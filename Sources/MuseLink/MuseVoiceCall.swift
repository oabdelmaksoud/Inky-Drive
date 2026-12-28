import Foundation

public enum MuseVoiceEnd: Equatable, Sendable {
    /// The caller or Muse ended the call.
    case finished
    /// The connection went. It can be called again on the next one.
    case lost
    case refused(String)
}

/// What the app does with a call. All of it runs on the main actor.
public struct MuseVoiceHandlers {
    let ready: @MainActor () -> Void
    let beginsSound: @MainActor () -> Void
    let sound: @MainActor (Data) -> Void
    /// What Muse said, in text, once it has said it.
    let said: @MainActor (String) -> Void
    let interrupted: @MainActor () -> Void
    let ended: @MainActor (MuseVoiceEnd) -> Void

    public init(ready: @escaping @MainActor () -> Void,
                beginsSound: @escaping @MainActor () -> Void = {},
                sound: @escaping @MainActor (Data) -> Void,
                said: @escaping @MainActor (String) -> Void = { _ in },
                interrupted: @escaping @MainActor () -> Void, ended: @escaping @MainActor (MuseVoiceEnd) -> Void) {
        self.ready = ready
        self.beginsSound = beginsSound
        self.sound = sound
        self.said = said
        self.interrupted = interrupted
        self.ended = ended
    }
}

/// One live call. It never throws: a fault ends the call and leaves phone control alone.
@MainActor
final class MuseVoiceCall {
    static let readyLimit = 35.0
    /// Half a second. Older sound is dropped rather than sent late.
    static let longestBacklog = 12
    static let longestReply = 64 * 1024

    let id = UUID().uuidString.lowercased()
    let started: Date
    private(set) var thread: String?
    private(set) var isReady = false
    private(set) var isOver = false

    private let node: String
    private let send: @MainActor (Data) -> Task<Void, Error>?
    private let now: @MainActor () -> Date
    private let handlers: MuseVoiceHandlers
    private var lines = MuseLineDecoder()
    private var microphone = Data()
    private var backlog = 0
    private var held = false
    private var words = ""
    /// The pieces were delivered when the reply ended. Its whole text may still follow, and is the same answer.
    private var deliveredPieces = false
    private var seenReplies: Set<String> = []
    private var audibleReplies: Set<String> = []
    private var interruptedReplies: Set<String> = []
    private var nextSoundStartsReply = true
    private var watchdog: Task<Void, Never>?

    init(node: String, now: @escaping @MainActor () -> Date = { Date() }, handlers: MuseVoiceHandlers,
         send: @escaping @MainActor (Data) -> Task<Void, Error>?) {
        self.node = node
        self.now = now
        self.handlers = handlers
        self.send = send
        started = now()
    }

    func begin() {
        _ = send(MuseVoiceWire.start(call: id, node: node))
        // After connection the shared listening preference owns inactivity.
        watchdog = Task { [weak self] in
            while !Task.isCancelled, self != nil {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                self?.checkStartupTimeout()
            }
        }
    }

    func checkStartupTimeout() {
        guard !isOver, !isReady, now().timeIntervalSince(started) >= Self.readyLimit else { return }
        finish(.refused("Muse didn’t answer the voice call."))
    }

    func receive(_ payload: MuseServiceFrame.Payload?) {
        guard !isOver else { return }
        switch payload {
        case .reset: finish(isReady ? .finished : .refused("Muse didn’t accept the voice call."))
        case .response(let response):
            guard (200..<300).contains(response.status) else {
                finish(.refused("Muse didn’t accept the voice call (\(response.status))."))
                return
            }
            read(response.body, last: response.endBody)
        case .bodyChunk(let chunk): read(chunk.data, last: chunk.endBody)
        case .request, nil: break
        }
    }

    private func read(_ data: Data, last: Bool) {
        do {
            for line in try lines.feed(data) {
                handle(try MuseVoiceWire.event(line, call: id))
                guard !isOver else { return }
            }
        } catch {
            finish(.refused("The voice call stopped because Muse sent something unexpected."))
            return
        }
        if last { finish(isReady ? .finished : .refused("Muse didn’t accept the voice call.")) }
    }

    private func handle(_ event: MuseVoiceWire.Event) {
        switch event {
        case .ready(let thread):
            self.thread = thread
            guard !isReady else { return }
            isReady = true
            watchdog?.cancel()
            watchdog = nil
            handlers.ready()
        case .speech:
            // The caller speaks over Muse: what is still coming of the old replies is not played.
            interruptedReplies.formUnion(seenReplies)
            seenReplies.removeAll()
            audibleReplies.removeAll()
            nextSoundStartsReply = true
            handlers.interrupted()
        case .hold(let value): held = value
        case .stop: finish(.finished)
        case .audio(let pcm, let reply):
            guard isReady else { return }
            if let reply {
                guard !interruptedReplies.contains(reply) else { return }
                // Even a silent lead-in belongs to a reply the caller can interrupt.
                seenReplies.insert(reply)
            }
            // Silence keeps the line open without starting a spoken reply.
            guard pcm.contains(where: { $0 != 0 }) else { return }
            // Some calls omit response.created. Use the first audible packet
            // for each response ID, with event boundaries for ID-less audio.
            if let reply {
                if audibleReplies.insert(reply).inserted { handlers.beginsSound() }
            } else if nextSoundStartsReply {
                handlers.beginsSound()
            }
            nextSoundStartsReply = false
            handlers.sound(pcm)
        case .words(let more):
            guard isReady, words.utf8.count + more.utf8.count <= Self.longestReply else { return }
            words += more
        case .said(let whole):
            if !deliveredPieces || !words.isEmpty { deliver(whole.isEmpty ? words : whole) }
            deliveredPieces = false
        case .replyStarted:
            nextSoundStartsReply = true
            deliveredPieces = false
        case .replyEnded:
            nextSoundStartsReply = true
            // The whole text doesn't always come. What came in pieces is then the answer.
            if !words.isEmpty { deliveredPieces = true }
            deliver(words)
        case .dead: finish(isReady ? .lost : .refused("Muse couldn’t start the voice call."))
        case .activity, .other: break
        }
    }

    private func deliver(_ text: String) {
        words = ""
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isReady, !text.isEmpty, text.utf8.count <= Self.longestReply else { return }
        handlers.said(text)
    }

    /// Takes sound of any length. Nothing said before the call is ready is kept.
    func speak(_ pcm: Data) {
        guard isReady, !isOver, !held else { microphone = Data(); return }
        microphone.append(pcm)
        while microphone.count >= MuseVoiceFormat.frameBytes {
            let frame = Data(microphone.prefix(MuseVoiceFormat.frameBytes))
            microphone = Data(microphone.dropFirst(MuseVoiceFormat.frameBytes))
            guard backlog < Self.longestBacklog, let sending = send(MuseVoiceWire.sound(frame, at: now())) else { continue }
            backlog += 1
            Task { [weak self] in
                _ = try? await sending.value
                self?.backlog -= 1
            }
        }
    }

    func finish(_ end: MuseVoiceEnd) {
        guard !isOver else { return }
        deliver(words)
        isOver = true
        watchdog?.cancel()
        microphone = Data()
        handlers.ended(end)
    }
}
