import AVFoundation
import Foundation
import MuseLink

/// Talking to the assistant during a session. Phone control does not depend on it: when voice fails, only voice stops.
@MainActor @Observable
final class MuseTalk {
    enum Phase { case off, starting, on }

    @ObservationIgnored private var inputMeter = Waveform()
    @ObservationIgnored private(set) var inputWaveform: UInt64 = 0

    private func resetMeter() {
        inputMeter = Waveform()
        inputWaveform = 0
    }

    private(set) var phase = Phase.off {
        didSet {
            if phase != .on { hearsNothing = false; timing = SpeechTiming(); resetMeter() }
            if phase != oldValue { updateActivity() }
        }
    }
    private(set) var note = ""
    /// iOS delivers nothing but silence, which a person speaking would not know.
    private(set) var hearsNothing = false
    /// Nothing is heard or played while this is set.
    var muted = false {
        didSet {
            guard muted != oldValue else { return }
            resetMeter()
            updateActivity()
            if !muted && !recoveringPhone { sharingTimeout.activity() }
            timing = SpeechTiming()
            speech.reset()
            overlapsSpeaker = false
            audio.interrupt()
            appleVoice?.interrupt()
            guard muted, link.dropUnsent() else { return }
            waitingSince = nil
            note = link is AppleAssistant ? "Stopped because you paused. Check the screen." : "Your last request wasn’t sent, because you paused."
        }
    }
    /// The newest answer in text during this session.
    private(set) var reply = ""
    /// Something was said to Muse in Quiet, and it hasn't answered yet.
    private(set) var isWaiting = false
    var style: MuseStyle {
        didSet {
            guard style != oldValue, assistant == .muse else { return }
            UserDefaults.standard.set(style.rawValue, forKey: MuseStyle.key)
            guard phase != .off else { return }
            note = ""
            reply = ""
            waitingSince = nil
            speech.reset()
            overlapsSpeaker = false
            // The messages stay open in a call, so that an answer still on its way arrives.
            if style == .quiet {
                hangUp()
                Task { await replies.requestNotifications() }
            }
            phase = .starting
            tick()
        }
    }

    @ObservationIgnored private let link: any AssistantLink
    @ObservationIgnored private let assistant: Assistant
    @ObservationIgnored private let replies: AssistantReplies
    @ObservationIgnored private var name: String { assistant.name }
    @ObservationIgnored private let audio = MuseAudio()
    let appleVoice: SpokenReplies?
    @ObservationIgnored private var calling = false
    /// Changes when a call is given up here, so that its last events are not taken for the next one's.
    @ObservationIgnored private var currentCall = UUID()
    @ObservationIgnored private var messaging = false
    @ObservationIgnored private var currentMessages = UUID()
    @ObservationIgnored private var recoveringPhone = false
    @ObservationIgnored private var microphoneIsOpen = false
    @ObservationIgnored private var speech = MuseSpeech()
    @ObservationIgnored private var overlapsSpeaker = false
    @ObservationIgnored private var waitingSince: Date? {
        didSet {
            isWaiting = waitingSince != nil
            if waitingSince == nil { asked = nil }
        }
    }
    private static let longestWait = 120.0
    @ObservationIgnored private var listeningSince: Date?
    /// Calls in a row that were lost soon after they started.
    @ObservationIgnored private var losses = 0
    private static let mostLosses = 3
    private static let soon = 30.0
    @ObservationIgnored let activity = SessionActivity()
    @ObservationIgnored let times: MuseTimes
    /// The last request, until Muse has used the phone or answered.
    @ObservationIgnored private var asked: ContinuousClock.Instant?
    @ObservationIgnored private var firstCommandPending = false
    @ObservationIgnored private var timing = SpeechTiming()
    @ObservationIgnored private var sharingTimeout = SharingTimeout()

    var sharingExpired: Bool {
        let speaking = style == .quiet ? speech.isSpeaking : timing.recentSpeech(at: ProcessInfo.processInfo.systemUptime)
        return sharingTimeout.expired(speaking: phase == .on && !muted && speaking)
    }
    @ObservationIgnored private var report = Report()
    @ObservationIgnored private var saved = Report()
    @ObservationIgnored private var lastSave: Date?

    init(link: any AssistantLink, assistant: Assistant, times: MuseTimes) {
        self.link = link
        self.assistant = assistant
        self.times = times
        replies = assistant.replies
        let speechKey = assistant == .cloud ? "skymuse.cloud.speakReplies" : "skymuse.apple.speakReplies"
        appleVoice = link is AppleAssistant ? SpokenReplies(key: speechKey) : nil
        // Apple sends messages even when the local voice reads them aloud.
        style = assistant == .muse ? MuseStyle.current : .quiet
        (link as? AppleAssistant)?.silenceReply = { [weak self] in self?.appleVoice?.interrupt() }
    }

