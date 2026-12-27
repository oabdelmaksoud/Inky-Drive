import Foundation
import Testing
@testable import MuseLink

/// Plays Muse's side of a conversation in messages.
@MainActor
private final class Muse {
    private(set) var requests: [(id: Int64, path: String, body: [String: Any])] = []
    private(set) var cancelled: [Int64] = []
    private(set) var said: [String] = []
    private(set) var failed: [String] = []
    private(set) var ignored = 0
    private(set) var talk: MuseConversation!

    let log: MuseChatLog

    init(patience: Duration = .seconds(20), log: MuseChatLog? = nil) {
        let log = log ?? MuseChatLog(chat: "chat")
        self.log = log
        let handlers = MuseMessageHandlers(said: { [weak self] in self?.said.append($0) }, ignored: { [weak self] in self?.ignored += 1 },
                                           failed: { [weak self] in self?.failed.append($0) }, lost: {})
        talk = MuseConversation(node: "node", log: log, handlers: handlers, patience: patience,
                                pause: .milliseconds(20), request: { [weak self] path, body, _ in
            guard let self else { return nil }
            let id = Int64(requests.count + 1)
            requests.append((id, path, (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:]))
            return (id, Task {})
        }, cancel: { [weak self] in self?.cancelled.append($0) })
        talk.begin()
    }

    func last(_ path: String) -> Int64 { requests.last { $0.path == path }?.id ?? -1 }
    func count(_ path: String) -> Int { requests.filter { $0.path == path }.count }

    func answer(_ id: Int64, _ status: Int32, _ body: [String: Any]? = nil, ends: Bool = true) {
        let data = body.flatMap { try? JSONSerialization.data(withJSONObject: $0) } ?? Data()
        _ = talk.receive(id, .response(MuseApplicationResponse(status: status, headers: [], body: data, endBody: ends)))
    }
    func open() { answer(last("/chat/subscribe"), 200, ends: false) }
    func acknowledge(_ message: String) { answer(last("/chat/stream"), 200, ["result": ["message_id": message]]) }

    func event(_ name: String, _ id: String, _ fields: [String: Any] = [:]) {
        let row: [String: Any] = ["type": "event", "event": name,
                                  "payload": ["message_id": id, "session_id": "chat"].merging(fields) { $1 }]
        let data = (try? JSONSerialization.data(withJSONObject: row)) ?? Data()
        _ = talk.receive(last("/chat/subscribe"), .bodyChunk(MuseBodyChunk(data: data + Data([10]), endBody: false)))
    }
}

@MainActor @Suite struct MuseMessagesTests {
    @Test func aSentenceGoesUpAndItsAnswerComesBack() throws {
        let muse = Muse()
        muse.talk.say(Data("wav".utf8))
        #expect(muse.count("/chat/stream") == 0)
        muse.open()
        let body = try #require(muse.requests.last?.body)
        #expect(body["session_id"] as? String == "chat" && body["device_id"] as? String == "node")
        let items = try #require(body["items"] as? [[String: Any]])
        #expect(items.map { $0["type"] as? String } == ["text", "file"])
        #expect(items.last?["data_base64"] as? String == Data("wav".utf8).base64EncodedString())
        muse.acknowledge("m1")
        muse.event("delta.message_start", "a1", ["reply_to_message_id": "m1"])
        muse.event("delta.text_append", "a1", ["text": "It is "])
        muse.event("delta.text_append", "a1", ["text": "noon."])
        muse.event("delta.message_done", "a1")
        muse.event("message.assistant", "assistant-msg-a1", ["display_text": "It is noon."])
        #expect(muse.said == ["It is noon."])
        // The introduction goes only once.
        muse.talk.say(Data("two".utf8))
        #expect((muse.requests.last?.body["items"] as? [[String: Any]])?.count == 1)
    }

    @Test func oldAnswersAreNeverShown() {
        let muse = Muse()
        muse.open()
        muse.event("message.assistant", "old", ["display_text": "Yesterday"])
        muse.talk.say(Data([1]))
        muse.event("message.assistant", "older", ["display_text": "Last week", "reply_to_message_id": "m0"])
        muse.acknowledge("m1")
        muse.event("message.assistant", "old", ["display_text": "Yesterday"])
        muse.event("message.assistant", "elsewhere", ["display_text": "Other", "session_id": "main"])
        #expect(muse.said.isEmpty)
        muse.event("message.assistant", "a1", ["display_text": "Now"])
        #expect(muse.said == ["Now"])
    }

