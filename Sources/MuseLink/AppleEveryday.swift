import Foundation

/// Self-contained spoken calculations have no destination on the phone.
/// The model still answers first. Only a fully understood calculation can correct it.
enum AppleEveryday {
    static func recognizes(_ request: String) -> Bool {
        let text = request.lowercased()
        guard text.count <= 400,
              !text.contains(#/\b(?:tap|press|click|open|launch|show|scroll|type|send|buy|delete|set|screen|clock|calendar|alarm|reminder|messages|settings|calculator|phone|iphone|app|timer|maps|weather|today|tomorrow|now)\b/#),
              text.contains(#/\b(?:what|when|how|calculate|convert|tell me)\b/#)
        else { return false }
        if text.contains(#/\b(?:split|share|divide|divided)\b/#),
           text.contains(#/\$|\b(?:dollars?|bill|tip|each|per person|ways)\b/#) { return true }
        if text.contains(#/\b(?:leave|depart|start walking)\b/#),
           text.contains(#/\bminutes?\b/#),
           text.contains(#/\b(?:early|before|arrive|reach)\b/#) { return true }
        return text.contains(#/\bhours?\b/#) && text.contains(#/\bminutes?\b/#)
            && text.contains(#/\b(?:how many|convert)\b/#)
    }

    static func checked(_ answer: String, for request: String) -> String {
        guard recognizes(request) else { return answer }
        let text = normalized(request)
        guard let result = duration(text) ?? departure(text) ?? share(text) else { return answer }
        // Do not accept a coincidental match in intermediate working or a conflicting second answer.
        let actual = normalized(answer).replacing(#/^(?:leave at |you should leave at |each person pays |it is )/#, with: "")
            .replacing(#/ (?:each|per person)$/#, with: "")
        return actual == normalized(result) ? answer : "Local calculation gives \(result)."
    }

    /// Dictation may spell out quantities or use numerals. Keep adjacent
    /// independent numbers separate, e.g. “seven forty” becomes “7 40”.
    private static func normalized(_ original: String) -> String {
        let text = original.lowercased()
            .trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters).subtracting(CharacterSet(charactersIn: "-")))
            .replacing(#/\b([ap])\.m\.?/#) { "\($0.1)m" }
            .replacing(#/([a-z])-([a-z])/#) { "\($0.1) \($0.2)" }
            .replacing(#/[,.!?;]?\s+/#, with: " ")
            .replacing(#/\bat ([0-9]{1,2})\.([0-9]{2})\b/#) { "at \($0.1):\($0.2)" }
            .replacing(#/\bat ([0-9]{1,2})([0-9]{2})\b/#) { "at \($0.1):\($0.2)" }
        let units = ["zero","one","two","three","four","five","six","seven","eight","nine","ten","eleven","twelve",
                     "thirteen","fourteen","fifteen","sixteen","seventeen","eighteen","nineteen"]
        let tens = ["twenty","thirty","forty","fifty","sixty","seventy","eighty","ninety"]
        // Combine only spoken tens with spoken units. In "$90, 3 ways"
        // the second number is a count, never the units digit of the price.
        let combined = text.replacing(#/\b(twenty|thirty|forty|fifty|sixty|seventy|eighty|ninety) (one|two|three|four|five|six|seven|eight|nine)\b/#) {
            guard let ten = tens.firstIndex(of: String($0.1)), let unit = units.firstIndex(of: String($0.2)) else { return String($0.0) }
            return String((ten + 2) * 10 + unit)
        }
        let numbers = combined.replacing(#/\b[a-z]+\b/#) { word -> String in
            let name = String(word.output)
            if let unit = units.firstIndex(of: name) { return String(unit) }
            if let ten = tens.firstIndex(of: name) { return String((ten + 2) * 10) }
            return name
        }
        return numbers
            .replacing(#/\b([1-9]) hundred(?: (?:and )?([0-9]{1,2})\b)?/#) {
                "\($0.1)" + String(format: "%02d", $0.2.flatMap { Int($0) } ?? 0)
            }
    }

    private static func duration(_ text: String) -> String? {
        guard let match = text.wholeMatch(of: #/(?:how many hours and minutes (?:are in|is|in|make up)|convert) ([0-9]{1,6}) minutes?(?: (?:to|into) hours and minutes)?/#),
              let minutes = Int(match.1) else { return nil }
        return "\(minutes / 60) hour\(minutes / 60 == 1 ? "" : "s") and \(minutes % 60) minute\(minutes % 60 == 1 ? "" : "s")"
    }

    private static func departure(_ text: String) -> String? {
        let plan = text.replacing(#/^(?:if |(?:what time|when) should (?:i|we) leave if )/#, with: "")
            .replacing(#/ (?:what time|when) should (?:i|we) leave$/#, with: "")
        guard let m = plan.wholeMatch(of: #/(?:my |the |our )?[a-z]+ (?:leaves|departs|starts) at ([0-9]{1,2})[: ]([0-9]{2}) ?(am|pm)? (?:and )?(?:the |my |our )?(?:walk|drive|trip|ride) takes ([0-9]{1,3}) minutes? (?:and )?(?:i|we) (?:need|want|have) to arrive ([0-9]{1,3}) minutes? early/#),
              let h = Int(m.1), h < 24, let minute = Int(m.2), minute < 60,
              let travel = Int(m.4), let buffer = Int(m.5), travel + buffer < 1440 else { return nil }
        let is12 = m.3 != nil
        guard !is12 || (1...12).contains(h) else { return nil }
        let hour = is12 ? h % 12 + (m.3 == "pm" ? 12 : 0) : h
        let start = hour * 60 + minute - travel - buffer
        let clock = (start + 1440) % 1440
        let displayHour = is12 ? (clock / 60 + 11) % 12 + 1 : clock / 60
        let suffix = is12 ? (clock < 720 ? " AM" : " PM") : ""
        return String(format: "%d:%02d", displayHour, clock % 60) + suffix + (start < 0 ? " the previous day" : "")
    }

    private static func share(_ text: String) -> String? {
        let problem = text
            .replacing(#/^(?:if |how much (?:does each person pay|is it per person) if |what is the cost per person if )/#, with: "")
            .replacing(#/ how much (?:does each person pay|is it per person)$/#, with: "")
            .replacing(#/\$([0-9]+)\b/#) { "\($0.1) dollars" }
        let total: Substring, people: Substring, extra: Substring
        if let m = problem.wholeMatch(of: #/(?:i |we )?split (?:a |the )?([0-9]{1,6}) dollars?(?: (?:dinner )?bill)? (?:equally )?(?:between |among )?([0-9]{1,3}) (?:people|friends|ways) (?:equally )?and add (?:a )?([0-9]{1,5}) dollars?(?: tip)? (?:per person|each)/#) {
            (total, people, extra) = (m.1, m.2, m.3)
        } else if let m = problem.wholeMatch(of: #/([0-9]{1,3}) (?:friends|people) split (?:a |the )?([0-9]{1,6}) dollars?(?: (?:dinner )?bill)? (?:equally )?and each (?:friend |person )?adds (?:a )?([0-9]{1,5}) dollars?(?: tip)?/#) {
            (people, total, extra) = (m.1, m.2, m.3)
        } else { return nil }
        guard let dollars = Int(total), let count = Int(people), count > 0,
              let tip = Int(extra), dollars * 100 % count == 0 else { return nil }
        let cents = dollars * 100 / count + tip * 100
        return "$\(cents / 100)" + (cents % 100 == 0 ? "" : String(format: ".%02d", cents % 100))
    }
}
