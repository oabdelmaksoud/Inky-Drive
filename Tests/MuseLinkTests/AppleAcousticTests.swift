import Testing
@testable import MuseLink

@MainActor struct AppleAcousticTests {
    @Test func fragmentsAndConflicts() {
        var phrase = AppleSpeechText()
        phrase.append("In Calculator tap the addition sign", alternatives: [])
        phrase.append("then tap the number six", alternatives: ["then tap the number 6"])
        phrase.append("then tap equals", alternatives: [])
        #expect(!phrase.conflictingKeys)
        #expect(AppleKeySequence.parse(phrase.words) == .keys(["+", "6", "="]))
        var conflict = AppleSpeechText()
        conflict.append("Tap the addition sign then tap the number six then tap equals",
                        alternatives: ["Tap the addition sign then tap the number seven then tap equals"])
        #expect(conflict.conflictingKeys)
    }

    @Test func clockTabs() {
        let tabs = "Open Clock then tap the World Clock tab then tap the Stopwatch tab."
        #expect(AppleScreenCheck.recognizes(tabs))
        #expect(AppleScreenCheck(tabs)?.steps == [.open(names: ["clock"]), .tap(labels: ["world clock"]), .tap(labels: ["stopwatch"])])
        #expect(AppleScreenCheck("In Clock tap Stopwatch then check Lap")?.steps.last == .see(labels:["lap"]))
        #expect(AppleScreenCheck("Open Clock then tap Stop then tap the Stopwatch tab") == nil)
    }

    @Test(arguments: ["AC", "C"])
    func clearCannotMaskMissingOperator(_ clear: String) async throws {
        let worker = AppleWork(screen: { Issue.record("Unexpected screen read"); return [] }, act: { _ in
            Issue.record("Unexpected launch or tap")
            return .init(worked: false, problem: "", texts: [])
        }, mind: .init(onDevice: true, route: { _ in Issue.record("Unexpected routing"); return .ignore },
            answer: { _, _ in Issue.record("Unexpected answer"); return nil },
            tell: { _ in Issue.record("Unexpected model call"); return "" },
            next: { _, _, _ in Issue.record("Unexpected planning"); return .impossible }), pause: { _ in })
        let reply = try await worker.run("Open Calculator then tap \(clear) then tap 8 then tap 3 then tap equals")
        #expect(reply == .said("I heard digits and equals, but no operator. Please say the operation again."))
    }

    @Test(arguments: ["good", "wrong", "stale", "badResult", "switched"])
    func validatesBeforeFirstTap(_ scenario: String) async throws {
        let page = (0...9).map(String.init) + ["+", "AC", "÷", "=", "×"]
        var decisions = 0, taps = [String]()
        let worker = AppleWork(screen: { scenario == "switched" ? ["+", "6", "="] : page }, act: { plan in
            if case .open = plan.steps[0] {
                return .init(worked: true, problem: "", texts: page, settled: true, calculatorDisplay: "28")
            }
            #expect(decisions == 3)
            #expect(plan.exactLabels && plan.calculatorOnly)
            if case .tap(let labels) = plan.steps[0] { taps.append(labels[0]) }
            return .init(worked: true, problem: "", texts: page, settled: scenario != "stale",
                         calculatorDisplay: taps.count == 3 ? (scenario == "badResult" ? "35" : "34") : nil)
        }, mind: .init(onDevice: true, route: { _ in .ignore }, answer: { _, _ in nil }, tell: { _ in "" },
        next: { _, _, _ in
            let key = ["+",scenario == "wrong" ? "7" : "6","="][decisions]
            decisions += 1
            return .act(.tap(labels: [key]))
        }), pause: { _ in }, display: { "28" })
        let reply = try await worker.run("In Calculator tap the addition sign, then tap the number six, then tap the equals sign.")
        #expect((reply == .said("Calculator shows 34.")) == (scenario == "good"))
        #expect(taps == (["wrong","switched"].contains(scenario) ? [] : scenario == "stale" ? ["+"] : ["+","6","="]))
    }