    @Test func anAnswerBeforeTheAcknowledgementIsKept() {
        let muse = Muse()
        muse.open()
        muse.talk.say(Data([1]))
        muse.event("message.assistant", "a1", ["display_text": "Fast", "reply_to_message_id": "m1"])
        #expect(muse.said.isEmpty)
        muse.acknowledge("m1")
        #expect(muse.said == ["Fast"])
    }

    @Test func theFirstMessageMakesTheChat() {
        let muse = Muse()
        muse.answer(muse.last("/chat/subscribe"), 404)
        muse.talk.say(Data([1]))
        muse.acknowledge("m1")
        #expect(muse.count("/chat/subscribe") == 2)
        muse.open()
        muse.event("message.assistant", "a1", ["transcript": ["messages": [
            ["id": "a1", "role": "assistant", "content": [["type": "text", "text": "aside", "recipient": "commentary"],
                                                          ["type": "text", "text": "Hello"]]]]]])
        #expect(muse.said == ["Hello"])
    }

    @Test func aRefusedOrLostMessageIsReportedAndTheNextOneWorks() async throws {
        let muse = Muse(patience: .milliseconds(30))
        muse.open()
        muse.talk.say(Data([1]))
        muse.answer(muse.last("/chat/stream"), 503)
        #expect(muse.failed.count == 1)
        muse.talk.say(Data([2]))
        // Until it is given up for good, however busy the machine is.
        for _ in 0..<500 where muse.log.unanswered > 0 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(muse.log.unanswered == 0)
        #expect(muse.failed.count == 2)
        muse.talk.say(Data([3]))
        muse.acknowledge("m3")
        muse.event("message.assistant", "a3", ["display_text": "Here"])
        #expect(muse.said == ["Here"])
    }

    @Test func aLateConfirmationStillBringsTheAnswer() async throws {
        let muse = Muse(patience: .milliseconds(60))
        muse.open()
        muse.talk.say(Data([1]))
        try await Task.sleep(for: .milliseconds(110))
        #expect(muse.failed == [MuseConversation.unconfirmed])
        muse.event("message.assistant", "a1", ["display_text": "Done", "reply_to_message_id": "m1"])
        muse.acknowledge("m1")
        #expect(muse.said == ["Done"])
    }

    @Test func aConnectionLostBeforeTheConfirmationDoesNotBlockLaterAnswers() {
        let first = Muse()
        first.open()
        first.talk.say(Data([1]))
        first.talk.stop(lost: true)
        #expect(first.failed == [MuseConversation.unconfirmed])
        let next = Muse(log: first.log)
        next.open()
        next.talk.say(Data([2]))
        next.acknowledge("m2")
        next.event("message.assistant", "a2", ["display_text": "Two"])
        #expect(next.said == ["Two"])
    }

    @Test func whatWasNotSentIsDroppedOnPauseAndOnStop() {
        let muse = Muse()
        muse.talk.say(Data([1]))
        #expect(muse.talk.dropUnsent() && !muse.talk.dropUnsent())
        muse.open()
        #expect(muse.count("/chat/stream") == 0)
        muse.talk.say(Data([2]))
        muse.talk.stop()
        #expect(muse.failed.isEmpty)
    }

    @Test func aRequestThatWaitedTooLongIsNotSentLater() async throws {
        let muse = Muse(patience: .milliseconds(30))
        muse.talk.say(Data([1]))
        try await Task.sleep(for: .milliseconds(150))
        muse.open()
        #expect(muse.count("/chat/stream") == 0 && muse.failed.count == 1)
    }

    @Test func sideTalkBringsNoAnswer() {
        let muse = Muse()
        muse.open()
        muse.talk.say(Data([1]))
        muse.acknowledge("m1")
        muse.event("message.assistant", "a1", ["display_text": "[skip]"])
        muse.event("message.assistant", "a2", ["display_text": "Skip the song?"])
        #expect(muse.ignored == 1 && muse.said == ["Skip the song?"])
    }

    @Test func aShortWordIsHeard() {
        var speech = MuseSpeech()
        #expect(notes(&speech, sound(1, level: 60) + sound(0.4, level: 4000) + sound(1.5, level: 60)).count == 1)
    }

    @Test func aDroppedSubscriptionIsOpenedAgainWithoutRepeating() async throws {
        let muse = Muse()
        muse.open()
        muse.talk.say(Data([1]))
        muse.acknowledge("m1")
        muse.event("message.assistant", "a1", ["display_text": "One"])
        _ = muse.talk.receive(muse.last("/chat/subscribe"), .reset(MuseReset(code: .cancelled, reason: "")))
        try await Task.sleep(for: .milliseconds(150))
        #expect(muse.count("/chat/subscribe") == 2)
        muse.open()
        muse.event("message.assistant", "a1", ["display_text": "One"])
        muse.event("message.assistant", "a2", ["display_text": "Two", "reply_to_message_id": "a1"])
        #expect(muse.said == ["One", "Two"])
        muse.talk.stop()
        #expect(muse.cancelled == [muse.last("/chat/subscribe")])
    }

