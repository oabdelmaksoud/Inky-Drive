import Foundation

/// An explicit spoken check is a bounded routine, not a request to infer any
/// extra actions. A label after "check" is always an observation.
struct AppleScreenCheck {
    let steps: [MusePlan.Step]

    static func recognizes(_ words: String) -> Bool {
        let key = InkyRoutine.key(words)
        if key.contains(#/^(?:please )?(?:in|open|launch) (?:the )?clock(?: app)?[ ,.;].*\btap .*\btab\b/#) { return true }
        return key.range(of: #"\b(?:check|verify|see)\b"#, options: .regularExpression) != nil &&
            key.range(of: #"\b(?:open|launch|tap|press|click|scroll|then)\b"#, options: .regularExpression) != nil
    }

    // Only known navigation rows. An arbitrary exact label could be a switch
    // or a destructive button, even if the user allows transactions elsewhere.
    private static let destinations: [String: Set<String>] = [
        "settings": ["general", "accessibility", "display & brightness", "battery", "notifications"],
        "general": ["about", "software update", "iphone storage", "keyboard"],
        "clock": ["world clock", "alarms", "stopwatch", "timers"]
    ]

    private static func safeName(_ name: String) -> Bool {
        name.wholeMatch(of: #/[\p{L}\p{N}][\p{L}\p{N}’'& -]{0,60}/#) != nil &&
            name.range(of: #"\b(?:and|or|then|not|never|instead|open|launch|tap|press|click|type|enter|write|scroll|swipe|change|turn|toggle|enable|disable|check|verify|see|back|home)\b"#,
                       options: .regularExpression) == nil && !MuseSafety.isSensitive(name)
    }

    init?(_ words: String) {
        let key = InkyRoutine.key(words)
            .replacingOccurrences(of: "display and brightness", with: "display & brightness")
            .replacingOccurrences(of: #"^please "#, with: "", options: .regularExpression)
            .replacing(#/^in (?:the )?clock\b/#, with: "open clock")
            .replacing(#/\b(tap|press|check|verify), +/#) { "\($0.1) " }
            .replacing(#/\bworld clock,? tap,? then tap /#, with: "world clock tab then tap ")
        // Speech recognition may omit punctuation altogether.
        let parts = key.replacingOccurrences(
            of: #"\s*[,;.]\s*(?:and )?(?:then )?| (?:and )?then | and | (?=(?:tap|press|click|scroll|check|verify|see) )"#,
            with: "\n", options: .regularExpression).components(separatedBy: "\n")
        guard (2...8).contains(parts.count),
              let opening = parts[0].wholeMatch(of: #/(?:open|launch) (?:the )?(.+?)(?: app)?/#) else { return nil }
        let app = String(opening.1)
        guard Self.safeName(app), app.split(separator: " ").count <= 3,
              QuickRequest.plan(for: "Open " + app)?.steps == [.open(names: [app])] else { return nil }
        var page = app
        var plan = [MusePlan.Step.open(names: [app])]
        for part in parts.dropFirst() {
            if let scroll = part.wholeMatch(of: #/scroll (up|down)(?: (once|twice))?/#) {
                let step = MusePlan.Step.scroll(scroll.1 == "up" ? .up : .down)
                plan.append(step)
                if scroll.2 == "twice" { plan.append(step) }
                continue
            }
            guard let clause = part.wholeMatch(of: #/(tap|press|click|check|verify|see) (.+)/#) else { return nil }
            var label = String(clause.2)
            if app == "clock" {
                label = label.replacing(#/^the /#, with: "").replacing(#/ tab$/#, with: "")
                    .replacing(#/^stop watch$/#, with: "stopwatch")
            }
            guard Self.safeName(label) else { return nil }
            switch clause.1 {
            case "check", "verify", "see":
                // Only a read-only check on the Stopwatch can mean Lap.
                if app == "clock", plan.last == .tap(labels: ["stopwatch"]), label == "lab" { label = "lap" }
                plan.append(.see(labels: [label]))
            default:
                guard Self.destinations[page]?.contains(label) == true else { return nil }
                plan.append(.tap(labels: [label]))
                if app != "clock" { page = label }
            }
        }
        guard plan.count <= 8 else { return nil }
        let tabsOnly = app == "clock" && key.hasSuffix(" tab") && plan.dropFirst().allSatisfy {
            if case .tap = $0 { return true }
            return false
        }
        if !tabsOnly { guard case .see = plan.last else { return nil } }
        self.steps = plan
    }

    /// Settings can reopen its previous page. Require its unique heading,
    /// the requested next landmark, and a second independent landmark.
    func restored(at index: Int, page: [String]) -> Bool {
        guard index == 1, steps.first == .open(names: ["settings"]), steps.count > 2,
              case .tap(let heading) = steps[index], case .see(let checks) = steps[index + 1] else { return false }
        let landmarks: [String]
        switch heading[0] {
        case "general": landmarks = ["about", "software update", "iphone storage"]
        case "display & brightness": landmarks = ["text size", "bold text", "night shift"]
        case "accessibility": landmarks = ["voiceover", "zoom", "display & text size"]
        default: return false
        }
        func unique(_ label: String) -> Bool { page.filter { $0 == label }.count == 1 }
        return unique(heading[0]) && landmarks.contains(checks[0]) && unique(checks[0])
            && landmarks.contains { $0 != checks[0] && unique($0) }
    }
}
