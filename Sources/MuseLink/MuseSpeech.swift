// The end-of-speech idea and the note's format are taken from MuseDive for iPhone (Sources/Core/MuseVoice.swift,
// commit 9f3711b), Copyright 2026 notef, Apache License, Version 2.0. See NOTICE.

import Foundation

/// Cuts what the microphone hears into sentences, so that each can be sent as one message.
public struct MuseSpeech {
    static let block = MuseVoiceFormat.rate / 100
    static let noteRate = 16_000
    /// Ten-millisecond windows. Leave more room for pauses inside longer requests.
    static let before = 40, leastSpeech = 24, longest = 3000
    public enum PausePolicy { case standard, clauses, onDevice }
    private let pausePolicy: PausePolicy
    private var quietEnd: Int {
        // Keep the quick cutoff for short interruptions such as “stop”.
        guard loud >= 50 else { return 55 }
        switch pausePolicy {
        case .standard: return loud < 110 ? 55 : 80
        case .clauses: return loud < 110 ? 85 : 115
        case .onDevice: return 140
        }
    }
    /// Mean level, out of 32768. Speech close to an iPhone is well above it.
    static let quietest = 500.0

    private var pending = Data()
    private var blocks: [Data] = []
    private var floor = 100.0
    private var loud = 0, quiet = 0
    public private(set) var isSpeaking = false

    public init(allowClausePauses: Bool = false) {
        self.init(pausePolicy: allowClausePauses ? .clauses : .standard)
    }

    public init(pausePolicy: PausePolicy) {
        self.pausePolicy = pausePolicy
    }

    /// Takes 16-bit sound at `MuseVoiceFormat.rate`. Returns a finished sentence as a WAV file.
    public mutating func feed(_ pcm: Data) -> Data? {
        pending.append(pcm)
        var note: Data?
        while pending.count >= Self.block * 2 {
            let next = Data(pending.prefix(Self.block * 2))
            pending = Data(pending.dropFirst(Self.block * 2))
            note = take(next) ?? note
        }
        return note
    }

    public mutating func reset() {
        let floor = floor
        self = MuseSpeech(pausePolicy: pausePolicy)
        self.floor = floor
    }

    private mutating func take(_ block: Data) -> Data? {
        let level = Self.level(block)
        // Follows the room: down at once, up slowly, so that steady noise stops counting as speech.
        floor = max(40, min(level, floor * 1.003))
        // A quieter ending can sustain speech but cannot start another request.
        let threshold = isSpeaking ? max(260, floor * 1.8) : max(Self.quietest, floor * 3)
        let isLoud = level >= threshold
        blocks.append(block)
        if !isSpeaking {
            loud = isLoud ? loud + 1 : 0
            // Short initial words can arrive before the first sustained vowel.
            // Preserve them in memory without lowering the noise floor.
            let preRoll = pausePolicy == .onDevice ? 85 : Self.before
            blocks = Array(blocks.suffix(preRoll + loud))
            guard loud >= (pausePolicy == .onDevice ? 6 : 10) else { return nil }
            isSpeaking = true
            quiet = 0
            return nil
        }
        if isLoud { loud += 1; quiet = 0 } else { quiet += 1 }
        guard quiet >= quietEnd || blocks.count >= Self.longest else { return nil }
        // A knock or a cough is not a sentence, and Muse would answer that it didn't understand.
        let note = loud >= Self.leastSpeech ? Self.wav(blocks) : nil
        blocks = []
        loud = 0
        quiet = 0
        isSpeaking = false
        return note
    }

    private static func samples(_ data: Data) -> [Int] {
        data.withUnsafeBytes { bytes in
            (0..<data.count / 2).map { Int(Int16(littleEndian: bytes.loadUnaligned(fromByteOffset: $0 * 2, as: Int16.self))) }
        }
    }

    private static func level(_ data: Data) -> Double {
        let samples = samples(data)
        return samples.reduce(0.0) { $0 + abs(Double($1)) } / Double(max(1, samples.count))
    }

    /// Muse's own devices record notes at 16 kHz: every three samples become two.
    static func wav(_ blocks: [Data]) -> Data {
        let source = samples(blocks.reduce(into: Data()) { $0.append($1) })
        var sound = Data(capacity: source.count * 4 / 3)
        func put<T: FixedWidthInteger>(_ value: T, to data: inout Data) {
            withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
        }
        for index in stride(from: 0, to: source.count - 2, by: 3) {
            put(Int16(source[index]), to: &sound)
            put(Int16((source[index + 1] + source[index + 2]) / 2), to: &sound)
        }
        var file = Data("RIFF".utf8)
        put(UInt32(36 + sound.count), to: &file)
        file.append(Data("WAVEfmt ".utf8))
        put(UInt32(16), to: &file); put(UInt16(1), to: &file); put(UInt16(1), to: &file)
        put(UInt32(noteRate), to: &file); put(UInt32(noteRate * 2), to: &file)
        put(UInt16(2), to: &file); put(UInt16(16), to: &file)
        file.append(Data("data".utf8))
        put(UInt32(sound.count), to: &file)
        return file + sound
    }
}
