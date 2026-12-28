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
    /// Includes malformed requests so no other planner can execute a partial check.
    public static func isScreenCheck(_ words: String) -> Bool {
        AppleScreenCheck.recognizes(words)
    }

    public static func visibleCalculatorKeypad(_ labels: [String]) -> Bool {
        AppleCheck.visibleKeypad(labels, remaining: [])
    }

    public struct Outcome {
        public let worked: Bool, problem: String, texts: [String]
        public let settled: Bool?, screenChanged: Bool?
        public let calculatorDisplay: String?
        public init(worked: Bool, problem: String, texts: [String],
                    settled: Bool? = nil, screenChanged: Bool? = nil, calculatorDisplay: String? = nil) {
            self.worked = worked
            self.problem = problem
            self.texts = texts
            self.settled = settled
            self.screenChanged = screenChanged
            self.calculatorDisplay = calculatorDisplay
        }
    }
    public enum Result: Equatable { case said(String), ignored }

    static let mostSteps = 6, mostFailures = 2
    /// Seconds between tries while Apple refuses.
    static let breaks = [5.0, 10, 20, 30]
    static let done = "Done."
    static let scrollsSent = "I sent the requested scrolls."
    static let uncertain = "I sent the action but couldn’t verify the screen. Check it before trying again."
    static let missingKeypad = "I couldn’t verify the Calculator keys, so I stopped."
    static let clarify = "Please name the app and the action, or say which visible button to tap."
    static let unreadable = "Look at the switch on the screen. I can only read text, so I can’t tell whether it’s on."
    static let tired = "Apple’s AI needs a break after many requests. Try again in a minute. Simple ones like “Open Clock” still work."
    public static let protected = "I stopped because that action wasn’t approved in Inky."

    /// Apple's model. Each call counts towards its limit.
    public struct Mind {
        var isOpenRouterFree = false
        let onDevice: Bool
        let preferLocalDigits: Bool
        let route: (_ request: String) async throws -> AppleRoute
        let answer: (_ request: String, _ screen: [String]) async throws -> String?
        let tell: (_ request: String) async throws -> String
        let next: (_ request: String, _ screen: [String], _ done: [String]) async throws -> AppleMove
        public init(onDevice: Bool = false, preferLocalDigits: Bool = false,
                    route: @escaping (String) async throws -> AppleRoute, answer: @escaping (String, [String]) async throws -> String?,
                    tell: @escaping (String) async throws -> String, next: @escaping (String, [String], [String]) async throws -> AppleMove) {
            self.onDevice = onDevice
            self.preferLocalDigits = preferLocalDigits
            self.route = route
            self.answer = answer
            self.tell = tell
            self.next = next
        }
    }

    private struct Tired: Error {}
    private struct Unconfirmed: Error {}
    private struct NotApproved: Error {}

    let screen: () async throws -> [String]
    let act: (MusePlan) async throws -> Outcome
    let mind: Mind
    let pause: (Double) async throws -> Void
    /// What the iPhone knows by itself.
    let fact: (String) -> String?
    /// Fixed diagnostic categories only. Never include requests or screen text.
    let note: (Miss) -> Void
    let progress: (String) -> Void
    /// Value from the same frame as the most recent screen() read, if reliable.
    let display: () -> String?
    public enum Miss: Sendable {
        case page, screen, unclear, mapped, localDigitFallback, localDigitPlan, openRouterFreeStep
        case tapPlanning, tapRejected, keypadMissing, digitMismatch, parsedKeys, keyConflict, everyday, calculation
        case displayVerified, displayMismatch, observationRetry
    }

    public init(screen: @escaping () async throws -> [String], act: @escaping (MusePlan) async throws -> Outcome, mind: Mind,
                pause: @escaping (Double) async throws -> Void, fact: @escaping (String) -> String? = { _ in nil },
                note: @escaping (Miss) -> Void = { _ in }, progress: @escaping (String) -> Void = { _ in },
                display: @escaping () -> String? = { nil }) {
        self.screen = screen
        self.act = { plan in
            try Task.checkCancellation()
            let outcome = try await act(plan)
            try Task.checkCancellation()
            // A successful delivery can still have an expired or moving final frame.
            // Do not let another action (or a retry) proceed on that evidence.
            if outcome.worked && outcome.settled == false { throw Unconfirmed() }
            return outcome
        }
        self.mind = mind
        self.pause = pause
        self.fact = fact
        self.note = note
        self.progress = progress
        self.display = display
    }

    public func run(_ request: String) async throws -> Result {
        do { return try await execute(request) }
        catch is Unconfirmed { return .said(Self.uncertain) }
        catch is NotApproved { return .said(Self.protected) }
    }

    private func execute(_ request: String) async throws -> Result {
        try Task.checkCancellation()
        if mind.onDevice {
            if let keys = AppleKeySequence.parse(request) {
                do { return .said(try await enterKeys(keys, request: request)) }
                catch is Tired { return .said(Self.tired) }
            }
            if AppleEveryday.recognizes(request) {
                note(.everyday)
                do {
                    let answer = try await patiently { try await mind.tell(request) }
                    let checked = AppleEveryday.checked(answer, for: request)
                    if checked != answer { note(.calculation) }
                    return .said(checked)
                } catch is Tired { return .said(Self.tired) }
            }
            let query = InkyRoutine.key(request)
            if query.wholeMatch(of: #/what(?: is|’s|'s) the (?:current )?number (?:shown |displayed )?(?:in|on) (?:the )?(?:calculator|this screen)(?: divided by ([1-9]|two|three|four|five|six|seven|eight|nine))?/#) != nil {
                let page = try await screen()
                guard Self.visibleCalculatorKeypad(page), let value = display(), let number = Int(value) else {
                    return .said("I couldn’t verify the current Calculator display.")
                }
                if query.contains("divided by "), let word = query.split(separator: " ").last,
                   let divisor = Int(word) ?? ["zero","one","two","three","four","five","six","seven","eight","nine"].firstIndex(of: String(word)), divisor > 0 {
                    return .said("Local calculation gives " + (Double(number) / Double(divisor)).formatted() + ".")
                }
                return .said("Calculator shows \(value).")
            }
        }
        if mind.onDevice, Self.isScreenCheck(request) {
            guard let check = AppleScreenCheck(request) else {
                return .said("Name one app, then a page to tap, and end with a label to check.")
            }
            return .said(try await runCheck(check))
        }
        // Speech recognition may have delivered "In Calculator" as a separate
        // utterance. Never assume that earlier request put us on a keypad.
        let arithmeticRequest = request.replacingOccurrences(
            of: #"^\s*(?:please\s+)?(?:open|launch|in)\s+(?:the\s+)?calculator(?:\s+app)?(?:[,.;:]|\s)+"#,
            with: "", options: [.regularExpression, .caseInsensitive])
        if mind.onDevice, let taps = AppleCheck.currentArithmetic(arithmeticRequest) {
            guard let clauses = AppleArithmetic.instructions(taps),
                  let digits = AppleArithmetic.digits(taps) ?? AppleCheck.relativeDigits(taps),
                  digits.count <= Self.mostSteps, clauses.count == digits.count else {
                note(.tapRejected)
                return .said("I couldn’t verify every tap. Say each one separately.")
            }
            let page: [String]
            let baseline: String?
            if arithmeticRequest != request {
                let opened = try await act(MusePlan(steps: [.open(names: ["Calculator"])]))
                guard opened.worked else { return .said("I couldn’t open Calculator.") }
                page = opened.texts
                baseline = opened.calculatorDisplay
            } else {
                page = try await screen()
                baseline = display()
            }
            do { return .said(try await change(clauses.joined(separator: ", "), page, [], tapLimit: digits.count,
                                              digits: digits, baseline: baseline)) }
            catch is Tired { return .said(Self.tired) }
        }
        if mind.onDevice, AppleCheck.incompleteTap(request) {
            note(.tapRejected)
            return .said(Self.clarify)
        }
        if let known = fact(request) { return .said(known) }
        // "Open Clock and tell me the time in Cairo", or the same in two sentences.
        for (command, question) in AppleCheck.commandThenQuestion(request) {
            guard let known = fact(question), let plan = QuickRequest.plan(for: command) else { continue }
            let outcome = try await act(plan)
            return .said(outcome.worked ? known : known + " I couldn’t open that, though.")
        }
        if let search = SearchRequest.find(request) {
            if mind.onDevice && !AppleCheck.namesApp(search.app, in: request, search: true) {
                return .said(Self.clarify)
            }
            do { return .said(try await look(search)) } catch is Tired { return .said(Self.tired) }
        }
        if let plan = AppleCheck.scrollPlan(request) {
            // The phone verifies a fresh frame between gestures inside this single plan.
            progress("Following \(plan.steps.count) steps")
            let outcome = try await act(plan)
            if isProtected(outcome) { return .said(Self.protected) }
            if !outcome.worked { return .said("I stopped before finishing the scrolls. Check the screen.") }
            return .said(Self.scrollsSent)
        }
        // A small spoken riddle can look like a literal label to QuickRequest.
        // Keep named tap sequences ordered and resolve each against its own page.
        let namedTaps = AppleCheck.appTaps(request)
        if let plan = QuickRequest.plan(for: request), !mind.onDevice || namedTaps == nil {
            if plan.steps.count > 1 { progress("Following \(plan.steps.count) steps") }
            var checked = plan
            if mind.onDevice { checked.exactLabels = true }
            let outcome = try await act(checked)
            if outcome.worked { return .said(Self.done) }
            if isProtected(outcome) { return .said(Self.protected) }
            if plan.steps.count > 1 { return .said("I stopped before finishing the steps. Check the screen.") }
            if mind.onDevice { return .said("I couldn’t confirm that action. Check the screen.") }
        }
        do {
            // A named app and an explicit tap need a target decision, not a navigation guess.
            if let (app, taps, count) = namedTaps {
                guard count <= Self.mostSteps else { return .said("Please ask for fewer taps at a time.") }
                let opened = try await act(MusePlan(steps: [.open(names: [app])]))
                guard opened.worked else {
                    return .said(isProtected(opened) ? Self.protected : "I couldn’t open \(app).")
                }
                let page = opened.texts.isEmpty ? try await screen() : opened.texts
                let digits = app.lowercased() == "calculator"
                    ? AppleCheck.relativeDigits(taps) ?? (mind.onDevice ? AppleArithmetic.digits(taps) : nil)
                    : nil
                return .said(try await change(taps, page, [], tapLimit: count, digits: digits,
                                              baseline: opened.texts.isEmpty ? display() : opened.calculatorDisplay))
            }
            guard case .go(var app, var path, let want, var isGeneral) = try await patiently({ try await mind.route(request) }) else { return .ignored }
            // Where Inky knows the way itself, the model only says what is wanted there.
            if let place = KnownPlaces.find(request), !mind.onDevice || AppleCheck.namesApp(place.app, in: request) {
                (app, path, isGeneral) = (place.app, place.path, false)
                note(.mapped)
            }
            if mind.onDevice {
                if let app {
                    guard AppleCheck.namesApp(app, in: request) else { return .said(Self.clarify) }
                } else {
                    // A fragment may describe an app or button, without asking to touch anything.
                    guard path.isEmpty, want != .change || AppleCheck.directAction(request) else {
                        return .said(Self.clarify)
                    }
                }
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
                if mind.onDevice, app == nil { return .said("I can’t see that on this screen.") }
                // The answer may be further down, or the page had not filled yet.
                let below = try await act(MusePlan(steps: [.scroll(.down)]))
                let more = below.texts.isEmpty ? try await screen() : below.texts
                if more != texts, let answer = try await patiently({ try await mind.answer(request, more) }) { return .said(answer) }
                note(.screen)
                return .said(app.map { "I opened \($0), but I can’t see the answer there." } ?? "I can’t see that on this screen.")
            case .change:
                // A wrong way there isn't the end: the model looks at the screen and finds its own.
                if let missing {
                    note(.page)
                    if mind.onDevice { return .said("I couldn’t confirm “\(missing)” on this page.") }
                }
                // With the app open, "Open Clock and start the stopwatch" is only its second half: the model would open Clock again.
                let rest = app.flatMap { AppleCheck.afterOpening($0, in: request) } ?? request
                // Preserve the steps already taken even when a later label disappeared.
                return .said(try await change(rest, texts, taps))
            }
        } catch is Tired { return .said(Self.tired) }
    }

    /// Parse the entire utterance first. Model proposals must agree with the
    /// independent key names before any touch, including a leading Clear.
    private func enterKeys(_ sequence: AppleKeySequence, request: String) async throws -> String {
        guard case .keys(let keys) = sequence, let clauses = AppleKeySequence.clauses(request),
              keys.count == clauses.count else {
            note(.tapRejected)
            return "I couldn’t verify the full sequence. Say each key after “tap”."
        }
        if keys.last == "=", keys.count > 1, !keys.contains(where: { ["+", "−", "×", "÷"].contains($0) }) {
            note(.tapRejected)
            return "I heard digits and equals, but no operator. Please say the operation again."
        }
        note(.parsedKeys)
        var page: [String]
        var initial: String?
        if InkyRoutine.key(request).contains("calculator") {
            let opened = try await act(MusePlan(steps: [.open(names: ["Calculator"])]))
            guard opened.worked else { return "I couldn’t open Calculator." }
            page = opened.texts
            initial = opened.calculatorDisplay
        } else {
            page = try await screen()
            initial = display()
        }
        let required = keys.filter { $0 != "C" && $0 != "AC" }
        guard let ready = try await keypad(page, remaining: required[...]) else { return Self.missingKeypad }
        for (index, clause) in clauses.enumerated() {
            try Task.checkCancellation()
            progress("Checking key \(index + 1) of \(keys.count)")
            note(.tapPlanning)
            let decision = try await patiently { try await mind.next("Calculator key: " + clause, ready, []) }
            guard decision == .act(.tap(labels: [keys[index]])) else {
                note(.keyConflict)
                return "I couldn’t confirm key \(index + 1). I haven’t tapped anything."
            }
        }
        var prefix = initial
        let startsNewNumber = ready.contains("AC") && !ready.contains("C")
        let result = Self.integerResult(keys, initial: initial)
        var last: Outcome?
        for (index, key) in keys.enumerated() {
            progress("Key \(index + 1) of \(keys.count)")
            let fresh = try await screen()
            guard try await keypad(fresh, remaining: [key][...]) != nil else { return Self.missingKeypad }
            if let prefix, display() != prefix {
                let retried = try await observeAgain()
                guard AppleCheck.visibleKeypad(retried, remaining: [key][...]), display() == prefix else {
                    return displayFailure()
                }
            }
            if index == 0, prefix == nil, key != "C" && key != "AC" {
                guard let current = display() else { return displayFailure() }
                prefix = current
            }
            let tap = MusePlan(steps: [.tap(labels: [key])], exactLabels: true, calculatorOnly: true)
            let outcome = try await act(tap)
            if isProtected(outcome) { return Self.protected }
            guard outcome.worked, outcome.settled == true else { return Self.uncertain }
            // A stable screen may still be the old one. Prove each digit
            // while the result strip represents an integer. Once an operator
            // appears the strip is an expression, so verify the final result.
            if key == "AC" || key == "C" {
                prefix = "0"
            } else if key.first?.isNumber == true, let previous = prefix {
                let expected = (previous == "0" || (index == 0 && startsNewNumber) ? "" : previous) + key
                guard expected != previous else { return displayFailure() }
                prefix = expected
            } else {
                prefix = nil
            }
            if let prefix, outcome.calculatorDisplay != prefix {
                let retry = try await observeAgain()
                guard Self.visibleCalculatorKeypad(retry), display() == prefix else { return displayFailure() }
            }
            last = outcome
        }
        if let result {
            var actual = last?.calculatorDisplay
            if actual == nil {
                let latest = try await observeAgain()
                guard Self.visibleCalculatorKeypad(latest) else { return Self.missingKeypad }
                actual = display()
            }
            guard result == actual else { return displayFailure() }
            note(.displayVerified)
            return "Calculator shows \(result)."
        }
        return "I tapped \(keys.joined(separator: " ")). Check the screen."
    }

    /// Independent check for a single integer calculation. Never infer a
    /// fraction, a rounded value or a chained operation from a partial read.
    private static func integerResult(_ keys: [String], initial: String?) -> String? {
        if keys == ["AC"] { return "0" }
        guard keys.last == "=" else { return nil }
        var expression = Array(keys.dropLast())
        if expression.first == "AC" { expression.removeFirst() }
        guard let index = expression.firstIndex(where: { ["+","−","×","÷"].contains($0) }),
              let left = index == 0 ? initial : (initial == "0" || keys.first == "AC" ? expression[..<index].joined() : nil),
              left.count <= 9, let a = Int(left), a >= 0,
              let b = Int(expression[(index + 1)...].joined()), b >= 0 else { return nil }
        switch expression[index] {
        case "+": return String(a + b)
        case "−" where a >= b: return String(a - b)
        case "×": return String(a * b)
        case "÷" where b != 0 && a.isMultiple(of: b): return String(a / b)
        default: return nil
        }
    }

    private func runCheck(_ check: AppleScreenCheck) async throws -> String {
        var page = [String]()
        for (index, step) in check.steps.enumerated() {
            try Task.checkCancellation()
            progress("Step \(index + 1) of \(check.steps.count)")
            if case .tap(let labels) = step {
                let target = labels[0]
                if !page.contains(target) { page = try await observeAgain().map(MuseText.fold) }
                guard page.filter({ $0 == target }).count == 1 else {
                    return "I couldn’t identify a unique button, so I stopped."
                }
                if check.restored(at: index, page: page) { continue }
            }
            // The phone independently checks exact labels immediately before input.
            // A see step only waits for fresh evidence. It can never become a tap.
            let result = try await act(MusePlan(steps: [step], exactLabels: true))
            if isProtected(result) { return Self.protected }
            guard result.worked, result.settled == true else {
                return "I couldn’t confirm step \(index + 1), so I stopped."
            }
            page = result.texts.map(MuseText.fold)
            if case .see(let labels) = step, page.filter({ $0 == labels[0] }).count != 1 {
                return "I couldn’t confirm one exact match on screen."
            }
            if case .tap = step, result.screenChanged != true { return Self.uncertain }
            if case .scroll = step, result.screenChanged != true { return Self.uncertain }
        }
        return Self.done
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
            if mind.onDevice {
                let target = MuseText.fold(label)
                func matches() -> Int { texts.filter { MuseText.fold($0) == target }.count }
                if matches() == 0 { texts = try await screen() }
                guard !target.isEmpty, matches() == 1 else { return (texts, label, taps) }
            }
            let tap = MusePlan(steps: [.tap(labels: [label])], exactLabels: mind.onDevice)
            // The tap itself waits a few seconds for its text: an app that is still opening has not drawn it yet.
            var tapped = try await act(tap)
            if isProtected(tapped) { throw NotApproved() }
            if !tapped.worked {
                texts = tapped.texts.isEmpty ? try await screen() : tapped.texts
                if mind.onDevice { return (texts, label, taps) }
                // Scrolling up brings back a tab bar that iOS has shrunk. Going back leaves a page deeper in the app.
                for move in [MusePlan.Step.scroll(.up), .back, .scroll(.down)] {
                    let moved = try await act(MusePlan(steps: [move]))
                    if isProtected(moved) { throw NotApproved() }
                    texts = moved.texts.isEmpty ? try await screen() : moved.texts
                    guard moved.worked, shows(label, texts) else { continue }
                    tapped = try await act(tap)
                    if isProtected(tapped) { throw NotApproved() }
                    break
                }
            }
            guard tapped.worked else { return (texts, label, taps) }
            texts = tapped.texts.isEmpty ? try await screen() : tapped.texts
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

    /// Each launch or keypress can briefly outpace OCR. Replace incomplete
    /// evidence with one fresh frame, never combine frames or retry input.
    private func keypad(_ page: [String], remaining: ArraySlice<String>) async throws -> [String]? {
        try Task.checkCancellation()
        if AppleCheck.visibleKeypad(page, remaining: remaining) { return page }
        guard mind.onDevice else { return nil }
        // A second match could be a different control. Don't wait it out.
        if !remaining.contains(where: { key in page.filter { $0 == key }.count > 1 }) {
            let fresh = try await observeAgain()
            if AppleCheck.visibleKeypad(fresh, remaining: remaining) { return fresh }
        }
        note(.keypadMissing)
        return nil
    }

    private func observeAgain() async throws -> [String] {
        note(.observationRetry)
        progress("Checking the screen…")
        try await Task.sleep(for: .milliseconds(280))
        let fresh = try await screen()
        try Task.checkCancellation()
        return fresh
    }

    private func displayFailure() -> String {
        note(.displayMismatch)
        return "I couldn’t confirm the Calculator display. I stopped before another tap."
    }

    private func change(_ request: String, _ page: [String], _ taps: [MusePlan.Step], tapLimit: Int? = nil,
                        digits: [String]? = nil, baseline: String? = nil) async throws -> String {
        var texts = page
        var verified = mind.onDevice && digits != nil ? baseline : nil
        let requiresDisplay = mind.onDevice && digits.map { $0.first == "0" || Set($0).count < $0.count } == true
        // The way here counts: its last text may have been the very switch that was asked for.
        var done = taps
        let arrived = done.count
        var failed: [MusePlan.Step] = []
        var stalePlans = 0
        var unchangedNavigation = 0
        var reconsidered = false
        let clauses = mind.onDevice && tapLimit != nil ? AppleCheck.tapParts(request).map(String.init) : []
        var local = !mind.onDevice && mind.preferLocalDigits && digits != nil
        if local { note(.localDigitPlan) }
        for _ in 0..<Self.mostSteps {
            if mind.onDevice, let digits {
                guard let ready = try await keypad(texts, remaining: digits[done.count...]) else { return Self.missingKeypad }
                texts = ready
            }
            let ordinal = done.count - arrived + 1
            progress(tapLimit.map { "Planning step \(ordinal) of \($0)" } ?? "Planning step \(ordinal)")
            // A typing target must match the original request. Only the tap-only path may add guidance.
            let focus = clauses.indices.contains(done.count) ? clauses[done.count] : nil
            var prompt = failed.isEmpty || tapLimit == nil ? request : request + "\nAn earlier attempt failed. Recheck the refreshed screen before continuing."
            if let focus {
                prompt += "\nOnly resolve tap \(ordinal) of \(clauses.count) now: \(focus). Choose its visible label or say impossible."
            }
            var move: AppleMove = .impossible
            // Directly bind literal labels before asking the model to interpret a description.
            if digits == nil, let focus, let literal = AppleCheck.literalMatches(focus, in: texts), !literal.isEmpty {
                guard literal.count == 1 else { return "I couldn’t identify a unique button, so I stopped." }
                move = .act(.tap(labels: literal))
            } else if !local {
                do {
                    if focus != nil { note(.tapPlanning) }
                    move = try await patiently { try await mind.next(prompt, texts, done.map(words)) }
                    if mind.onDevice, move == .finished, !reconsidered, focus != nil || done.isEmpty {
                        // A premature "finished" is a planning error, never permission to replay a gesture.
                        reconsidered = true
                        texts = try await observeAgain()
                        if let digits {
                            guard let ready = try await keypad(texts, remaining: digits[done.count...]) else { return Self.missingKeypad }
                            texts = ready
                        }
                        move = try await patiently { try await mind.next(focus ?? request, texts, []) }
                    }
                }
                catch let error as CloudFailure {
                    try Task.checkCancellation()
                    guard !mind.onDevice, [.unavailable, .response, .model, .limit].contains(error),
                          let digits, failed.isEmpty, digits.indices.contains(done.count),
                          done == digits.prefix(done.count).map({ .tap(labels: [$0]) }) else { throw error }
                    local = true
                    note(.localDigitFallback)
                }
            }
            if local, let digits {
                guard failed.isEmpty, digits.indices.contains(done.count) else {
                    return Self.missingKeypad
                }
                move = .act(.tap(labels: [digits[done.count]]))
            }
            guard case .act(let step) = move else {
                if let tapLimit, done.count < tapLimit {
                    if mind.onDevice { note(.tapRejected) }
                    return "I completed \(done.count) of \(tapLimit) taps. Check the screen."
                }
                if move == .finished, done.count > arrived || arrived > 0 { return "I \(done.map(words).joined(separator: ", ")). Check the screen." }
                return done.count == arrived ? "The page is open, but I’m not sure what to tap." : "I got this far: I \(words(done[done.count - 1])). Check the screen."
            }
            if mind.onDevice {
                // Explicit launches and Home commands are parsed before model planning.
                // A model cannot introduce another app switch during an active task.
                switch step {
                case .open, .home: return Self.clarify
                case .back, .scroll:
                    guard AppleCheck.requestsNavigation(step, in: request),
                          !done.contains(step), !failed.contains(step) else { return Self.clarify }
                default: break
                }
            }
            if tapLimit != nil {
                guard case .tap(let labels) = step, labels.count == 1, texts.contains(labels[0]) else {
                    if mind.onDevice { note(.tapRejected) }
                    return "I couldn’t verify a visible button for that tap."
                }
                if let digits, !digits.indices.contains(done.count) || labels[0] != digits[done.count] {
                    if mind.onDevice { note(.digitMismatch) }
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
                guard try await keypad(latest, remaining: digits[done.count...]) != nil else { return Self.missingKeypad }
                if mind.onDevice {
                    var current = display()
                    if current == nil && (verified != nil || requiresDisplay) {
                        let fresh = try await observeAgain()
                        guard AppleCheck.visibleKeypad(fresh, remaining: digits[done.count...]) else {
                            note(.keypadMissing)
                            return Self.missingKeypad
                        }
                        current = display()
                    }
                    if done.isEmpty, verified == nil { verified = current }
                    if let verified, current != verified { return displayFailure() }
                    if requiresDisplay && verified == nil { return displayFailure() }
                    // Calculator suppresses leading zeros. No later frame could prove this tap landed.
                    if verified == "0", digits[done.count] == "0" { return displayFailure() }
                }
            } else if case .tap(let labels) = step, mind.onDevice || labels.contains(where: texts.contains) {
                guard labels.count == 1 else { return "I couldn’t verify a single target." }
                let target = MuseText.fold(labels[0])
                if mind.onDevice, !texts.contains(labels[0]) || texts.filter({ MuseText.fold($0) == target }).count != 1 {
                    return "I couldn’t identify a unique button, so I stopped."
                }
                let latest = try await screen()
                let count = latest.filter({ MuseText.fold($0) == target }).count
                if mind.onDevice && count > 1 { return "I couldn’t identify a unique button, so I stopped." }
                guard !target.isEmpty, count == 1 else {
                    // Nothing was sent. Replan once against the new screen with progress intact.
                    guard stalePlans == 0, !latest.isEmpty else {
                        return "I couldn’t identify a unique button, so I stopped."
                    }
                    stalePlans += 1
                    progress("Screen changed. Replanning")
                    texts = latest
                    continue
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
            if done.contains(where: { same($0, step) }), !isRepeatable(step), verified == nil {
                return "I \(done.map(words).joined(separator: ", ")). Check the screen."
            }
            let outcome = try await act(MusePlan(steps: [step], exactLabels: mind.onDevice))
            if outcome.worked {
                var snapshot = outcome.texts
                if let digits, let previous = verified {
                    let expected = (previous == "0" ? "" : previous) + digits[done.count]
                    var actual = outcome.calculatorDisplay
                    if actual == nil || actual == previous {
                        snapshot = try await observeAgain()
                        actual = display()
                    }
                    guard actual != previous, actual == expected else { return displayFailure() }
                    verified = expected
                }
                if case .tap(let labels) = step, let label = labels.first,
                   let name = ScreenMerge.name(ofSwitch: label) {
                    // A settled frame alone does not prove that a switch changed.
                    let expected = name + (label.hasSuffix(ScreenMerge.on) ? ScreenMerge.off : ScreenMerge.on)
                    func verified(_ page: [String]) -> Bool {
                        page.filter { ScreenMerge.name(ofSwitch: $0) == name } == [expected]
                    }
                    if !verified(outcome.texts) {
                        progress("Checking the switch")
                        snapshot = try await screen()
                        guard verified(snapshot) else { return Self.uncertain }
                    }
                }
                if isRepeatable(step), outcome.screenChanged == false {
                    unchangedNavigation += 1
                    if unchangedNavigation >= 2 {
                        return "The screen stopped changing. I stopped navigating."
                    }
                } else { unchangedNavigation = 0 }
                if !local && mind.isOpenRouterFree { note(.openRouterFreeStep) }
                done.append(step)
                if done.count == tapLimit {
                    if let verified {
                        note(.displayVerified)
                        return "Calculator shows \(verified)."
                    }
                    if mind.onDevice, digits != nil { return "I sent the taps but couldn’t verify the displayed number." }
                    return "I \(done.map(words).joined(separator: ", ")). Check the screen."
                }
                texts = snapshot.isEmpty && !(mind.onDevice && digits != nil) ? try await screen() : snapshot
            } else {
                if isProtected(outcome) { return Self.protected }
                if mind.onDevice, case .tap = step { return "I couldn’t verify that tap, so I stopped." }
                failed.append(step)
                if failed.count >= Self.mostFailures { return "I couldn’t finish that. Check the screen, then try again." }
                texts = try await screen()
            }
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
        if first.map(MuseText.fold) == second.map(MuseText.fold) { return true }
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
    /// Only a positive command can authorize a destination suggested by the model.
    static func namesApp(_ app: String, in request: String, search: Bool = false) -> Bool {
        let text = InkyRoutine.key(polite(request))
        let name = NSRegularExpression.escapedPattern(for: InkyRoutine.key(app))
        guard !name.isEmpty else { return false }
        let lead = #"^(?:(?:please|can you|could you|would you|hey inky)[, ]+)*"#
        let destination = #"(?:the )?"# + name + #"(?: app)?(?=$|[,;:.]|\s+(?:and|then|tap|press|click|show|set|start|tell|find|search|scroll|open|go)\b)"#
        let command = lead + #"(?:open|launch|go to|take me to|show me|show|in) "# + destination
        if text.range(of: command, options: .regularExpression) != nil { return true }
        guard search else { return false }
        let lookup = lead + #"(?:find|show|recommend|search|look)\b.*\b(?:in |on |from )?(?:the |my |apple )?"# + name + #"(?: app)?(?: for |$)"#
        return text.range(of: lookup, options: .regularExpression) != nil
    }

    /// Counted repeats are handled by scrollPlan. A model proposal needs its
    /// own positive instruction, not a label like “Background” or “Scroll bar”.
    static func requestsNavigation(_ step: MusePlan.Step, in request: String) -> Bool {
        let text = InkyRoutine.key(request)
        guard text.range(of: #"\b(?:don['’]?t|do not|never|not|without|avoid|stop|cancel)\b"#,
                         options: .regularExpression) == nil else { return false }
        let phrase: String
        switch step {
        case .back: phrase = "go back"
        case .scroll(let direction): phrase = "scroll " + direction.rawValue
        default: return false
        }
        return tapParts(text).contains { clause in
            clause.range(of: #"^(?:please |can you |could you |would you )?"# + phrase + #"(?: once)?$"#,
                         options: .regularExpression) != nil
        }
    }

    static func directAction(_ request: String) -> Bool {
        InkyRoutine.key(request).range(of: #"^(?:(?:please|can you|could you|would you) )*(?:tap|press|click|type|enter|select|scroll|swipe|go back|turn|enable|disable|start|stop|set|change|write|send|delete|save)\s+\S"#, options: .regularExpression) != nil
    }

    static func incompleteTap(_ request: String) -> Bool {
        let text = InkyRoutine.key(request)
        if text.range(of: #"\b(?:tap|click|press)(?: the)?$"#, options: .regularExpression) != nil { return true }
        return text.range(of: #"\b(?:tap|press|click)\b"#, options: .regularExpression) != nil
            && text.range(of: #"\b(?:half|square root|double|twice|plus|minus|digit after|digit before|number after|number before)\b"#, options: .regularExpression) != nil
    }

    /// Return the whole utterance, including unsupported tails, so validation
    /// can reject an incomplete sequence before its first action.
    static func currentArithmetic(_ request: String) -> String? {
        let text = InkyRoutine.key(polite(request))
            .replacingOccurrences(of: #"^(?:(?:please|then|and|now)[\s,]+)+"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"\s*[:,.;]\s*(?:and\s+)?(?:then\s*)?[,;:]?\s*(?=(?:tap|press|click)\b)"#,
                                  with: ", ", options: .regularExpression)
            .replacingOccurrences(of: #"\s+(?:and\s+)?then[,;:]\s*"#, with: ", ", options: .regularExpression)
        guard text.range(of: #"^(?:tap|press|click)\s"#, options: .regularExpression) != nil,
              text.range(of: #"\b(?:half of|square root|double|twice|plus|minus|(?:digit|number) (?:that comes )?(?:right )?(?:after|before))\b|\s[+−-]\s"#,
                         options: .regularExpression) != nil else { return nil }
        return text
    }

    /// Compile only complete navigation requests. No tap, typing or implicit app
    /// switches may be introduced by expanding a count.
    static func scrollPlan(_ request: String) -> MusePlan? {
        guard request.localizedCaseInsensitiveContains("scroll") else { return nil }
        let words = polite(request).trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        let parts = tapParts(words)
        var steps: [MusePlan.Step] = []
        var scrolling = false
        for (index, part) in parts.enumerated() {
            if index == 0, let plan = QuickRequest.plan(for: String(part)),
               plan.steps.count == 1, case .open = plan.steps[0] {
                steps += plan.steps
                continue
            }
            let leg = #/(?:please\s+)?(scroll\s+)?(up|down)(?:\s+(once|twice|three times|[1-3] times))?/#
            guard let match = part.lowercased().wholeMatch(of: leg), scrolling || match.1 != nil else { return nil }
            let count: Int
            switch match.3 {
            case "twice", "2 times": count = 2
            case "three times", "3 times": count = 3
            default: count = 1
            }
            guard steps.count + count <= 8 else { return nil }
            let move = MusePlan.Step.scroll(match.2 == "up" ? .up : .down)
            steps.append(contentsOf: repeatElement(move, count: count))
            scrolling = true
        }
        return scrolling && steps.count > 1 ? MusePlan(steps: steps) : nil
    }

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

    static func literalMatches(_ clause: String, in texts: [String]) -> [String]? {
        guard let plan = QuickRequest.plan(for: clause), plan.steps.count == 1,
              case .tap(let labels) = plan.steps[0], let label = labels.first else { return nil }
        return texts.filter { MuseText.fold($0) == MuseText.fold(label) }
    }

    static func tapParts(_ taps: String) -> [Substring] {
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