    @Test(arguments: ["missing","changed","dropped","repeated","interrupted"])
    func staleDigitStopsTheSequence(_ scenario: String) async throws {
        let page = (0...9).map(String.init) + ["AC","÷","="]
        var current: String? = scenario == "missing" ? nil : scenario == "changed" ? "12" : "0"
        var taps = [String](), decisions = 0
        let worker = AppleWork(screen: { page }, act: { plan in
            if case .open = plan.steps[0] {
                return .init(worked: true, problem: "", texts: page, settled: true, calculatorDisplay: "0")
            }
            if case .tap(let labels) = plan.steps[0] { taps.append(labels[0]) }
            if scenario == "interrupted" { throw CancellationError() }
            if scenario == "repeated" { current = "8" }
            return .init(worked: true, problem: "", texts: page, settled: true, calculatorDisplay: current)
        }, mind: .init(onDevice: true, route: { _ in .ignore }, answer: { _, _ in nil }, tell: { _ in "" },
            next: { _,_,_ in
                defer { decisions += 1 }
                return .act(.tap(labels:[["8","8","÷","2","="][decisions]]))
            }), pause: { _ in }, display: { current })
        do {
            _ = try await worker.run("Open Calculator then tap eight then tap eight then tap divide then tap two then tap equals")
            #expect(scenario != "interrupted")
        } catch is CancellationError { #expect(scenario == "interrupted") }
        #expect(taps == (scenario == "repeated" ? ["8","8"] : ["changed","missing"].contains(scenario) ? [] : ["8"]))
    }

    @Test func everydayStaysReadOnly() async throws {
        var calls = 0
        let worker = AppleWork(screen: { Issue.record("Unneeded screen"); return [] }, act: { _ in
            Issue.record("Unexpected action")
            return .init(worked: false, problem: "", texts: [])
        }, mind: .init(onDevice: true, route: { _ in Issue.record("No destination"); return .ignore },
            answer: { _, _ in nil }, tell: { _ in calls += 1; return "three hours" }, next: { _,_,_ in .impossible }),
            pause: { _ in })
        let result = try await worker.run("How many hours and minutes are in 150 minutes?")
        #expect(result == .said("Local calculation gives 2 hours and 30 minutes."))
        #expect(calls == 1)
    }
}

extension AppleAcousticTests {
    @Test func punctuationFromAcousticReplay() {
        let train = "If my train leaves at 9.30 and the walk takes 20 minutes and I need to arrive 10 minutes early, what time should I leave?"
        #expect(AppleEveryday.checked("8:50", for: train) == "Local calculation gives 9:00.")
        let bill = "How much does each person pay if we split $90, 3 ways and add $6 each?"
        #expect(AppleEveryday.checked("$35", for: bill) == "Local calculation gives $36.")
        let clock = "Open clock, then tap, stopwatch, then check lab."
        #expect(AppleScreenCheck(clock)?.steps.last == .see(labels:["lap"]))
        #expect(AppleScreenCheck("Open clock, then tap the world clock, tap, then tap the stopwatch tab.")?.steps.count == 3)
    }

    @Test func secondReadingCannotChangeDigitOrApp() {
        var audio = AppleSpeechText()
        audio.append("Open calculator, then tap 8, then tap 4, then tap 3, then tap equals.", alternatives: [])
        let all = "Open calculator then tap eight then tap four then tap divide then tap three then tap equals"
        #expect(audio.needsKeyCheck)
        #expect(audio.checked(against: all) == .clarified(all))
        #expect(audio.checked(against: all.replacingOccurrences(of: "four", with: "two")) == .conflict)
        #expect(audio.checked(against: all.replacingOccurrences(of: "Open calculator then ", with: "")) == .conflict)
        var add = AppleSpeechText()
        add.append("In Calculator tap plus then tap six then tap equals", alternatives: [])
        #expect(add.checked(against:"In Calculator tap plus then tap seven then tap equals") == .conflict)
        #expect(add.checked(against:"In Calculator tap minus then tap six then tap equals") == .conflict)
    }
}
