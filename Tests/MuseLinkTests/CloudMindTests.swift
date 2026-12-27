import Foundation
import Testing
@testable import MuseLink

struct CloudMindTests {
    @Test(arguments: [CloudProvider.claude, .gemini])
    func catalogAccess(_ provider: CloudProvider) async throws {
        let client = try CloudMind(provider: provider, model: "unverified", key: "test-token") { request in
            #expect(request.httpMethod == "GET")
            #expect(request.httpBody == nil)
            #expect(request.cachePolicy == .reloadIgnoringLocalCacheData)
            #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
            if provider == .claude {
                #expect(request.url?.absoluteString == "https://api.anthropic.com/v1/models?limit=1")
                #expect(request.value(forHTTPHeaderField: "x-api-key") == "test-token")
                #expect(request.value(forHTTPHeaderField: "anthropic-version") == "2023-06-01")
                return (Data(#"{"data":[{"id":"claude-test"}]}"#.utf8), 200)
            }
            #expect(request.url?.absoluteString == "https://generativelanguage.googleapis.com/v1beta/models?pageSize=1")
            #expect(request.value(forHTTPHeaderField: "x-goog-api-key") == "test-token")
            return (Data(#"{"models":[{"name":"models/gemini-test"}]}"#.utf8), 200)
        }
        try await client.checkAccess()
    }

    @Test func catalogErrors() async throws {
        for (status, expected) in [(400, CloudFailure.credentials), (401, .credentials), (403, .credentials),
                                   (429, .limit), (302, .unavailable), (500, .unavailable), (200, .response)] {
            let client = try CloudMind(provider: .gemini, model: "m", key: "k") { _ in
                (Data(#"{"models":[{}]}"#.utf8), status)
            }
            await #expect(throws: expected) { try await client.checkAccess() }
        }
    }

    @Test(arguments: [CloudProvider.openAI, .openRouter])
    func unsupportedCatalog(_ provider: CloudProvider) async throws {
        let client = try CloudMind(provider: provider, model: "m", key: "k") { _ in
            Issue.record("Unexpected catalog request")
            throw CloudFailure.unavailable
        }
        await #expect(throws: CloudFailure.configuration) { try await client.checkAccess() }
    }

    @Test(arguments: CloudProvider.allCases)
    func providerFormat(_ provider: CloudProvider) async throws {
        let client = try CloudMind(provider: provider, model: "test-model", key: "test-token") { request in
            let expected: [CloudProvider: String] = [.claude: "api.anthropic.com", .gemini: "generativelanguage.googleapis.com",
                                                   .openAI: "api.openai.com", .openRouter: "openrouter.ai"]
            #expect(request.url?.host == expected[provider])
            #expect(request.url?.scheme == "https")
            #expect(request.httpMethod == "POST")
            let data = try #require(request.httpBody)
            #expect(!String(decoding: data, as: UTF8.self).contains("test-token"))
            let body = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
            #expect(body["model"] as? String == "test-model")
            #expect(body["provider"] == nil)
            let reply = #"{"want":"know","app":"Clock"}"#
            if provider == .claude {
                #expect(request.value(forHTTPHeaderField: "x-api-key") == "test-token")
                #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
                #expect(body["system"] != nil)
                return (try JSONSerialization.data(withJSONObject: ["content": [["type": "text", "text": reply]]]), 200)
            }
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer test-token")
            return (try JSONSerialization.data(withJSONObject: ["choices": [["message": ["content": reply]]]]), 200)
        }
        let route = try await client.mind.route("What alarms are set?")
        #expect(route == .go(app: "Clock", path: [], want: .know, isGeneral: false))
    }

    @Test(arguments: ["openrouter/free", "meta-llama/llama-3.3-70b-instruct:free"])
    func freeOpenRouterOnlyUsesZeroPricedEndpoints(_ model: String) async throws {
        let client = try CloudMind(provider: .openRouter, model: model, key: "test-token") { request in
            let data = try #require(request.httpBody)
            let body = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
            #expect(body["model"] as? String == model)
            #expect(body["models"] == nil)
            let provider = try #require(body["provider"] as? [String: Any])
            #expect(provider["max_price"] as? [String: Int] == ["prompt": 0, "completion": 0, "request": 0])
            #expect(provider["order"] == nil)
            let reply = #"{"answer":"Paris"}"#
            return (try JSONSerialization.data(withJSONObject: ["choices": [["message": ["content": reply]]]]), 200)
        }
        let answer = try await client.mind.tell("What is the capital of France?")
        #expect(answer == "Paris")
    }

    @Test func freeOpenRouterStopsOnLimits() async throws {
        for (status, response) in [(429, "{}"), (402, "{}"), (200, #"{"error":{"code":429}}"#),
                                   (200, #"{"choices":[{"error":{"code":429}}]}"#)] {
            var calls = 0
            let client = try CloudMind(provider: .openRouter, model: "openrouter/free", key: "test-token") { _ in
                calls += 1
                return (Data(response.utf8), status)
            }
            await #expect(throws: CloudFailure.limit) { try await client.mind.tell("question") }
            #expect(calls == 1)
        }
    }

    private func mock(_ text: String, status: Int = 200) throws -> AppleWork.Mind {
        try CloudMind(provider: .openAI, model: "m", key: "k") { _ in
            (try JSONSerialization.data(withJSONObject: ["choices": [["message": ["content": text]]]]), status)
        }.mind
    }

    @Test func groundedAction() async throws {
        let mind = try mock(#"{"action":"tap","target":"Alarms"}"#)
        let move = try await mind.next("Choose alarms", ["Alarms"], [])
        #expect(move == .act(.tap(labels: ["Alarms"])))
        await #expect(throws: CloudFailure.response) { try await mind.next("Choose alarms", ["Timers"], []) }
        let typing = try mock(#"{"action":"type","target":"unrequested"}"#)
        await #expect(throws: CloudFailure.response) { try await typing.next("Type hello", [], []) }
    }

    @Test func pageRequestCannotBecomeAnEdit() async throws {
        let mind = try mock(#"{"want":"change","app":"Settings","path":["Bluetooth"]}"#)
        let route = try await mind.route("Show me Bluetooth settings")
        #expect(route == .go(app: "Settings", path: ["Bluetooth"], want: .see, isGeneral: false))
    }

    @Test func failClosed() async throws {
        #expect(throws: CloudFailure.configuration) { try CloudMind(provider: .gemini, model: "m", key: "a\nb") }
        await #expect(throws: CloudFailure.credentials) { try await mock("", status: 401).route("request") }
        await #expect(throws: CloudFailure.limit) { try await mock("", status: 429).route("request") }
        await #expect(throws: CloudFailure.response) { try await mock("invalid").route("request") }
    }
}
