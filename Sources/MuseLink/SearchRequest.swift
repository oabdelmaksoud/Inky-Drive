import Foundation

/// "Search the App Store for chess": Inky does these itself. Apple's model can't search, and picks the wrong app.
public struct SearchRequest: Equatable, Sendable {
    public let app: String
    /// Texts of the search field or tab, most likely first.
    public let field: [String]
    public let query: String
    let recommend: Bool

    private static let places: [(String, String, [String])] = [
        (#"(?:the\s+)?app\s*store"#, "App Store", ["Search"]),
        (#"(?:the\s+)?(?:web|internet)|safari|google|online"#, "Safari", ["Search or enter website name", "Search or enter website", "Search"]),
        (#"(?:the\s+)?amazon(?:\s+shopping)?(?:\s+app)?"#, "Amazon", ["Search Amazon", "Search or ask a question", "Search"]),
        (#"youtube"#, "YouTube", ["Search YouTube", "Search"]),
        (#"(?:apple\s+)?maps"#, "Maps", ["Search Maps", "Search"]),
        (#"(?:apple\s+)?music"#, "Music", ["Search"]),
        (#"(?:my\s+)?notes"#, "Notes", ["Search"]),
        (#"(?:my\s+)?photos"#, "Photos", ["Search"]),
        (#"settings"#, "Settings", ["Search"]),
    ]

    public static func find(_ request: String) -> SearchRequest? {
        let text = AppleCheck.polite(request).trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        func first(_ pattern: String, _ groups: Int) -> [String]? {
            guard let regex = try? NSRegularExpression(pattern: "^(?:please\\s+)?(?:can you\\s+)?" + pattern + "$", options: [.caseInsensitive]),
                  let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
            return (1...groups).map { Range(match.range(at: $0), in: text).map { String(text[$0]) } ?? "" }
        }
        for (place, app, field) in places {
            // Keep the chosen app even when “game” would otherwise send us to the App Store.
            let item = #"(?:an?\s+|the\s+)?(?:good|best|great|top[- ]rated|highly rated)\s+(.+?)(?:\s+to buy)?"#
            let recommendation = first(#"(?:open|go to|launch)\s+(?:"# + place + #")\s*[,.:]?\s+(?:and\s+|then\s+)*(?:find|show|recommend)\s+(?:me\s+)?"# + item, 1)
                ?? first(#"(?:find|show|recommend)\s+(?:me\s+)?"# + item + #"\s+(?:on|in|from)\s+(?:"# + place + #")"#, 1)
            if let query = recommendation?.first { return SearchRequest(app, field, query, recommend: true) }
            // "Search the App Store for chess", "Open the App Store and search for chess", "Look up chess on the web"
            let found = first(#"(?:search|look)\s+(?:in\s+|on\s+)?(?:"# + place + #")\s+for\s+(.+)"#, 1)
                ?? first(#"(?:open|go to)\s+(?:"# + place + #")\s*,?\s+(?:and\s+|then\s+)*(?:(?:search|look)\s+for|find(?:\s+me)?)\s+(.+)"#, 1)
                ?? first(#"(?:search for|search|look up|look for|find)\s+(.+?)\s+(?:in|on)\s+(?:"# + place + #")"#, 1)
            if let query = found?[0], let search = SearchRequest(app, field, query) { return search }
        }
        // "Find me a chess game", "Find an app for editing photos". Narrow on purpose: "Get me a game plan" is no search.
        if let found = first(#"(?:find|search for|look for|get me)\s+(?:me\s+)?(?:an?|some)\s+(\w+(?:\s+\w+){0,2}\s+(?:games?|apps?)|(?:games?|apps?)\s+(?:for|to|like|about)\s+.+)"#, 1) {
            return SearchRequest("App Store", ["Search"], found[0])
        }
        return nil
    }

    private init?(_ app: String, _ field: [String], _ query: String, recommend: Bool = false) {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        // "Search YouTube for cats and play the first one" is more than a search: it goes to the model.
        guard !query.isEmpty, query.count <= 80, !query.contains(where: \.isNewline), !query.contains(","),
              query.range(of: #"\b(?:and|then)\b"#, options: [.regularExpression, .caseInsensitive]) == nil else { return nil }
        self.recommend = recommend
        (self.app, self.field, self.query) = (app, field, query)
    }
}
