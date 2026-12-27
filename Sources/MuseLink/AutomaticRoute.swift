import Foundation

@MainActor
protocol AutomaticLink: AnyObject {
    var state: MuseLink.State { get }
    var paired: Bool { get }
    var onCommand: MuseLink.Handler? { get set }
    func connect()
    func disconnect()
    func startMessages(_ handlers: MuseMessageHandlers) -> Bool
    func say(_ wav: Data)
    func endMessages()
}

extension MuseLink: AutomaticLink {}

/// One message owns phone control only until its reply, cancellation or deadline.
@MainActor
public final class AutomaticRoute {
    private let link: any AutomaticLink
    private var closed = false
    private var result: AppleWork.Result?

    public convenience init(link: MuseLink) { self.init(connection: link) }
    init(connection: any AutomaticLink) { link = connection }

    /// Local commands must never load a provider key or send a recording.
    public static func needsRemoteHelp(_ words: String, phone: QuickFact.Phone) -> Bool {
        guard words.contains(where: { $0.isLetter || $0.isNumber }),
              !QuickRequest.isStop(words), QuickRequest.plan(for: words) == nil,
              QuickFact.answer(words, phone) == nil else { return false }
        for (command, question) in AppleCheck.commandThenQuestion(words) {
            if QuickRequest.plan(for: command) != nil, QuickFact.answer(question, phone) != nil { return false }
        }
        return true
    }

    /// Resolve only the explicitly selected provider, and only for a complex turn.
    public static func cloudMind(for words: String, phone: QuickFact.Phone,
                                 provider: () throws -> CloudMind) throws -> AppleWork.Mind? {
        guard needsRemoteHelp(words, phone: phone) else { return nil }
        return try provider().mind
    }

    public func stop() {
        guard !closed else { return }
        closed = true
        link.onCommand = nil
        link.endMessages()
        link.disconnect()
    }

    /// Only nil permits local fallback. After handing off the recording, never repeat an uncertain action.
    public func ask(_ wav: Data, consent: @escaping @MainActor () -> Bool,
                    command: @escaping MuseLink.Handler) async throws -> AppleWork.Result? {
        try Task.checkCancellation()
        guard !closed, consent(), link.paired else { return nil }
        defer { stop() }
        link.connect()
        let connectBy = ContinuousClock.now + .seconds(8)
        while link.state == .connecting, ContinuousClock.now < connectBy {
            try await Task.sleep(for: .milliseconds(100))
            guard !closed, consent() else { throw CancellationError() }
        }
        try Task.checkCancellation()
        guard link.state == .connected else { return nil }
        let uncertain = AppleWork.Result.said("Muse didn’t confirm the result. Check the screen before trying again.")
        let handlers = MuseMessageHandlers(
            said: { [weak self] in self?.finish(.said($0)) },
            ignored: { [weak self] in self?.finish(.ignored) },
            failed: { [weak self] reason in self?.finish(.said(reason)) },
            lost: { [weak self] in self?.finish(uncertain) }
        )
        guard link.startMessages(handlers) else { return nil }
        link.onCommand = { [weak self] action, seconds in
            guard let self, !self.closed, self.result == nil, consent(), !Task.isCancelled else {
                return .fail("This request has ended.")
            }
            return await command(action, seconds)
        }
        link.say(wav)
        let deadline = ContinuousClock.now + .seconds(120)
        while result == nil, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(100))
            guard !closed, consent() else { throw CancellationError() }
        }
        try Task.checkCancellation()
        return result ?? uncertain
    }

    private func finish(_ answer: AppleWork.Result) {
        guard !closed, result == nil else { return }
        result = answer
        link.onCommand = nil
    }
}
