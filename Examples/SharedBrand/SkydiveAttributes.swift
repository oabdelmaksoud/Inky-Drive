import ActivityKit
import Foundation

struct SkydiveAttributes: ActivityAttributes {
    static let replyURL = URL(string:"skymuse://read-reply")!

    // Optional so an activity created before provider artwork still decodes.
    var provider: Provider?

    enum Provider: String, Codable, Hashable {
        case chatGPT, muse, iphone, claude, gemini, openAI, openRouter
    }

    // Screen labels and model-generated instructions must stay inside Inky.
    enum Progress: Codable, Hashable {
        case working, checking, scrolling, step(Int, Int)

        init(_ text: String) {
            switch text {
            case "Scrolling…": self = .scrolling
            case "Checking the screen…": self = .checking
            default:
                let parts = text.split(separator: " ")
                if parts.count == 4, parts[0] == "Step", parts[2] == "of",
                   let index = Int(parts[1]), let total = Int(parts[3]),
                   index > 0, index <= total, total <= 999 {
                    self = .step(index, total)
                } else {
                    self = .working
                }
            }
        }

        var title: String {
            switch self {
            case .working: "Working"
            case .checking: "Checking screen"
            case .scrolling: "Scrolling"
            case .step(let index, let total): "Step \(index) of \(total)"
            }
        }
    }

    struct ContentState: Codable, Hashable {
        var phase: Phase = .ready
        var issue: ControlIssue?
        var progress: Progress?
        var hasUnreadUpdate = false
        var title: String { issue?.title ?? progress?.title ?? phase.title }
        var sharingActive: Bool { phase.sharingActive }
        var feedbackNote: SessionNote? {
            if case .feedback(let note) = phase { return note }
            return nil
        }
    }

    enum Phase: Codable, Hashable {
        case ready, sharing, paused, voiceOff, feedback(SessionNote)

        var title: String {
            switch self {
            case .ready: "Connecting"
            case .sharing: "Listening"
            case .paused: "Sharing paused"
            case .voiceOff: "Microphone off"
            case .feedback(let note):
                switch note.kind {
                case .reply: "Reply"
                case .done: "Done"
                case .progress: "Working"
                case .help: "Needs help"
                }
            }
        }

        var sharingActive: Bool {
            switch self {
            case .sharing, .feedback: true
            default: false
            }
        }
    }
}
