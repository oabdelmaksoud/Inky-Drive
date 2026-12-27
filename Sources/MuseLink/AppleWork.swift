import Foundation

/// Where a request leads, as Apple's model understands it. Inky goes there itself.
public enum AppleRoute: Equatable, Sendable {
    public enum Want: Sendable { case know, see, change }
    /// `app` is nil for the page that is open now. `isGeneral`: a question that no app answers.
    case go(app: String?, path: [String], want: Want, isGeneral: Bool)
    /// Not meant for the assistant.
    case ignore
}

/// One step on the page where a request is carried out.
public enum AppleMove: Equatable, Sendable {
    case act(MusePlan.Step)
    case finished, impossible
}

/// Apple refuses for a while after many questions from behind another app.
public struct AppleBusy: Error { public init() {} }

/// Carries out one spoken request with as few questions to Apple's model as possible.
@MainActor
public struct AppleWork {
    public static func visibleCalculatorKeypad(_ labels: [String]) -> Bool {
        AppleCheck.visibleKeypad(labels, remaining: [])
    }

    public struct Outcome {
        public let worked: Bool, problem: String, texts: [String]
        public init(worked: Bool, problem: String, texts: [String]) {
            self.worked = worked
            self.problem = problem
            self.texts = texts
        }
    }
    public enum Result: Equatable { case said(String), ignored }

    static let mostSteps = 6, mostFailures = 2
    /// Seconds between tries while Apple refuses.
    static let breaks = [5.0, 10, 20, 30]
    static let done = "Done."
    static let unreadable = "Look at the switch on the screen. I can only read text, so I can’t tell whether it’s on."
    static let tired = "Apple’s AI needs a break after many requests. Try again in a minute. Simple ones like “Open Clock” still work."
    public static let protected = "I stopped because that action wasn’t approved in Inky."

    /// Apple's model. Each call counts towards its limit.
    public struct Mind {
        var isOpenRouterFree = false
        let preferLocalDigits: Bool
        let route: (_ request: String) async throws -> AppleRoute
        let answer: (_ request: String, _ screen: [String]) async throws -> String?
        let tell: (_ request: String) async throws -> String
        let next: (_ request: String, _ screen: [String], _ done: [String]) async throws -> AppleMove
        public init(preferLocalDigits: Bool = false,
                    route: @escaping (String) async throws -> AppleRoute, answer: @escaping (String, [String]) async throws -> String?,
                    tell: @escaping (String) async throws -> String, next: @escaping (String, [String], [String]) async throws -> AppleMove) {
            self.preferLocalDigits = preferLocalDigits
            self.route = route
            self.answer = answer
            self.tell = tell
            self.next = next
        }
    }

    private struct Tired: Error {}

    let screen: () async throws -> [String]
    let act: (MusePlan) async throws -> Outcome
    let mind: Mind
    let pause: (Double) async throws -> Void
    /// What the iPhone knows by itself.
    let fact: (String) -> String?
    /// Fixed diagnostic categories only. Never include requests or screen text.
    let note: (Miss) -> Void
    public enum Miss: Sendable { case page, screen, unclear, mapped, localDigitFallback, localDigitPlan, openRouterFreeStep }

    public init(screen: @escaping () async throws -> [String], act: @escaping (MusePlan) async throws -> Outcome, mind: Mind,
                pause: @escaping (Double) async throws -> Void, fact: @escaping (String) -> String? = { _ in nil },
                note: @escaping (Miss) -> Void = { _ in }) {
        self.screen = screen
        self.act = { plan in
            try Task.checkCancellation()
            return try await act(plan)
        }
        self.mind = mind
        self.pause = pause
        self.fact = fact
        self.note = note
    }