    /// Keep arbitrary failure messages out of the diagnostic report.
    enum EndCause: String {
        case userStop, viewDisappeared, phoneDisconnected, sharingEnded, inactivity, rejected, startup, cellularRestart
        case microphoneDenied, microphoneInterrupted, microphoneStartup, voiceLost, voiceFinished, voiceRefused
    }

    func prepareReport() {
        report = Report()
        times.reset()
    }

    /// Opens the microphone. The call itself starts once Muse is connected. Call it with the app in front.
    func start() async {
        guard phase == .off, !recoveringPhone else { return }
        sharingTimeout.activity()
        phase = .starting
        note = ""
        losses = 0
        reply = ""
        waitingSince = nil
        listeningSince = nil
        speech = MuseSpeech(pausePolicy: assistant == .apple ? .onDevice : assistant == .cloud ? .clauses : .standard)
        overlapsSpeaker = false
        prepareReport()
        asked = nil
        firstCommandPending = false
        if style == .quiet { await replies.requestNotifications() }
        guard phase == .starting, !Task.isCancelled else { return }
        let allowed = await AVAudioApplication.requestRecordPermission()
        guard phase == .starting, !Task.isCancelled else { return }
        guard allowed else {
            phase = .off
            report.end = EndCause.microphoneDenied.rawValue
            save()
            note = "To talk to \(name) here, allow the microphone for Inky in Settings." + (assistant == .muse ? " You can still ask in the Muse app." : "")
            return
        }
        do {
            try audio.start(onSound: { [weak self] in self?.heard($0) }, onInterruption: { [weak self] in
                self?.speech.reset()
                self?.overlapsSpeaker = false
                self?.timing = SpeechTiming()
                self?.appleVoice?.interrupt()
            }, onFailure: { [weak self] in
                self?.fail(.microphoneInterrupted, "Another app or a call took the microphone. Tap Talk to \(self?.name ?? "Muse") to continue.")
            })
            microphoneIsOpen = true
            appleVoice?.begin()
        } catch { fail(.microphoneStartup, "The microphone didn’t start. Tap Talk to \(name) to try again.") }
    }

    /// Keep the microphone open but discard input until the new phone connection is usable.
    func suspendForPhoneRecovery() {
        guard !recoveringPhone else { return }
        recoveringPhone = true
        if phase != .off { phase = .starting }
        currentMessages = UUID()
        hangUp()
        appleVoice?.interrupt()
        link.endMessages()
        messaging = false
        muted = true
        speech.reset()
        overlapsSpeaker = false
        listeningSince = nil
        waitingSince = nil
        firstCommandPending = false
        reply = ""
        save()
    }

    func resumeAfterPhoneRecovery(paused: Bool) {
        guard recoveringPhone else { return }
        // Reconnecting is not user activity. Keep the original sharing deadline.
        muted = paused
        recoveringPhone = false
        if !sharingExpired { tick() }
    }

    /// Called about twice a second during a session.
    func tick() {
        if phase == .starting, !recoveringPhone, !muted, microphoneIsOpen, link.state == .connected {
            if style == .quiet { converse() } else if !calling { call() }
        }
        if phase == .on, !muted, !report.heardSound, let listeningSince {
            hearsNothing = Date().timeIntervalSince(listeningSince) > 6
        }
        if let since = waitingSince, Date().timeIntervalSince(since) > Self.longestWait {
            waitingSince = nil
            note = "\(name) hasn’t answered yet. You can ask again."
        }
        // This runs for every picture, and the counts change with each.
        if lastSave.map({ Date().timeIntervalSince($0) > 2 }) ?? true { save() }
    }

    /// Quiet: each sentence is sent as a message, and the answer comes back as text. No call is open.
    private func converse() {
        if !messaging {
            let id = UUID()
            currentMessages = id
            messaging = link.startMessages(MuseMessageHandlers(
                said: { [weak self] text in
                    guard let self, currentMessages == id else { return }
                    answered(text)
                },
                ignored: { [weak self] in
                    guard let self, currentMessages == id else { return }
                    report.ignored += 1
                    waitingSince = link.isWorking ? Date() : nil
                    note = "\(name) took that as not meant for it."
                },
                failed: { [weak self] reason in
                    guard let self, currentMessages == id else { return }
                    waitingSince = link.isWorking ? Date() : nil
                    asked = nil
                    note = reason
                    replies.notifyStatus(reason)
                },
                lost: { [weak self] in
                    guard let self, currentMessages == id else { return }
                    messaging = false
                    waitingSince = nil
                    speech.reset()
                    overlapsSpeaker = false
                    // The microphone stays open: behind another app it could not be opened again.
                    if style == .quiet, phase == .on { phase = .starting }
                }))
        }
        guard messaging else { return }
        phase = .on
        listeningSince = listeningSince ?? Date()
    }

