import Foundation

/// A local routine stores named controls, never coordinates, recordings or typed input.
public struct InkyRoutine: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public let name: String
    public let lines: [String]

    public static func key(_ text: String) -> String {
        text.lowercased().split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
            .trimmingCharacters(in: CharacterSet(charactersIn: ".!?"))
    }

    public init?(id: UUID = UUID(), name: String, script: String) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let lines = script.split(whereSeparator: { $0.isNewline }).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard (1...40).contains(name.count), name.allSatisfy({ $0.isLetter || $0.isNumber || $0 == " " }),
              !Self.key(name).isEmpty, (2...16).contains(lines.count),
              lines.allSatisfy({ Self.step($0) != nil }),
              case .open = Self.step(lines[0]), case .see = Self.step(lines.last!) else { return nil }
        self.id = id
        self.name = name
        self.lines = lines
    }

    static func step(_ line: String) -> MusePlan.Step? {
        switch line.lowercased() {
        case "scroll up": return .scroll(.up)
        case "scroll down": return .scroll(.down)
        case "back": return .back
        default: break
        }
        let parts = line.split(separator: " ", maxSplits: 1)
        guard parts.count == 2 else { return nil }
        let label = parts[1].trimmingCharacters(in: .whitespaces)
        guard (1...80).contains(label.count) else { return nil }
        switch parts[0].lowercased() {
        case "open": return .open(names: [label])
        case "tap": return .tap(labels: [label])
        case "see": return .see(labels: [label])
        default: return nil
        }
    }

    public static func demonstration(_ plan: MusePlan) -> [String]? {
        var result = [String]()
        for step in plan.steps {
            switch step {
            case .open(let names) where names.count == 1: result.append("Open " + names[0])
            case .tap(let labels) where labels.count == 1: result.append("Tap " + labels[0])
            case .see(let labels) where labels.count == 1: result.append("See " + labels[0])
            case .scroll(let direction): result.append("Scroll " + direction.rawValue)
            case .back: result.append("Back")
            default: return nil
            }
        }
        guard result.allSatisfy({ $0.rangeOfCharacter(from: .newlines) == nil }) else { return nil }
        return result
    }

    public static func exact(_ label: String, in texts: [MuseText]) -> [MuseText] {
        let wanted = MuseText.fold(label)
        guard !wanted.isEmpty else { return [] }
        return texts.filter { MuseText.fold($0.text) == wanted }
    }

    /// A lost acknowledgement never causes an action to be sent again.
    /// Only read-only checks can be attempted a second time.
    @MainActor public func run(
        fromCheck: Int? = nil,
        checkpoint: (Int?) -> Void = { _ in },
        progress: (String) -> Void,
        perform: (MusePlan) async throws -> MuseReply
    ) async throws -> String {
        guard InkyRoutine(name: name, script: lines.joined(separator: "\n"))?.lines == lines else {
            return "Check this routine in Inky before running it."
        }
        if let fromCheck {
            guard lines.indices.contains(fromCheck), case .see = Self.step(lines[fromCheck]) else {
                return "No safe screen check to resume."
            }
        }
        for (index, line) in lines.enumerated().dropFirst(fromCheck ?? 0) {
            try Task.checkCancellation()
            guard let step = Self.step(line) else { throw CancellationError() }
            let checking: Bool
            if case .see = step { checking = true } else { checking = false }
            // Invalidate the previous checkpoint before any new input can be sent.
            checkpoint(checking ? index : nil)
            let label = "Step \(index + 1) of \(lines.count)"
            for attempt in 0...(checking ? 1 : 0) {
                progress(attempt == 0 ? label : "Checking again")
                let reply = try await perform(MusePlan(steps: [step], exactLabels: true))
                try Task.checkCancellation()
                let payload = reply.body["payload"] as? [String: Any]
                if reply.succeeded, payload?["settled"] as? Bool == true,
                   checking ? payload?["outcome"] as? String == "verified" : payload?["screen_changed"] as? Bool == true {
                    break
                }
                if checking && attempt == 0 && payload?["input_sent"] as? Bool != true {
                    try await Task.sleep(for: .milliseconds(350))
                    continue
                }
                if checking {
                    checkpoint(index)
                    return "I couldn’t confirm step \(index + 1). Say “Resume routine” to check again."
                }
                return "Stopped at step \(index + 1) of \(lines.count). Check the screen before continuing."
            }
        }
        checkpoint(nil)
        return "Finished. I found \(lines.last!.dropFirst(4)) on screen."
    }
}
