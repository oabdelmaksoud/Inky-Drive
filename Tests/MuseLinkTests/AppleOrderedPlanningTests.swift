import Testing
@testable import MuseLink

@MainActor @Suite struct AppleOrderedPlanningTests {
    private let keypad = (0...9).map(String.init) + ["AC", "+"]
    private let example = "In Calculator, tap half of sixteen, then tap the square root of nine, then tap double three."

    @Test(arguments: ["Tap half of fourteen then tap half of ten then tap double two",
                      "Tap half of 14. Then, tap half of ten, then tap double 2.",
                      "Please tap half of fourteen; tap half of ten. Tap double two!"])
    func splitSpeechContinuesOnTheVisibleKeypad(_ utterance: String) async throws {
        var steps = [MusePlan.Step]()
        var notes = [AppleWork.Miss]()
        let worker = AppleWork(screen: { keypad }, act: { plan in
            steps += plan.steps
            return .init(worked: true, problem: "", texts: keypad)
        }, mind: .init(onDevice: true, route: { _ in .ignore }, answer: { _, _ in nil }, tell: { _ in "" },
                       next: { _, _, done in .act(.tap(labels: [["7", "5", "4"][done.count]])) }),
           pause: { _ in }, note: { notes.append($0) })
        _ = try await worker.run(utterance)
        #expect(steps == ["7", "5", "4"].map { .tap(labels: [$0]) })
        #expect(notes == [.tapPlanning, .tapPlanning, .tapPlanning])
    }

    @Test(arguments: ["In Calculator, tap half of 14 then tap half of nine",
                      "Open Calculator, then tap half of 14 then tap half of 14",
                      "Launch Calculator and tap double two then open Messages",
                      "Tap half of 14 then tap half of nine", "Tap half of 14 then open Messages",
                      "Tap half of 14 then tap half of 14", "Tap half of fourteen or tap half of ten"])
    func noPartialDispatchOnAmbiguousSpeech(_ utterance: String) async throws {
        var notes = [AppleWork.Miss]()
        let worker = AppleWork(screen: { keypad }, act: { _ in
            Issue.record("Partially understood instructions cannot tap")
            return .init(worked: false, problem: "", texts: [])
        }, mind: .init(onDevice: true, route: { _ in .ignore }, answer: { _, _ in nil }, tell: { _ in "" },
                       next: { _, _, _ in .impossible }), pause: { _ in }, note: { notes.append($0) })
        _ = try await worker.run(utterance)
        #expect(notes == [.tapRejected])
    }

    @Test func wrongScreenBlocksArithmetic() async throws {
        var notes = [AppleWork.Miss]()
        let worker = AppleWork(screen: { ["7", "5", "4", "Call"] }, act: { _ in
            Issue.record("Digits alone cannot identify Calculator")
            return .init(worked: false, problem: "", texts: [])
        }, mind: .init(onDevice: true, route: { _ in .ignore }, answer: { _, _ in nil }, tell: { _ in "" },
                       next: { _, _, _ in .impossible }), pause: { _ in }, note: { notes.append($0) })
        _ = try await worker.run("Tap half of fourteen then tap half of ten then tap double two.")
        #expect(notes == [.keypadMissing])
    }

    @Test func reasoningUsesOneClauseAtATimeAndDoesNotSkipAnEarlyFinish() async throws {
        var steps = [MusePlan.Step]()
        var prompts = [String]()
        let worker = AppleWork(screen: { keypad }, act: { plan in
            if case .tap = plan.steps.first { #expect(plan.exactLabels) }
            steps += plan.steps
            return .init(worked: true, problem: "", texts: keypad)
        }, mind: .init(onDevice: true, route: { _ in .ignore }, answer: { _, _ in nil }, tell: { _ in "" },
                       next: { request, _, _ in
            prompts.append(request)
            switch prompts.count {
            case 1: return .act(.tap(labels: ["8"]))
            case 2: return .finished
            case 3: return .act(.tap(labels: ["3"]))
            default: return .act(.tap(labels: ["6"]))
            }
        }), pause: { _ in })
        _ = try await worker.run(example)
        #expect(steps == [.open(names: ["Calculator"]), .tap(labels: ["8"]), .tap(labels: ["3"]), .tap(labels: ["6"])])
        try #require(prompts.count == 4)
        #expect(prompts[0].contains("1 of 3 now: tap half of sixteen"))
        #expect(prompts[2] == "tap the square root of nine")
        #expect(prompts[3].contains("3 of 3 now: tap double three"))
    }

    @Test func literalLabelsRequireOneMatchOnEachFreshPage() async throws {
        var steps = [MusePlan.Step]()
        var page = ["General"]
        let worker = AppleWork(screen: { page }, act: { plan in
            steps += plan.steps
            if steps.count == 2 { page = ["About", "ABOUT"] }
            return .init(worked: true, problem: "", texts: page, settled: true)
        }, mind: .init(onDevice: true, route: { _ in .ignore }, answer: { _, _ in nil }, tell: { _ in "" },
                       next: { _, _, _ in Issue.record("Ambiguous labels cannot be guessed"); return .impossible }),
           pause: { _ in })
        _ = try await worker.run("Open Settings, tap General, then tap About")
        #expect(steps == [.open(names: ["Settings"]), .tap(labels: ["General"])])
    }

    @Test func incorrectReasoningNeverSubstitutesALocalTap() async throws {
        var steps = [MusePlan.Step]()
        let worker = AppleWork(screen: { keypad }, act: { plan in
            steps += plan.steps
            return .init(worked: true, problem: "", texts: keypad)
        }, mind: .init(onDevice: true, route: { _ in .ignore }, answer: { _, _ in nil }, tell: { _ in "" },
                       next: { _, _, _ in .act(.tap(labels: ["7"])) }), pause: { _ in })
        _ = try await worker.run(example)
        #expect(steps == [.open(names: ["Calculator"])])
    }

    @Test func failedNavigationHandsOffLatestObservation() async throws {
        var seen = [[String]]()
        let worker = AppleWork(screen: { ["stale"] }, act: { plan in
            switch plan.steps[0] {
            case .open: return .init(worked: true, problem: "", texts: ["List"])
            case .tap: return .init(worked: false, problem: "", texts: ["Before navigation"])
            case .scroll(.down): return .init(worked: true, problem: "", texts: ["Current page"])
            default: return .init(worked: true, problem: "", texts: ["Interim page"])
            }
        }, mind: .init(onDevice: true, route: { _ in .go(app: "Clock", path: ["Missing"], want: .change, isGeneral: false) },
                       answer: { _, _ in nil }, tell: { _ in "" }, next: { _, page, _ in
            seen.append(page)
            return .impossible
        }), pause: { _ in })
        _ = try await worker.run("Set this up")
        #expect(seen == [["Current page"]])
    }
}
