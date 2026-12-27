import Foundation

/// Recognize local commands before the general planner can reinterpret them.
public enum WandShortcut: Equatable, Sendable {
    case repeatAnswer, recall(String), run(String), resume, clarify

    public static func parse(_ words: String, savedNames: [String] = []) -> WandShortcut? {
        let request = InkyRoutine.key(words)
            .replacingOccurrences(of: #"^(?:please[, ]+)?(?:(?:could|would|can) you[, ]+)?(?:please[, ]+)?"#,
                                  with: "", options: .regularExpression)
        let full = request
        let stripped = request.replacingOccurrences(of: #"[, ]+please$"#, with: "", options: .regularExpression)
        return parseCommand(stripped, full: full, savedNames: savedNames)
    }

    private static func parseCommand(_ request: String, full: String, savedNames: [String]) -> WandShortcut? {

        switch request {
        case "repeat the answer", "repeat your answer", "repeat your last answer", "repeat the last answer",
             "repeat your response", "repeat your last response", "repeat that", "repeat what you said",
             "say that again", "say it again", "what did you say", "what did you just say":
            return .repeatAnswer
        case "resume routine", "resume the routine": return .resume
        default: break
        }

        // Only strip punctuation around a name. Never extract a name from part
        // of a compound command or guess which of two names the owner meant.
        let routine = #"^run (?:the )?routine\b(?: (?:named|called)\b)?"#
        let recall = #"^recall my\b"#
        let isRun = request.range(of: routine, options: .regularExpression) != nil
        guard let prefix = request.range(of: isRun ? routine : recall, options: .regularExpression) else {
            if request.range(of: #"\b(?:run|resume) (?:the )?routine\b"#, options: .regularExpression) != nil {
                return .clarify
            }
            return nil
        }
        let remainder = String(request[prefix.upperBound...])
        guard let separator = remainder.range(of: #"^[,: ]+"#, options: .regularExpression) else { return .clarify }
        let name = InkyRoutine.key(String(remainder[separator.upperBound...])
            .trimmingCharacters(in: CharacterSet(charactersIn: "\"'“”‘’ ")))
        guard (1...40).contains(name.count),
              name.range(of: #"\b(?:and|or|then|before|after|instead|unless|except|if|please)\b"#,
                         options: .regularExpression) == nil,
              !isRun || name.allSatisfy({ $0.isLetter || $0.isNumber || $0 == " " }) else { return .clarify }
        // Some older libraries have names like “Named Travel” or “Travel Please”.
        // Such a phrase must never silently start a different routine.
        let saved = Set(savedNames.map(InkyRoutine.key))
        var possible = Set([name])
        let literalPrefix = isRun ? #"^run (?:the )?routine[, :]+"# : #"^recall my[, :]+"#
        for variant in [full, request] {
            let literal = variant.replacingOccurrences(of: literalPrefix, with: "", options: .regularExpression)
            possible.insert(literal)
            if isRun {
                possible.insert(literal.replacingOccurrences(of: #"^(named|called)[, :]+"#, with: "", options: .regularExpression))
            }
        }
        let matches = saved.intersection(possible)
        guard matches.count <= 1 else { return .clarify }
        let resolved = matches.first ?? name
        return isRun ? .run(resolved) : .recall(resolved)
    }
}