    // MARK: - Speech

    private func sound(_ seconds: Double, level: Int16) -> Data {
        var data = Data()
        for index in 0..<Int(seconds * Double(MuseVoiceFormat.rate)) {
            withUnsafeBytes(of: (index / 40 % 2 == 0 ? level : -level).littleEndian) { data.append(contentsOf: $0) }
        }
        return data
    }

    /// Fed as the microphone does, in pieces of 40 ms.
    private func notes(_ speech: inout MuseSpeech, _ sound: Data) -> [Data] {
        stride(from: 0, to: sound.count, by: 1920).compactMap { speech.feed(Data(sound[$0..<min($0 + 1920, sound.count)])) }
    }

    @Test func eachSentenceIsCutWhenTheSpeakerStops() throws {
        var speech = MuseSpeech()
        let all = notes(&speech, sound(1, level: 60) + sound(2, level: 4000) + sound(1.5, level: 60)
                        + sound(1, level: 4000) + sound(1.5, level: 60))
        #expect(all.count == 2)
        let first = try #require(all.first)
        #expect(first.prefix(4) == Data("RIFF".utf8))
        // About 2 s of speech, 0.4 s before it and 1 s after it, at 16 kHz.
        #expect(abs(Double(first.count - 44) / 32_000 - 3.4) < 0.25)
        #expect(!speech.isSpeaking)
    }

    @Test func cloudWandKeepsPausedClausesTogetherAfterReset() {
        var wand = MuseSpeech(allowClausePauses: true)
        _ = notes(&wand, sound(1, level: 4000))
        wand.reset()
        #expect(!wand.isSpeaking)
        let phrase = sound(0.7, level: 4000) + sound(0.8, level: 60)
            + sound(0.7, level: 4000) + sound(1, level: 60)
            + sound(0.7, level: 4000) + sound(1.2, level: 60)
        #expect(notes(&wand, phrase).count == 1)
        #expect(!wand.isSpeaking)
        var standard = MuseSpeech()
        #expect(notes(&standard, phrase).count == 3)
    }

    @Test func cloudWandEndsShortInterruptionsPromptly() {
        var speech = MuseSpeech(allowClausePauses: true)
        #expect(notes(&speech, sound(0.4, level: 4000) + sound(0.56, level: 60)).count == 1)
    }

    @Test func onDeviceWandKeepsClausePausesWithinOneUtteranceAfterReset() {
        var wand = MuseSpeech(pausePolicy: .onDevice)
        _ = notes(&wand, sound(1, level: 4000))
        wand.reset()
        #expect(!wand.isSpeaking)
        #expect(notes(&wand, sound(1.5, level: 60)).isEmpty)
        let phrase = sound(0.7, level: 4000) + sound(1.3, level: 60)
            + sound(0.8, level: 4000) + sound(1.3, level: 60)
            + sound(0.7, level: 4000) + sound(1.4, level: 60)
        #expect(notes(&wand, phrase).count == 1)
        #expect(!wand.isSpeaking)
        var cloud = MuseSpeech(allowClausePauses: true)
        #expect(notes(&cloud, phrase).count == 3)
    }

    @Test func onDeviceWandEndsShortInterruptionsPromptly() {
        var speech = MuseSpeech(pausePolicy: .onDevice)
        #expect(notes(&speech, sound(0.4, level: 4000) + sound(0.56, level: 60)).count == 1)
        #expect(!speech.isSpeaking)
    }

    @Test func silenceClicksAndSteadyNoiseAreNotSent() {
        var speech = MuseSpeech()
        #expect(notes(&speech, sound(5, level: 0)).isEmpty)
        #expect(notes(&speech, sound(0.1, level: 9000) + sound(2, level: 60)).isEmpty)
        #expect(notes(&speech, sound(0.2, level: 9000) + sound(2, level: 60)).isEmpty)
        // Noise may be taken for speech once, but not again and again.
        let noisy = notes(&speech, sound(60, level: 900))
        #expect(noisy.count <= 1)
    }

    @Test func aLongSpeechIsSentInParts() {
        var speech = MuseSpeech()
        var talk = Data()
        for _ in 0..<40 { talk += sound(0.8, level: 4000) + sound(0.2, level: 60) }
        let parts = notes(&speech, talk)
        #expect(parts.count == 1)
        #expect(parts.allSatisfy { $0.count < MuseConversation.longestNote })
    }
}
