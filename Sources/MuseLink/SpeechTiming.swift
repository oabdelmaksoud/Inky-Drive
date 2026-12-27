import Foundation

/// Approximate turn timings. Stores no speech or transcripts. Both inputs use
/// 20 ms windows at the fourth level of Waveform.h (328 RMS, about -40 dBFS).
public struct SpeechTiming {
    public init() {}
    private var previousSequence: UInt32?
    private var lastActive: Double?
    private var activeWindows = 0
    private var endpoint: Double?
    private var measuredPlayback = false
    private var measuredCommand = false
    private var ignoreUntil = 0.0
    private var power: Int64 = 0
    private var samples = 0

    public mutating func waveform(_ snapshot: UInt64, now: Double, playing: Bool) {
        let sequence = UInt32(snapshot >> 32)
        defer { previousSequence = sequence }
        guard let previousSequence else { return }
        let count = min(5, Int(sequence &- previousSequence))
        for offset in (0..<count).reversed() {
            let level = (snapshot >> (4 * offset)) & 15
            window(level >= 4, at: now - Double(offset) * 0.02, playing: playing)
        }
    }

    public mutating func pcm(_ data: Data, now: Double, playing: Bool) {
        let size = MuseVoiceFormat.rate / 50
        data.withUnsafeBytes { bytes in
            let frames = bytes.count / 2
            for i in 0..<frames {
                let value = Int64(Int16(littleEndian: bytes.loadUnaligned(fromByteOffset: i * 2, as: Int16.self)))
                power += value * value
                samples += 1
                if samples == size {
                    let time = now - Double(frames - i - 1) / Double(MuseVoiceFormat.rate)
                    window(power >= Int64(size) * 328 * 328, at: time, playing: playing)
                    samples = 0
                    power = 0
                }
            }
        }
    }

    private mutating func window(_ active: Bool, at time: Double, playing: Bool) {
        if playing { ignoreUntil = time + 0.3 }
        guard active, time >= ignoreUntil else { return }
        if let lastActive, time - lastActive > 0.18 { activeWindows = 0 }
        lastActive = time
        activeWindows += 1
        guard activeWindows >= 5 else { return }
        endpoint = time
        measuredPlayback = false
        measuredCommand = false
    }

    /// Meter activity grants a short grace period, never a full sharing renewal.
    public func recentSpeech(at time: Double) -> Bool {
        guard let endpoint else { return false }
        return (0...2).contains(time - endpoint)
    }

    /// Playback and dispatch may happen in either order for a single turn.
    public mutating func response(at time: Double, playback: Bool) -> Int? {
        if playback { ignoreUntil = time + 0.3 }
        guard let endpoint, (0.18...30).contains(time - endpoint) else { return nil }
        if playback {
            guard !measuredPlayback else { return nil }
            measuredPlayback = true
        } else {
            guard !measuredCommand else { return nil }
            measuredCommand = true
        }
        return Int(((time - endpoint) * 1000).rounded())
    }
}
