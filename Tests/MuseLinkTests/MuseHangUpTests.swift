import Foundation
import Testing
@testable import MuseLink

@MainActor @Suite struct MuseHangUpTests {
    /// Keeps what was sent, readable because the test's ciphers have no key.
    private final class Socket: MuseSocket, @unchecked Sendable {
        private let lock = NSLock()
        private var events = [String]()
        var log: [String] { lock.withLock { events } }

        func send(_ message: URLSessionWebSocketTask.Message) async throws {
            try lock.withLock {
                guard events.last != "closed" else { throw URLError(.cancelled) }
                guard case .data(let data) = message else { return }
                for path in ["/voice/realtime", "/voice/end-call", "input_audio_buffer.append"]
                where data.range(of: Data(path.utf8)) != nil { events.append(path) }
            }
        }
        func cancel(with closeCode: URLSessionWebSocketTask.CloseCode, reason: Data?) {
            lock.withLock { events.append("closed") }
        }
    }

    private func session(_ socket: Socket) -> MuseSession {
        let session = MuseSession(host: "h", vm: "v", token: "t", node: "n", registered: {}, handlerAtReceipt: { nil })
        session.adopt(socket, MuseNoiseTransport(send: MuseCipherState(), recv: MuseCipherState()))
        return session
    }
    private func settle(_ socket: Socket) async throws {
        for _ in 0..<100 where !socket.log.contains("closed") { try await Task.sleep(for: .milliseconds(50)) }
    }
    private let quiet = MuseVoiceHandlers(ready: {}, sound: { _ in }, interrupted: {}, ended: { _ in })

    @Test func sessionForwardsEachReplyBoundaryBeforeItsAudio() throws {
        let session = session(Socket())
        defer { session.close() }
        var events = [String]()
        #expect(session.startVoice(MuseVoiceHandlers(
            ready: {}, beginsSound: { events.append("new") }, sound: { _ in events.append("audio") },
            interrupted: {}, ended: { _ in })))
        let call = try #require(session.voice?.call)
        let records = """
        {"type":"hatch.voice.session","call_id":"\(call.id)"}
        {"type":"response.audio.delta","delta":"AQI="}
        {"type":"response.audio.delta","delta":"AQI="}
        {"type":"response.done"}
        {"type":"response.audio.delta","delta":"AQI="}

        """
        call.receive(.bodyChunk(MuseBodyChunk(data: Data(records.utf8), endBody: false)))
        #expect(events == ["new", "audio", "audio", "new", "audio"])
    }

    @Test func stoppingHangsUpBeforeTheConnectionCloses() async throws {
        let socket = Socket(), session = session(socket)
        #expect(session.startVoice(quiet))
        session.endVoice()
        session.close()
        session.speak(Data(count: 9600))
        try await settle(socket)
        #expect(socket.log == ["/voice/realtime", "/voice/end-call", "closed"])
    }

    @Test func closingAloneHangsUpToo() async throws {
        let socket = Socket(), session = session(socket)
        var ends = [MuseVoiceEnd]()
        #expect(session.startVoice(MuseVoiceHandlers(ready: {}, sound: { _ in }, interrupted: {}, ended: { ends.append($0) })))
        #expect(!session.startVoice(quiet))
        session.close()
        try await settle(socket)
        #expect(socket.log == ["/voice/realtime", "/voice/end-call", "closed"])
        #expect(ends == [.lost])
    }

    @Test func withoutACallTheConnectionClosesAtOnce() {
        let socket = Socket(), session = session(socket)
        session.close()
        #expect(socket.log == ["closed"])
        #expect(!session.startVoice(quiet))
    }
}