    public func run(_ request: String) async throws -> Result {
        if let known = fact(request) { return .said(known) }
        // "Open Clock and tell me the time in Cairo", or the same in two sentences.
        for (command, question) in AppleCheck.commandThenQuestion(request) {
            guard let known = fact(question), let plan = QuickRequest.plan(for: command) else { continue }
            let outcome = try await act(plan)
            return .said(outcome.worked ? known : known + " I couldn’t open that, though.")
        }
        if let search = SearchRequest.find(request) {
            do { return .said(try await look(search)) } catch is Tired { return .said(Self.tired) }
        }
        if let plan = QuickRequest.plan(for: request) {
            let outcome = try await act(plan)
            if outcome.worked { return .said(Self.done) }
            if isProtected(outcome) { return .said(Self.protected) }
        }
        do {
            // A named app and an explicit tap need a target decision, not a navigation guess.
            if let (app, taps, count) = AppleCheck.appTaps(request) {
                guard count <= Self.mostSteps else { return .said("Please ask for fewer taps at a time.") }
                let opened = try await act(MusePlan(steps: [.open(names: [app])]))
                guard opened.worked else {
                    return .said(isProtected(opened) ? Self.protected : "I couldn’t open \(app).")
                }
                let page = opened.texts.isEmpty ? try await screen() : opened.texts
                let digits = app.lowercased() == "calculator" ? AppleCheck.relativeDigits(taps) : nil
                return .said(try await change(taps, page, [], tapLimit: count, digits: digits))
            }
            guard case .go(var app, var path, let want, var isGeneral) = try await patiently({ try await mind.route(request) }) else { return .ignored }
            // Where Inky knows the way itself, the model only says what is wanted there.
            if let place = KnownPlaces.find(request) {
                (app, path, isGeneral) = (place.app, place.path, false)
                note(.mapped)
            }
            if app == nil, path.isEmpty, want == .see {
                // The model pointed at the page that is already open. Nothing would happen, so it isn't called a success.
                note(.unclear)
                return .said("I’m not sure where to find that. Try naming the app, like “Open Clock, tap Alarms”.")
            }
            if isGeneral, want == .know { return .said(try await patiently { try await mind.tell(request) }) }
            var texts: [String]
            if let app {
                let opened = try await act(MusePlan(steps: [.open(names: [app])]))
                guard opened.worked else {
                    return .said(isProtected(opened) ? Self.protected : "I couldn’t open \(app).")
                }
                texts = opened.texts
            } else { texts = try await screen() }
            if texts.isEmpty { texts = try await screen() }
            // Looking something up must never change it.
            let safePath = want == .change ? path : path.filter { !AppleCheck.isSwitch($0) }
            let (page, missing, taps) = try await follow(safePath, from: texts)
            texts = page
            switch want {
            case .see: return .said(missing.map { "I opened \(app ?? "the page"), but couldn’t find “\($0)”." } ?? "Here it is.")
            case .know:
                // A switch's state is known only where iOS told it, as "… switch, on".
                if AppleCheck.asksForSwitch(request), !texts.contains(where: { text in
                    ScreenMerge.name(ofSwitch: text).map { MuseText.fold(request).contains(MuseText.fold($0)) } ?? false
                }) {
                    return .said(Self.unreadable)
                }
                // Never answered from a page it didn't mean to be on: the model reads a timer as an alarm.
                if let missing {
                    note(.page)
                    return .said("I opened \(app ?? "the page"), but couldn’t get to “\(missing)”.")
                }
                if let answer = try await patiently({ try await mind.answer(request, texts) }) { return .said(answer) }
                // The answer may be further down, or the page had not filled yet.
                let below = try await act(MusePlan(steps: [.scroll(.down)]))
                let more = below.texts.isEmpty ? try await screen() : below.texts
                if more != texts, let answer = try await patiently({ try await mind.answer(request, more) }) { return .said(answer) }
                note(.screen)
                return .said(app.map { "I opened \($0), but I can’t see the answer there." } ?? "I can’t see that on this screen.")
            case .change:
                // A wrong way there isn't the end: the model looks at the screen and finds its own.
                if missing != nil { note(.page) }
                // With the app open, "Open Clock and start the stopwatch" is only its second half: the model would open Clock again.
                let rest = app.flatMap { AppleCheck.afterOpening($0, in: request) } ?? request
                // Taps on a way that didn't arrive fulfil nothing.
                return .said(try await change(rest, texts, missing == nil ? taps : []))
            }
        } catch is Tired { return .said(Self.tired) }
    }

