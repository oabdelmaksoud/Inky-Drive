import Foundation
import Testing
@testable import MuseLink

@MainActor
struct AutomaticRouteTests {
    @MainActor
    private final class Link: AutomaticLink {
        var state: MuseLink.State = .connected
        var paired = true
        var onCommand: MuseLink.Handler?
        var messages: MuseMessageHandlers?
        var recordings: [Data] = []
        var connects = 0
        var disconnects = 0
        var sent: () -> Void = {}
        func connect() { connects += 1 }
        func disconnect() { disconnects += 1 }
        func startMessages(_ handlers: MuseMessageHandlers) -> Bool { messages = handlers; return true }
        func say(_ wav: Data) { recordings.append(wav); sent() }
        func endMessages() { messages = nil }
    }

    @Test func classifiesWholeRequests() {
        let phone = QuickFact.Phone(now: .now, zone: .current, locale: .current, battery: 0.5,
                                    isCharging: false, isLowPower: false, system: "27")
        for local in ["Open Clock", "Open Clock, tap Timers", "What is my battery level?",
                      "Open Clock and tell me the time in Cairo", "Stop", "..."] {
            #expect(!AutomaticRoute.needsRemoteHelp(local, phone: phone))
        }
        for complex in ["Open Amazon and find me a good game to buy", "Compare these prices", "Explain gravity"] {
            #expect(AutomaticRoute.needsRemoteHelp(complex, phone: phone))
        }
    }

    @Test func cloudSelectionSkipsProviderForSimpleRequests() throws {
        let phone = QuickFact.Phone(now: .now, zone: .current, locale: .current, battery: 0.5,
                                    isCharging: false, isLowPower: false, system: "27")
        for words in ["Open Clock", "What is my battery level?", "Stop", "Open Clock and tell me the time in Cairo"] {
            let mind = try AutomaticRoute.cloudMind(for: words, phone: phone) {
                Issue.record("Local requests must not load cloud credentials")
                throw CloudFailure.configuration
            }
            #expect(mind == nil)
        }
    }

    @Test func complexCloudTurnUsesOnlyChosenProvider() async throws {
        let phone = QuickFact.Phone(now: .now, zone: .current, locale: .current, battery: 0.5,
                                    isCharging: false, isLowPower: false, system: "27")
        let words = "Compare these prices"
        let selected = try AutomaticRoute.cloudMind(for: words, phone: phone) {
            try CloudMind(provider: .openAI, model: "test", key: "mock") { request in
                #expect(request.url?.host == "api.openai.com")
                let text = #"{"want":"know","app":""}"#
                return (try JSONSerialization.data(withJSONObject: ["choices": [["message": ["content": text]]]]), 200)
            }
        }
        let mind = try #require(selected)
        let route = try await mind.route(words)
        #expect(route == .go(app: nil, path: [], want: .know, isGeneral: false))
        #expect(throws: CloudFailure.configuration) {
            try AutomaticRoute.cloudMind(for: words, phone: phone) { throw CloudFailure.configuration }
        }
    }

    @Test func noNetworkWithoutConsentOrPairing() async throws {
        for (allowed, paired) in [(true, false), (false, true)] {
            let link = Link()
            link.paired = paired
            let result = try await AutomaticRoute(connection: link).ask(Data(), consent: { allowed }) { _, _ in .ok() }
            #expect(result == nil)
            #expect(link.connects == 0)
            #expect(link.recordings.isEmpty)
        }
    }

    @Test func fallbackOnlyBeforeDispatch() async throws {
        let link = Link()
        link.state = .waiting("Offline")
        let local = try await AutomaticRoute(connection: link).ask(Data(), consent: { true }) { _, _ in .ok() }
        #expect(local == nil)
        #expect(link.recordings.isEmpty)
        link.state = .connected
        link.sent = { [weak link] in link?.messages?.lost() }
        let wav = Data([1, 2, 3])
        let result = try await AutomaticRoute(connection: link).ask(wav, consent: { true }) { _, _ in .ok() }
        #expect(result != nil)
        #expect(link.recordings == [wav])
        #expect(link.disconnects == 2)
        #expect(link.onCommand == nil)
    }

    @Test func endRevokesPendingCommands() async throws {
        let link = Link()
        let route = AutomaticRoute(connection: link)
        var actions = 0
        let (events, signal) = AsyncStream<Void>.makeStream()
        link.sent = { signal.yield(()) }
        let task = Task { @MainActor in
            try await route.ask(Data(), consent: { true }) { _, _ in
                actions += 1
                return .ok()
            }
        }
        for await _ in events { break }
        let handler = try #require(link.onCommand)
        let accepted = await handler(.home, 5)
        #expect(accepted.succeeded)
        link.messages?.said("Done")
        let late = await handler(.home, 5)
        #expect(!late.succeeded)
        #expect(try await task.value == .said("Done"))
        #expect(actions == 1)
        #expect(link.disconnects == 1)
    }
}
