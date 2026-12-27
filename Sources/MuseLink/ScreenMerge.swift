import CoreGraphics
import Foundation

/// Adds what iOS says about the screen to the text that was read from its picture: buttons that show only an icon, and
/// whether a switch is on. The two are read at slightly different moments, so the elements count only when they agree
/// with the picture about where things are. What is added never loosens a safety check: those keep to the picture's text.
public enum ScreenMerge {
    public enum Outcome: Equatable, Sendable { case added(Int), disagreed, nothing }

    /// Names that the picture must confirm before the elements are trusted, and the share of them that must be in place.
    static let leastChecked = 3, leastAgreement = 0.9
    /// Larger than this, an element is a card or a row, not an icon.
    static let widest = 0.3, tallest = 0.12
    private static let usable: Set<ScreenElement.Kind> = [.button, .toggle, .tab, .link, .slider, .picker]
    public static let on = " switch, on", off = " switch, off"

    /// `width` and `height` are the screen in points, as the elements' frames are. Returns the names to add.
    public static func additions(to texts: [MuseText], from reading: ScreenReading?, width: Double, height: Double) -> ([MuseText], Outcome) {
        guard let reading, reading.end == .whole, width > 0, height > 0 else { return ([], .nothing) }
        let screen = CGRect(x: 0, y: 0, width: 1, height: 1)
        let placed: [(ScreenElement, CGRect)] = reading.elements.compactMap { element in
            guard element.isVisible, !element.name.isEmpty, let frame = element.frame else { return nil }
            let box = CGRect(x: frame.minX / width, y: frame.minY / height, width: frame.width / width, height: frame.height / height)
            return screen.contains(CGPoint(x: box.midX, y: box.midY)) ? (element, box) : nil
        }
        guard !placed.isEmpty else { return ([], .nothing) }
        // A name that stands once in the picture and once among the elements must be in the same place in both.
        // One that has moved means the page scrolled or changed between the two reads.
        let pictured = Dictionary(grouping: texts) { MuseText.fold($0.text) }
        let named = Dictionary(grouping: placed) { MuseText.fold($0.0.name) }
        var checked = 0, agreed = 0
        for (name, elements) in named {
            guard elements.count == 1, let found = pictured[name], found.count == 1 else { continue }
            checked += 1
            if elements[0].1.insetBy(dx: -0.02, dy: -0.01).contains(found[0].center) { agreed += 1 }
        }
        guard checked >= leastChecked, Double(agreed) >= leastAgreement * Double(checked) else { return ([], .disagreed) }
        var added: [MuseText] = []
        for (element, box) in placed where usable.contains(element.kind) && element.isEnabled && element.name.count <= 60 {
            if let isOn = element.isOn {
                // In words, so an assistant that only reads text knows the state.
                added.append(MuseText(element.name + (isOn ? on : off), box))
            } else if box.width <= widest, box.height <= tallest, !texts.contains(where: { box.contains($0.center) }) {
                // Only where the picture shows no text at all: an icon.
                added.append(MuseText(element.name, box))
            }
        }
        return (added, .added(added.count))
    }

    /// "Wi-Fi switch, off" -> "Wi-Fi"
    public static func name(ofSwitch text: String) -> String? {
        for state in [on, off] where text.hasSuffix(state) { return String(text.dropLast(state.count)) }
        return nil
    }
}
