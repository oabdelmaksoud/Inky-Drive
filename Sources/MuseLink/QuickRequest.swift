import Foundation

/// Plain requests in English, such as "Open Clock, tap Timers, then go home", understood without any AI.
/// Apple limits how often its model may be asked from behind another app, so these cost it nothing.
public enum QuickRequest {
    private static let polite = #"^(?:(?:hey|ok|okay|please|now|and|then|can you|could you|would you|will you|i want you to|just)[\s,]+)+"#
    private static let ending = #"[\s,]+(?:please|for me|now|thanks|thank you)$"#
    private static let joint = #"\s*(?:[,;.]\s*(?:and\s+then\s+|then\s+|and\s+)?|\s+and\s+then\s+|\s+then\s+|\s+and\s+)"#
    /// Words that point at something on a page, not at an app.
    private static let notApps: Set<String> = ["tab", "page", "menu", "link", "button", "first", "last", "latest", "next", "my", "a", "an", "new",
                                               "message", "email", "it", "this", "that", "for", "in", "on", "with", "to", "from", "of", "file", "photo"]
    /// "Settings" is an app, "Bluetooth settings" a page in it.
    private static let onlyAlone: Set<String> = ["settings", "setting"]
    private static let notLabels: Set<String> = ["it", "this", "that", "first", "last", "second", "third", "next", "icon", "one", "in", "on", "at",
                                                 "with", "for", "twice", "again"]

    public static func isStop(_ request: String) -> Bool {
        matches(trimmed(request), #"^(?:stop(?:\s+(?:it|that))?|cancel(?:\s+(?:it|that))?|never\s*mind)$"#)
    }

    /// Nil unless every part is understood: a half-understood request belongs to the AI.
    public static func plan(for request: String) -> MusePlan? {
        let whole = trimmed(request)
        // Only inherit the tap verb for an explicit ordered sequence of individual digits.
        // Splitting "tap 1.5" or "tap Save, Cancel" into separate taps would be ambiguous.
        if matches(whole, #"^(?:tap|press|click)\s+[0-9](?:\s+(?:and\s+)?then\s+[0-9]){1,7}$"#) {
            return MusePlan(steps: whole.filter(\.isNumber).map { .tap(labels: [String($0)]) })
        }
        let marked = whole.replacingOccurrences(of: joint, with: "\n", options: [.regularExpression, .caseInsensitive])
        let parts = marked.split(separator: "\n").map { trimmed(String($0)) }.filter { !$0.isEmpty }
        guard (1...8).contains(parts.count) else { return nil }
        var steps: [MusePlan.Step] = []
        for part in parts {
            guard let step = step(part) else { return nil }
            steps.append(step)
        }
        return MusePlan(steps: steps)
    }

    private static func trimmed(_ text: String) -> String {
        var text = text.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        for pattern in [polite, ending] {
            text = text.replacingOccurrences(of: pattern, with: "", options: [.regularExpression, .caseInsensitive])
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
    }

    private static func step(_ part: String) -> MusePlan.Step? {
        if matches(part, #"^(?:go(?:\s+back)?\s+home|(?:(?:go|return|take me)\s+(?:back\s+)?to\s+)?(?:the\s+|my\s+)?home\s*screen)$"#) { return .home }
        if matches(part, #"^go\s+back$"#) { return .back }
        if matches(part, #"^scroll(?:\s+down)?$"#) { return .scroll(.down) }
        if matches(part, #"^scroll\s+up$"#) { return .scroll(.up) }
        if let name = rest(of: part, after: #"^(?:open|launch)\s+(?:up\s+)?(?:the\s+)?"#, before: #"\s+app$"#), isName(name, without: notApps) {
            return .open(names: [name])
        }
        if let label = rest(of: part, after: #"^(?:tap|press|click)\s+(?:on\s+)?(?:the\s+)?"#, before: #"\s+(?:tab|button)$"#),
           isName(label, without: notLabels),
           !matches(label, #"\b(?:after|before|above|below|beside|following|preceding)\s+\S"#) {
            return .tap(labels: [label])
        }
        return nil
    }

    private static func matches(_ text: String, _ pattern: String) -> Bool {
        text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
    }

    private static func rest(of text: String, after start: String, before end: String) -> String? {
        guard let head = text.range(of: start, options: [.regularExpression, .caseInsensitive]) else { return nil }
        let rest = String(text[head.upperBound...]).replacingOccurrences(of: end, with: "", options: [.regularExpression, .caseInsensitive])
        return rest.isEmpty ? nil : rest
    }

    private static func isName(_ name: String, without words: Set<String>) -> Bool {
        let parts = name.lowercased().split(separator: " ").map(String.init)
        return (1...3).contains(parts.count) && name.count <= 40 && !parts.contains(where: words.contains)
            && (parts.count == 1 || !parts.contains(where: onlyAlone.contains)) && !name.contains("|")
    }
}
