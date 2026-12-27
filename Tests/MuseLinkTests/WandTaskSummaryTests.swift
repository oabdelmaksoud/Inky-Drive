import Testing
@testable import MuseLink

@MainActor @Suite struct WandTaskSummaryTests {
    @Test func verifiedResultExpiresWithoutExtendingOnFollowUps() {
        var task = WandTaskSummary()
        let start = ContinuousClock.now
        task.record(MusePlan(steps: [.open(names: ["Calculator"])]))
        for number in ["7", "5", "4"] { task.record(MusePlan(steps: [.tap(labels: [number])])) }
        #expect(task.reply(to: "What was the result?") == "I don’t have a recent verified number.")
        task.finish(verifiedDisplay: "754", now: start)
        #expect(task.reply(to: "How many steps?", now: start) == "I completed 4 steps.")
        #expect(task.reply(to: "What did you just do?", now: start) == "I made 3 taps in Calculator and verified 754.")
        #expect(task.reply(to: "What was the last number?", now: start + .seconds(59)) == "Calculator showed 754.")
        #expect(task.reply(to: "What was the result?", now: start + .seconds(60)) == "I don’t have a recent verified number.")
        #expect(task.reply(to: "How many steps?") == "I don’t have a recent completed task.")
    }

    @Test func navigationSummaryExcludesLabelsAndFailedReplacements() {
        var task = WandTaskSummary()
        task.record(MusePlan(steps: [.open(names: ["Private app"]), .scroll(.down), .tap(labels: ["Secret"])]))
        task.finishIfConfirmed(.said(AppleWork.done))
        #expect(task.reply(to: "What did you just do?") == "I completed 3 steps. 1 app launch, 1 tap, 1 scroll.")
        #expect(task.reply(to: "What was the result?") == "I don’t have a recent verified number.")
        #expect(task.reply(to: "What did you just do then do it again") == nil)
        #expect(task.reply(to: "Repeat your answer") == nil)
        task.record(MusePlan(steps: [.back]))
        task.finishIfConfirmed(.said(AppleWork.uncertain))
        #expect(task.reply(to: "How many steps?") == "I don’t have a recent completed task.")
    }

    @Test(arguments: ["", "1.2", "1234567", "1 and tap 2", "−1"])
    func onlyShortNumericObservationsCanBeRecalled(_ value: String) {
        var task = WandTaskSummary()
        task.record(MusePlan(steps: [.tap(labels: ["8"])]))
        task.finish(verifiedDisplay: value)
        #expect(task.reply(to: "What was the last number?") == "I don’t have a recent verified number.")
    }
}