    /// Taps its way to the page. Returns what the page shows, the text that couldn't be found, and the taps.
    private func follow(_ path: [String], from start: [String]) async throws -> ([String], String?, [MusePlan.Step]) {
        var texts = start
        var taps: [MusePlan.Step] = []
        var index = 0
        // An app may open where it was left: further along, or on another of its pages.
        if let deepest = path.indices.last(where: { shows(path[$0], texts) }) { index = deepest }
        while index < path.count {
            let label = path[index]
            let tap = MusePlan(steps: [.tap(labels: [label])])
            // The tap itself waits a few seconds for its text: an app that is still opening has not drawn it yet.
            var tapped = try await act(tap)
            if !tapped.worked, !isProtected(tapped) {
                // Scrolling up brings back a tab bar that iOS has shrunk. Going back leaves a page deeper in the app.
                for move in [MusePlan.Step.scroll(.up), .back, .scroll(.down)] {
                    let moved = try await act(MusePlan(steps: [move]))
                    let seen = moved.texts.isEmpty ? try await screen() : moved.texts
                    guard shows(label, seen) else { continue }
                    tapped = try await act(tap)
                    break
                }
            }
            texts = tapped.texts.isEmpty ? try await screen() : tapped.texts
            guard tapped.worked else { return (texts, label, taps) }
            taps.append(.tap(labels: [label]))
            index += 1
        }
        return (texts, nil, taps)
    }

    /// Opens the app, types the words into its search field and starts the search.
    private func look(_ search: SearchRequest) async throws -> String {
        // A slow launch may have succeeded long before the first readable picture arrives.
        let opened = try await act(MusePlan(steps: [.open(names: [search.app])]))
        guard opened.worked else { return isProtected(opened) ? Self.protected : "I couldn’t open \(search.app)." }
        if opened.texts.isEmpty {
            guard try await !screen().isEmpty else { return "I couldn’t read \(search.app)." }
        }
        try Task.checkCancellation()
        let typed = try await act(MusePlan(steps: [.tap(labels: search.field), .type(text: search.query)]))
        guard typed.worked else {
            return isProtected(typed) ? Self.protected : "I couldn’t search \(search.app). Check the screen."
        }
        if search.recommend { return try await recommend(search, typed.texts) }
        let results = "Here are the results for “\(search.query)” in \(search.app)."
        // A suggestion with the same words starts the search without the Return key, which is protected.
        // The field itself now shows those words too: only a changed screen counts.
        if !MuseSafety.isSensitive(search.query) {
            let tapped = try await act(MusePlan(steps: [.tap(labels: [search.query])]))
            // A few names come and go between two looks at the same page, so only a page that really differs counts.
            let before = Set(typed.texts), after = Set(tapped.texts)
            if tapped.worked, !after.isEmpty, before.symmetricDifference(after).count > max(5, before.count / 4) { return results }
        }
        if try await act(MusePlan(steps: [.enter])).worked { return results }
        return "I typed “\(search.query)” in \(search.app). Tap Search on the keyboard to see the results."
    }

    /// After starting the search, only read. A late picture must never cause a second submission.
    private func recommend(_ search: SearchRequest, _ typed: [String]) async throws -> String {
        let before = typed.isEmpty ? try await screen() : typed
        let missing = "I couldn’t verify the results in \(search.app) well enough to recommend one."
        let query = MuseText.fold(search.query)
        guard !MuseSafety.isSensitive(query), query != "search", before.map(MuseText.fold).contains(query) else { return missing }
        // Tapping the first copy of the query refocuses the field. Use a visible Search key or a distinct suggestion.
        let key = before.first { MuseText.fold($0) == "search" }
        let suggestion = before.first { line in
            let text = MuseText.fold(line)
            guard text.count <= 60, !MuseSafety.isSensitive(line), !text.contains("cart") else { return false }
            return text == query + "s" || text.hasPrefix(query + " ") || text.hasPrefix(query + "s ")
        }
        guard let label = key ?? suggestion else { return missing }
        try Task.checkCancellation()
        let pick = try await act(MusePlan(steps: [.tap(labels: [label])]))
        guard pick.worked else { return isProtected(pick) ? Self.protected : missing }
        var page = pick.texts
        let original = Set(before.map(MuseText.fold))
        var examined = Set<Set<String>>()
        for attempt in 0...3 {
            if attempt > 0 {
                if !page.isEmpty { try await Task.sleep(for: .milliseconds(350)) }
                try Task.checkCancellation()
                page = try await screen()
            }
            let new = page.filter { !original.contains(MuseText.fold($0)) }
            let contents = Set(new.map(MuseText.fold))
            guard contents.count >= 3, examined.insert(contents).inserted else { continue }
            let prompt = """
            Which \(search.query) would you recommend from these visible results? Consider visible ratings, reviews and prices.
            Copy only the exact title of one listing. If these are suggestions or no relevant listing is visible, say it isn't on screen.
            """
            guard let title = try await patiently({ try await mind.answer(prompt, new) }) else {
                if examined.count >= 2 { break }
                continue
            }
            guard let match = new.first(where: { MuseText.fold($0) == MuseText.fold(title) }),
                  match.contains(where: \.isLetter), !MuseSafety.isSensitive(match) else { break }
            return "I’d suggest “\(match)” from the results in \(search.app)."
        }
        note(.screen)
        return missing
    }

