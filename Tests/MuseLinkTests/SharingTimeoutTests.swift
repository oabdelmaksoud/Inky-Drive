import Foundation
import Testing
@testable import MuseLink

struct SharingTimeoutTests {
    @Test func neverKeepsListeningThroughLongGaps() {
        let start = ContinuousClock.now
        var clock = SharingTimeout(period: .never, now: start)
        for seconds in [120, 151, 301, 1_801, 3_601, 86_400] {
            #expect(!clock.expired(speaking: false, now: start + .seconds(seconds)))
        }
        clock.activity(now: start + .seconds(86_401))
        #expect(!clock.expired(speaking: true, now: start + .seconds(172_800)))
    }

    @Test func savedPeriodAppliesToTheNextSession() throws {
        let name = "SharingTimeoutTests." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let key = SharingTimeout.preferenceKey
        #expect(SharingTimeout.savedPeriod(in: defaults) == .never)
        let start = ContinuousClock.now
        for period in SharingTimeout.Period.allCases {
            defaults.set(period.rawValue, forKey: key)
            let saved = SharingTimeout.savedPeriod(in: defaults)
            #expect(saved == period)
            let session = SharingTimeout(period: saved, now: start)
            defaults.set(0, forKey: key)
            guard period != .never else { continue }
            let limit = start + .seconds(period.rawValue * 60)
            #expect(!session.expired(speaking: false, now: limit - .milliseconds(1)))
            #expect(session.expired(speaking: false, now: limit))
            let next = SharingTimeout(period: SharingTimeout.savedPeriod(in: defaults), now: start)
            #expect(!next.expired(speaking: false, now: limit))
        }
        for invalid in [-1, 3, 120, Int.max] {
            defaults.set(invalid, forKey: key)
            #expect(SharingTimeout.savedPeriod(in: defaults) == SharingTimeout.defaultPeriod)
        }
    }

    @Test func backgroundSoundHasBoundedGrace() {
        let start = ContinuousClock.now
        let clock = SharingTimeout(period: .two, now: start)
        #expect(!clock.expired(speaking: false, now: start + .seconds(119)))
        #expect(clock.expired(speaking: false, now: start + .seconds(120)))
        #expect(!clock.expired(speaking: true, now: start + .seconds(120)))
        #expect(clock.expired(speaking: true, now: start + .seconds(150)))
    }

    @Test func realActivityRenewsSharing() {
        let start = ContinuousClock.now
        var clock = SharingTimeout(period: .two, now: start)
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
