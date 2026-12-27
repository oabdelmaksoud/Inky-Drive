import Testing
@testable import MuseLink

@MainActor @Suite struct AppleStepTests {
    private let request = "In Calculator, tap the digit after seven, then tap the digit before five"

    private let keypad = (0...9).map(String.init) + ["AC", "+"]

    private func work(screen: @escaping () async throws -> [String] = { [] },
                      act: @escaping (MusePlan) async throws -> AppleWork.Outcome,
                      next: @escaping (String, [String], [String]) async throws -> AppleMove) -> AppleWork {
        AppleWork(screen: screen, act: act, mind: .init(route: { _ in
            Issue.record("Named tap intent should skip the navigation classifier")
            return .ignore
        }, answer: { _, _ in nil }, tell: { _ in "" }, next: next), pause: { _ in })
    }

    @Test func inferredTapsUseTheLatestScreenInOrder() async throws {
        var steps: [MusePlan.Step] = []
        let worker = work(screen: { keypad }, act: { plan in
            steps += plan.steps
            return .init(worked: true, problem: "", texts: [["8"], ["4"], ["84"]][steps.count - 1])
        }, next: { words, page, done in
            #expect(words.hasPrefix("tap the digit"))
            #expect(page == [["8"], ["4"], ["84"]][done.count])
            if done.count >= 2 { Issue.record("Unnecessary planning call"); return .finished }
            return .act(.tap(labels: page))
        })
        let result = try await worker.run(request)
        #expect(steps == [.open(names: ["Calculator"]), .tap(labels: ["8"]), .tap(labels: ["4"])])
        #expect(result == .said("I tapped “8”, tapped “4”. Check the screen."))
    }

    @Test func failedTapRefreshesAndDoesNotRepeat() async throws {
        var steps: [MusePlan.Step] = []
        var reads = 0
        let worker = work(screen: { reads += 1; return reads == 1 ? keypad : ["8", "9"] }, act: { plan in
            steps += plan.steps
            return .init(worked: steps.count == 1, problem: "", texts: ["8"])
        }, next: { words, page, done in
            #expect(done.isEmpty)
            if steps.count == 2 {
                #expect(page == ["8", "9"])
                #expect(words.contains("attempt failed"))
            }
            return .act(.tap(labels: ["8"]))
        })
        let result = try await worker.run(request)
        #expect(reads == 2)
        #expect(steps.count == 2)
        #expect(result != .said(AppleWork.done))
    }

    @Test func onlyVisibleTapsAreAllowed() async throws {
        for step in [MusePlan.Step.enter, .type(text: "8"), .tap(labels: ["9"])] {
            var steps: [MusePlan.Step] = []
            let worker = work(act: { plan in
                steps += plan.steps
                return .init(worked: true, problem: "", texts: ["8"])
            }, next: { _, _, _ in .act(step) })
            _ = try await worker.run(request)
            #expect(steps == [.open(names: ["Calculator"])])
        }
    }

    @Test func cancellationAfterPlanningStopsTheTap() async throws {
        var steps: [MusePlan.Step] = []
        let worker = work(act: { plan in
            steps += plan.steps
            return .init(worked: true, problem: "", texts: ["8"])
        }, next: { _, _, _ in
            withUnsafeCurrentTask { $0?.cancel() }
            return .act(.tap(labels: ["8"]))
        })
        let task = Task { try await worker.run(request) }
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(steps == [.open(names: ["Calculator"])])
    }

    @Test func distinguishTapCommandsFromQuestions() {
        #expect(AppleCheck.appTaps("Open Calculator and tap the digit after seven")?.0 == "Calculator")
        #expect(!AppleCheck.asksForPage("Open Calculator. Tap the digit after seven"))
        #expect(AppleCheck.appTaps("What happens in Calculator if I tap the digit after seven?") == nil)
        #expect(AppleCheck.appTaps("Open Clock and tell me what to tap") == nil)
        #expect(AppleCheck.appTaps("In Calculator, tap 5 and then go home") == nil)
    }
}