    private func change(_ request: String, _ page: [String], _ taps: [MusePlan.Step], tapLimit: Int? = nil,
                        digits: [String]? = nil) async throws -> String {
        var texts = page
        // The way here counts: its last text may have been the very switch that was asked for.
        var done = taps
        let arrived = done.count
        var failed: [MusePlan.Step] = []
        var local = mind.preferLocalDigits && digits != nil
        if local { note(.localDigitPlan) }
        for _ in 0..<Self.mostSteps {
            // A typing target must match the original request. Only the tap-only path may add guidance.
            let prompt = failed.isEmpty || tapLimit == nil ? request : request + "\nAn earlier attempt failed. Recheck the refreshed screen before continuing."
            var move: AppleMove = .impossible
            if !local {
                do { move = try await patiently { try await mind.next(prompt, texts, done.map(words)) } }
                catch let error as CloudFailure {
                    try Task.checkCancellation()
                    guard [.unavailable, .response, .model, .limit].contains(error),
                          let digits, failed.isEmpty, digits.indices.contains(done.count),
                          done == digits.prefix(done.count).map({ .tap(labels: [$0]) }) else { throw error }
                    local = true
                    note(.localDigitFallback)
                }
            }
            if local, let digits {
                guard failed.isEmpty, digits.indices.contains(done.count) else {
                    return "I couldn’t verify the Calculator keys, so I stopped."
                }
                move = .act(.tap(labels: [digits[done.count]]))
            }
            guard case .act(let step) = move else {
                if move == .finished, done.count > arrived || arrived > 0 { return "I \(done.map(words).joined(separator: ", ")). Check the screen." }
                return done.count == arrived ? "The page is open, but I’m not sure what to tap." : "I got this far: I \(words(done[done.count - 1])). Check the screen."
            }
            if tapLimit != nil {
                guard case .tap(let labels) = step, labels.count == 1, texts.contains(labels[0]) else {
                    return "I couldn’t verify a visible button for that tap."
                }
                if let digits, !digits.indices.contains(done.count) || labels[0] != digits[done.count] {
                    return "That key doesn’t match your request, so I stopped."
                }
            }
            if failed.contains(where: { same($0, step) }), !isRepeatable(step) {
                return "I couldn’t verify that step, so I stopped."
            }
            if let digits {
                // A slow provider can outlive the original screen. Recheck before any inferred tap.
                try Task.checkCancellation()
                let latest = try await screen()
                guard AppleCheck.visibleKeypad(latest, remaining: digits[done.count...]) else {
                    return "I couldn’t verify the Calculator keys, so I stopped."
                }
            }
            // After something was done here, leaving for another app is the model carrying on past the end.
            if case .open = step, done[arrived...].contains(where: { if case .tap = $0 { true } else if case .type = $0 { true } else { false } }) {
                return "I \(done.map(words).joined(separator: ", ")). Check the screen."
            }
            // Return only belongs after typing. Anywhere else the model means "confirm", and there is nothing to confirm.
            if step == .enter, done.last.map({ if case .type = $0 { false } else { true } }) ?? true {
                return done.count > arrived || arrived > 0 ? "I \(done.map(words).joined(separator: ", ")). Check the screen." : "The page is open, but I’m not sure what to tap."
            }
            // Once it is done, the model often taps the same switch again, which would undo it.
            if done.contains(where: { same($0, step) }), !isRepeatable(step) { return "I \(done.map(words).joined(separator: ", ")). Check the screen." }
            let outcome = try await act(MusePlan(steps: [step]))
            if outcome.worked {
                if !local && mind.isOpenRouterFree { note(.openRouterFreeStep) }
                done.append(step)
                if done.count == tapLimit { return "I \(done.map(words).joined(separator: ", ")). Check the screen." }
            } else {
                if isProtected(outcome) { return Self.protected }
                failed.append(step)
                if failed.count >= Self.mostFailures { return "I couldn’t finish that. Check the screen, then try again." }
                texts = try await screen()
                continue
            }
            texts = outcome.texts.isEmpty ? try await screen() : outcome.texts
        }
        return "That took too many steps, so I stopped. Check the screen."
    }

