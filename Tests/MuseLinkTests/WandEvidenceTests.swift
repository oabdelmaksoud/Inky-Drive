import Foundation
import Testing
@testable import MuseLink

struct WandEvidenceTests {
    private let digits = (0...9).map { digit in
        MuseText(String(digit), CGRect(x: 0.1 + Double(digit % 3) * 0.24,
                                       y: 0.5 + Double(digit / 3) * 0.1, width: 0.08, height: 0.04))
    }
    private let clear = MuseText("AC", CGRect(x: 0.33, y: 0.44, width: 0.1, height: 0.05))
    private let divide = MuseText("÷", CGRect(x: 0.8, y: 0.44, width: 0.1, height: 0.05))

    @Test func clearRequiresTheCurrentStateOfOneVerifiedKey() {
        let c = MuseText("C", clear.box)
        let keys = digits + [divide, clear]
        #expect(WandEvidence.exactCalculatorButtons("AC", keys: []) == nil)
        #expect(WandEvidence.exactCalculatorButtons("AC", keys: [clear]) == [])
        #expect(WandEvidence.exactCalculatorButtons("Clear history", keys: keys) == nil)
        #expect(WandEvidence.exactCalculatorButtons("C", keys: keys) == [])
        #expect(WandEvidence.exactCalculatorButtons("AC", keys: keys + [c]) == [])
        #expect(WandEvidence.exactCalculatorButtons("AC", keys: digits + [divide, c]) == [])
        #expect(WandEvidence.exactCalculatorButtons("C", keys: digits + [divide, c]) == [c])
        for name in ["AC", "аС", "A C", "all clear"] {
            #expect(WandEvidence.exactCalculatorButtons(name, keys: keys) == [clear])
        }
    }

    @Test func operatorNamesOnlyMatchVerifiedKeys() {
        let keys = digits + [clear, divide]
        for (symbol, name) in [("÷","division"), ("×","multiply"), ("−","minus"), ("+","add"), ("=","equals")] {
            let key = MuseText(symbol, divide.box)
            #expect(WandEvidence.exactCalculatorButtons(name, keys: digits + [clear, key]) == [key])
        }
        #expect(WandEvidence.exactCalculatorButtons("+", keys: keys) == [])
        #expect(WandEvidence.exactCalculatorButtons("÷", keys: keys + [divide])?.count == 2)
        #expect(WandEvidence.exactCalculatorButtons("6", keys: keys) == [digits[6]])
    }

    @Test func clearAndOperatorObservationsMergeOnlyOnTheSameKey() {
        let keys = digits + [clear, divide]
        let ocr = MuseText("AC", clear.box.offsetBy(dx: -0.01, dy: 0.002))
        let named = MuseText("All Clear", clear.box)
        let operatorName = MuseText("Divide", divide.box)
        let elsewhere = MuseText("AC", clear.box.offsetBy(dx: 0, dy: -0.1))
        let labels = [ocr, named, operatorName, elsewhere] + keys
        let page = WandEvidence.planningLabels(labels, keys: keys)
        #expect(page.filter { $0.text == "AC" } == [clear, elsewhere])
        #expect(page.filter { $0.text == "÷" } == [divide])
        #expect(!page.contains(named) && !page.contains(operatorName))
        #expect(WandEvidence.planningLabels(labels, keys: []) == labels)
    }

    @Test func requiresIndependentAnchors() {
        #expect(WandEvidence.confirmsSettings(["Settings","General","Cellular","Bluetooth"]))
        #expect(WandEvidence.confirmsSettings(["General","About","Software Update","iPhone Storage"]))
        #expect(!WandEvidence.confirmsSettings(["General","About","About","About"]))
        #expect(!WandEvidence.confirmsSettings(["Settings","General","About","Wi-Fi"]))
    }
    @Test func separatesDisplayFromButtonsOnlyOnRecognizedKeypad() {
        let display = MuseText("5", CGRect(x: 0.6, y: 0.2, width: 0.1, height: 0.05))
        let keys = (1...9).map { MuseText(String($0), CGRect(x: 0.2, y: 0.7, width: 0.1, height: 0.04)) }
        let labels = [display] + keys
        #expect(WandEvidence.planningLabels(labels, keys: []) == labels)
        let page = WandEvidence.planningLabels(labels, keys: keys)
        #expect(page.first?.text == "Display 5")
        #expect(page.filter { $0.text == "5" } == [keys[4]])
    }

    @Test func onlySameButtonReadingsCollapse() {
        let keys = digits
        let duplicate = MuseText("5", keys[5].box.offsetBy(dx: 0.012, dy: -0.007))
        let other = MuseText("5", keys[5].box.offsetBy(dx: 0, dy: 0.12))
        let display = MuseText("5", CGRect(x: 0.75, y: 0.29, width: 0.1, height: 0.05))
        let labels = [display, duplicate] + keys
        let page = WandEvidence.planningLabels(labels, keys: keys)
        #expect(page.first?.text == "Display 5")
        #expect(page.filter { $0.text == "5" } == [keys[5]])
        #expect(AppleCheck.visibleKeypad(page.map(\.text) + ["AC", "+"], remaining: ["5"]))
        let ambiguous = WandEvidence.planningLabels(labels + [other], keys: keys)
        #expect(ambiguous.filter { $0.text == "5" } == [keys[5], other])
        #expect(!AppleCheck.visibleKeypad(ambiguous.map(\.text) + ["AC", "+"], remaining: ["5"]))
        #expect(WandEvidence.planningLabels(labels, keys: []) == labels)
    }
}
