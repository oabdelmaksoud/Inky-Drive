import Foundation
import Testing
@testable import MuseLink

struct VoiceInterruptionTests {
    @Test func correctionReplacesOnlyAnExplicitSingleAction() {
        var policy = VoiceInterruption()
        #expect(policy.hear("Stop, open WhatsApp instead.", duringSpeaker: false, now: 0) == .replace("open WhatsApp"))
        #expect(policy.hear("Wait, I meant Mohamed.", duringSpeaker: false, now: 1) == .clarify)
        #expect(policy.hear("Stop the timer", duringSpeaker: false, now: 2) == .request)
        #expect(policy.hear("Don't stop", duringSpeaker: false, now: 3) == .request)
        #expect(policy.hear("Stop it", duringSpeaker: false, now: 4) == .stop)
    }

    @Test func onlyAFreshExplicitCorrectionCanResumeAndOnlyOnce() {
        var policy = VoiceInterruption()
        #expect(policy.hear("Wait, tap Mohamed instead", duringSpeaker: false, now: 2) == .hold)
        #expect(policy.hear("Continue", duringSpeaker: false, now: 10) == .replace("tap Mohamed"))
        #expect(policy.hear("Continue", duringSpeaker: false, now: 11) == .clarify)
        #expect(policy.hear("Wait, open Mail", duringSpeaker: false, now: 12) == .hold)
        #expect(policy.hear("Resume", duringSpeaker: false, now: 32) == .clarify)
        #expect(policy.hear("Please pause, go back", duringSpeaker: false, now: 33) == .hold)
        #expect(policy.hear("Open Clock", duringSpeaker: false, now: 34) == .request)
        #expect(policy.hear("Resume", duringSpeaker: false, now: 35) == .clarify)
    }

    @Test func speakerOverlapCanOnlyStop() {
        var policy = VoiceInterruption()
        #expect(policy.hear("Wait, tap Send", duringSpeaker: false, now: 0) == .hold)
        for phrase in ["Continue", "Approve", "Yes", "Tap Send"] {
            #expect(policy.hear(phrase, duringSpeaker: true, now: 1) == .ignore)
        }
        #expect(policy.hear("Stop, tap Send", duringSpeaker: true, now: 2) == .stop)
        #expect(policy.hear("Continue", duringSpeaker: false, now: 3) == .clarify)
    }

    private func windows(_ count: Int, level: Int16) -> Data {
        let samples = Array(repeating: level.littleEndian, count: count * MuseSpeech.block)
        return samples.withUnsafeBytes { Data($0) }
    }

    @Test func quietEndingsSustainSpeechButCannotStartIt() {
        var speech = MuseSpeech()
        #expect(speech.feed(windows(80, level: 330)) == nil)
        #expect(!speech.isSpeaking)
        #expect(speech.feed(windows(30, level: 2000)) == nil)
        #expect(speech.feed(windows(60, level: 330)) == nil)
        #expect(speech.isSpeaking)
        #expect(speech.feed(windows(54, level: 0)) == nil)
        #expect(speech.feed(windows(1, level: 0)) != nil)
    }

    @Test func longerRequestsTolerateMidSentencePauses() {
        var speech = MuseSpeech()
        #expect(speech.feed(windows(120, level: 2000)) == nil)
        #expect(speech.feed(windows(70, level: 0)) == nil)
        #expect(speech.feed(windows(40, level: 2000)) == nil)
        #expect(speech.feed(windows(80, level: 0)) != nil)
    }
}
