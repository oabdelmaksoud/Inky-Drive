import Foundation

/// Session-only counts. Never retain app names, tap targets, typed text or a replayable plan.
public struct WandTaskSummary {
    private var steps = 0, taps = 0, scrolls = 0, checks = 0, launches = 0
    private var result: String?
    private var expires: ContinuousClock.Instant?

    public init() {}

    public mutating func record(_ plan: MusePlan) {
        if expires != nil { self = Self() }
        for step in plan.steps {
            switch step {
            case .open: launches += 1
            case .tap: taps += 1
            case .scroll: scrolls += 1
            case .see: checks += 1
            case .home, .back, .type, .enter: break
            case .wait: continue
            }
            steps += 1
        }
    }

    @MainActor public mutating func finishIfConfirmed(_ outcome: AppleWork.Result) {
        if outcome == .said(AppleWork.done) || outcome == .said(AppleWork.scrollsSent) { finish() }
        else if expires == nil { self = Self() }
    }

    /// Called only after the entire task succeeds. A numeric result requires
    /// the planner's separate confirmation of the final Calculator readout.
    public mutating func finish(verifiedDisplay: String? = nil, now: ContinuousClock.Instant = .now) {
        guard steps > 0 else { return }
        if let value = verifiedDisplay, taps > 0, (1...6).contains(value.utf8.count),
           value.utf8.allSatisfy({ (48...57).contains($0) }) {
            result = value
        }
        expires = now + .seconds(60)
    }

    public mutating func reply(to words: String, now: ContinuousClock.Instant = .now) -> String? {
        if let expires, now >= expires { self = Self() }
        let query = InkyRoutine.key(words)
        switch query {
        case "what was the result", "what was the last number", "what was the final number":
            guard let result else { return "I don’t have a recent verified number." }
            return "Calculator showed \(result)."
        case "what did you just do", "what did you do", "how many steps", "how many steps did you take":
            guard expires != nil else { return "I don’t have a recent completed task." }
            let total = "I completed \(steps) step\(steps == 1 ? "" : "s")."
            if query.hasPrefix("how many") { return total }
            if let result { return "I made \(taps) tap\(taps == 1 ? "" : "s") in Calculator and verified \(result)." }
            let counts = [(launches, "app launch", "app launches"), (taps, "tap", "taps"),
                          (scrolls, "scroll", "scrolls"), (checks, "screen check", "screen checks")]
            let details = counts.filter { $0.0 > 0 }.map { "\($0.0) \($0.0 == 1 ? $0.1 : $0.2)" }
            return details.isEmpty ? total : total + " " + details.joined(separator: ", ") + "."
        default: return nil
        }
    }
}