    private func answered(_ text: String) {
        if !muted { sharingTimeout.activity() }
        report.replies += 1
        if let asked { times.add("request until answer", since: asked) }
        asked = nil
        firstCommandPending = false
        waitingSince = link.isWorking ? Date() : nil
        note = ""
        reply = text
        if replies.receive(text, activity: muted ? nil : activity) { report.islandReplies += 1 }
        guard phase == .on, !muted else { return }
        appleVoice?.say(text, onPlayback: { [weak self] in self?.notePlayback() }, mute: { [weak self] suppressed in
            // Do not pause the session or cancel queued requests to suppress speaker echo.
            if suppressed {
                self?.speech.reset()
                self?.overlapsSpeaker = true
            }
        })
    }

    private func notePlayback() {
        guard !recoveringPhone, phase == .on, !muted else { return }
        sharingTimeout.activity()
        if let ms = timing.response(at: ProcessInfo.processInfo.systemUptime, playback: true) {
            report.speechToPlaybackMs.append(ms)
            if report.speechToPlaybackMs.count > 32 { report.speechToPlaybackMs.removeFirst() }
        }
    }

    private func call() {
        let id = UUID()
        currentCall = id
        calling = link.startVoice(MuseVoiceHandlers(
            ready: { [weak self] in
                guard let self, currentCall == id, phase != .off else { return }
                phase = .on
                listeningSince = Date()
                report.calls += 1
            },
            sound: { [weak self] pcm in
                guard let self, currentCall == id, phase == .on else { return }
                report.museSeconds += Double(pcm.count / 2) / Double(MuseVoiceFormat.rate)
                guard !muted else { return }
                audio.play(pcm) { notePlayback() }
            },
            said: { [weak self] text in
                guard let self, currentCall == id, phase == .on else { return }
                answered(text)
            },
            interrupted: { [weak self] in
                guard let self, currentCall == id else { return }
                audio.interrupt()
            },
            ended: { [weak self] end in
                guard let self, currentCall == id else { return }
                ended(end)
            }))
    }

    private func hangUp() {
        currentCall = UUID()
        audio.interrupt()
        guard calling else { return }
        calling = false
        link.endVoice()
    }

    private func ended(_ end: MuseVoiceEnd) {
        calling = false
        guard phase != .off else { return }
        switch end {
        case .lost:
            report.end = EndCause.voiceLost.rawValue
            let lasted = listeningSince.map { Date().timeIntervalSince($0) } ?? 0
            listeningSince = nil
            losses = lasted < Self.soon ? losses + 1 : 0
            guard losses < Self.mostLosses else {
                fail(.voiceLost, "Muse keeps dropping the voice call. Phone control is still on. Tap Talk to Muse to try again.")
                return
            }
            // The microphone stays open: behind another app it could not be opened again.
            audio.interrupt()
            phase = .starting
        case .finished:
            report.end = EndCause.voiceFinished.rawValue
            phase = .off
            microphoneIsOpen = false
            note = "The voice call ended. Phone control is still on."
            replies.notifyStatus("Muse stopped listening. Open Inky to talk again.")
            Task { await audio.finish() }
        case .refused(let reason): fail(.voiceRefused, reason)
        }
        save()
    }

