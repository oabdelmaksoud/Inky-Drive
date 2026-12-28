import Foundation

/// Keep final recognition segments separate. A word boundary must not turn
/// "tap 8" and "then tap 4" into a new label, or "8" and "4" into "84".
public struct AppleSpeechText: Sendable {
    private var segments = [[String]]()
    public init() {}

    public mutating func append(_ text: String, alternatives: [String]) {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return }
        segments.append([value] + alternatives.prefix(3).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) })
    }

    public var words: String { segments.map { $0[0] }.joined(separator: " ") }

    public var needsKeyCheck: Bool {
        let text = InkyRoutine.key(words)
        return text.contains(#/^(?:please )?(?:(?:open|in|launch) (?:the )?calculator\b.*)?(?:tap|click|press)\b/#)
            && text.contains(#/\b(?:equals?|sign|symbol|divide|division|multiply|times|plus|minus|addition|subtraction|multiplication)\b|[÷×+=−]/#)
    }

    public enum Check: Equatable, Sendable { case original, clarified(String), conflict }

    /// Only repair an omitted binary operator between matching explicitly
    /// spoken operands. Neither digits nor the app can be supplied by a guess.
    public func checked(against dictation: String) -> Check {
        guard case .keys(let other) = AppleKeySequence.parse(dictation),
              case .keys(let primary) = AppleKeySequence.parse(words), other != primary else { return .original }
        let ops = ["+", "−", "×", "÷"]
        let digits = primary.filter { $0.first?.isNumber == true }
        guard primary == digits + ["="], digits.count > 1, other.last == "=",
              other.count == primary.count + 1, let op = other.firstIndex(where: ops.contains),
              op > 0, op < other.count - 2, other.filter({ !ops.contains($0) }) == primary,
              InkyRoutine.key(dictation).contains("calculator") == InkyRoutine.key(words).contains("calculator")
        else { return .conflict }
        return .clarified(dictation)
    }

    /// Alternatives can veto a conflicting control sequence. Never promote
    /// an alternative into a command the primary transcription didn't contain.
    public var conflictingKeys: Bool {
        let best = segments.map { $0[0] }
        guard let expected = Self.keys(words) else { return false }
        for (index, choices) in segments.enumerated() {
            for choice in choices.dropFirst() where choice != best[index] && !choice.isEmpty {
                var variant = best
                variant[index] = choice
                if let other = Self.keys(variant.joined(separator: " ")), other != expected { return true }
            }
        }
        return false
    }

    private static func keys(_ text: String) -> [String]? {
        if case .keys(let values) = AppleKeySequence.parse(text) { return values }
        let taps = InkyRoutine.key(text).replacingOccurrences(
            of: #"^(?:please )?(?:open|launch|in) (?:the )?calculator(?: app)?[,.;:]? (?:then )?"#,
            with: "", options: .regularExpression)
        return AppleArithmetic.digits(taps)
    }
}
