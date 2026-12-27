import Foundation

/// Only the result line above a verified portrait keypad can confirm input.
public enum CalculatorDisplay {
    public static let region = CGRect(x: 0, y: 0.30, width: 1, height: 0.11)

    public static func isKeypad(_ keys: [MuseText]) -> Bool {
        let labels = keys.filter { $0.center.y > region.maxY }.map(\.text)
        return AppleCheck.visibleKeypad(labels, remaining: [])
    }

    /// Accept integers and correctly grouped thousands. Dropping arbitrary
    /// punctuation would turn a negative, fraction or expression into digits.
    public static func digits(_ text: String) -> String? {
        let value = text.trimmingCharacters(in: .whitespaces)
        guard value.wholeMatch(of: #/(?:0|[1-9][0-9]*|[1-9][0-9]{0,2}(?:,[0-9]{3})+)/#) != nil else { return nil }
        return value.replacingOccurrences(of: ",", with: "")
    }

    /// Check both margins against the original line. A clipped suffix such as
    /// "54" in "754", or a dropped minus sign, cannot confirm a tap.
    public static func read(_ labels: [MuseText], firstInk: CGFloat) -> String? {
        let line = labels.filter { region.contains($0.center) }
        guard line.count == 1, let label = line.first,
              (0.33...0.39).contains(label.center.y),
              (0.035...0.09).contains(label.box.height),
              (0.93...1).contains(label.box.maxX),
              abs(label.box.minX - firstInk) < 0.032 else { return nil }
        return digits(label.text)
    }
}
