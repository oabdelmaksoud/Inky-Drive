import Foundation
import Testing
@testable import MuseLink

@MainActor @Suite struct MuseVoiceTests {
    private final class Line {
        var sent = [Data](), log = [String](), time = Date(timeIntervalSince1970: 1000)
        var stalled = false
        var replyStarts = 0
    }
    private let line = Line()

    private func call() -> MuseVoiceCall {
        let line = line
        return MuseVoiceCall(node: "n", now: { line.time }, handlers: MuseVoiceHandlers(
            ready: { line.log.append("ready") }, beginsSound: { line.replyStarts += 1 },
            sound: { line.log.append("sound \($0.count)") },
            said: { line.log.append("said \($0)") },
            interrupted: { line.log.append("interrupted") }, ended: { line.log.append("\($0)") }), send: { data in
                line.sent.append(data)
                return Task { while line.stalled { try await Task.sleep(for: .milliseconds(5)) } }
            })
    }
    private func hear(_ call: MuseVoiceCall, _ object: [String: Any], last: Bool = false) {
        let data = try! JSONSerialization.data(withJSONObject: object) + Data("\n".utf8)
        call.receive(.bodyChunk(MuseBodyChunk(data: data, endBody: last)))
    }
    private func ready(_ call: MuseVoiceCall) { hear(call, ["type": "hatch.voice.session", "call_id": call.id, "session_id": "s", "thread_id": "t"]) }
    private func sound(_ call: MuseVoiceCall, _ reply: String, _ bytes: [UInt8] = [1, 2, 3, 4]) {
        hear(call, ["type": "continuous_audio_video.delta", "response_id": reply,
                    "audio_delta": ["audio_frames": Data(bytes).base64EncodedString(), "format": ["type": "audio/pcm", "rate": 24000]]])
    }

    @Test func theCallNamesThePhoneItRunsOn() throws {
        let call = call()
        call.begin()
        let lines = try #require(String(data: line.sent[0], encoding: .utf8)).split(separator: "\n")
        let start = try #require(try JSONSerialization.jsonObject(with: Data(lines[0].utf8)) as? [String: Any])
        #expect(lines.count == 2 && lines[1].contains("end_call_stop"))
        #expect(start["device_id"] as? String == "n" && start["call_id"] as? String == call.id)
        #expect(start["proactive_greeting_enabled"] as? Bool == false && start["screen"] == nil && start["device"] == nil)
        call.finish(.finished)
    }

    @Test func soundIsSentInWholePiecesAndOnlyDuringTheCall() {
        let call = call()
        call.speak(Data(count: 5000))
        #expect(line.sent.isEmpty)
        ready(call)
        call.speak(Data(count: 1000))
        #expect(line.sent.isEmpty)
        call.speak(Data(count: 3000))
        #expect(line.sent.count == 2)
        hear(call, ["type": "hatch.voice.switch_input_hold", "held": true])
        call.speak(Data(count: 5000))
        #expect(line.sent.count == 2)
        call.finish(.finished)
        call.speak(Data(count: 5000))
        #expect(line.sent.count == 2)
    }

    @Test func soundIsDroppedRatherThanSentLate() {
        let call = call()
        ready(call)
        line.stalled = true
        call.speak(Data(count: MuseVoiceFormat.frameBytes * 40))
        #expect(line.sent.count == MuseVoiceCall.longestBacklog)
        line.stalled = false
    }

    @Test func audioChunksDoNotReopenASilencedReply() {
        let call = call()
        ready(call)
        sound(call, "first", [0, 0])
        #expect(line.replyStarts == 0)
        sound(call, "first")
        sound(call, "first")
        #expect(line.replyStarts == 1)
        sound(call, "next")
        #expect(line.replyStarts == 2)
    }

    @Test func interruptingASilentLeadInDropsItsLateAudio() {
        let call = call()
        ready(call)
        sound(call, "old", [0, 0])
        hear(call, ["type": "input_audio_buffer.speech_started"])
        sound(call, "old")
        #expect(line.replyStarts == 0)
        sound(call, "new")
        #expect(line.replyStarts == 1)
        #expect(line.log == ["ready", "interrupted", "sound 4"])
    }

    @Test func idlessAudioStartsAFreshReplyAfterDoneWithoutCreated() {
        let call = call()
        ready(call)
        let packet = ["type": "response.audio.delta", "delta": Data([1, 2]).base64EncodedString()]
        hear(call, packet)
        hear(call, packet)
        #expect(line.replyStarts == 1)
        hear(call, ["type": "response.done"])
        hear(call, packet)
        #expect(line.replyStarts == 2)
    }

    @Test func speakingOverMuseSilencesTheOldReplyOnly() {
        let call = call()
        ready(call)
        sound(call, "r1")
        hear(call, ["type": "input_audio_buffer.speech_started", "item_id": "i"])
        sound(call, "r1")
        sound(call, "r2")
        sound(call, "r2", [0, 0])
        #expect(line.log == ["ready", "sound 4", "interrupted", "sound 4"])
    }

