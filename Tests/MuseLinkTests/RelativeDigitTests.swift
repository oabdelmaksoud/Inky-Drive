import Testing
@testable import MuseLink

@MainActor @Suite struct RelativeDigitTests {
    private let request = "In Calculator, tap the digit after seven, then tap the digit before five."
    private let keypad = (0...9).map(String.init) + ["+", "AC"]
    private let open = MusePlan.Step.open(names: ["Calculator"])

    @Test(arguments: [OpenRouterFree.router, "vendor/chosen:free"])
    func freeCalculatorUsesNoProviderForExactRelativeTaps(_ model: String) async throws {
        var steps = [MusePlan.Step](), notes = [AppleWork.Miss](), reads = 0
        let client = try CloudMind(provider: .openRouter, model: model, key: "mock") { _ in
            Issue.record("This exact digit sequence needs no provider request")
            throw CloudFailure.unavailable
        }
        let worker = AppleWork(screen: { reads += 1; return keypad }, act: { plan in
            steps += plan.steps
            return .init(worked: true, problem: "", texts: keypad)
        }, mind: client.mind, pause: { _ in }, note: { notes.append($0) })
        _ = try await worker.run(request)
        #expect(steps == [open, .tap(labels: ["8"]), .tap(labels: ["4"])])
        #expect(notes == [.localDigitPlan])
        #expect(reads == 2)
    }

    @Test(arguments: ["In Clock, tap the digit after four", "In Calculator, tap the largest digit"])
    func unrelatedTapsStillUsePlanning(_ words: String) async throws {
        var calls = 0
        let worker = AppleWork(screen: { keypad }, act: { _ in
            .init(worked: true, problem: "", texts: keypad)
        }, mind: .init(preferLocalDigits: true, route: { _ in .ignore }, answer: { _, _ in nil },
                       tell: { _ in "" }, next: { _, _, _ in calls += 1; return .impossible }),
           pause: { _ in })
        _ = try await worker.run(words)
        #expect(calls == 1)
    }

    private func work(steps: @escaping (MusePlan.Step) -> Void,
                      current: @escaping () -> [String],
                      fallback: @escaping () -> Void = {},
                      next: @escaping () throws -> AppleMove) -> AppleWork {
        AppleWork(screen: current, act: { plan in
            steps(plan.steps[0])
            return .init(worked: true, problem: "", texts: current())
        }, mind: .init(route: { _ in .ignore }, answer: { _, _ in nil }, tell: { _ in "" },
                       next: { _, _, _ in try next() }), pause: { _ in },
                  note: { if $0 == .localDigitFallback { fallback() } })
    }

    @Test(arguments: [CloudFailure.unavailable, .response, .limit, .model])
    func fallsBackOnce(_ error: CloudFailure) async throws {
        var steps = [MusePlan.Step](), calls = 0, fallbacks = 0
        let worker = work(steps: { steps.append($0) }, current: { keypad }, fallback: { fallbacks += 1 }) {
            calls += 1
            throw error
        }
        _ = try await worker.run(request)
        #expect(calls == 1 && fallbacks == 1)
        #expect(steps == [open, .tap(labels: ["8"]), .tap(labels: ["4"])])
    }

    @Test func launchNeedsCalculatorControlsAsWellAsDigits() {
        #expect(AppleWork.visibleCalculatorKeypad(keypad))
        #expect(AppleWork.visibleCalculatorKeypad(["%", "+/_", "1", "2", "4", "5", "6", "8", "9"]))
        #expect(!AppleWork.visibleCalculatorKeypad((0...9).map(String.init)))
        #expect(!AppleWork.visibleCalculatorKeypad(["Calculator", "AC", "+", "1", "2", "3"]))
    }

    @Test func partialConversionKeypadWithOCRSignToggle() {
        let labels = ["%", "+/_", "1", "2", "4", "5", "6", "8", "9"]
        #expect(AppleCheck.visibleKeypad(labels, remaining: ["8", "4"]))
        #expect(!AppleCheck.visibleKeypad(labels, remaining: ["7"]))
    }

    @Test func resumesAtNextDigit() async throws {
        var steps = [MusePlan.Step](), calls = 0
        let worker = work(steps: { steps.append($0) }, current: { keypad }) {
            calls += 1
            if calls == 1 { return .act(.tap(labels: ["2"])) }
            throw CloudFailure.unavailable
        }
        _ = try await worker.run("Open Calculator and tap the number before 3 then press the digit that comes right after zero")
        #expect(steps == [open, .tap(labels: ["2"]), .tap(labels: ["1"])])
        #expect(calls == 2)
    }

    @Test func stopsOnWrongKeyOrChangedScreen() async throws {
        for latest in [keypad + ["8"], keypad.filter { $0 != "4" }, ["8", "4"], (0...9).map(String.init) + ["+", "%"]] {
            var steps = [MusePlan.Step](), changed = false
            let worker = work(steps: { steps.append($0) }, current: { changed ? latest : keypad }) {
                changed = true
                throw CloudFailure.unavailable
            }
            _ = try await worker.run(request)
            #expect(steps == [open])
        }
        var steps = [MusePlan.Step]()
        let wrong = work(steps: { steps.append($0) }, current: { keypad }) { .act(.tap(labels: ["7"])) }
        _ = try await wrong.run(request)
        #expect(steps == [open])
        let changed = work(steps: { steps.append($0) }, current: { steps.count > 2 ? ["4"] : keypad }) {
            throw CloudFailure.limit
        }
        _ = try await changed.run(request)
        #expect(steps == [open, open, .tap(labels: ["8"])])
    }

    @Test func modelSuccessCannotActOnReplacedKeypad() async throws {
        var steps = [MusePlan.Step](), changed = false
        let worker = work(steps: { steps.append($0) }, current: { changed ? ["8", "4"] : keypad }) {
            changed = true
            return .act(.tap(labels: ["8"]))
        }
        _ = try await worker.run(request)
        #expect(steps == [open])
    }

    @Test func rejectsAmbiguityAndOtherApps() async {
        for words in ["In Clock, tap the digit after 1", "In Calculator tap the digit before zero",
                      "In Calculator tap the digit after 9", "In Calculator tap the digit after 3 or 4",
                      "In Calculator tap the digit before 4 then tap the digit after 2"] {
            var steps = [MusePlan.Step]()
            let worker = work(steps: { steps.append($0) }, current: { keypad }) { throw CloudFailure.unavailable }
            await #expect(throws: CloudFailure.unavailable) { try await worker.run(words) }
            #expect(steps.count == 1)
        }
    }

    @Test func cancellationAndDeniedCredentialsStopInput() async {
        var steps = [MusePlan.Step]()
        let denied = work(steps: { steps.append($0) }, current: { keypad }) { throw CloudFailure.credentials }
        await #expect(throws: CloudFailure.credentials) { try await denied.run(request) }
        let cancelled = work(steps: { steps.append($0) }, current: { keypad }) {
            withUnsafeCurrentTask { $0?.cancel() }
            throw CloudFailure.unavailable
        }
        let task = Task { try await cancelled.run(request) }
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(steps == [open, open])
    }
}
