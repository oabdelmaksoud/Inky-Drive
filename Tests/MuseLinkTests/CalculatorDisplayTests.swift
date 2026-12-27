import Foundation
import Testing
@testable import MuseLink

@Suite struct CalculatorDisplayTests {
    private func result(_ value: String) -> MuseText {
        MuseText(value, CGRect(x: 0.68, y: 0.33, width: 0.28, height: 0.06))
    }

    @Test func requiresIndependentKeypadEvidence() {
        let digits = (1...6).map { MuseText(String($0), CGRect(x: 0.3, y: 0.6, width: 0.04, height: 0.04)) }
        let markers = ["C", "÷"].map { MuseText($0, CGRect(x: 0.3, y: 0.45, width: 0.04, height: 0.04)) }
        #expect(CalculatorDisplay.isKeypad(digits + markers))
        #expect(!CalculatorDisplay.isKeypad(digits))
        #expect(!CalculatorDisplay.isKeypad(digits.dropLast() + markers + [result("6")]))
    }

    @Test func readsOnlyTheCompleteDisplay() {
        let clock = MuseText("1:23", CGRect(x: 0.12, y: 0, width: 0.12, height: 0.03))
        #expect(CalculatorDisplay.read([clock, result("754")], firstInk: 0.69) == "754")
        #expect(CalculatorDisplay.read([result("754")], firstInk: 0.55) == nil)
        #expect(CalculatorDisplay.read([result("754"), result("123")], firstInk: 0.68) == nil)
        #expect(CalculatorDisplay.read([clock], firstInk: 0.12) == nil)
        #expect(CalculatorDisplay.digits("0") == "0")
        #expect(CalculatorDisplay.digits("754,754,835") == "754754835")
    }

    @Test(arguments: ["", "-7", "−7", "+7", "3×4", "1.2", "12,34", "1,000.0", "1 2", "O", "7:54", "007", "1,,000"])
    func rejectsNonIntegerOrAmbiguousText(_ input: String) {
        #expect(CalculatorDisplay.digits(input) == nil)
    }
}
