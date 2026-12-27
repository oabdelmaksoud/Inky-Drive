import Testing
@testable import MuseLink

struct SharingTimeoutTests {
    @Test func backgroundSoundHasBoundedGrace() {
        let start = ContinuousClock.now
        let clock = SharingTimeout(now: start)
        #expect(!clock.expired(speaking: false, now: start + .seconds(119)))
        #expect(clock.expired(speaking: false, now: start + .seconds(120)))
        #expect(!clock.expired(speaking: true, now: start + .seconds(120)))
        #expect(clock.expired(speaking: true, now: start + .seconds(150)))
    }

    @Test func realActivityRenewsSharing() {
        let start = ContinuousClock.now
        var clock = SharingTimeout(now: start)
        clock.activity(now: start + .seconds(110))
        #expect(!clock.expired(speaking: false, now: start + .seconds(120)))
        #expect(clock.expired(speaking: false, now: start + .seconds(230)))
    }

    @Test func graceIgnoresPlaybackAndOldSpeech() {
        var timing = SpeechTiming()
        timing.waveform(0, now: 1, playing: false)
        timing.waveform((5 << 32) | 0x44444, now: 1.1, playing: true)
        #expect(!timing.recentSpeech(at: 1.2))
        timing.waveform((10 << 32) | 0x44444, now: 2, playing: false)
        #expect(timing.recentSpeech(at: 2.1))
        #expect(!timing.recentSpeech(at: 4.1))
    }
}
