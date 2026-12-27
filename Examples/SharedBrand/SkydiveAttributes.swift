import ActivityKit
import Foundation

struct SkydiveAttributes: ActivityAttributes {
    static let replyURL = URL(string:"skymuse://read-reply")!

    // Optional so an activity created before provider artwork still decodes.
    var provider: Provider?

    enum Provider: String, Codable, Hashable {
        case chatGPT, muse, iphone, claude, gemini, openAI, openRouter
    }

    struct ContentState: Codable, Hashable {
        var phase: Phase = .ready
        var issue: ControlIssue?
        var hasUnreadUpdate = false
        var title: String { issue?.title ?? phase.title }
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
