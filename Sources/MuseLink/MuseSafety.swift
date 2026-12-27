import CoreGraphics
import Foundation

/// Refuses actions that send, buy, delete or unlock something, until the owner allows them on the phone.
/// Muse's own word that the owner asked is not proof: only the owner’s decision in the app counts.
public struct MuseSafety: Equatable, Sendable {
    public var allowsSensitive: Bool
    public init(allowsSensitive: Bool = false) { self.allowsSensitive = allowsSensitive }

    static let words: Set<String> = [
        "delete", "erase", "remove", "reset", "wipe", "restore", "forget", "purchase", "buy", "pay", "checkout",
        "order", "subscribe", "unsubscribe", "subscription", "upgrade", "renew", "redeem", "donate", "transfer",
        "withdraw", "send", "resend", "submit", "post", "publish", "share", "reply", "call", "logout", "signout",
        "password", "passcode", "install", "uninstall", "confirm", "agree", "accept", "allow", "trust", "unlock",
        "unsend", "trash", "deactivate", "reserve", "bid", "نشر", "رد", "الرد", "مسح", "حجز", "اشتر", "اشتري", "ادفع", "احذف", "ارسل", "أرسل",
    ]
    private static let foldedWords = Set(words.map(MuseText.fold))
    static let phrases = ["check out", "sign out", "log out", "face id", "touch id", "apple pay", "book now", "close account", "empty bin", "clear history", "clear all", "clear data",
                          "clear browsing"]
    /// These say what a button does however long its text is.
    static let always: Set<String> = ["delete", "erase", "purchase", "subscribe", "unsubscribe", "pay", "uninstall"]
    static let wholeLabels: Set<String> = ["get", "ok", "yes", "book", "bin"]
    /// Written without word spaces, so these are looked for anywhere in the label.
    static let unspaced = [
        "削除", "消去", "リセット", "初期化", "復元", "解除", "購入", "支払", "決済", "課金", "注文", "予約", "申し込", "申込",
        "寄付", "解約", "退会", "入手", "振込", "送金", "送信", "送る", "再送", "転送", "投稿", "共有", "返信", "発信",
        "サインアウト", "ログアウト", "パスワード", "パスコード", "インストール", "認証", "同意", "承諾", "許可", "承認", "信頼", "確定",
        "حذف", "إرسال", "ارسال", "شراء", "دفع", "مشاركة", "تأكيد", "موافق", "كلمة المرور", "تحويل", "سماح", "إزالة", "تسجيل الخروج",
        "تثبيت", "اشتراك",
    ]
    /// A longer line is prose about an action, not the button that does it.
    static let longestLabel = 8

    static func isSensitive(_ label: String) -> Bool {
        let folded = MuseText.fold(label)
        if unspaced.contains(where: { folded.contains(MuseText.fold($0)) }) { return true }
        let parts = folded.split { !$0.isLetter && !$0.isNumber }.map(String.init)
        // A button that begins with the verb is one at any length. Prices and counts are not words.
        if let verb = parts.first(where: { $0.contains(where: \.isLetter) }), foldedWords.contains(verb) { return true }
        if parts.contains(where: always.contains) { return true }
        guard parts.filter({ $0.contains(where: \.isLetter) }).count <= longestLabel else { return false }
        let plain = parts.joined(separator: " ")
        return wholeLabels.contains(plain) || parts.contains(where: foldedWords.contains)
            || phrases.contains { (" " + plain + " ").contains(" " + $0 + " ") }
    }

    /// Why a tap at `point` is refused, judged by the text that belongs to that spot.
    public func refusal(tapAt point: CGPoint, in texts: [MuseText]) -> String? {
        guard !allowsSensitive else { return nil }
        return texts.first { Self.isSensitive($0.text) && Self.covers($0, point, texts) }.map { Self.reason($0.text) }
    }

    /// For names that iOS gave to things the picture shows no text for. They can only add a refusal.
    public func refusal(tapAt point: CGPoint, onNamed elements: [MuseText]) -> String? {
        guard !allowsSensitive else { return nil }
        return elements.first { Self.isSensitive($0.text) && $0.box.insetBy(dx: -0.03, dy: -0.02).contains(point) }.map { Self.reason($0.text) }
    }

