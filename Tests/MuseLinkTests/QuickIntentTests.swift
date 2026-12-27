import Foundation
import Testing
@testable import MuseLink

@MainActor
struct QuickIntentTests {
    @Test(arguments: [
        "Tap the digit after seven", "Press the number before 9", "Click the key below B",
        "Tap the following digit", "Open Calculator and tap the digit after 7",
        "In Calculator, tap the digit that comes right after seven"
    ])
    func relativeTargetsNeedReasoning(_ words: String) {
        let phone = QuickFact.Phone(now: .now, zone: .current, locale: .current, battery: 0.5,
                                    isCharging: false, isLowPower: false, system: "27")
        #expect(QuickRequest.plan(for: words) == nil)
        #expect(AutomaticRoute.needsRemoteHelp(words, phone: phone))
    }

    @Test func directLabelsAndOrderedTaps() {
        #expect(QuickRequest.plan(for: "Tap the Alarm tab")?.steps == [.tap(labels: ["Alarm"])])
        let pair: [MusePlan.Step] = [.tap(labels: ["7"]), .tap(labels: ["8"])]
        #expect(QuickRequest.plan(for: "Tap 7 then tap 8")?.steps == pair)
        #expect(QuickRequest.plan(for: "Please press 7 and then 8.")?.steps == pair)
        #expect(QuickRequest.plan(for: "Tap 7 then 8 then 9")?.steps == pair + [.tap(labels: ["9"])])
        for words in ["Tap Save, Cancel", "Tap 1.5", "Tap 7 then 88", "Tap 7 then 8 then send",
                      "Tap 1 then 2 then 3 then 4 then 5 then 6 then 7 then 8 then 9"] {
            #expect(QuickRequest.plan(for: words) == nil)
        }
    }
}
