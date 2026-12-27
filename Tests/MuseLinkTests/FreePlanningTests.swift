import Foundation
import Testing
@testable import MuseLink

struct FreePlanningTests {
    @Test func paidAndOtherProvidersKeepTheirPlanner() throws {
        for (provider, model) in [(CloudProvider.openRouter, "vendor/paid"),
                                  (.openAI, "vendor/fast:free"), (.gemini, OpenRouterFree.router)] {
            let client = try CloudMind(provider: provider, model: model, key: "mock") { _ in
                Issue.record("Choosing a planner should never make a request")
                throw CloudFailure.unavailable
            }
            #expect(!client.mind.preferLocalDigits)
        }
    }

    private func reply(_ text: String) throws -> (Data, Int) {
        (try JSONSerialization.data(withJSONObject: ["choices": [["message": ["content": text]]]]), 200)
    }

    @MainActor @Test(arguments: [false, true])
    func indirectArithmeticRequiresProviderSteps(_ failSecond: Bool) async throws {
        let words = "In Calculator, tap the smallest even prime, then tap the square root of sixteen, then tap half of ten"
        let keypad = (0...9).map(String.init) + ["AC", "+"]
        var calls = 0, steps = [MusePlan.Step](), notes = [AppleWork.Miss]()
        let mind = try CloudMind(provider: .openRouter, model: OpenRouterFree.router, key: "mock") { _ in
            calls += 1
            if failSecond && calls == 2 { return (Data(), 429) }
            let digit = try #require([1: 2, 2: 4, 3: 5][calls])
            return try reply(#"{"action":"tap","target":\#(digit)}"#)
        }.mind
        #expect(mind.preferLocalDigits)
        let worker = AppleWork(screen: { keypad }, act: { plan in
            steps += plan.steps
            return .init(worked: true, problem: "", texts: keypad)
        }, mind: mind, pause: { _ in }, note: { notes.append($0) })
        if failSecond {
            await #expect(throws: CloudFailure.limit) { try await worker.run(words) }
            #expect(calls == 2)
            #expect(steps == [.open(names: ["Calculator"]), .tap(labels: ["2"])])
            #expect(notes == [.openRouterFreeStep])
        } else {
            _ = try await worker.run(words)
            #expect(calls == 3)
            #expect(steps == [.open(names: ["Calculator"]), .tap(labels: ["2"]), .tap(labels: ["4"]), .tap(labels: ["5"])])
            #expect(notes == [.openRouterFreeStep, .openRouterFreeStep, .openRouterFreeStep])
        }
    }

    @Test(arguments: ["{}", "invalid JSON", "unavailable"])
    func autoRetriesPlanningOnlyOnce(_ first: String) async throws {
        var requests = [URLRequest]()
        let mind = try CloudMind(provider: .openRouter, model: OpenRouterFree.router, key: "mock") { request in
            requests.append(request)
            if requests.count == 1 {
                if first == "unavailable" { throw URLError(.timedOut) }
                return try reply(first)
            }
            return try reply(#"{"want":"change","app":"Calculator"}"#)
        }.mind
        let route = try await mind.route("In Calculator tap the key after three")
        #expect(route == .go(app: "Calculator", path: [], want: .change, isGeneral: false))
        #expect(requests.map(\.timeoutInterval) == [6, 12])
        for request in requests {
            let data = try #require(request.httpBody)
            let body = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
            #expect(body["model"] as? String == OpenRouterFree.router)
            #expect(body["models"] == nil)
            #expect(body["response_format"] as? [String: String] == ["type": "json_object"])
            #expect(body["max_tokens"] as? Int == 384)
            #expect(body["reasoning"] as? [String: String] == ["effort": "minimal"])
            let provider = try #require(body["provider"] as? [String: Any])
            #expect(provider["sort"] as? String == "latency")
            #expect(provider["max_price"] as? [String: Int] == ["request": 0, "prompt": 0, "completion": 0])
        }
    }

    @Test func unavailableDecisionRetriesWithLongerTimeout() async throws {
        var timeouts = [TimeInterval]()
        let mind = try CloudMind(provider: .openRouter, model: OpenRouterFree.router, key: "mock") { request in
            timeouts.append(request.timeoutInterval)
            if timeouts.count == 1 { return (Data(), 503) }
            return try reply(#"{"action":"tap","target":4}"#)
        }.mind
        let move = try await mind.next("Tap twice two", ["4"], [])
        #expect(move == .act(.tap(labels: ["4"])))
        #expect(timeouts == [6, 12])
    }

    @Test func nextUsesProgressAndVisibleDigit() async throws {
        var calls = 0
        let mind = try CloudMind(provider: .openRouter, model: OpenRouterFree.router, key: "mock") { request in
            calls += 1
            let data = try #require(request.httpBody)
            #expect(String(decoding: data, as: UTF8.self).contains("tapped 3"))
            return try reply(calls == 1 ? "{}" : #"{"action":"tap","target":4}"#)
        }.mind
        let move = try await mind.next("Tap three then its successor", ["3", "4"], ["tapped 3"])
        #expect(move == .act(.tap(labels: ["4"])))
        #expect(calls == 2)
    }

    @Test(arguments: [#"{"action":"tap","target":6}"#, #"{"action":"tap","target":42}"#,
                      #"{"action":"type","target":4}"#, #"{"action":"tap","target":"Missing"}"#])
    func invalidTargetsFailClosed(_ text: String) async throws {
        var calls = 0
        let mind = try CloudMind(provider: .openRouter, model: OpenRouterFree.router, key: "mock") { _ in
            calls += 1
            return try reply(text)
        }.mind
        await #expect(throws: CloudFailure.response) { try await mind.next("Tap 4", ["4", "42"], []) }
        #expect(calls == 1)
    }

    @Test(arguments: [400, 404, 422])
    func unsupportedJSONModeRelaxesFormatOnlyOnce(_ status: Int) async throws {
        var calls = 0
        let mind = try CloudMind(provider: .openRouter, model: OpenRouterFree.router, key: "mock") { request in
            calls += 1
            let data = try #require(request.httpBody)
            let body = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
            #expect(body["model"] as? String == OpenRouterFree.router)
            #expect((body["response_format"] != nil) == (calls == 1))
            #expect((body["reasoning"] != nil) == (calls == 1))
            #expect(body["max_tokens"] as? Int == 384)
            let provider = try #require(body["provider"] as? [String: Any])
            #expect(provider["sort"] as? String == "latency")
            #expect(provider["max_price"] as? [String: Int] == ["request": 0, "prompt": 0, "completion": 0])
            return (Data(), status)
        }.mind
        await #expect(throws: CloudFailure.model) { try await mind.route("Tap four") }
        #expect(calls == 2)
    }

    @Test func retryBudgetAndLimits() async throws {
        for (model, status, expected, count) in [(OpenRouterFree.router, 503, CloudFailure.unavailable, 2),
                                                  (OpenRouterFree.router, 429, .limit, 1),
                                                  (OpenRouterFree.router, 401, .credentials, 1),
                                                  ("vendor/fixed:free", 503, .unavailable, 1),
                                                  ("vendor/paid", 503, .unavailable, 1)] {
            var calls = 0
            let mind = try CloudMind(provider: .openRouter, model: model, key: "mock") { _ in
                calls += 1
                return (Data(), status)
            }.mind
            await #expect(throws: expected) { try await mind.next("Tap 4", ["4"], []) }
            #expect(calls == count)
        }
    }
}
