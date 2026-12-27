import Testing
@testable import MuseLink

@MainActor @Suite struct AppleScreenCheckTests {
    private let request = "Open Settings, then tap General, then check About, then check Software Update."
    private let expected: [MusePlan.Step] = [
        .open(names: ["settings"]), .tap(labels: ["general"]),
        .see(labels: ["about"]), .see(labels: ["software update"])
    ]
    private let root = ["Settings", "General", "Battery"]
    private let general = ["General", "About", "Software Update"]
    private var local: AppleWork.Mind {
        .init(onDevice: true, route: { _ in
            Issue.record("An explicit check must not fall through to model navigation")
            return .ignore
        }, answer: { _, _ in nil }, tell: { _ in "" }, next: { _, _, _ in .impossible })
    }

    @Test func compilesWholeSpokenChecks() {
        #expect(AppleScreenCheck(request)?.steps == expected)
        #expect(AppleScreenCheck("Please open Settings tap General check About check Software Update")?.steps == expected)
        #expect(AppleScreenCheck("Open Clock and tap Timers, then verify Stopwatch")?.steps ==
                [.open(names: ["clock"]), .tap(labels: ["timers"]), .see(labels: ["stopwatch"])])
        #expect(AppleScreenCheck("Open Settings. Scroll down twice. Scroll up. Check General.")?.steps ==
                [.open(names: ["settings"]), .scroll(.down), .scroll(.down), .scroll(.up), .see(labels: ["general"])])
        #expect(!AppleWork.isScreenCheck("Open Settings and tap General"))
    }

    @Test(arguments: ["Open Settings or Clock, check About", "Open Settings and open Clock then check About",
                      "Open Settings, tap Airplane Mode, check About", "Open Settings, tap Delete, check About",
                      "Open Settings then check About then tap General", "Tap General then check About",
                      "Open Clock then check Alarms and type Test", "Open Settings tap General then check",
                      "Do not open Settings, check About", "Open Settings then check About or Software Update",
                      "Open Settings, check About buy it", "Open Settings, tap General then check About then",
                      "Open Settings, scroll down twice, scroll up twice, scroll down twice, scroll up twice, check General"])
    func rejectsWholeInvalidChain(_ words: String) async throws {
        #expect(AppleWork.isScreenCheck(words))
        let worker = AppleWork(screen: { [] }, act: { _ in
            Issue.record("A malformed chain must not dispatch a prefix")
            return .init(worked: false, problem: "", texts: [])
        }, mind: local, pause: { _ in })
        let result = try await worker.run(words)
        #expect(result != .said(AppleWork.done))
    }

    @Test(arguments: ["normal", "restored", "duplicateTap", "duplicateCheck", "missingCheck", "unsettled", "failedTap", "unchanged"])
    func usesFreshEvidenceAndNeverReplays(_ scenario: String) async throws {
        var actions = [MusePlan.Step]()
        let worker = AppleWork(screen: { Issue.record("Unexpected recovery"); return [] }, act: { plan in
            #expect(plan.exactLabels && plan.steps.count == 1)
            actions += plan.steps
            var page = general
            var worked = true, settled = true, changed = true
            switch plan.steps.first {
            case .open:
                if scenario == "duplicateTap" { page = root + ["GENERAL"] }
                else if scenario != "restored" { page = root }
            case .tap:
                worked = scenario != "failedTap"
                changed = scenario != "unchanged"
            case .see:
                if scenario == "duplicateCheck" { page += ["ABOUT"] }
                if scenario == "missingCheck" { page = ["General", "About this iPhone"] }
                if scenario == "unsettled" { settled = false }
            default: Issue.record("Unexpected action")
            }
            return .init(worked: worked, problem: "", texts: page, settled: settled, screenChanged: changed)
        }, mind: local, pause: { _ in })
        let result = try await worker.run(request)
        #expect((result == .said(AppleWork.done)) == ["normal", "restored"].contains(scenario))
        switch scenario {
        case "normal": #expect(actions == expected)
        case "restored": #expect(actions == [expected[0], expected[2], expected[3]])
        case "duplicateTap": #expect(actions == Array(expected.prefix(1)))
        case "unchanged", "failedTap": #expect(actions == Array(expected.prefix(2)))
        default: #expect(actions == Array(expected.prefix(3)))
        }
    }
}
