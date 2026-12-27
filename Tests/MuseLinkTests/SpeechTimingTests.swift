import Foundation
import Testing
@testable import MuseLink

struct SpeechTimingTests {
    private func speech(_ level: Int16) -> Data {
        Array(repeating: level.littleEndian, count: MuseVoiceFormat.rate / 10).withUnsafeBytes { Data($0) }
    }

    @Test func matchingWindowsAndIndependentFirstResponses() {
        var pcm = SpeechTiming(), wave = SpeechTiming()
        wave.waveform(0, now: 1, playing: false)
        wave.waveform((5 << 32) | 0x44444, now: 1.1, playing: false)
        wave.waveform((5 << 32) | 0x44444, now: 1.4, playing: false)
        pcm.pcm(speech(-328), now: 1.1, playing: false)
        for var clock in [pcm, wave] {
            #expect(clock.response(at: 1.2, playback: false) == nil)
            #expect(clock.response(at: 1.8, playback: false) == 700)
            #expect(clock.response(at: 2.0, playback: true) == 900)
            #expect(clock.response(at: 2.1, playback: true) == nil)
            #expect(clock.response(at: 2.2, playback: false) == nil)
        }
    }

    @Test func ignoreEchoNoiseAndExpiredTurns() {
        var clock = SpeechTiming()
        clock.pcm(speech(327), now: 1, playing: false)
        clock.pcm(speech(500), now: 2, playing: true)
        clock.pcm(speech(500), now: 2.2, playing: false)
        #expect(clock.response(at: 3, playback: true) == nil)
        clock.pcm(speech(500), now: 4, playing: false)
        #expect(clock.response(at: 5, playback: true) == 1000)
        clock.pcm(speech(500), now: 6, playing: false)
        #expect(clock.response(at: 8, playback: true) == 2000)
        #expect(clock.response(at: 37, playback: false) == nil)
    }
}