    /// Send buttons are often a bare arrow beside the text. After typing, a spot without its own text is refused.
    public func refusal(unlabeledTapAt point: CGPoint, in texts: [MuseText]) -> String? {
        guard !allowsSensitive else { return nil }
        let labeled = texts.contains { $0.box.insetBy(dx: -0.02, dy: -max(0.01, $0.box.height / 2)).contains(point) }
        return labeled ? nil : "text was typed here and this spot has no readable label, so it may send it. " + Self.howToAllow
    }

    public func refusal(tapOn label: String) -> String? {
        !allowsSensitive && Self.isSensitive(label) ? Self.reason(label) : nil
    }

    /// Return sends the message in many apps, and the screen does not say when.
    public func refusalForReturn() -> String? {
        allowsSensitive ? nil : "Return can send or submit. " + Self.howToAllow
    }

    /// A finger that lifts on or near the button where it went down presses it, so such a swipe is judged as a tap.
    /// A long sideways drag deletes a message in Mail or confirms a slider, without any button to read.
    public func refusal(swipeFrom start: CGPoint, to end: CGPoint, in texts: [MuseText]) -> String? {
        guard !allowsSensitive else { return nil }
        if abs(end.y - start.y) < Self.leavesButton, let reason = refusal(tapAt: start, in: texts) { return reason }
        guard abs(end.x - start.x) > Self.longestSidewaysDrag else { return nil }
        return "a sideways swipe across more than half the screen can delete or confirm something. Use a shorter one, or: " + Self.howToAllow
    }
    static let longestSidewaysDrag = 0.5
    /// About 130 points on an iPhone, well past the 70 or so that iOS still counts as inside a button.
    public static let leavesButton = 0.15

    public func refusalForTyping(in texts: [MuseText]) -> String? {
        guard !allowsSensitive else { return nil }
        let asksForSecret = texts.contains { item in
            let parts = MuseText.fold(item.text).split { !$0.isLetter && !$0.isNumber }.map(String.init)
            let plain = " " + parts.joined(separator: " ") + " "
            return parts.last == "pin" || parts.count <= Self.longestPrompt && Self.secrets.contains { plain.contains(" " + $0 + " ") }
                || Self.unspacedSecrets.contains { MuseText.fold(item.text).contains(MuseText.fold($0)) }
        }
        return asksForSecret ? "this screen asks for a password or card code. " + Self.howToAllow : nil
    }

    static let secrets = ["password", "passcode", "cvv", "cvc", "security code", "verification code", "one time code",
                          "card number", "enter pin", "your pin", "pin code"]
    static let unspacedSecrets = ["パスワード", "パスコード", "暗証番号", "認証コード", "كلمة المرور", "كلمة السر", "رمز التحقق", "رمز الأمان"]
    static let longestPrompt = 14

    /// Checked before the first step, so a plan is refused whole instead of stopping halfway.
    public func refusal(of plan: MusePlan) -> String? {
        guard !allowsSensitive else { return nil }
        for step in plan.steps {
            switch step {
            case .tap(let labels):
                if let reason = labels.lazy.compactMap({ refusal(tapOn: $0) }).first { return reason }
            case .enter: return refusalForReturn()
            default: continue
            }
        }
        return nil
    }

    public static let howToAllow = "The owner did not approve this action in Inky. Stop here. Do not retry or work around it."
    private static func reason(_ label: String) -> String { "“\(label.prefix(40))” is a protected action. " + howToAllow }

    /// A button is wider than its text. Text alone in its row stands for the whole row.
    private static func covers(_ item: MuseText, _ point: CGPoint, _ texts: [MuseText]) -> Bool {
        let reach = max(0.022, item.box.height)
        guard point.y > item.box.minY - reach, point.y < item.box.maxY + reach else { return false }
        if point.x > item.box.minX - 0.08, point.x < item.box.maxX + 0.08 { return true }
        return !texts.contains { $0 != item && abs($0.box.midY - item.box.midY) < max($0.box.height, item.box.height) / 2 }
    }
}
