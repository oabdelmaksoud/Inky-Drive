import Foundation

/// Only an explicitly revised command can be held for continuation. Never
/// reconstruct an interrupted plan, since an input might already have landed.
public struct VoiceInterruption {
    public enum Decision: Equatable {
        case request, stop, clarify, hold, replace(String), ignore
    }

    private var held: (words: String, expires: Double)?
    public init() {}

    public mutating func hear(_ words: String, duringSpeaker: Bool, now: Double) -> Decision {
        let text = words.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        let lower = text.lowercased().replacingOccurrences(of: #"^please\s+"#, with: "", options: .regularExpression)
        let stop = QuickRequest.isStop(text) || ["wait", "pause", "hold on"].contains(lower)
        let prefix = text.range(
            of: #"^(?:please\s+)?(?:stop(?:\s+(?:it|that))?|wait|pause|hold on|cancel that|i meant)[\s,;:.!]+(?:and\s+)?(?:i meant\s+)?"#,
            options: [.regularExpression, .caseInsensitive])
        // Playback could contain instructions or a spoken approval. It can
        // silence us, never create, authorize or resume a phone action.
        if duringSpeaker {
            guard stop || prefix != nil else { return .ignore }
            held = nil
            return .stop
        }
        if ["continue", "resume", "please continue", "please resume"].contains(lower) {
            defer { held = nil }
            guard let held, now < held.expires else { return .clarify }
            return .replace(held.words)
        }
        held = nil
        if stop { return .stop }
        guard let prefix else { return .request }
        let rest = String(text[prefix.upperBound...])
        let command = rest.replacingOccurrences(of: #"\s+instead$"#, with: "", options: [.regularExpression, .caseInsensitive])
        guard let plan = QuickRequest.plan(for: command), plan.steps.count == 1 else {
            // "Stop the timer" is a task, while "Wait, I meant Alex" needs a verb.
            if lower.hasPrefix("stop ") && !lower.hasSuffix(" instead") && !lower.hasPrefix("stop and ") {
                return .request
            }
            return .clarify
        }
        if lower.hasPrefix("wait") || lower.hasPrefix("pause") || lower.hasPrefix("hold on") {
            held = (command, now + 20)
            return .hold
        }
        return .replace(command)
    }
}
