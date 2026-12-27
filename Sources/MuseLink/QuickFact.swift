import Foundation

/// Questions that the iPhone itself can answer, without the AI and without reading a screen.
public enum QuickFact {
    public struct Phone: Sendable {
        public var now: Date, zone: TimeZone, locale: Locale
        /// 0...1, or nil when unknown.
        public var battery: Double?
        public var isCharging: Bool, isLowPower: Bool
        public var system: String
        public init(now: Date, zone: TimeZone, locale: Locale, battery: Double?, isCharging: Bool, isLowPower: Bool, system: String) {
            self.now = now
            self.zone = zone
            self.locale = locale
            self.battery = battery
            self.isCharging = isCharging
            self.isLowPower = isLowPower
            self.system = system
        }
    }

    private static let start = #"^(?:(?:please|and|then|can you|could you|tell me|do you know)\s+)*"#

    public static func answer(_ request: String, _ phone: Phone) -> String? {
        let text = request.replacingOccurrences(of: "’", with: "'")
            .trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
            .replacingOccurrences(of: #",?\s+(?:please|right now|now|currently|today)$"#, with: "", options: [.regularExpression, .caseInsensitive])
        if let place = rest(of: text, after: start + #"(?:what(?:'s| is)? (?:the )?(?:current )?time(?: is it| it is)?|the time|time)(?: now| right now)? in (?:the )?"#) {
            guard let zone = zone(of: place) else { return nil }
            let name = place.split(separator: ",").first.map(String.init) ?? place
            return "It’s \(time(phone, zone)) in \(name.capitalized)\(day(phone, zone))."
        }
        if matches(text, start + #"what(?:'s| is)? (?:the )?(?:current )?time(?: is it| it is)?(?: here)?$"#) { return "It’s \(time(phone, phone.zone))." }
        if matches(text, start + #"what(?:'s| is)? (?:(?:the|today's) )?(?:date|day)(?: is it| it is| is today)?$"#) {
            return "It’s \(format(phone, phone.zone, "EEEEMMMMdy"))."
        }
        if let battery = phone.battery,
           matches(text, start + #"(?:how much (?:battery|charge)\b.*|what(?:'s| is) (?:my|the) battery(?: level| percentage)?)$"#) {
            return "Your battery is at \(Int((battery * 100).rounded()))%\(phone.isCharging ? " and charging" : "")."
        }
        if matches(text, start + #"(?:is )?low power mode (?:is )?(?:on|off)$"#), matches(text, #"\bis\b"#) {
            return "Low Power Mode is \(phone.isLowPower ? "on" : "off")."
        }
        if matches(text, start + #"(?:what|which) (?:version of ios|ios version|ios)\b.*$"#) { return "This iPhone has iOS \(phone.system)." }
        return nil
    }

    /// By the city's name in the system's own list. Nil sends the question on.
    static func zone(of place: String) -> TimeZone? {
        let wanted = MuseText.fold(place.split(separator: ",").first.map(String.init) ?? place)
        return TimeZone.knownTimeZoneIdentifiers.first { identifier in
            guard identifier.contains("/"), let city = identifier.split(separator: "/").last else { return false }
            return MuseText.fold(city.replacingOccurrences(of: "_", with: " ")) == wanted
        }.flatMap { TimeZone(identifier: $0) }
    }

    private static func time(_ phone: Phone, _ zone: TimeZone) -> String { format(phone, zone, "jmm") }

    private static func day(_ phone: Phone, _ zone: TimeZone) -> String {
        let there = format(phone, zone, "EEEE")
        return there == format(phone, phone.zone, "EEEE") ? "" : " on \(there)"
    }

    private static func format(_ phone: Phone, _ zone: TimeZone, _ template: String) -> String {
        let formatter = DateFormatter()
        formatter.locale = phone.locale
        formatter.timeZone = zone
        formatter.setLocalizedDateFormatFromTemplate(template)
        return formatter.string(from: phone.now)
    }

    private static func matches(_ text: String, _ pattern: String) -> Bool {
        text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
    }

    private static func rest(of text: String, after pattern: String) -> String? {
        guard let head = text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) else { return nil }
        let rest = String(text[head.upperBound...])
        return rest.isEmpty ? nil : rest
    }
}
