import CoreGraphics
import Foundation

public enum ActionApprovalRoute: Sendable {
    case muse, iphone, iphoneWithMuse, cloud(CloudProvider)

    public var key: String {
        let id = switch self {
        case .muse: "muse"
        case .iphone: "apple"
        case .iphoneWithMuse: "appleWithMuse"
        case .cloud(let provider): "cloud." + provider.rawValue
        }
        return "skymuse.autonomy." + id + ".autoApproveAll"
    }
}

public enum TransactionPermission {
    public static let chatGPTKey = "skymuse.autonomy.chatGPT.transactions"
    public static let chatGPTExtremeKey = "skymuse.autonomy.chatGPT.extreme"

    public static func key(for approvalKey: String) -> String {
        approvalKey + ".transactions"
    }

    public static func extremeKey(for approvalKey: String) -> String {
        approvalKey + ".extreme"
    }

    static let labels = Set([
        "send", "send message", "send email", "send now", "resend",
        "buy", "buy now", "purchase", "place order",
        "delete", "delete message", "delete photo", "delete file", "move to trash",
        "إرسال", "ارسال", "أرسل", "ارسل", "شراء", "اشتر", "اشتري", "حذف", "احذف",
        "送信", "送る", "購入", "削除"
    ].map(MuseText.fold))

    public static func matches(_ label: String) -> Bool {
        labels.contains(MuseText.fold(label))
    }

    /// Include the margin around button text for detection, never as evidence for approval.
    public static func matches(at point: CGPoint, in labels: [MuseText]) -> Bool {
        labels.contains { $0.box.insetBy(dx: -0.035, dy: -0.018).contains(point) && matches($0.text) }
    }

    private static let sendNames = Set(["Send", "Send message", "إرسال", "ارسال", "أرسل", "ارسل", "送信", "送る"].map(MuseText.fold))

    // Extreme extends the named actions. It does not authorize an arbitrary blank
    // coordinate, generic confirmation, account erasure or authentication prompt.
    private static let extendedLabels = Set([
        "Submit", "Submit form", "Submit application", "Post", "Publish", "Share", "Reply", "Call",
        "Checkout", "Check out", "Proceed to checkout", "Buy", "Buy now", "Purchase", "Place order",
        "Place your order", "Pay", "Pay now", "Order now", "Reserve", "Book now", "Subscribe", "Unsubscribe",
        "Delete", "Delete message", "Delete photo", "Delete file", "Delete item", "Delete note", "Delete event",
        "Delete conversation", "Delete chat", "Move to trash", "Trash", "Remove", "Remove item", "Remove from cart",
        "Allow", "Allow once", "Allow while using app", "Allow while using the app", "Don’t allow", "Don't allow",
        "Allow full access", "Allow limited access", "Allow access", "Install", "Uninstall", "Get",
        "شراء", "اشتري", "احذف", "حذف", "إزالة", "سماح", "السماح", "نشر", "مشاركة", "ادفع", "دفع",
        "購入", "削除", "投稿", "共有", "許可", "支払"
    ].map(MuseText.fold))

    public static func permitsExtendedTap(at point: CGPoint, seen: [MuseText], named: [MuseText],
                                          reading: ScreenReading?, coordinates: MuseCoordinates,
                                          requested: String?, double: Bool, holding: Bool) -> Bool {
        guard !double, !holding, let requested else { return false }
        let label = MuseText.fold(requested)
        let safety = MuseSafety()
        guard extendedLabels.contains(label), safety.refusalForTyping(in: seen + named) == nil else { return false }
        let targets = (seen + named).filter { MuseText.fold($0.text) == label }
        guard targets.count == 1, let target = targets.first, target.box.contains(point),
              !(seen + named).contains(where: { $0 != target && $0.box.contains(point) }),
              safety.refusal(tapAt: point, in: seen.filter { $0 != target }) == nil,
              safety.refusal(tapAt: point, onNamed: named.filter { $0 != target }) == nil else { return false }
        // A readable button label is enough. Icon-only controls require an enabled
        // iOS button from the complete reading that ScreenMerge aligned to this frame.
        if seen.contains(target) { return true }
        guard let reading, reading.end == .whole, !seen.contains(where: { $0.box.intersects(target.box) }) else { return false }
        let buttons = reading.elements.filter { $0.isVisible && MuseText.fold($0.name) == label }
        guard buttons.count == 1, let button = buttons.first, button.kind == .button,
              button.isEnabled, let frame = button.frame else { return false }
        return frame.contains(CGPoint(x: point.x * coordinates.width, y: point.y * coordinates.height))
    }

