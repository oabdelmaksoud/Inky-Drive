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
}
