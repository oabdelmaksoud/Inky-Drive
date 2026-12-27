// The records of a live voice call, after the Muse Gadget SDK (linux/src/musegadget/voice_call.py, commit 1c26f96),
// Copyright (c) Meta Platforms, Inc. and affiliates, Apache License, Version 2.0. See NOTICE.

import Foundation

/// Sound in a call is mono 16-bit PCM at 24 kHz, sent in pieces of 40 ms.
public enum MuseVoiceFormat {
    public static let rate = 24_000
    static let frameBytes = 960 * 2
    static let longestDelta = rate * 2 * 4
}

enum MuseVoiceWire {
    enum Event: Equatable {
        case ready(thread: String?)
        case speech
        case hold(Bool)
        case stop
        case audio(Data, reply: String?)
        /// More of the words Muse is speaking.
        case words(String)
        /// All the words of what it just said.
        case said(String)
        case replyStarted
        case replyEnded
        case activity
        case dead
        case other
    }

    private static func line(_ object: [String: Any]) -> Data {
        ((try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data()) + Data("\n".utf8)
    }

    /// Names no kind of device: Muse drops speech from some kinds as not meant for it.
    static func start(call: String, node: String) -> Data {
        line(["type": "hatch.voice.call.start", "call_id": call, "device_id": node,
              "call_media_type": "audio", "proactive_greeting_enabled": false])
        // Muse may hang up when the caller says goodbye.
            + line(["type": "hatch.voice.capability.offer", "end_call_stop": 1])
    }

    static func sound(_ pcm: Data, at time: Date) -> Data {
        line(["type": "input_audio_buffer.append", "audio": pcm.base64EncodedString(),
              "send_timestamp_ms": Int(time.timeIntervalSince1970 * 1000)])
    }

    static func end(call: String, thread: String?, from start: Date, to end: Date) -> Data {
        let style = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
        var body: [String: Any] = ["call_id": call, "call_started_at": start.formatted(style),
                                   "call_ended_at": max(end, start.addingTimeInterval(0.001)).formatted(style)]
        if let thread { body["thread_id"] = thread }
        return (try? JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])) ?? Data()
    }

    static func event(_ data: Data, call: String) throws -> Event {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let kind = object["type"] as? String else { throw MuseNoiseError.protocolError("voice record") }
        switch kind {
        case "hatch.voice.session":
            guard object["call_id"] as? String == call else { throw MuseNoiseError.protocolError("voice call identity") }
            return .ready(thread: object["thread_id"] as? String)
        case "input_audio_buffer.speech_started": return .speech
        case "hatch.voice.switch_input_hold": return .hold(object["held"] as? Bool ?? false)
        case "conversation.item.added":
            let item = object["item"] as? [String: Any]
            let name = (item?["name"] as? String ?? "").trimmingCharacters(in: .whitespaces).lowercased()
            return item?["type"] as? String == "session_control" && name == "stop" ? .stop : .activity
        case "error": return (object["error"] as? [String: Any])?["code"] as? String == "session_dead" ? .dead : .other
        case "continuous_audio_video.delta":
            guard let audio = object["audio_delta"] as? [String: Any] else { return .other }
            let format = audio["format"] as? [String: Any]
            guard format.map({ $0["rate"] as? Int == MuseVoiceFormat.rate && ["", "audio/pcm"].contains($0["type"] as? String ?? "") }) ?? true,
                  audio["num_channels"] as? Int ?? 1 == 1 else { throw MuseNoiseError.protocolError("voice format") }
            return .audio(try pcm(audio["audio_frames"]), reply: object["response_id"] as? String)
        case "response.output_audio.delta", "response.audio.delta": return .audio(try pcm(object["delta"]), reply: nil)
        case "hatch.voice.turn_started", "hatch.voice.turn_settled":
            return .activity
        case "response.created": return .replyStarted
        case "response.done", "response.completed": return .replyEnded
        case "response.output_audio_transcript.delta": return .words(object["delta"] as? String ?? "")
        case "response.output_audio_transcript.done": return .said(object["transcript"] as? String ?? "")
        default: return .other
        }
    }

    private static func pcm(_ value: Any?) throws -> Data {
        guard let text = value as? String, text.utf8.count <= MuseVoiceFormat.longestDelta * 4 / 3 + 4,
              let data = Data(base64Encoded: text), data.count.isMultiple(of: 2) else { throw MuseNoiseError.protocolError("voice sound") }
        return data
    }
}

/// Splits a stream into lines, however it was cut up on the way.
struct MuseLineDecoder {
    private var buffer = Data()
    private static let longest = 1024 * 1024

    mutating func feed(_ data: Data) throws -> [Data] {
        buffer.append(data)
        var lines = [Data]()
        while let end = buffer.firstIndex(of: 10) {
            let line = buffer[buffer.startIndex..<end]
            if line.contains(where: { $0 > 32 }) { lines.append(Data(line)) }
            buffer = Data(buffer[buffer.index(after: end)...])
        }
        guard buffer.count <= Self.longest else { throw MuseNoiseError.payloadTooLarge(buffer.count) }
        return lines
    }
}