    private func shows(_ label: String, _ texts: [String]) -> Bool {
        !MuseText.matches(label, in: texts.map { MuseText($0, .zero) }).isEmpty
    }

    private func patiently<T>(_ question: () async throws -> T) async throws -> T {
        for seconds in Self.breaks {
            try Task.checkCancellation()
            do { return try await question() } catch is AppleBusy { try await pause(seconds) }
        }
        do { return try await question() } catch is AppleBusy { throw Tired() }
    }

    private func isProtected(_ outcome: Outcome) -> Bool { outcome.problem.contains(MuseSafety.howToAllow) }

    /// "Wi-Fi switch, off" and, once tapped, "Wi-Fi switch, on" are the same switch: a second tap would undo the first.
    private func same(_ one: MusePlan.Step, _ other: MusePlan.Step) -> Bool {
        guard case .tap(let first) = one, case .tap(let second) = other, first != second else { return one == other }
        // Only two taps on the switch itself: the row "Wi-Fi" on the way there is a different thing.
        let names = [first, second].map { $0.compactMap { ScreenMerge.name(ofSwitch: $0).map(MuseText.fold) } }
        return !names[0].isEmpty && names[0].count == first.count && names[0] == names[1]
    }

    private func isRepeatable(_ step: MusePlan.Step) -> Bool {
        if case .scroll = step { true } else { step == .back }
    }

    private func words(_ step: MusePlan.Step) -> String {
        switch step {
        case .home: "went to the Home Screen"
        case .open(let names): "opened \(names[0])"
        case .tap(let labels): "tapped “\(labels[0])”"
        case .see(let labels): "looked for “\(labels[0])”"
        case .back: "went back"
        case .scroll(let direction): "scrolled \(direction.rawValue)"
        case .wait: "waited"
        case .type: "typed the text"
        case .enter: "pressed Return"
        }
    }
}