    private func heard(_ pcm: Data) {
        guard phase == .on else { return }
        if !muted && !pcm.isEmpty {
            inputWaveform = pcm.withUnsafeBytes { bytes in
                let samples = bytes.bindMemory(to: Int16.self)
                return waveformAppendMuse(&inputMeter, samples.baseAddress, samples.count)
            }
        }
        report.microphoneSeconds += Double(pcm.count / 2) / Double(MuseVoiceFormat.rate)
        if !report.heardSound, pcm.contains(where: { $0 != 0 }) {
            report.heardSound = true
            hearsNothing = false
        }
        if style == .quiet {
            guard !muted else { return }
            if let appleVoice {
                timing.pcm(pcm, now: ProcessInfo.processInfo.systemUptime, playing: appleVoice.speakerMuted)
                if appleVoice.speakerMuted { overlapsSpeaker = true }
            }
            let sentence = speech.feed(pcm)
            if speech.isSpeaking, !overlapsSpeaker, appleVoice?.playing == true { appleVoice?.interrupt() }
            if overlapsSpeaker {
                if let sentence {
                    (link as? AppleAssistant)?.transcribe(sentence, duringSpeaker: true)
                }
                // Never include the speaker tail or pre-roll in a new request.
                if appleVoice?.speakerMuted != true, !speech.isSpeaking {
                    speech.reset()
                    overlapsSpeaker = false
                }
                return
            }
            guard let sentence else { return }
            note = ""
            reply = ""
            waitingSince = Date()
            report.messages += 1
            // Several sentences in a row count from the first.
            if asked == nil {
                asked = .now
                firstCommandPending = true
            }
            // Local transcription may reject this audio. Only accepted work or a reply renews sharing.
            if !(link is AppleAssistant) { sharingTimeout.activity() }
            link.say(sentence)
            return
        }
        // Muse needs to hear quiet to know that a sentence is over.
        if !muted {
            timing.pcm(pcm, now: ProcessInfo.processInfo.systemUptime, playing: audio.hasQueuedPlayback)
        }
        link.speak(muted ? Data(count: pcm.count) : pcm)
    }

    /// Counts what Muse asked of the phone while it could be talked to.
    func noteCommand() {
        guard !recoveringPhone else { return }
        if !muted { sharingTimeout.activity() }
        if phase == .on { report.commands += 1 }
        if phase == .on, !muted, style == .call || (link is AppleAssistant && firstCommandPending),
           let ms = timing.response(at: ProcessInfo.processInfo.systemUptime, playback: false) {
            report.speechToCommandMs.append(ms)
            if report.speechToCommandMs.count > 32 { report.speechToCommandMs.removeFirst() }
        }
        if firstCommandPending, let asked { times.add("request until first command", since: asked) }
        firstCommandPending = false
    }

    /// Kept apart, so that the cause is known afterwards.
    func noteTrouble(_ trouble: MusePhone.Trouble) {
        switch trouble {
        case .sharing: report.sharingLost += 1
        case .phone: report.phoneLost += 1
        case .touch: report.touchLost += 1
        }
    }

    private func fail(_ cause: EndCause, _ reason: String) {
        phase = .off
        note = reason
        report.end = cause.rawValue
        appleVoice?.finish()
        audio.stop()
        microphoneIsOpen = false
        hangUp()
        replies.notifyStatus(reason)
        save()
    }

    private func updateActivity() {
        if phase == .off { activity.update(.voiceOff) }
        else if muted { activity.update(.paused) }
        else { activity.update(phase == .on ? .sharing : .ready) }
    }

    func startActivity(backgrounded: Bool) {
        activity.setBackgrounded(backgrounded)
        activity.start(assistant: assistant)
        updateActivity()
        if activity.isActive { report.islandStarts += 1 }
        save()
    }

    /// Immediate. Nothing is heard or sent after it.
    func stop(_ cause: EndCause) {
        activity.end()
        let wasOn = phase != .off
        recoveringPhone = false
        currentMessages = UUID()
        phase = .off
        note = ""
        reply = ""
        waitingSince = nil
        appleVoice?.finish()
        audio.stop()
        microphoneIsOpen = false
        replies.clearNotifications()
        hangUp()
        link.endMessages()
        messaging = false
        report.sessionEnd = cause.rawValue
        if wasOn || report.end.isEmpty { report.end = cause.rawValue }
        save()
    }

    // MARK: - Diagnosis

    /// Counts only: no sound, words or names.
    private struct Report: Codable, Equatable {
        var assistant = ""
        var calls = 0, messages = 0, ignored = 0, commands = 0, replies = 0
        var islandStarts = 0, islandReplies = 0
        var sharingLost = 0, phoneLost = 0, touchLost = 0
        var heardSound = false
        var speechToPlaybackMs: [Int] = [], speechToCommandMs: [Int] = []
        var microphoneSeconds = 0.0, museSeconds = 0.0
        var end = "", sessionEnd = ""
        var times: [String: MuseTimes.Step] = [:]
    }

    private func save() {
        report.times = times.steps
        report.assistant = assistant.rawValue
        guard report != saved else { return }
        saved = report
        lastSave = Date()
        let folder = URL.applicationSupportDirectory.appending(path: "Muse")
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try JSONEncoder().encode(report).write(to: folder.appending(path: "last-voice.json"), options: [.atomic, .completeFileProtection])
        } catch { print("Inky could not save the voice counts.") }
    }
}
