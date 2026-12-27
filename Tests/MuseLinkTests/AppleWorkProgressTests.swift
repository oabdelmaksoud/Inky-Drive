import Testing
@testable import MuseLink

@MainActor @Suite struct AppleWorkProgressTests {
    private func mind(_ next: @escaping ([String], [String]) -> AppleMove) -> AppleWork.Mind {
        .init(route: { _ in .go(app: nil, path: [], want: .change, isGeneral: false) },
              answer: { _, _ in nil }, tell: { _ in "" }, next: { _, page, done in next(page, done) })
    }

    @Test func groupedScrollsUseOneCheckedPhonePlan() async throws {
        var plans: [MusePlan] = []
        var progress: [String] = []
        let work = AppleWork(screen: { [] }, act: { plan in
            plans.append(plan)
            return .init(worked: true, problem: "", texts: [], settled: true)
        }, mind: mind { _, _ in Issue.record("Should not invoke the model"); return .impossible },
           pause: { _ in }, progress: { progress.append($0) })
        _ = try await work.run("Open Settings, scroll down twice, then up twice.")
        #expect(plans == [MusePlan(steps: [.open(names: ["Settings"]), .scroll(.down), .scroll(.down),
                                          .scroll(.up), .scroll(.up)])])
        #expect(progress == ["Following 5 steps"])
    }

    @Test(arguments: ["Scroll down twice and tap Send", "Scroll up 23 times", "Scroll down twice, up, open Mail",
                      "Scroll down three times, up three times, down three times", "Should I scroll down twice?"])
    func rejectsPartialOrExcessivePlans(_ words: String) {
        #expect(AppleCheck.scrollPlan(words) == nil)
    }

    @Test func staleTargetReplansOnceFromCompletedSteps() async throws {
        var reads = [["First"], ["First"], ["New"], ["New"]]
        var acted = [MusePlan.Step]()
        var checkpoints = [[String]]()
        let work = AppleWork(screen: { reads.removeFirst() }, act: { plan in
            acted += plan.steps
            return .init(worked: true, problem: "", texts: acted.count == 1 ? ["Old"] : ["End"])
        }, mind: mind { page, done in
            checkpoints.append(done)
            return page == ["End"] ? .finished : .act(.tap(labels: page))
        }, pause: { _ in })
        _ = try await work.run("Proceed through the choices")
        #expect(acted == [.tap(labels: ["First"]), .tap(labels: ["New"])])
        #expect(checkpoints.map(\.count) == [0, 1, 1, 2])
    }

    @Test func ambiguousTapDoesNotLoop() async throws {
        var calls = 0
        let work = AppleWork(screen: { ["Next", "Next"] }, act: { _ in
            Issue.record("No unique target")
            return .init(worked: false, problem: "", texts: [])
        }, mind: mind { _, _ in calls += 1; return .act(.tap(labels: ["Next"])) }, pause: { _ in })
        _ = try await work.run("Proceed through the choices")
        #expect(calls == 2)
    }

    @Test func unsettledDeliveryStopsBeforeReplanning() async throws {
        var actions = 0
        let work = AppleWork(screen: { ["Next"] }, act: { _ in
            actions += 1
            return .init(worked: true, problem: "", texts: ["Next"], settled: false)
        }, mind: mind { _, _ in .act(.tap(labels: ["Next"])) }, pause: { _ in })
        #expect(try await work.run("Proceed through the choices") == .said(AppleWork.uncertain))
        #expect(actions == 1)
    }

    @Test(arguments: [true, false])
    func switchVerificationRechecksWithoutRetapping(_ changed: Bool) async throws {
        let off = "Test switch, off"
        var reads = [[off], [off], [changed ? "Test switch, on" : off]]
        var taps = 0
        let work = AppleWork(screen: { reads.removeFirst() }, act: { _ in
            taps += 1
            return .init(worked: true, problem: "", texts: [off], settled: true)
        }, mind: mind { _, done in done.isEmpty ? .act(.tap(labels: [off])) : .finished }, pause: { _ in })
        let answer = try await work.run("Turn on Test")
        #expect((answer == .said(AppleWork.uncertain)) == !changed)
        #expect(taps == 1)
        #expect(reads.isEmpty)
    }

    @Test func repeatedUnchangedNavigationStopsEarly() async throws {
        var actions = 0
        let work = AppleWork(screen: { ["Bottom"] }, act: { _ in
            actions += 1
            return .init(worked: true, problem: "", texts: ["Bottom"], settled: true, screenChanged: false)
        }, mind: mind { _, _ in .act(.scroll(.down)) }, pause: { _ in })
        _ = try await work.run("Find the oldest one")
        #expect(actions == 2)
    }
}