/// What the model says is checked before it counts.
enum AppleCheck {
    /// Only an imperative beginning with a named app qualifies. Questions keep the usual read-only route.
    static func appTaps(_ request: String) -> (String, String, Int)? {
        let pattern = #"^\s*(?:please\s+)?(?:open|launch|in)\s+([\p{L}\p{N} &'-]{1,40}?)(?:\s*[,.;]\s*|\s+)(?:and\s+)?(?:then\s+)?((?:tap|press|click)\s+.+)$"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive),
              let match = regex.firstMatch(in: request, range: NSRange(request.startIndex..., in: request)),
              let name = Range(match.range(at: 1), in: request), let action = Range(match.range(at: 2), in: request),
              let steps = QuickRequest.plan(for: "Open " + request[name])?.steps,
              steps.count == 1, case .open(let apps) = steps[0], let app = apps.first,
              !MuseSafety.isSensitive(app) else { return nil }
        let taps = String(request[action])
        let parts = tapParts(taps)
        guard !parts.isEmpty,
              parts.allSatisfy({ $0.range(of: #"^(?:tap|press|click)\s+\S"#, options: [.regularExpression, .caseInsensitive]) != nil })
        else { return nil }
        return (app, taps, parts.count)
    }

    private static func tapParts(_ taps: String) -> [Substring] {
        polite(taps).replacingOccurrences(
            of: #"\s*(?:[,.;]\s*(?:and\s+)?(?:then\s+)?|\s+and\s+(?:then\s+)?|\s+then\s+)"#,
            with: "\n", options: [.regularExpression, .caseInsensitive]
        ).split(separator: "\n")
    }

    static func relativeDigits(_ taps: String) -> [String]? {
        let names = ["zero", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine"]
        let pattern = #/(?:tap|press|click)\s+(?:the\s+)?(?:digit|number)\s+(?:that\s+comes\s+)?(?:right\s+)?(after|before)\s+([a-z]+|[0-9])/#
        var targets = [String]()
        for part in tapParts(taps.lowercased()) {
            guard let match = part.wholeMatch(of: pattern),
                  let base = Int(match.2) ?? names.firstIndex(of: String(match.2)) else { return nil }
            let digit = base + (match.1 == "after" ? 1 : -1)
            guard names.indices.contains(digit), !targets.contains(String(digit)) else { return nil }
            targets.append(String(digit))
        }
        return targets.isEmpty ? nil : targets
    }

    static func visibleKeypad(_ texts: [String], remaining: ArraySlice<String>) -> Bool {
        // Vision reads the sign toggle as "+/_" on the conversion keypad.
        let labels = Set(texts.map { $0 == "+/_" || $0 == "+/-" ? "±" : $0 })
        return labels.intersection(["÷", "×", "+", "=", "AC", "C", "%", "±", "−"]).count >= 2
            && !labels.isDisjoint(with: ["÷", "×", "=", "AC", "C", "±"])
            && labels.intersection((0...9).map(String.init)).count >= 6
            && remaining.allSatisfy { key in texts.filter { $0 == key }.count == 1 }
    }

    /// Every number in an answer must be on the screen or in the request. The model likes to invent times.
    static func isBacked(_ reply: String, by sources: [String]) -> Bool {
        func numbers(_ text: String) -> [String] { text.split { !$0.isNumber }.map(String.init) }
        let known = Set(sources.flatMap(numbers))
        return numbers(reply).allSatisfy(known.contains)
    }

    /// Rows of Settings that a tap may turn on or off, rather than open.
    static func isSwitch(_ label: String) -> Bool {
        ["low power mode", "airplane mode", "cellular data", "data roaming", "true tone", "raise to wake", "low data mode", "silent mode"]
            .contains(MuseText.fold(label))
    }

    /// "Is Bluetooth on?" The screen shows that by a switch, not in words.
    static func asksForSwitch(_ request: String) -> Bool {
        request.range(of: #"^\W*(?:is|are)\b.*\b(?:on|off|enabled|disabled|activated)\W*$"#, options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// "Go to …" and the like never ask for a fact, whatever the model makes of them.
    static func asksForPage(_ request: String) -> Bool {
        appTaps(request) == nil && request.range(of: #"\b(?:tell me|what|when|how|which|who)\b"#, options: [.regularExpression, .caseInsensitive]) == nil
            // "Open Clock and start the stopwatch" asks for more than the page.
            && polite(request).range(of: #"\b(?:and|then)\b|,"#, options: [.regularExpression, .caseInsensitive]) == nil
            && request.range(of: #"^\W*(?:please\s+)?(?:go to|show me|show|open|take me to|bring up)\s"#, options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// Without a closing "please" or "thanks", which say nothing about what is wanted.
    static func polite(_ request: String) -> String {
        request.replacingOccurrences(of: #"[\s,]*\b(?:please|now|thanks|thank you)\W*$"#, with: "", options: [.regularExpression, .caseInsensitive])
    }

    /// "Open Clock and start the stopwatch" -> "start the stopwatch". Only when the first half is just the app.
    static func afterOpening(_ app: String, in request: String) -> String? {
        let name = NSRegularExpression.escapedPattern(for: app)
        let pattern = #"^\W*(?:please\s+)?(?:open|go to|launch)\s+(?:the\s+)?"# + name + #"(?:\s+app)?(?:\s*,\s*(?:and\s+)?(?:then\s+)?|\s+and\s+then\s+|\s+and\s+|\s+then\s+)(.+)$"#
        let text = polite(request)
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let rest = Range(match.range(at: 1), in: text) else { return nil }
        let words = text[rest].trimmingCharacters(in: .whitespacesAndNewlines)
        return words.split(separator: " ").count >= 2 ? words : nil
    }

    /// Every way to cut a request into a command and a question that follows it.
    static func commandThenQuestion(_ request: String) -> [(String, String)] {
        let pattern = #"(?:[.,;!?]\s*|\s+)(?:and\s+then\s+|then\s+|and\s+)?(?=(?:tell me|what|how much|which|is)\b)"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return [] }
        return regex.matches(in: request, range: NSRange(request.startIndex..., in: request)).compactMap { match in
            guard let cut = Range(match.range, in: request), cut.lowerBound > request.startIndex else { return nil }
            return (String(request[..<cut.lowerBound]), String(request[cut.upperBound...]))
        }
    }
}
