import CoreGraphics
import Foundation

/// One thing on the screen as iOS describes it to assistive apps: what it is, where, and its state.
public struct ScreenElement: Equatable, Sendable {
    public enum Kind: String, Sendable { case button, toggle, field, text, image, key, tab, slider, picker, link, cell, other }

    public let depth: Int
    public let kind: Kind
    public let name: String
    /// A switch's "1" or "0", a slider's percentage. Never what was typed into a field.
    public let value: String
    /// In screen points. Nil when iOS gave none, or it belongs to another process and isn't placed yet.
    public let frame: CGRect?
    public let isEnabled: Bool, isVisible: Bool, isFocused: Bool, isSelected: Bool

    /// For a switch: whether it is on. Nil for anything else.
    public var isOn: Bool? {
        guard kind == .toggle else { return nil }
        return ["1", "on", "true"].contains(value.lowercased()) ? true : ["0", "off", "false"].contains(value.lowercased()) ? false : nil
    }
}

/// A whole screen, read once.
public struct ScreenReading: Equatable, Sendable {
    public enum End: Int, Sendable { case whole, time, count, depth, unreadable, failed }
    public let seconds: Double
    public let end: End
    public internal(set) var elements: [ScreenElement]

    // UIAccessibilityTraits, private bits included, as iOS 27 reports them.
    private static let button: UInt64 = 1, link: UInt64 = 1 << 1, image: UInt64 = 1 << 2, key: UInt64 = 1 << 5, staticText: UInt64 = 1 << 6
    private static let search: UInt64 = 1 << 10, adjustable: UInt64 = 1 << 12, textField: UInt64 = 1 << 18, toggle: UInt64 = 1 << 53

    /// The text the phone connection hands over: a header line, then one tab-separated line per element.
    public init?(_ text: String) {
        var lines = text.split(separator: "\n", omittingEmptySubsequences: false)[...]
        guard let header = lines.popFirst()?.split(separator: "\t"), header.count == 3,
              let milliseconds = Double(header[0]), let end = Int(header[1]).flatMap(End.init) else { return nil }
        seconds = milliseconds / 1000
        self.end = end
        elements = lines.compactMap { line in
            let parts = line.split(separator: "\t", maxSplits: 9, omittingEmptySubsequences: false)
            guard parts.count == 10, let depth = Int(parts[0]), let traits = UInt64(parts[1]), let type = Int(parts[2]), let flags = Int(parts[3]) else { return nil }
            let numbers = parts[4...7].map { Double($0) }
            var frame: CGRect?
            if let x = numbers[0], let y = numbers[1], let width = numbers[2], let height = numbers[3], width > 0, height > 0, flags & 4 == 0 {
                frame = CGRect(x: x, y: y, width: width, height: height)
            }
            return ScreenElement(depth: depth, kind: Self.kind(traits, type), name: String(parts[9]), value: String(parts[8]), frame: frame,
                                 isEnabled: flags & 1 != 0, isVisible: flags & 2 != 0, isFocused: flags & 8 != 0, isSelected: flags & 16 != 0)
        }
    }

    /// The XCUIElementType decides where it is specific; the traits fill in the rest.
    static func kind(_ traits: UInt64, _ type: Int) -> ScreenElement.Kind {
        // A switch is often reported as a button that also has the switch trait.
        if traits & toggle != 0, ![45, 49, 50, 52].contains(type) { return .toggle }
        switch type {
        case 40, 41, 12: return .toggle
        case 45, 49, 50, 52: return .field
        case 33: return .slider
        case 38, 39, 51: return .picker
        case 20: return .key
        case 80: return .tab
        case 42: return .link
        case 9, 10, 14, 16, 17, 37, 79: return .button
        default: break
        }
        if traits & toggle != 0 { return .toggle }
        if traits & (textField | search) != 0 { return .field }
        if traits & key != 0 { return .key }
        if traits & button != 0 { return .button }
        if traits & link != 0 { return .link }
        if traits & adjustable != 0 { return .slider }
        if type == 75 { return .cell }
        if traits & staticText != 0 || type == 48 { return .text }
        if traits & image != 0 || type == 43 || type == 44 { return .image }
        return .other
    }
}
