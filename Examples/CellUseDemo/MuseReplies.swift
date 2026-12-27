import SwiftUI
import UIKit
import UserNotifications

/// How the owner talks with Muse in this app: in a voice call, or in messages, as with ChatGPT.
enum MuseStyle: String, CaseIterable, Identifiable {
    case call, quiet

    static let key = "skymuse.museStyle"
    static var current: MuseStyle {
        UserDefaults.standard.string(forKey: key).flatMap(MuseStyle.init) ?? .call
    }

    var id: String { rawValue }
    var name: String { self == .call ? "Call" : "Quiet" }
    var explanation: String { self == .call ? "A voice call. Muse talks back." : "No call. Muse works silently and answers in text." }
}

/// An assistant's answers in text: saved locally, with a notification fallback when the Island is unavailable.
@MainActor
final class AssistantReplies {
    static let cloud = AssistantReplies(name: "Cloud", folder: "CloudReplies")
    static let muse = AssistantReplies(name: "Muse", folder: "MuseReplies")
    static let apple = AssistantReplies(name: Assistant.apple.name, folder: "AppleReplies")

    let inbox: ReplyInbox
    private let name: String
    private let replyID = "skymuse.reply", statusID = "skymuse.status"
    /// Changes when a session stops, so that a notification still on its way is taken back.
    private var generation = 0

    private init(name: String, folder: String) {
        self.name = name
        inbox = ReplyInbox(folder: folder)
    }

    func requestNotifications() async {
        _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
    }

    func receive(_ text: String, activity: SessionActivity?) -> Bool {
        guard let note = SessionNote(.reply, text) else { return false }
        inbox.receive(SavedReply(id: UUID(), date: Date(), note: note))
        // A paused session keeps the answer in history without displaying an alert.
        guard let activity else { return false }
        if activity.requestReply(note.preview) { return true }
        notify(note.preview.text, id: replyID)
        return false
    }

    /// Kept apart from the answers: it must not replace the last one.
    func notifyStatus(_ text: String) { notify(text, id: statusID) }

    private func notify(_ text: String, id: String) {
        guard SessionNotifications.preferred, UIApplication.shared.applicationState == .background else { return }
        let content = UNMutableNotificationContent()
        content.title = name
        content.body = text
        content.sound = .default
        // One at a time: a newer answer replaces the last. Without permission the list still has it.
        let request = UNNotificationRequest(identifier: id, content: content, trigger: nil)
        let current = generation
        Task {
            guard generation == current else { return }
            try? await UNUserNotificationCenter.current().add(request)
            if generation != current { remove() }
        }
    }

    func clearNotifications() {
        generation += 1
        remove()
    }

    private func remove() {
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [replyID, statusID])
        center.removeDeliveredNotifications(withIdentifiers: [replyID, statusID])
    }
}
