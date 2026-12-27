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
        var reads = 0
        let worker = AppleWork(screen: { reads += 1; return ["7", "5", "4", "Call"] }, act: { _ in
            Issue.record("Digits alone cannot identify Calculator")
            return .init(worked: false, problem: "", texts: [])
        }, mind: .init(onDevice: true, route: { _ in .ignore }, answer: { _, _ in nil }, tell: { _ in "" },
                       next: { _, _, _ in .impossible }), pause: { _ in }, note: { notes.append($0) })
        _ = try await worker.run("Tap half of fourteen then tap half of ten then tap double two.")
        #expect(notes == [.keypadMissing])
        #expect(reads == 2)
    }

    @Test func lateKeypadDoesNotRelaunchOrRetap() async throws {
        var steps = [MusePlan.Step]()
        var reads = 0
        let worker = AppleWork(screen: { reads += 1; return keypad }, act: { plan in
            steps += plan.steps
            return .init(worked: true, problem: "", texts: steps.count == 1 ? ["AC", "8"] : keypad)
        }, mind: .init(onDevice: true, route: { _ in .ignore }, answer: { _, _ in nil }, tell: { _ in "" },
                       next: { _, screen, _ in
            #expect(screen == keypad)
            return .act(.tap(labels: ["8"]))
        }), pause: { _ in })
        _ = try await worker.run("Open Calculator, tap half of sixteen.")
        #expect(reads == 2) // After launch, then revalidate immediately before touch.
        #expect(steps == [.open(names: ["Calculator"]), .tap(labels: ["8"])])
    }

    @Test(arguments: ["recovered", "missingAfterTap", "missingBeforeTouch", "ambiguous"])
    func incompleteFramesOnlyRetryObservation(_ scenario: String) async throws {
        let gap = ["Display 7", "5"]
        var reads = 0, decisions = 0
        var notes = [AppleWork.Miss]()
        var steps = [MusePlan.Step]()
        let worker = AppleWork(screen: {
            reads += 1
            switch reads {
            case 1: return keypad // pre-dispatch for 7
            case 2: return scenario == "missingAfterTap" ? gap : keypad
            case 3: return gap // pre-dispatch for 5
            case 4: return scenario == "missingBeforeTouch" ? gap : keypad
            default: Issue.record("Exceeded the read-only retry budget"); return []
            }
        }, act: { plan in
            steps += plan.steps
            let afterSeven = scenario == "ambiguous" ? keypad + ["5"] : gap
            return .init(worked: true, problem: "", texts: steps.count == 2 ? afterSeven : keypad)
        }, mind: .init(onDevice: true, route: { _ in .ignore }, answer: { _, _ in nil }, tell: { _ in "" },
                       next: { _, page, done in
            #expect(page == keypad)
            decisions += 1
            return .act(.tap(labels: [done.isEmpty ? "7" : "5"]))
        }), pause: { _ in }, note: { notes.append($0) })
        _ = try await worker.run("In Calculator, tap half of fourteen then tap half of ten.")
        var expected = [MusePlan.Step.open(names: ["Calculator"]), .tap(labels: ["7"])]
        if scenario == "recovered" { expected.append(.tap(labels: ["5"])) }
        #expect(steps == expected)
        #expect(decisions == (scenario == "missingAfterTap" || scenario == "ambiguous" ? 1 : 2))
        #expect(reads == (scenario == "ambiguous" ? 1 : scenario == "missingAfterTap" ? 2 : 4))
        #expect(notes.contains(.keypadMissing) == (scenario != "recovered"))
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

    @Test(arguments: ["Alarms", "Show my alarms", "Set this up", "Don’t open Clock",
                      "I was talking about Clock", "Open Settings and show my alarms", "In Calculator, tap half",
                      "Tap the digit after", "Half of fourteen", "Tap"])
    func fragmentsCannotLaunchAnInferredApp(_ request: String) async throws {
        let worker = AppleWork(screen: { ["Alarms"] }, act: { _ in
            Issue.record("An unrequested app or gesture was dispatched")
            return .init(worked: true, problem: "", texts: [])
        }, mind: .init(onDevice: true, route: { _ in .go(app: "Clock", path: ["Alarms"], want: .change, isGeneral: false) },
                       answer: { _, _ in nil }, tell: { _ in "" }, next: { _, _, _ in .act(.home) }), pause: { _ in })
        _ = try await worker.run(request)
    }

    @Test(arguments: [MusePlan.Step.open(names: ["Clock"]), .home, .back, .scroll(.down)])
    func modelCannotIntroduceUnrequestedNavigation(_ step: MusePlan.Step) async throws {
        let worker = AppleWork(screen: { ["List"] }, act: { _ in
            Issue.record("Model introduced an unrequested navigation step")
            return .init(worked: true, problem: "", texts: [])
        }, mind: .init(onDevice: true, route: { _ in .go(app: nil, path: [], want: .change, isGeneral: false) },
                       answer: { _, _ in nil }, tell: { _ in "" }, next: { _, _, _ in .act(step) }), pause: { _ in })
        _ = try await worker.run("Select the largest item")
    }

    @Test func navigationRequiresPositiveDirectionSpecificClauses() {
        #expect(AppleCheck.requestsNavigation(.back, in: "Select General, then go back."))
        #expect(AppleCheck.requestsNavigation(.scroll(.down), in: "Please scroll down once."))
        #expect(!AppleCheck.requestsNavigation(.scroll(.up), in: "Scroll down"))
        for request in ["Select background", "Select Back", "Select the scroll bar", "Don't go back",
                        "Select General and don’t scroll up", "Do not tap General then go back",
                        "Never scroll down", "Select the word scroll down"] {
            for step in [MusePlan.Step.back, .scroll(.up), .scroll(.down)] {
                #expect(!AppleCheck.requestsNavigation(step, in: request))
            }
        }
    }

    @Test func failedNavigationStopsWithoutBlindGestures() async throws {
        var steps = [MusePlan.Step]()
        let worker = AppleWork(screen: { ["List"] }, act: { plan in
            steps += plan.steps
            return .init(worked: true, problem: "", texts: ["List"])
        }, mind: .init(onDevice: true, route: { _ in .go(app: "Clock", path: ["Missing"], want: .change, isGeneral: false) },
                       answer: { _, _ in nil }, tell: { _ in "" }, next: { _, _, _ in
            Issue.record("A missing page should not act elsewhere")
            return .impossible
        }), pause: { _ in })
        _ = try await worker.run("Open Clock and set this up")
        #expect(steps == [.open(names: ["Clock"])])
    }

    @Test func explicitSettingsStillOpens() async throws {
        var steps = [MusePlan.Step]()
        let worker = AppleWork(screen: { [] }, act: { plan in
            steps += plan.steps
            return .init(worked: true, problem: "", texts: ["General"])
        }, mind: .init(onDevice: true, route: { _ in .ignore }, answer: { _, _ in nil },
                       tell: { _ in "" }, next: { _, _, _ in .impossible }), pause: { _ in })
        _ = try await worker.run("Open Settings")
        #expect(steps == [.open(names: ["Settings"])])
    }
}
