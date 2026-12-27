import Foundation
import Testing
@testable import MuseLink

struct WandEvidenceTests {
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
        let keys: [MuseText] = (0...9).map { digit in
            let x = 0.1 + Double(digit % 3) * 0.24
            let y = 0.5 + Double(digit / 3) * 0.1
            return MuseText(String(digit), CGRect(x: x, y: y, width: 0.08, height: 0.04))
        }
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