    /// A destructive edit or Return needs a focused field, not merely a page
    /// containing some text. Never replace a draft or submit on a credential screen.
    public static func permitsExtendedEdit(key: MuseKey? = nil, replacing: Bool = false,
                                           texts: [MuseText], reading: ScreenReading?, alignment: ScreenMerge.Outcome) -> Bool {
        let safety = MuseSafety()
        guard !texts.isEmpty, safety.refusalForTyping(in: texts) == nil else { return false }
        if key == .enter && texts.contains(where: { sendNames.contains(MuseText.fold($0.text)) }) { return false }
        if let key, ![.space, .backspace, .undo, .enter].contains(key) { return false }
        let fields = reading?.elements.filter { $0.isVisible && $0.kind == .field && $0.isFocused } ?? []
        if !fields.isEmpty {
            guard fields.count == 1, let field = fields.first, field.isEnabled,
                  safety.refusalForTyping(in: [MuseText(field.name, .zero)]) == nil else { return false }
        }
        if !replacing && (key == nil || key == .space) { return true }
        // Even a complete accessibility snapshot may belong to a different page.
        // Use a mismatched reading only to reject a secret, never to prove focus.
        guard case .added = alignment else { return false }
        return reading?.end == .whole && fields.count == 1
    }

    /// A named icon alone cannot authorize a tap. Require a fresh, enabled button from
    /// the same iOS reading as ScreenMerge, beside the exact text we just entered.
    public static func permitsMessageIcon(at point: CGPoint, seen: [MuseText], named: [MuseText],
                                          reading: ScreenReading?, coordinates: MuseCoordinates,
                                          draft: String, requested: String?, double: Bool, holding: Bool) -> Bool {
        guard !double, !holding, let reading, reading.end == .whole,
              let requested, sendNames.contains(MuseText.fold(requested)),
              !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        let buttons = named.filter { sendNames.contains(MuseText.fold($0.text)) }
        guard buttons.count == 1, let button = buttons.first, button.box.contains(point),
              MuseText.fold(button.text) == MuseText.fold(requested),
              !seen.contains(where: { sendNames.contains(MuseText.fold($0.text)) || $0.box.intersects(button.box) }),
              !named.contains(where: { $0 != button && $0.box.intersects(button.box) }) else { return false }
        let elements = reading.elements.filter { $0.isVisible && sendNames.contains(MuseText.fold($0.name)) }
        guard elements.count == 1, let element = elements.first, element.kind == .button, element.isEnabled,
              element.name == button.text, let frame = element.frame,
              frame.contains(CGPoint(x: point.x * coordinates.width, y: point.y * coordinates.height)) else { return false }
        let safety = MuseSafety()
        guard safety.refusalForTyping(in: seen + named) == nil,
              safety.refusal(tapAt: point, in: seen) == nil,
              safety.refusal(tapAt: point, onNamed: named.filter { $0 != button }) == nil else { return false }
        let row = seen.filter { button.box.minY...button.box.maxY ~= $0.center.y }
        return row.count == 1 && row.first?.text == draft
    }

    /// Require a single visible target. A command's wording or a nearby label alone cannot grant permission.
    public static func permitsTap(at point: CGPoint, seen: [MuseText], named: [MuseText],
                                  requested: String?, double: Bool, holding: Bool) -> Bool {
        guard !double, !holding,
              let target = seen.first(where: { $0.box.contains(point) }), matches(target.text) else { return false }
        let label = MuseText.fold(target.text)
        if let requested, MuseText.fold(requested) != label { return false }
        let safety = MuseSafety()
        guard safety.refusalForTyping(in: seen + named) == nil else { return false }
        let others = seen.filter { $0 != target }
        return !others.contains { $0.box.contains(point) }
            && safety.refusal(tapAt: point, in: others) == nil
            && !named.contains { $0.box.insetBy(dx: -0.03, dy: -0.02).contains(point) && MuseText.fold($0.text) != label }
    }
}

