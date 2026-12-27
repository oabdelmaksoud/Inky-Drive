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

    /// Keep a Calculator result visible as context, but don't treat the display
    /// itself as a second keypad button when it shows just one digit.
    public static func planningLabels(_ labels: [MuseText], keys: [MuseText]) -> [MuseText] {
        guard Set(keys.map(\.text)).intersection((0...9).map(String.init)).count >= 6 else { return labels }
        return labels.map { item in
            guard item.center.y < 0.44, item.text.count == 1, item.text.first?.isNumber == true,
                  keys.contains(where: { $0.text == item.text && $0.center.y > 0.45 }) else { return item }
            return MuseText("Display " + item.text, item.box)
        }
    }
}
