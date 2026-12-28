// Follows the Muse Gadget SDK (linux/src/musegadget/: link_client.py and muse_turn.py, commit 1c26f96),
// Copyright (c) Meta Platforms, Inc. and affiliates, and MuseDive for iPhone (Sources/Core/MuseVoice.swift, commit
// 9f3711b), Copyright 2026 notef. Both under the Apache License, Version 2.0. See NOTICE.

import Foundation

/// What the app does with a conversation in messages. All of it runs on the main actor.
public struct MuseMessageHandlers {
    public let said: @MainActor (String) -> Void
    /// Muse took it for something that wasn't meant for it.
    public let ignored: @MainActor () -> Void
    /// Something the owner said didn't get through. The conversation goes on.
    public let failed: @MainActor (String) -> Void
    /// The connection went. It can be opened again on the next one.
    public let lost: @MainActor () -> Void

    public init(said: @escaping @MainActor (String) -> Void, ignored: @escaping @MainActor () -> Void, failed: @escaping @MainActor (String) -> Void,
                lost: @escaping @MainActor () -> Void) {
        self.said = said
        self.ignored = ignored
        self.failed = failed
        self.lost = lost
    }
}

/// One line of the chat's events.
struct MuseChatRow: Equatable {
    var event = "", chat = "", id = "", parent = "", piece = ""
    /// The whole text, when the row gives it.
    var text: String?
    var isReady = true

    init?(_ line: Data) {
        guard let root = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any], root["type"] as? String == "event",
              let fields = root["payload"] as? [String: Any], fields["role"] as? String != "user" else { return nil }
        func text(_ keys: String...) -> String { keys.lazy.compactMap { fields[$0] as? String }.first { !$0.isEmpty } ?? "" }
        event = root["event"] as? String ?? text("event")
        chat = text("session_id").isEmpty ? root["session_id"] as? String ?? "" : text("session_id")
        id = Self.bare(text("message_id").isEmpty ? root["message_id"] as? String ?? text("id") : text("message_id"))
        parent = Self.bare(text("reply_to_message_id", "parent_message_id"))
        piece = fields["text"] as? String ?? ""
        isReady = fields["display_text_ready"] as? Bool ?? true
        self.text = fields["display_text"] as? String ?? Self.transcript(fields["transcript"], id)
            ?? (fields["content"] as? String).flatMap { $0.isEmpty ? nil : $0 }
    }

    /// Muse names one message in two ways.
    static func bare(_ id: String) -> String {
        let prefix = "assistant-msg-"
        return id.hasPrefix(prefix) ? String(id.dropFirst(prefix.count)) : id
    }

    /// Only the message's own row, and nothing that Muse marks as an aside.
    private static func transcript(_ value: Any?, _ id: String) -> String? {
        if let text = value as? String { return text }
        let rows = (value as? [String: Any])?["messages"] as? [[String: Any]] ?? []
        guard let own = rows.last(where: { $0["role"] as? String == "assistant" && bare($0["id"] as? String ?? "") == id }),
              let parts = own["content"] as? [[String: Any]] else { return nil }
        return parts.filter { $0["type"] as? String == "text" && ($0["recipient"] as? String)?.lowercased() != "commentary" }
            .compactMap { $0["text"] as? String }.filter { !$0.isEmpty }.joined(separator: "\n")
    }
}

/// Which of the chat's messages answer something said in this session. It outlives a lost connection.
@MainActor
final class MuseChatLog {
    static let longestReply = 64 * 1024, mostHeld = 64, mostForeign = 2048

    let chat: String
    /// Whether Muse was told where the messages come from.
    var isIntroduced = false
    private var own: Set<String> = []
    private var foreign: Set<String> = []
    private var delivered: Set<String> = []
    private var pieces: [String: String] = [:]
    private var parents: [String: String] = [:]
    private var held: [MuseChatRow] = []
    private(set) var unanswered = 0