/// Phone recovery must not grant a permission that was absent at session start.
public struct SessionApproval: Sendable {
    private let key: String
    private let generation: Int

    public init?(key: String?, generation: Int, defaults: UserDefaults = .standard) {
        guard let key, defaults.bool(forKey: key) else { return nil }
        self.key = key
        self.generation = generation
    }

    public func allows(key: String?, generation: Int, defaults: UserDefaults = .standard) -> Bool {
        self.key == key && self.generation == generation && defaults.bool(forKey: self.key)
    }
}

public enum ActionAutonomy: String, CaseIterable, Sendable {
    case guided = "Guided"
    case balanced = "Balanced"
    case handsFree = "Hands-free"

    public enum Effect: Sendable { case navigation, edit, protected }

    public func asks(_ effect: Effect, autoApproveAll: Bool = false) -> Bool {
        guard !autoApproveAll else { return false }
        return switch effect {
        case .navigation: self == .guided
        case .edit: self != .handsFree
        case .protected: true
        }
    }

    /// A second OCR pass can identify a routine key. It never approves a blank target.
    public func canUseVerifiedCalculatorKey(sensitive: Bool, hasTyped: Bool, double: Bool, holding: Bool) -> Bool {
        self == .handsFree && !sensitive && !hasTyped && !double && !holding
    }
}

extension MuseText {
    /// Only a verified Calculator keypad can interpret aliases. An empty result
    /// means the key is missing, so a readout cannot substitute for the button.
    public static func calculatorMatches(_ label: String, keys: [MuseText]) -> [MuseText]? {
        guard !keys.isEmpty else { return nil }
        let token = fold(label).uppercased()
        let key: String
        switch token {
        case "C", "С", "AC", "АC", "AС", "АС":
            return keys.filter { $0.text == "C" || $0.text == "AC" }
        case "-", "−": key = "−"
        case "*", "X", "×": key = "×"
        case "/", "÷": key = "÷"
        case "+", "%", "=": key = token
        default:
            guard token.count == 1, token.first?.isNumber == true else { return nil }
            key = token
        }
        return keys.filter { $0.text == key }
    }
}

/// No approval survives a change of position, visible label or page. A small amount of
/// OCR box jitter is normal between frames of an otherwise identical screen.
public struct ActionSnapshot: Sendable {
    private let grid: MuseGrid
    private let point: CGPoint?
    private let labels: [MuseText]

    public init(grid: MuseGrid, point: CGPoint?, texts: [MuseText]) {
        self.grid = grid
        self.point = point
        self.labels = texts.filter { item in
            if let point { return item.box.insetBy(dx: -0.03, dy: -0.02).contains(point) }
            // Typing and Return have no coordinate. A different recipient can change
            // only a few pixels, so compare all readable labels outside system bars.
            return MuseCoordinates.touchableRows.contains(item.center.y)
        }
    }

    public func matches(_ current: ActionSnapshot) -> Bool {
        guard point == current.point, current.grid.change(from: grid) < MuseGrid.still else { return false }
        if let point, current.grid.change(from: grid, around: point.y) >= MuseGrid.sameRow { return false }
        return labels.count == current.labels.count && labels.allSatisfy { old in
            current.labels.contains { new in
                old.text == new.text && abs(old.center.x - new.center.x) <= 0.01
                    && abs(old.center.y - new.center.y) <= 0.005
            }
        }
    }
}

/// A previous tap counts as a miss only when the next attempt still sees the same page.
/// Keep the first point as the anchor so small offsets cannot walk across the screen.
public struct RepeatedTapGuard: Sendable {
    private var first: CGPoint?
    private var page: MuseGrid?
    private var attempts = 0
    public init() {}

    public mutating func record(point: CGPoint, coordinates: MuseCoordinates, grid: MuseGrid) -> Bool {
        if let first, let page,
           abs(first.x - point.x) * coordinates.width <= 20,
           abs(first.y - point.y) * coordinates.height <= 20,
           grid.change(from: page) < MuseGrid.still,
           grid.change(from: page, around: first.y) < MuseGrid.sameRow {
            guard attempts < 2 else { return false }
            attempts += 1
        } else {
            self.first = point
            self.page = grid
            attempts = 1
        }
        return true
    }
}
