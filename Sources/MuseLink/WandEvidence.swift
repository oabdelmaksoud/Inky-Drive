import Foundation

public enum WandEvidence {
    /// An ambiguous launch acknowledgement is never a reason to open an app again.
    /// Only accept a known page with multiple independent visual anchors.
    public static func confirmsSettings(_ texts: [String]) -> Bool {
        let page = Set(texts.map(MuseText.fold))
        let signatures: [(String, Set<String>)] = [
            ("settings", ["wi-fi", "bluetooth", "cellular", "general", "airplane mode", "battery"]),
            ("general", ["about", "software update", "iphone storage", "airdrop", "airplay & continuity"]),
            ("display & brightness", ["text size", "bold text", "night shift", "true tone"]),
            ("accessibility", ["voiceover", "zoom", "display & text size", "motion"])
        ]
        return signatures.contains { page.contains($0.0) && page.intersection($0.1).count >= 3 }
    }

    /// Only interpret these names within a verified keypad. During exact
    /// execution C and AC are distinct states of the same physical button.
    private static func keyName(_ label: String) -> String? {
        let name = MuseText.fold(label)
        switch name {
        case "ac", "a c", "аc", "aс", "ас", "all clear": return "AC"
        case "c", "с", "clear": return "C"
        case "+", "plus", "add", "addition": return "+"
        case "−", "-", "minus", "subtract", "subtraction": return "−"
        case "×", "*", "x", "times", "multiply", "multiplication": return "×"
        case "÷", "/", "divide", "division": return "÷"
        case "=", "equal", "equals": return "="
        case "%", "percent": return "%"
        default:
            guard name.count == 1, name.first?.isNumber == true else { return nil }
            return name
        }
    }

    /// A missing or ambiguous verified button prevents fallback to a result
    /// or an unrelated text label. Non-keypad controls use standard matching.
    public static func exactCalculatorButtons(_ label: String, keys: [MuseText]) -> [MuseText]? {
        guard !keys.isEmpty, let name = keyName(label) else { return nil }
        guard CalculatorDisplay.isKeypad(keys) else { return [] }
        if name == "AC" || name == "C" {
            let clear = keys.filter { $0.text == "AC" || $0.text == "C" }
            guard clear.count == 1, clear.first?.text == name else { return [] }
            return clear
        }
        return keys.filter { $0.text == name }
    }

    /// Keep a Calculator result visible as context, but don't treat the display
    /// itself as a second keypad button when it shows just one digit.
    public static func planningLabels(_ labels: [MuseText], keys: [MuseText]) -> [MuseText] {
        guard Set(keys.map(\.text)).intersection((0...9).map(String.init)).count >= 6 else { return labels }
        var reported = Set<String>()
        return labels.compactMap { item in
            guard let name = keyName(item.text) else { return item }
            let anchors = keys.filter { $0.text == name && $0.center.y > CalculatorDisplay.region.maxY }
            guard anchors.count == 1, let key = anchors.first else { return item }
            if item.center.y < 0.44, name.first?.isNumber == true {
                return MuseText("Display " + item.text, item.box)
            }
            // The same physical button can be in OCR, accessibility and the
            // verified keypad. Never collapse the same label in another row.
            guard abs(item.center.x - key.center.x) <= 0.04,
                  abs(item.center.y - key.center.y) <= 0.018 else { return item }
            return reported.insert(name).inserted ? key : nil
        }
    }
}