    init(chat: String) { self.chat = chat }

    /// A message leaves. Until Muse names it, an answer can't be told from an old one.
    func expect() { unanswered += 1 }

    func gaveUp() -> [String] { settle([]) }

    /// The answers that came before the acknowledgement.
    func acknowledged(_ ids: [String]) -> [String] { settle(ids) }

    private func settle(_ ids: [String]) -> [String] {
        unanswered = max(0, unanswered - 1)
        own.formUnion(ids.filter { !$0.isEmpty })
        let waiting = held
        held = []
        return waiting.compactMap(accept)
    }

    /// The text, when the row completes an answer that hasn't been handed out yet.
    func accept(_ row: MuseChatRow) -> String? {
        guard row.event.hasPrefix("delta.") || row.event == "message.assistant", !row.id.isEmpty,
              row.chat.isEmpty || row.chat == chat, !foreign.contains(row.id), !delivered.contains(row.id) else { return nil }
        let parent = row.parent.isEmpty || row.parent == row.id ? parents[row.id] ?? "" : row.parent
        if !own.contains(parent) {
            if unanswered > 0 {
                held = (held + [row]).suffix(Self.mostHeld)
                return nil
            }
            // Muse leaves the parent out on some answers. Before anything was said, they can only be old.
            guard parent.isEmpty, !own.isEmpty else {
                if foreign.count >= Self.mostForeign { foreign = [] }
                foreign.insert(row.id)
                return nil
            }
        }
        parents[row.id] = parent
        switch row.event {
        case "delta.text_append":
            pieces[row.id] = String((pieces[row.id] ?? "").appending(row.piece).prefix(Self.longestReply))
            return nil
        case "delta.message_done": break
        case "message.assistant" where row.isReady: break
        default: return nil
        }
        let text = (row.text ?? pieces[row.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        delivered.insert(row.id)
        // An answer to an answer belongs to the owner's request too.
        own.insert(row.id)
        pieces[row.id] = nil
        return String(text.prefix(Self.longestReply))
    }
}

/// Talks to Muse in messages: spoken notes go up, written answers come back. There is no call to keep open.
@MainActor
final class MuseConversation {
    static let longestNote = 2 * 1024 * 1024
    static let mostWaiting = 5
    static let unconfirmed = "Muse hasn’t confirmed what you said. Check whether it was done before you say it again."
    typealias Sent = (id: Int64, done: Task<Void, Error>)
    static let introduction = "This is a spoken request from the iPhone that is connected as \(MuseCatalog.displayName). "
        + "For phone tasks, use that device's commands. " + MuseCatalog.actFirst + " " + MuseCatalog.replyGuidance + " "
        + "Group routine steps in a phone.run plan up to max_plan_steps. Every action already returns the new screen's texts, so read the screen again only when a result is uncertain. "
        + PlaybackGuidance.instructions + " "
        + MuseCatalog.messaging + " "
        + MuseCatalog.extreme + " "
        + "Answer briefly, in text. "
        + "The microphone stays open, so you also hear things that are not for you: people talking to each other, TV, music, noise, half a sentence. "
        + "Act only on a request that is clearly meant for you. For anything else use no commands and answer with exactly [skip] and nothing more. "
        + "The owner doesn't see that. This holds for every recording in this chat."

    private enum Subscription: Equatable { case closed, opening, open, absent }

    private let node: String
    private let log: MuseChatLog
    private let handlers: MuseMessageHandlers
    private let request: @MainActor (_ path: String, _ body: Data, _ accept: String) -> Sent?
    private let cancel: @MainActor (Int64) -> Void
    private let patience: Duration, pause: Duration
    private var subscription = Subscription.closed
    private var stream: Int64?
    private var lines = MuseLineDecoder()
    private var failures = 0
    /// Said while the answers can't be received yet. Old requests are dropped: they must not run later as a surprise.
    private var waiting: [(wav: Data, since: ContinuousClock.Instant)] = []
    private var notes: [Int64: Data] = [:]
    private var timers: [Int64: Task<Void, Never>] = [:]
    private var retry: Task<Void, Never>?
    private var isOver = false

    init(node: String, log: MuseChatLog, handlers: MuseMessageHandlers, patience: Duration = .seconds(20),
         pause: Duration = .seconds(2), request: @escaping @MainActor (String, Data, String) -> Sent?,
         cancel: @escaping @MainActor (Int64) -> Void) {
        self.node = node
        self.log = log
        self.handlers = handlers
        self.patience = patience
        self.pause = pause
        self.request = request
        self.cancel = cancel
    }

    func begin() { subscribe() }

    func say(_ wav: Data) {
        guard !isOver else { return }
        guard wav.count <= Self.longestNote else { handlers.failed("That was too long for Muse. Say it in shorter parts."); return }
        guard waiting.count < Self.mostWaiting else { handlers.failed("Muse can’t be reached right now. Say it again in a moment."); return }
        waiting.append((wav, .now))
        flush()
    }

    /// Drops what hasn't left yet. True when there was something.
    func dropUnsent() -> Bool {
        defer { waiting = [] }
        return !waiting.isEmpty
    }

    /// `lost` when the connection went, and not the owner's wish.
    func stop(lost: Bool = false) {
        guard !isOver else { return }
        let unconfirmed = notes.keys.count, unsent = dropUnsent()
        notes = [:]
        for _ in 0..<unconfirmed { log.gaveUp().forEach(deliver) }
        if lost, unconfirmed > 0 { handlers.failed(Self.unconfirmed) }
        else if lost, unsent { handlers.failed("The connection dropped before that was sent. Say it again.") }
        isOver = true
        retry?.cancel()
        timers.values.forEach { $0.cancel() }
        if let stream { cancel(stream) }
    }

    /// Whether the piece was part of this conversation.
    func receive(_ id: Int64, _ payload: MuseServiceFrame.Payload?) -> Bool {
        if id == stream { events(payload); return true }
        guard notes[id] != nil else { return false }
        acknowledge(id, payload)
        return true
    }

    // MARK: - Answers

    static func isSkip(_ text: String) -> Bool {
        text.lowercased().filter(\.isLetter) == "skip"
    }

    private func deliver(_ text: String) {
        if Self.isSkip(text) { handlers.ignored() } else { handlers.said(text) }
    }

    private func subscribe() {
        guard !isOver, subscription != .opening, subscription != .open else { return }
        lines = MuseLineDecoder()
        subscription = .opening
        guard let body = try? JSONSerialization.data(withJSONObject: ["session_id": log.chat]),
              let sent = request("/chat/subscribe", body, "application/x-ndjson") else { unsubscribed(); return }
        let id = sent.id
        stream = id
        watch(sent) { [weak self] in
            guard let self, stream == id, subscription == .opening else { return }
            cancel(id)
            unsubscribed()
        }
    }

    private func events(_ payload: MuseServiceFrame.Payload?) {
        switch payload {
        case .response(let response):
            forget(stream)
            if response.status == 404 {
                // The first message makes the chat.
                stream = nil
                subscription = .absent
                flush()
                return
            }
            guard (200..<300).contains(response.status) else { unsubscribed(); return }
            subscription = .open
            read(response.body)
            if response.endBody { unsubscribed() } else { flush() }
        case .bodyChunk(let chunk):
            read(chunk.data)
            if chunk.endBody { unsubscribed() }
        case .reset: unsubscribed()
        case .request, nil: break
        }
    }

    private func read(_ data: Data) {
        guard let new = try? lines.feed(data) else { unsubscribed(); return }
        if !new.isEmpty { failures = 0 }
        new.compactMap(MuseChatRow.init).compactMap(log.accept).forEach(deliver)
    }

    private func unsubscribed() {
        guard !isOver else { return }
        forget(stream)
        stream = nil
        subscription = .closed
        failures += 1
        dropOld()
        if failures == 5 { handlers.failed("Muse’s answers aren’t coming through. Inky keeps trying.") }
        retry?.cancel()
        retry = Task { [weak self, pause] in
            try? await Task.sleep(for: pause)
            if !Task.isCancelled { self?.subscribe() }
        }
    }

    // MARK: - Requests

    private func flush() {
        guard subscription == .open || subscription == .absent else { return }
        dropOld()
        let ready = waiting
        waiting = []
        ready.forEach { post($0.wav) }
    }

    private func dropOld() {
        let fresh = waiting.filter { $0.since.duration(to: .now) < patience }
        guard fresh.count < waiting.count else { return }
        waiting = fresh
        handlers.failed("What you said didn’t reach Muse. Say it again.")
    }

    private func post(_ wav: Data) {
        var items: [[String: Any]] = [["type": "file", "mime_type": "audio/wav", "filename": "voice_note.wav",
                                       "data_base64": wav.base64EncodedString()]]
        let message = log.isIntroduced ? "" : Self.introduction
        if !message.isEmpty { items.insert(["type": "text", "text": message], at: 0) }
        let body: [String: Any] = ["message": message, "device_id": node, "session_id": log.chat, "output_modality": "text",
                                   "device": "mcu-wearable", "items": items]
        guard let data = try? JSONSerialization.data(withJSONObject: body),
              let sent = request("/chat/stream", data, "application/json") else {
            handlers.failed("What you said didn’t reach Muse. Say it again.")
            return
        }
        log.expect()
        let id = sent.id
        notes[id] = Data()
        // The owner hears of it soon, but a late confirmation still counts.
        watch(sent) { [weak self] in
            guard let self, notes[id] != nil else { return }
            handlers.failed(Self.unconfirmed)
            watch(sent, times: 3) { [weak self] in
                guard let self, notes.removeValue(forKey: id) != nil else { return }
                forget(id)
                log.gaveUp().forEach(deliver)
            }
        }
    }

    private func acknowledge(_ id: Int64, _ payload: MuseServiceFrame.Payload?) {
        let isLast: Bool
        switch payload {
        case .response(let response):
            guard (200..<300).contains(response.status) else { give(up: id); return }
            notes[id]?.append(response.body)
            isLast = response.endBody
        case .bodyChunk(let chunk):
            notes[id]?.append(chunk.data)
            isLast = chunk.endBody
        case .reset: give(up: id); return
        case .request, nil: return
        }
        let root = notes[id].flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]
        let fields = root?["result"] as? [String: Any] ?? root
        let ids = ["message_id", "reply_to_message_id"].compactMap { fields?[$0] as? String }.filter { !$0.isEmpty }
        guard !ids.isEmpty else {
            if isLast { give(up: id) }
            return
        }
        notes[id] = nil
        forget(id)
        log.isIntroduced = true
        log.acknowledged(ids).forEach(deliver)
        if subscription == .absent { subscribe() }
    }

    private func give(up id: Int64) {
        guard notes.removeValue(forKey: id) != nil else { return }
        forget(id)
        log.gaveUp().forEach(deliver)
        handlers.failed("Muse didn’t take what you said. Say it again.")
    }

    // MARK: - Time

    /// The time counts from when everything has left: a long note takes a while on a slow connection.
    private func watch(_ sent: Sent, times: Int = 1, _ late: @escaping @MainActor () -> Void) {
        timers[sent.id] = Task { [patience] in
            try? await sent.done.value
            try? await Task.sleep(for: patience * times)
            if !Task.isCancelled { late() }
        }
    }

    private func forget(_ id: Int64?) {
        guard let id else { return }
        timers.removeValue(forKey: id)?.cancel()
    }
}
