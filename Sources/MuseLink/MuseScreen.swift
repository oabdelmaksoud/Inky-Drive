import CoreGraphics
import Foundation

/// One piece of text read from the screen. `box` is in 0...1 of the picture, origin at the top left.
public struct MuseText: Equatable, Sendable {
    public let text: String
    public let box: CGRect
    public init(_ text: String, _ box: CGRect) {
        self.text = text
        self.box = box
    }
    public var center: CGPoint { CGPoint(x: box.midX, y: box.midY) }

    /// Case, width, accents and spacing are folded, so screen text and labels from Muse compare equal.
    static func fold(_ text: String) -> String {
        // Folding keeps Arabic vowel marks and the stretching line, which would split or change a word.
        String(String.UnicodeScalarView(text.unicodeScalars.filter {
            !(0x064B...0x065F).contains($0.value) && $0.value != 0x0670 && $0.value != 0x0640
        }))
            .folding(options: [.caseInsensitive, .widthInsensitive, .diacriticInsensitive], locale: nil)
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// As `matches(_:in:)`, with what the picture shows ahead of what iOS only named: the same command taps the same
    /// text as it did before names were added.
    public static func matches(_ label: String, in seen: [MuseText], thenNamed named: [MuseText]) -> [MuseText] {
        let wanted = fold(label)
        let all = matches(label, in: seen) + matches(label, in: named)
        return all.filter { fold($0.text) == wanted } + all.filter { fold($0.text) != wanted }
    }

    /// Exact matches come first, then partial ones, each from top to bottom.
    public static func matches(_ label: String, in texts: [MuseText]) -> [MuseText] {
        let wanted = fold(label)
        guard !wanted.isEmpty else { return [] }
        let ordered = texts.sorted { ($0.box.midY, $0.box.minX) < ($1.box.midY, $1.box.minX) }
        let exact = ordered.filter { fold($0.text) == wanted }
        return exact + ordered.filter { fold($0.text) != wanted && fold($0.text).contains(wanted) }
    }
}

/// The one conversion between the picture and the logical points Muse sees and sends.
public struct MuseCoordinates: Equatable, Sendable {
    public let width: Double
    public let height: Double

    public init?(pixelWidth: Int, pixelHeight: Int, scale: Double) {
        guard pixelWidth > 0, pixelHeight > 0, scale.isFinite, scale > 0 else { return nil }
        width = (Double(pixelWidth) / scale).rounded()
        height = (Double(pixelHeight) / scale).rounded()
    }

    /// Skydive never touches the edges that belong to iOS: the status bar and the home bar.
    /// The names in a tab bar sit at about 0.96 on an iPhone 15 Pro Max, and the home bar begins below them.
    public static let touchableRows = 0.055...0.975

    public func normalized(x: Double, y: Double) throws -> CGPoint {
        guard x.isFinite, y.isFinite, (0..<width).contains(x), (0..<height).contains(y) else {
            throw MuseCommandError("x and y must be inside the \(Int(width)) x \(Int(height)) screen")
        }
        let point = CGPoint(x: x / width, y: y / height)
        guard Self.touchableRows.contains(point.y) else {
            throw MuseCommandError("the status bar and home bar cannot be touched")
        }
        return point
    }

    public func json(_ texts: [MuseText]) -> [[String: Any]] {
        texts.map { item in
            ["text": item.text,
             "x": Int((item.box.midX * width).rounded()), "y": Int((item.box.midY * height).rounded()),
             "w": Int((item.box.width * width).rounded()), "h": Int((item.box.height * height).rounded())]
        }
    }
}

/// A small grey picture, for telling whether the screen moved.
public struct MuseGrid: Equatable, Sendable {
    static let columns = 48
    static let rows = 96
    let cells: [UInt8]

    init(cells: [UInt8]) { self.cells = cells }

    public init?(_ image: CGImage) {
        var cells = [UInt8](repeating: 0, count: Self.columns * Self.rows)
        let drawn = cells.withUnsafeMutableBytes { raw -> Bool in
            guard let context = CGContext(data: raw.baseAddress, width: Self.columns, height: Self.rows,
                                          bitsPerComponent: 8, bytesPerRow: Self.columns,
                                          space: CGColorSpaceCreateDeviceGray(),
                                          bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            context.interpolationQuality = .medium
            context.draw(image, in: CGRect(x: 0, y: 0, width: Self.columns, height: Self.rows))
            return true
        }
        guard drawn else { return nil }
        self.cells = cells
    }

    /// The changed share of the page, without the status bar with its clock.
    public func change(from other: MuseGrid) -> Double {
        let first = Self.columns * 6
        guard cells.count == other.cells.count, cells.count > first else { return 1 }
        let changed = (first..<cells.count).reduce(0) {
            $0 + (abs(Int(cells[$1]) - Int(other.cells[$1])) > 12 ? 1 : 0)
        }
        return Double(changed) / Double(cells.count - first)
    }

    /// A blinking caret or a small spinner is not a moving page.
    public static let still = 0.004
    /// Above this the page is a different one than Muse last saw.
    public static let replaced = 0.2

    /// The changed share of the rows around `y`, 0...1 from the top: what a finger there would now hit.
    public func change(from other: MuseGrid, around y: Double) -> Double {
        let middle = min(max(Int(y * Double(Self.rows)), 0), Self.rows - 1)
        let cellRange = max(0, middle - 5) * Self.columns..<min(Self.rows, middle + 6) * Self.columns
        guard cells.count == other.cells.count, cells.count >= cellRange.upperBound else { return 1 }
        let changed = cellRange.reduce(0) { $0 + (abs(Int(cells[$1]) - Int(other.cells[$1])) > 12 ? 1 : 0) }
        return Double(changed) / Double(cellRange.count)
    }
    /// A blinking caret passes. A line of different text does not.
    public static let sameRow = 0.006
}