    @Test func whatMuseSaysArrivesOnceAsText() {
        let call = call()
        let more = { self.hear(call, ["type": "response.output_audio_transcript.delta", "delta": $0]) }
        let ended = { self.hear(call, ["type": "response.done", "response": ["id": "r"]]) }
        more("early")
        ready(call)
        more("Clock ")
        more("is open")
        hear(call, ["type": "response.output_audio_transcript.done", "transcript": "Clock is open."])
        ended()
        more("Only in ")
        more("pieces ")
        ended()
        ended()
        hear(call, ["type": "response.output_audio_transcript.done", "transcript": " "])
        #expect(line.log == ["ready", "said Clock is open.", "said Only in pieces"])
    }

    @Test func theOrderOfTheEndNeitherRepeatsNorLosesAnAnswer() {
        let call = call()
        let words = { self.hear(call, ["type": "response.output_audio_transcript.delta", "delta": $0]) }
        let whole = { self.hear(call, ["type": "response.output_audio_transcript.done", "transcript": $0]) }
        let event = { self.hear(call, ["type": $0]) }
        ready(call)
        words("One")
        event("response.done")
        whole("One")
        event("response.created")
        whole("Two")
        event("response.done")
        event("response.created")
        words("Three")
        event("response.done")
        event("response.created")
        whole("Four")
        words("Five")
        hear(call, ["type": "conversation.item.added", "item": ["type": "session_control", "name": "stop"]])
        #expect(line.log == ["ready", "said One", "said Two", "said Three", "said Four", "said Five", "finished"])
    }

    @Test func recordsMayArriveInPieces() throws {
        let call = call()
        let data = try JSONSerialization.data(withJSONObject: ["type": "hatch.voice.session", "call_id": call.id]) + Data("\r\n\n".utf8)
        for byte in data { call.receive(.bodyChunk(MuseBodyChunk(data: Data([byte]), endBody: false))) }
        #expect(line.log == ["ready"])
    }

    @Test func everyFaultEndsTheCallOnce() {
        let refused = call()
        refused.receive(.response(MuseApplicationResponse(status: 403, headers: [], body: Data(), endBody: true)))
        refused.receive(.reset(MuseReset(code: .cancelled, reason: "")))
        #expect(line.log.count == 1 && line.log[0].contains("403"))
        line.log = []
        let broken = call()
        ready(broken)
        broken.receive(.bodyChunk(MuseBodyChunk(data: Data("nonsense\n".utf8), endBody: false)))
        ready(broken)
        #expect(line.log.count == 2 && line.log[1].contains("unexpected"))
        line.log = []
        let other = call()
        hear(other, ["type": "hatch.voice.session", "call_id": "someone else"])
        #expect(line.log.count == 1 && !other.isReady)
    }

    @Test func museCanHangUp() {
        let call = call()
        ready(call)
        hear(call, ["type": "conversation.item.added", "item": ["type": "message", "name": "stop"]])
        hear(call, ["type": "error", "error": ["code": "backend_error"]])
        #expect(!call.isOver)
        hear(call, ["type": "conversation.item.added", "item": ["type": "session_control", "name": "Stop", "call_id": "c"]])
        #expect(line.log == ["ready", "finished"])
    }

    @Test func unansweredCallsStillTimeOut() {
        let silent = call()
        silent.begin()
        line.time += MuseVoiceCall.readyLimit
        silent.checkStartupTimeout()
        #expect(silent.isOver)
    }

    @Test func readyCallLeavesIdleTimeoutToTheSharingSession() {
        let idle = call()
        idle.begin()
        ready(idle)
        for elapsed in [121.0, 301.0, 1801.0, 3601.0] {
            line.time = idle.started.addingTimeInterval(elapsed)
            idle.checkStartupTimeout()
            #expect(!idle.isOver)
        }
        idle.speak(Data(count: MuseVoiceFormat.frameBytes))
        #expect(line.sent.count == 2)
        sound(idle, "r")
        #expect(line.log == ["ready", "sound 4"])
        hear(idle, ["type": "conversation.item.added", "item": ["type": "session_control", "name": "stop"]])
        #expect(idle.isOver)
        #expect(line.log == ["ready", "sound 4", "finished"])
    }

    @Test func hangingUpNamesTheCallAndItsTimes() throws {
        let from = Date(timeIntervalSince1970: 1_798_000_000.25)
        let body = try #require(try JSONSerialization.jsonObject(with: MuseVoiceWire.end(call: "c", thread: "t", from: from, to: from)) as? [String: String])
        #expect(body["call_id"] == "c" && body["thread_id"] == "t")
        #expect(body["call_started_at"]?.hasSuffix(".250Z") == true && body["call_ended_at"] != body["call_started_at"])
    }
}
