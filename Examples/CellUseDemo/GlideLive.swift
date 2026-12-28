import AVFoundation
import MuseLink
import UIKit
import UserNotifications
import CellUse
import DeviceHubClient
import DeviceHubCore
import DeviceHubMedia
import Foundation
@preconcurrency import WebRTC

extension RemoteDisplayFrame {
    var glideGeometry: GlideScreenGeometry? {
        let geometry = GlideScreenGeometry(nativePixels: metadata.pixelSize, orientation: metadata.orientation)
        return geometry.matchesScreenshot(width: image.width, height: image.height) ? geometry : nil
    }
}

// A lease covers Swift queueing, native delivery and any awaited input cleanup.
// Never reuse the lease across calls, even when the phone transport survives.
@MainActor private final class CallInputLease {
    private var sealed = false
    private var pending = 0

    func begin() -> Bool {
        guard !sealed else { return false }
        pending += 1
        return true
    }

    func complete() { pending -= 1 }

    func sealForStop() -> Bool {
        guard !sealed else { return false }
        sealed = true
        return pending == 0
    }
}

private struct IncomingEvent: Sendable {
    let data: Data
    let arrival: Double
}

private struct IncomingFeedback: Sendable {
    let feedback: FastFeedback
    let arrival: Double
}

private final class Events: NSObject, RTCDataChannelDelegate {
    let stream: AsyncStream<IncomingEvent>
    let feedbackStream: AsyncStream<IncomingFeedback>
    private let sink: AsyncStream<IncomingEvent>.Continuation
    private let feedbackSink: AsyncStream<IncomingFeedback>.Continuation
    override init() {
        (stream,sink) = AsyncStream.makeStream(of:IncomingEvent.self,bufferingPolicy:.bufferingOldest(128))
        (feedbackStream,feedbackSink) = AsyncStream.makeStream(of:IncomingFeedback.self,bufferingPolicy:.bufferingOldest(256))
        super.init()
    }
    func dataChannelDidChangeState(_ dataChannel: RTCDataChannel) {
        if dataChannel.readyState == .closed {
            sink.finish()
            feedbackSink.finish()
        }
    }
    func dataChannel(_ dataChannel: RTCDataChannel, didReceiveMessageWith buffer: RTCDataBuffer) {
        let arrival = ProcessInfo.processInfo.systemUptime
        if let fast = ReplyPipeline.extractFastFeedback(from:buffer.data) {
            if case .ignore = fast { return }
            if case .dropped = feedbackSink.yield(IncomingFeedback(feedback:fast,arrival:arrival)) {
                if case .inkBatch = fast {
                    if case .dropped = sink.yield(IncomingEvent(data:buffer.data,arrival:arrival)) { sink.finish() }
                }
            }
            return
        }
        if case .dropped = sink.yield(IncomingEvent(data:buffer.data,arrival:arrival)) { sink.finish() }
    }
    func finish() {
        sink.finish()
        feedbackSink.finish()
    }
}

@MainActor @Observable final class GlideLive {
    let speech = SpokenReplies()
    let mediaQuiet = MediaQuiet()
    private static let ssl: Void = { RTCInitializeSSL() }()
    @ObservationIgnored private var capture: SkydiveAudio?
    var inputWaveform: UInt64 { capture?.waveformSnapshot ?? 0 }
    @ObservationIgnored private var callFactory: RTCPeerConnectionFactory?
    @ObservationIgnored private var peerPrep: PeerPrep?
    private(set) var active = false
    private(set) var connected = false
    @ObservationIgnored private var recordedFirstPhoneAction = false
    private(set) var message = ""
    private(set) var note: SessionNote?
    private(set) var unreadUpdate: SessionNote?

    private(set) var drawing: ScreenDrawing?
    private var drawingTime = -Double.infinity
    private var drawingTransition: UUID?
    private var drawingAction = Date.distantPast
    private var drawingRevision: UInt64?
    private(set) var drawingIsLatest = false
    private static let drawingHint = SessionNote(.reply,"Tap to view the marked screen.")

    func clearDrawing() {
        drawing = nil
        drawingIsLatest = false
        drawingTime = ProcessInfo.processInfo.systemUptime
        if let hint = Self.drawingHint { activity.dismissPreview(hint) }
    }

    private func applyInk(_ command: InkCommand, arrival: Double) -> Bool {
        if command.isClear {
            if arrival >= drawingTime {
                clearDrawing()
                drawingTime = arrival
            }
            return true
        }
        guard let mark = command.drawing else { return command.note != nil }
        guard !checking, !recoveringPhone, !actionInFlight, !touching, feedback.pending == nil,
              arrival >= drawingTime,
              arrival >= inputSince, let model = frameModel, leftApp == model.backgrounded,
              let device, device.id == model.session?.id, let frame = model.latestFrame,
              frame.metadata.receivedAt > max(shareAfter, lastAction), valid(frame) else { return false }
        let pixels = CGSize(width:cursor.width, height:cursor.height)
        guard ScreenDrawing.accepts(mark,in:pixels) else { return false }
        let append = drawingTransition == transition && drawingRevision == inputRevision &&
            drawingAction == lastAction && drawing?.pixels == pixels && arrival - drawingTime < 4 &&
            (drawing?.image != nil) == leftApp
        if !append {
            drawingTransition = transition
            drawingAction = lastAction
            drawingRevision = inputRevision
            drawing = ScreenDrawing(image:leftApp ? frame.image : nil, pixels:pixels, strokes:[])
        }
        guard let count = drawing?.strokes.count, count < 32 else { return false }
        drawing?.strokes.append(mark)
        drawingTime = arrival
        sharingTimeout.activity()
        if leftApp, !append || !drawingIsLatest, let hint = Self.drawingHint {
            drawingIsLatest = true
            let requested = activity.requestReply(hint)
            if !requested && bannersAvailable && SessionNotifications.preferred { deliverNotification(hint) }
        }
        return true
    }

    private var alertID = UUID()

    func markUpdateRead() {
        alertID = UUID()
        unreadUpdate = nil
        activity.setMissedUpdate(false)
    }

    private var recovery = ScreenRecovery()
    private var rejectedView = RejectedViewRefresh()
    private var editBarrier = EditBarrier()
    @ObservationIgnored private var editHint: Task<Void,Never>?

    private func deferEditHint() {
        guard editHint == nil else { return }
        let session = generation
        editHint = Task { [weak self] in
            do { try await Task.sleep(for:.seconds(7)) } catch { return }
            guard !Task.isCancelled, let self, self.generation == session else { return }
            self.editHint = nil
            guard self.streaming, !self.checking, !self.paused, !self.recoveringPhone,
                  self.displayCapture?.usable == true,
                  self.note == nil || self.note?.kind == .progress else { return }
            self.display(SessionNote(.help,"I couldn’t finish editing. Check the field and try again."))
        }
    }

    private var keyFailures = RepeatedFailure()
    private var lastHelp: (text:String, time:Double)?
    private var lastServerReplyAt = -Double.infinity
    private var noteExpiry: Task<Void,Never>?
    private var acceptingNotesSince = Double.infinity

    private func display(_ next: SessionNote?, arrival: Double? = nil) {
        guard streaming else { return }
        let now = ProcessInfo.processInfo.systemUptime
        if ReplyPipeline.shouldIgnoreDisplay(
            incoming:next,
            current:note,
            isLocal:arrival == nil,
            sinceLastServerReply:now - lastServerReplyAt
        ) { return }
        if let next, next.kind == .help, arrival == nil {
            if let lastHelp, lastHelp.text == next.text, now - lastHelp.time < 15 { return }
            lastHelp = (next.text,now)
        }
        guard note != next || arrival != nil else { return }
        let start = ProcessInfo.processInfo.systemUptime
        noteExpiry?.cancel()
        note = next
        if let next, next.needsAlert, arrival != nil {
            sharingTimeout.activity()
            lastServerReplyAt = start
            let session = generation
            var mutedByReply = false
            mediaQuiet.beginReply()
            if !mediaQuiet.permitsSpeech && speech.enabled { diagnostics.quietReply() }
            speech.say(next.text, mediaQuiet: mediaQuiet, onPlayback: { [weak self] in
                guard let self, self.generation == session, self.streaming else { return }
                self.measureResponse(at: ProcessInfo.processInfo.systemUptime, playback: true)
            }) { [weak self, weak track = microphone] muted in
                guard let self, self.generation == session, self.streaming,
                      let track, self.microphone === track else { return }
                if muted {
                    mutedByReply = track.isEnabled
                    track.isEnabled = false
                } else if mutedByReply && !self.needsUnmute {
                    if AVAudioApplication.shared.isInputMuted {
                        self.pauseForMutedInput()
                    } else {
                        track.isEnabled = true
                    }
                }
            }
        }
        var islandRequested: Bool?
        if let next, next.kind == .progress { activity.showProgress(next.text) }
        if let next, next.showsInLiveActivity {
            let preview = next.preview
            if next.needsAlert {
                drawingIsLatest = false
                // Only flag known delivery failures. ActivityKit doesn't report expansion.
                markUpdateRead()
                let sendingBanner = ReplyPipeline.shouldNotify(next, backgrounded:leftApp,
                    bannersAvailable:bannersAvailable, enabled:SessionNotifications.preferred)
                let expand = ReplyPipeline.shouldExpandActivity(next, backgrounded:leftApp)
                let requested = expand && requestIslandAlert(next, bannerUnavailable:!sendingBanner)
                islandRequested = requested
                if !expand { activity.update(.feedback(preview)) }
                if sendingBanner && !requested { deliverNotification(next) }
            } else {
                activity.update(.feedback(preview))
            }
        } else if next == nil {
            activity.update(audioReady ? .sharing : .ready)
        }
        diagnostics.record(.feedback,.processed,since:start,arrival:arrival,
            notice:next.flatMap { GlideReport.Notice(rawValue:$0.kind.rawValue) } ?? .cleared,
            islandRequested:islandRequested)
        guard let next else { return }
        let lifetime: Int = switch next.kind {
        case .reply: 24
        case .done, .help: 18
        case .progress: 5
        }
        noteExpiry = Task { [weak self] in
            do { try await Task.sleep(for:.seconds(lifetime)) } catch { return }
            self?.display(nil)
        }
    }

    private static let notificationID = "skyphone-session-latest"
    private(set) var bannersAvailable = false
    @ObservationIgnored private var notificationTask: Task<Void,Never>?
    @ObservationIgnored private var permissionTask: Task<Void,Never>?

    private func prepareNotifications() {
        permissionTask?.cancel()
        permissionTask = Task { [weak self] in
            let settings = await UNUserNotificationCenter.current().notificationSettings()
            guard !Task.isCancelled else { return }
            self?.bannersAvailable = SessionNotifications.canShowBanner(settings)
        }
    }

    func returnedToApp() {
        background(false)
        clearSessionNotification()
        prepareNotifications()
    }

    private func clearSessionNotification() {
        alertID = UUID()
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers:[Self.notificationID])
        center.removeDeliveredNotifications(withIdentifiers:[Self.notificationID])
    }

    @discardableResult
    private func requestIslandAlert(_ update: SessionNote, bannerUnavailable: Bool) -> Bool {
        let requested = activity.requestReply(update.preview)
        if ReplyPipeline.shouldBadge(update, backgrounded:leftApp, activityRequested:requested, bannerUnavailable:bannerUnavailable) {
            unreadUpdate = update
            activity.setMissedUpdate(true)
        }
        return requested
    }

    private func deliverNotification(_ update: SessionNote) {
        let id = alertID
        let previous = notificationTask
        // Serialize additions so a slow older request can't replace the newest reply.
        notificationTask = Task { [weak self] in
            await previous?.value
            guard let self, self.leftApp, self.alertID == id else { return }
            let center = UNUserNotificationCenter.current()
            let content = UNMutableNotificationContent()
            content.title = SessionActivity.alertTitle(for:update.kind)
            content.body = update.preview.text
            if !AVAudioSession.sharedInstance().isOtherAudioPlaying { content.sound = .default }
            content.interruptionLevel = .timeSensitive
            let request = UNNotificationRequest(identifier:Self.notificationID, content:content, trigger:nil)
            do {
                try await center.add(request)
                // The user may have returned or stopped while add was in flight.
                if self.alertID != id {
                    center.removePendingNotificationRequests(withIdentifiers:[Self.notificationID])
                    center.removeDeliveredNotifications(withIdentifiers:[Self.notificationID])
                }
            } catch {
                guard self.leftApp, self.alertID == id else { return }
                self.requestIslandAlert(update, bannerUnavailable:true)
            }
        }
    }

    private func clearNotes() {
        editHint?.cancel()
        editHint = nil
        clearDrawing()
        keyFailures.reset()
        recovery = ScreenRecovery()
        lastHelp = nil
        lastServerReplyAt = -Double.infinity
        acceptingNotesSince = .infinity
        noteExpiry?.cancel()
        noteExpiry = nil
        note = nil
    }
    private(set) var issue: ControlIssue? {
        didSet { activity.setIssue(issue) }
    }
    private(set) var inputs = 0
    @ObservationIgnored private let activity = SessionActivity()
    private var run: Task<Void,Never>?
    private var pump: Task<Void,Never>?
    private var feedbackPump: Task<Void,Never>?
    private var heartbeat: Task<Void,Never>?
    @ObservationIgnored private var timing = SpeechTiming()
    @ObservationIgnored private var sharingTimeout = SharingTimeout()
    @ObservationIgnored private var timingMonitor: Task<Void,Never>?
    private var audioMonitor: Task<Void,Never>?
    private(set) var audioReady = false
    private(set) var quietInput = false
    private weak var frameModel: ProbeModel?
    private var peer: RTCPeerConnection?
    private var channel: RTCDataChannel?
    private var events: Events?
    private var cursor = GlideCursor(width:720,height:1560)
    @ObservationIgnored private var replies: CommandReplies?
    private var callRecovery = CallRecovery()
    private var receipts: [String:[String:Any]] = [:]
    @ObservationIgnored let diagnostics = GlideDiagnostics()
    @ObservationIgnored private let frameGate = SignalGate()
    @ObservationIgnored private var audioObserver: NSObjectProtocol?
    private var connection = SessionConnection()
    private var failure: GlideReport.End = .connectionFailed
    private var origin = 0.0
    private var frameTime = Date.distantPast
    private var lastAction = Date.distantPast
    private var checking = false
    private var inputLease = CallInputLease()
    private var generation = UUID()
    private var allowsTransactions = false
    private var allowsExtreme = false
    private var extremeActive: Bool {
        allowsExtreme && allowsTransactions &&
        UserDefaults.standard.bool(forKey: TransactionPermission.chatGPTKey) &&
        UserDefaults.standard.bool(forKey: TransactionPermission.chatGPTExtremeKey)
    }
    private var device: DeviceSession?
    private var recoveringPhone = false
    private var screenGeometry: GlideScreenGeometry?
    private var inputSince = 0.0
    private var inputRevision: UInt64 = 0
    @ObservationIgnored private let launcher = PairedLauncher()
    private var failedLaunches = Set<QuickLaunch>()
    @ObservationIgnored private var displayCapture: LiveDisplayCapture?
    @ObservationIgnored private var displayCaptureFrame: RemoteDisplayFrame?
    private var awaitingPicker = false
    private var displayCaptureRevision: UInt64 = 0
    private var displayCapturePreviewOnly = false
    private var leftApp = false
    private var shareAfter = Date.distantFuture

    private(set) var paused = false
    private(set) var failedInputs = 0
    private var transition = UUID()
    private var microphone: RTCAudioTrack?
    private var contactTimeout: Task<Void,Never>?
    private var actionInFlight = false
    private var publishedSample = ScreenSample()
    private var dragReference: ScreenSample?
    private var confirmation: ScreenConfirmation?
    @ObservationIgnored private var previousLaunchFrame: RemoteDisplayFrame?
    private var confirmedAction: Date?
    private var feedback = NavigationFeedback()
    private var contactStart = 0.0
    private var lastMovement = 0.0
    private var touching = false

    private func cancelContact() {
        contactTimeout?.cancel()
        contactTimeout = nil
        dragReference = nil
        guard touching || cursor.dragStart != nil else { return }
        cursor = GlideCursor(width:cursor.width,height:cursor.height)
        transition = UUID()
        frameGate.signal()
        let lease = inputLease
        if touching, let device, lease.begin() {
            Task {
                defer { lease.complete() }
                try? await device.command(.releaseAllInput)
            }
        }
        touching = false
    }

    private func resetTouchTimeout() {
        contactTimeout?.cancel()
        contactTimeout = Task { [weak self] in
            do { try await Task.sleep(for:.seconds(6)) } catch { return }
            self?.cancelContact()
        }
    }


    private weak var usageAccount: GlideAccount?
    private var armed = false
    var streaming: Bool { connected && armed }

    private(set) var needsUnmute = false

    func resumeFromButton(_ model: ProbeModel) {
        guard paused else { return }
        if needsUnmute {
            do { try AVAudioApplication.shared.setInputMuted(false) }
            catch { message = "Couldn’t unmute Inky."; return }
        }
        resume(model)
    }

    func resume(_ model: ProbeModel) {
        guard connected, !leftApp, !armed, !model.backgrounded,
              let device, model.session?.id == device.id else { return }
        transition = UUID()
        needsUnmute = false
        paused = false
        armed = true
        shareAfter = Date()
        frameTime = .distantPast
        do {
            if !speech.enabled && AVAudioSession.sharedInstance().category == .record { try PhoneMic.activate() }
            else { try Self.activateAudio() }
        } catch { audioFailed(); return }
        mediaQuiet.start { [weak self] quiet in
            guard let self else { return }
            diagnostics.mediaQuiet(quiet)
            capture?.silenceOutput = quiet
            if quiet { speech.interrupt() }
        }
        microphone?.isEnabled = true
        guard capture?.startCapture() == true else {
            recordInput()
            audioFailed()
            return
        }
        speech.begin()
        diagnostics.sharing(true)
        displayCapture?.publishWandFrames(!recoveringPhone)
        acceptingNotesSince = ProcessInfo.processInfo.systemUptime
        sharingTimeout.activity()
        issue = nil
        activity.ensureActive()
        activity.update(.ready)
        monitorAudio()
    }

    private func recordInput() {
        guard let capture else { return }
        let session = AVAudioSession.sharedInstance()
        diagnostics.route(muted:AVAudioApplication.shared.isInputMuted,
                          builtIn:session.currentRoute.inputs.contains { $0.portType == .builtInMic },
                          recordingOnly:session.category == .record, signal:capture.hasSignal,
                          voiceProcessing:capture.voiceProcessingActive)
        diagnostics.input(frames:Int(capture.inputFrames), forwarded:Int(capture.deliveredFrames),
                          signal:capture.hasSignal, status:capture.lastStatus)
    }

    private func pauseForMutedInput() {
        pause()
        issue = .muted
        needsUnmute = true
        message = "Inky’s microphone is muted."
    }

    private func measureResponse(at time: Double, playback: Bool) {
        if let ms = timing.response(at: time, playback: playback) {
            diagnostics.speechLatency(ms, playback: playback)
        }
    }

    private func monitorAudio() {
        timingMonitor?.cancel()
        timing = SpeechTiming()
        // The capture meter holds five 20 ms windows. Consume each sequence only once.
        timingMonitor = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(60)) } catch { return }
                guard let self, self.streaming, let capture = self.capture else { return }
                let meter = capture.waveformSnapshot
                self.diagnostics.observeLevel(meter)
                self.timing.waveform(meter, now: ProcessInfo.processInfo.systemUptime,
                                     playing: self.speech.playing)
            }
        }
        audioMonitor?.cancel()
        audioReady = false
        quietInput = false
        message = "Starting the microphone…"
        guard let pc = peer else { return }
        audioMonitor = Task {
            var health = AudioHealth(now:ProcessInfo.processInfo.systemUptime)
            while !Task.isCancelled && streaming {
                do { try await Task.sleep(for:.milliseconds(audioReady ? 500 : (quietInput ? 400 : 125))) } catch { return }
                guard !Task.isCancelled, streaming, peer === pc else { return }
                let counters: MediaCounters = await withCheckedContinuation { reply in
                    pc.statistics { report in
                        var sample = MediaCounters()
                        for stat in report.statistics.values {
                            sample.include(type:stat.type,values:stat.values)
                        }
                        reply.resume(returning:sample)
                    }
                }
                guard !Task.isCancelled, streaming, peer === pc else { return }
                recordInput()
                if AVAudioApplication.shared.isInputMuted {
                    pauseForMutedInput()
                    return
                }
                diagnostics.media(audio:counters.audioPackets,video:counters.videoPackets,
                                  seconds:counters.sampledSeconds,energy:counters.energy)
                var measured = counters
                measured.rawSignal = capture?.hasSignal
                measured.deliveredFrames = capture?.deliveredFrames
                measured.nonzeroFrames = capture?.nonzeroFrames
                let action = health.update(measured,now:ProcessInfo.processInfo.systemUptime)
                diagnostics.digitalSilence(health.digitalSilence)
                switch action {
                case .pending: break
                case .flowing:
                    if !audioReady {
                        diagnostics.firstSound()
                        audioReady = true
                        if note == nil { activity.update(.sharing) }
                        quietInput = false
                        message = "What would you like to do?"
                    }
                case .quiet:
                    if !quietInput {
                        audioReady = false
                        quietInput = true
                        message = "Try Voice Memos with Inky closed. If that’s silent too, restart your iPhone."
                    }
                case .noVideo:
                    connection.stage = .videoStream
                    stop("Your screen wasn’t sending. Start a new session to retry.", .connectionFailed)
                    return
                case .restart:
                    audioReady = false
                    quietInput = false
                    speech.finish()
                    timing = SpeechTiming()
                    diagnostics.restartedAudio()
                    message = "Reconnecting the microphone…"
                    microphone?.isEnabled = false
                    capture?.stopCapture()
                    do {
                        try await Task.sleep(for:.milliseconds(250))
                        guard !Task.isCancelled, streaming, peer === pc else { return }
                        try AVAudioSession.sharedInstance().setActive(false)
                        // Keep the alternate microphone recovery path, but permit playback
                        // when possible. If the duplex route fails, prefer working capture.
                        if speech.enabled {
                            do { try PhoneMic.activate(alternate:true, playback:true) }
                            catch { try PhoneMic.activate(alternate:true) }
                        } else {
                            try PhoneMic.activate(alternate:true)
                        }
                        microphone?.isEnabled = true
                        var restarted = capture?.startCapture() == true
                        if !restarted && speech.enabled && AVAudioSession.sharedInstance().category == .playAndRecord {
                            try PhoneMic.activate(alternate:true)
                            restarted = capture?.startCapture() == true
                        }
                        guard restarted else {
                            recordInput()
                            audioFailed()
                            return
                        }
                        speech.begin()
                    } catch {
                        guard !Task.isCancelled, streaming, peer === pc else { return }
                        audioFailed()
                        return
                    }
                case .stalled:
                    audioFailed()
                    return
                }
            }
        }
    }

    private func audioFailed() {
        connection.stage = .audioStream
        stop("The microphone stopped sending audio. Start a new session to retry.", .connectionFailed)
    }

    private func clearObservation() {
        previousLaunchFrame = nil
        publishedSample = ScreenSample()
        confirmation = nil
        confirmedAction = nil
        feedback = NavigationFeedback()
        inputSince = .infinity
    }

    func pause() {
        guard streaming else { return }
        mediaQuiet.stop()
        capture?.silenceOutput = false
        speech.finish()
        launcher.cancelLaunch()
        transition = UUID()
        cancelContact()
        armed = false
        paused = true
        displayCapture?.publishWandFrames(false)
        clearObservation()
        frameGate.signal()
        shareAfter = .distantFuture
        frameTime = .distantPast
        timingMonitor?.cancel(); timingMonitor = nil
        audioMonitor?.cancel(); audioMonitor = nil; audioReady = false
        microphone?.isEnabled = false
        capture?.stopCapture()
        recordInput()
        try? AVAudioSession.sharedInstance().setActive(false,options:.notifyOthersOnDeactivation)
        diagnostics.sharing(false)
        clearNotes()
        issue = nil
        activity.update(.paused)
        message = "Your screen and microphone are off."
    }

    func background(_ value: Bool) {
        guard active, leftApp != value else { return }
        cancelContact()
        leftApp = value
        activity.setBackgrounded(value)
        guard connected else {
            if awaitingPicker { return }
            if value { stop("Connection interrupted. Tap Start sharing again and keep Inky open.", .setupInterrupted) }
            return
        }
        transition = UUID()
        frameGate.signal()
        frameTime = .distantPast
        cursor = GlideCursor(width:cursor.width,height:cursor.height)
        if armed {
            shareAfter = Date()
            inputSince = .infinity
        }
    }

    func stop(_ reason: String = "Session ended.", _ end: GlideReport.End = .stopped, allowCellularRestart: Bool = false) {
        guard active else { return }
        awaitingPicker = false
        peerPrep?.cancel()
        peerPrep = nil
        displayCapture?.close()
        displayCapture = nil
        displayCaptureFrame = nil
        mediaQuiet.stop()
        speech.finish()
        launcher.cancelLaunch()
        if let audioObserver { NotificationCenter.default.removeObserver(audioObserver) }
        audioObserver = nil
        cancelContact()
        let idleAtStop = inputLease.sealForStop()
        recordInput()
        capture?.stopCapture()
        clearNotes()
        let failureIssue: ControlIssue? = switch end {
        case .phoneDisconnected: .disconnected
        case .channelClosed, .serviceEnded, .serviceError: .service
        case .confirmation: .confirmation
        default: nil
        }
        clearSessionNotification()
        unreadUpdate = nil
        activity.end(issue:failureIssue)
        issue = nil
        diagnostics.finish(end)
        SkyPhoneAnalytics.endSession(end,connected:connected,firstActionAccepted:recordedFirstPhoneAction,
                                     serviceCode:diagnostics.terminalServiceCode(for:end),
                                     duration:ProcessInfo.processInfo.systemUptime-origin,
                                     trace:end == .connectionFailed ? connection : nil,
                                     ice:peer?.iceConnectionState.rawValue, channel:channel?.readyState.rawValue,
                                     possibleVPNConflict:frameModel?.possibleVPNConflict == true)
        if let usageAccount { diagnostics.measureEnd(usageAccount) }
        needsUnmute = false
        clearObservation()
        let connectedAtStop = connected
        active = false; connected = false; generation = UUID()
        armed = false; paused = false
        timingMonitor?.cancel(); timingMonitor = nil
        audioMonitor?.cancel(); audioMonitor = nil; audioReady = false
        microphone?.isEnabled = false; microphone = nil
        transition = UUID()
        frameGate.signal()
        frameModel?.liveFrameSignal?.finish()
        frameModel?.liveFrameSignal = nil
        if let model = frameModel, let id = device?.id {
            let parked = idleAtStop && allowCellularRestart && connectedAtStop && end == .stopped && model.session?.id == id && model.parkCellularLink()
            if !parked, model.session?.id == id || recoveringPhone { model.disconnectAfterLiveStop() }
        }
        recoveringPhone = false
        frameModel = nil
        heartbeat?.cancel(); heartbeat = nil
        feedbackPump?.cancel(); feedbackPump = nil
        run?.cancel(); pump?.cancel(); run = nil; pump = nil
        replies?.cancel()
        replies = nil
        events?.finish(); events = nil
        channel?.delegate = nil; channel?.close(); channel = nil
        peer?.close(); peer = nil; device = nil
        callFactory = nil
        capture = nil
        try? AVAudioSession.sharedInstance().setPreferredInput(nil)
        try? AVAudioSession.sharedInstance().setActive(false,options:.notifyOthersOnDeactivation)
        message = end == .stopped || end == .hangup ? "" : reason
    }

    func clearSessionMessage() {
        if !active { message = "" }
    }

    func start(_ model: ProbeModel, _ account: GlideAccount, meter: Task<AccountUsage?,Never>, tappedAt: Double,
               prep: PeerPrep? = nil, preparedCapture: LiveDisplayCapture? = nil) {
        guard !active, model.readyToStream, let session = model.session,
              let geometry = model.latestFrame?.glideGeometry else {
            SkyPhoneAnalytics.gate(.blocked, reason:.screenUnavailable)
            message = "Inky couldn’t read your screen."; return
        }
        peerPrep = prep
        displayCapture = preparedCapture
        prepareNotifications()
        sharingTimeout = SharingTimeout()
        allowsTransactions = UserDefaults.standard.bool(forKey: TransactionPermission.chatGPTKey)
        allowsExtreme = allowsTransactions && UserDefaults.standard.bool(forKey: TransactionPermission.chatGPTExtremeKey)
        inputLease = CallInputLease()
        active = true; message = "Keep Inky open until you’re connected."; device = session
        frameModel = model
        origin = ProcessInfo.processInfo.systemUptime
        recordedFirstPhoneAction = false
        SkyPhoneAnalytics.track(.sessionStarted)
        failedInputs = 0; frameTime = .distantPast; lastAction = .distantPast
        failedLaunches.removeAll()
        leftApp = false; checking = false; inputs = 0; receipts.removeAll()
        setScreenGeometry(geometry)
        inputSince = 0
        inputRevision = model.inputRevision
        let id = generation
        feedback = NavigationFeedback()
        rejectedView = RejectedViewRefresh()
        editBarrier = EditBarrier()
        diagnostics.start(at:origin,tappedAt:tappedAt)
        usageAccount = account
        diagnostics.measureStart(meter)
        let trace = SessionConnection()
        connection = trace
        failure = .connectionFailed
        audioObserver = NotificationCenter.default.addObserver(forName:AVAudioSession.interruptionNotification,
            object:AVAudioSession.sharedInstance(),queue:.main) { [weak self] note in
            guard let type = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  type == AVAudioSession.InterruptionType.began.rawValue else { return }
            Task { @MainActor in
                guard let self, self.generation == id else { return }
                self.diagnostics.interruption()
                if self.streaming {
                    self.pause()
                    self.issue = .interrupted
                    self.message = ControlIssue.interrupted.hint
                }
            }
        }
        run = Task {
            do {
                SkyPhoneAnalytics.gate(.microphone)
                guard await AVAudioApplication.requestRecordPermission() else {
                    SkyPhoneAnalytics.gate(.blocked, reason:.microphoneDenied)
                    throw GlideError("Allow microphone access in Settings.")
                }
                SkyPhoneAnalytics.gate(.allowed)
                try Task.checkCancellation()
                do {
                    let displayCapture = preparedCapture ?? LiveDisplayCapture()
                    self.displayCapture = displayCapture
                    awaitingPicker = true
                    // Keep the native session supplied even when its previous still
                    // has timed out. Only the validated frame path below can open input.
                    displayCapture.enableChatGPTFrames { [weak self] offered, consumed in
                        guard let self, self.generation == id else { return }
                        self.diagnostics.sharedFrames(offered: offered, consumed: consumed)
                    }
                    displayCapture.onFrameHealth = { [weak self] invalid, busy, expired, failed, inactive in
                        guard let self, self.generation == id else { return }
                        self.diagnostics.captureHealth(invalid: invalid, busy: busy, expired: expired,
                                                       failed: failed, inactive: inactive)
                    }
                    try await displayCapture.open(deliver: { [weak self, weak model] image, stamp in
                        guard let self, let model, self.generation == id, self.streaming,
                              self.leftApp == model.backgrounded, stamp > self.shareAfter,
                              !self.recoveringPhone, let current = self.device,
                              model.session?.id == current.id, model.inputReady,
                              let png = model.latestFrame, self.inputRevision == model.inputRevision,
                              png.metadata.generation.rawValue == current.id.rawValue,
                              let geometry = png.glideGeometry, geometry == self.screenGeometry,
                              png.metadata.orientation == .portrait,
                              image.width == png.image.width, image.height == png.image.height else { return }
                        let preview = !self.isFresh(png)
                        guard !preview || GlideControlState.canPreview(stream: stamp, paired: png.metadata.receivedAt,
                                                                     after: self.shareAfter, now: Date()) else { return }
                        if self.confirmation?.kind == .launch, !preview, !self.displayCapturePreviewOnly,
                           self.displayCaptureRevision == model.inputRevision {
                            self.previousLaunchFrame = self.displayCaptureFrame
                        } else {
                            self.previousLaunchFrame = nil
                        }
                        self.displayCapturePreviewOnly = preview
                        self.displayCaptureRevision = model.inputRevision
                        self.displayCaptureFrame = RemoteDisplayFrame(metadata:.videoFrame(FrameMetadata(
                            generation:png.metadata.generation, sequenceNumber:0, receivedAt:stamp,
                            pixelSize:png.metadata.pixelSize, orientation:.portrait)),image:image)
                        model.liveFrameSignal?.yield(())
                    }, onGap: { [weak self] in
                        guard let self, self.generation == id, self.streaming else { return }
                        // Invalidate in-flight renders and queued commands. Only publishing
                        // a fresh verified frame can reopen input. Never replay a gesture.
                        self.launcher.cancelLaunch()
                        self.cancelContact()
                        self.transition = UUID()
                        self.displayCaptureFrame = nil
                        self.clearObservation()
                        self.shareAfter = max(self.shareAfter, Date())
                        self.frameTime = .distantPast
                        self.frameGate.signal()
                    }, fail: { [weak self] in
                        guard let self, self.generation == id else { return }
                        self.stop("Sharing ended. Dismiss the panel, then tap Start sharing to try again.", .setupInterrupted)
                    })
                    awaitingPicker = false
                    guard !model.backgrounded, UIApplication.shared.applicationState == .active else { throw CancellationError() }
                    leftApp = false
                    try Task.checkCancellation()
                }
                try await connect(model,account,trace)
            } catch {
                guard generation == id else { return }
                trace.record(error)
                if awaitingPicker {
                    stop("Screen sharing unavailable. Dismiss the panel and tap Start sharing to try again.", .setupInterrupted)
                } else if trace.answerTimedOut {
                    stop("ChatGPT took too long to respond. Your pairing is saved. Tap Start sharing to try again.", failure)
                } else if ChatGPTReachability.isNetworkFailure(error) {
                    stop("Couldn’t reach ChatGPT. Check your connection. This app’s local VPN may replace another VPN. Try a network where ChatGPT works without one.", failure)
                } else { stop(error.localizedDescription, failure) }
            }
        }
    }

    private static func activateAudio() throws {
        let audio = AVAudioSession.sharedInstance()
        let options: AVAudioSession.CategoryOptions = [.defaultToSpeaker,.allowBluetoothHFP,.mixWithOthers]
        do { try audio.setCategory(.playAndRecord,mode:.voiceChat,options:options) }
        catch { try audio.setCategory(.playAndRecord,mode:.default,options:options) }
        try? audio.setPreferredSampleRate(48000)
        try? audio.setPreferredIOBufferDuration(0.01)
        try? audio.setAllowHapticsAndSystemSoundsDuringRecording(true)
        try audio.setActive(true)
    }

    /// Local negotiation can overlap the iOS picker and phone verification. Only
    /// connect() activates audio, signals the server or attaches the event listener.
    @MainActor final class PeerPrep {
        fileprivate struct Local {
            let factory: RTCPeerConnectionFactory
            let io: SkydiveAudio
            let pc: RTCPeerConnection
            let mic: RTCAudioTrack
            let source: RTCVideoSource
            let capturer: RTCVideoCapturer
            let screen: RTCRtpTransceiver
            let data: RTCDataChannel
            let sdp: String
        }

        private var task: Task<Void, Error>?
        private var stage = SessionConnection.Stage.peerCreation
        private var pending: RTCPeerConnection?
        private var local: Local?

        init() {
            task = Task { [weak self] in
                guard let self else { throw CancellationError() }
                try Task.checkCancellation()
                try await prepare()
            }
        }

        func cancel() {
            task?.cancel()
            task = nil
            pending?.close()
            pending = nil
            local = nil
        }

        fileprivate func wait(_ trace: SessionConnection) async throws {
            guard let task else { throw CancellationError() }
            do { try await task.value }
            catch { trace.stage = stage; throw error }
        }

        // Synchronous transfer after the caller rechecks its session identity.
        fileprivate func take() throws -> Local {
            guard let local else { throw CancellationError() }
            self.local = nil
            pending = nil
            task = nil
            return local
        }

        private func prepare() async throws {
            stage = .peerCreation
            let config = RTCConfiguration()
            config.sdpSemantics = .unifiedPlan
            _ = GlideLive.ssl
            let io = SkydiveAudio()
            let factory = RTCPeerConnectionFactory(encoderFactory:RTCDefaultVideoEncoderFactory(),
                decoderFactory:RTCDefaultVideoDecoderFactory(),audioDevice:io)
            let constraints = RTCMediaConstraints(mandatoryConstraints:nil,optionalConstraints:nil)
            guard let pc = factory.peerConnection(with:config,constraints:constraints,delegate:nil) else {
                throw GlideError("WebRTC could not start.")
            }
            pending = pc
            stage = .mediaTracks
            let mic = factory.audioTrack(withTrackId:"mic")
            let source = factory.videoSource(forScreenCast:true)
            let capturer = RTCVideoCapturer(delegate:source)
            let video = factory.videoTrack(with:source,trackId:"screen")
            let send = RTCRtpTransceiverInit()
            send.direction = .sendOnly
            mic.isEnabled = false
            guard pc.add(mic,streamIds:["glide"]) != nil else { throw GlideError("Microphone track unavailable.") }
            guard let screen = pc.addTransceiver(with:video,init:send) else { throw GlideError("Screen track unavailable.") }
            let dc = RTCDataChannelConfiguration()
            dc.isNegotiated = true; dc.channelId = 0; dc.isOrdered = true
            stage = .dataChannel
            guard let data = pc.dataChannel(forLabel:"",configuration:dc) else { throw GlideError("No command channel.") }
            stage = .offer
            let offer = try await pc.offer(for:constraints)
            try Task.checkCancellation()
            stage = .localDescription
            try await pc.setLocalDescription(offer)
            try Task.checkCancellation()
            stage = .iceGathering
            for _ in 0..<150 where pc.iceGatheringState != .complete { try await Task.sleep(for:.milliseconds(20)) }
            try Task.checkCancellation()
            local = Local(factory:factory, io:io, pc:pc, mic:mic, source:source, capturer:capturer,
                          screen:screen, data:data, sdp:pc.localDescription?.sdp ?? offer.sdp)
            StartTrace.note("chatgpt local peer ready")
        }
    }

    private func connect(_ model: ProbeModel, _ account: GlideAccount, _ trace: SessionConnection) async throws {
        let lease = inputLease
        let route = model.localConnection.manualStartGeneration
        trace.stage = .audioSession
        try Self.activateAudio()
        let prep = peerPrep ?? PeerPrep()
        peerPrep = prep
        try await prep.wait(trace)
        try Task.checkCancellation()
        guard active, peerPrep === prep, model.session?.id == device?.id,
              model.localConnection.manualStartGeneration == route, displayCapture?.running == true else {
            throw GlideError("Phone control or sharing changed. Tap Start sharing again.")
        }
        let local = try prep.take()
        peerPrep = nil
        let pc = local.pc, data = local.data, screen = local.screen
        let source = local.source, capturer = local.capturer
        callFactory = local.factory
        capture = local.io
        microphone = local.mic
        peer = pc
        let listener = Events()
        events = listener; channel = data; data.delegate = listener
        StartTrace.note("chatgpt starting authentication")
        let answer = try await account.answer(local.sdp, width: cursor.width, height: cursor.height,
                                              pairedLaunchAvailable: skydive_launch_available(),
                                              allowsTransactions: allowsTransactions, allowsExtreme: allowsExtreme, trace: trace)
        try Task.checkCancellation()
        trace.stage = .remoteDescription
        try await pc.setRemoteDescription(RTCSessionDescription(type:.answer,sdp:answer))
        trace.stage = .channelOpen
        for _ in 0..<750 where data.readyState != .open { try await Task.sleep(for:.milliseconds(20)) }
        try Task.checkCancellation()
        guard data.readyState == .open else { throw GlideError("Could not open Inky’s command channel.") }
        let parameters = screen.sender.parameters
        parameters.degradationPreference = NSNumber(value:RTCDegradationPreference.maintainResolution.rawValue)
        screen.sender.parameters = parameters
        activity.setBackgrounded(leftApp)
        activity.start(assistant: .chatGPT)
        model.clearVPNWarning()
        callRecovery = CallRecovery()
        replies = CommandReplies(send: { [weak self] results in
            guard let self, self.active else { return false }
            let id = UUID().uuidString
            let reply: [String:Any] = ["type":"computer.command.results", "event_id":id,
                                       "results":results, "held_modifiers":[String]()]
            guard let bytes = try? JSONSerialization.data(withJSONObject:reply),
                  self.channel?.sendData(RTCDataBuffer(data:bytes,isBinary:false)) == true else { return false }
            self.diagnostics.sentReply(id:id,at:ProcessInfo.processInfo.systemUptime)
            return true
        }, failed: { [weak self] in
            self?.stop("Could not acknowledge command.", .replyFailed)
        })
        diagnostics.connected()
        connected = true
        sharingTimeout.activity()
        SkyPhoneAnalytics.trackSessionMilestone(.sessionConnected,elapsed:ProcessInfo.processInfo.systemUptime-origin,trace:trace)
        resume(model)
        try Task.checkCancellation()
        var renderer = SkydiveRenderer(width:cursor.width,height:cursor.height)
        let (signals,signal) = AsyncStream<Void>.makeStream(bufferingPolicy:.bufferingNewest(1))
        model.liveFrameSignal = signal
        // Also check for disconnection or a stalled stream without new frames.
        // Wake faster while waiting for a post-action screenshot so responses arrive sooner.
        heartbeat = Task { [weak self] in
            while !Task.isCancelled {
                signal.yield(())
                let fast = self.map { $0.feedback.pending != nil || Date() <= $0.shareAfter } ?? false
                do { try await Task.sleep(for:fast ? .milliseconds(50) : .milliseconds(150),clock:.continuous) } catch { return }
            }
        }
        pump = Task {
            var processed = Date.distantPast
            var sampled = Date.distantPast
            var pacing = ScreenPacing()
            var wait = ControlWait()
            for await _ in signals {
                guard !Task.isCancelled else { return }
                if sharingTimeout.expired(speaking: streaming && timing.recentSpeech(at: ProcessInfo.processInfo.systemUptime)) {
                    stop("Sharing ended due to inactivity.")
                    return
                }
                guard let displayCapture else { return }
                if let old = device, model.session == nil, data.readyState == .open {
                    guard await restoreControl(old, model: model, route: route, capture: displayCapture, data: data) else { return }
                    processed = .distantPast
                    sampled = .distantPast
                    pacing = ScreenPacing()
                    wait = ControlWait()
                    renderer = SkydiveRenderer(width:cursor.width,height:cursor.height)
                    continue
                }
                var frame = model.latestFrame
                guard displayCapture.usable else { continue }
                // A screenshot already in flight when a stream update arrives
                // must not supersede it. Allow the next independent screenshot
                // as evidence on a settled screen, never re-date an idle frame.
                if !displayCapturePreviewOnly, let current = displayCaptureFrame, displayCaptureRevision == model.inputRevision,
                   let png = frame, valid(png), valid(current),
                   current.metadata.receivedAt > shareAfter,
                   model.previousFrameTime <= current.metadata.receivedAt {
                    frame = current
                }
                let newGeometry = frame.flatMap { isFresh($0) ? $0.glideGeometry : nil }
                let geometryChanged = newGeometry.map { $0 != screenGeometry } ?? false
                if inputRevision != model.inputRevision || geometryChanged {
                    cancelContact()
                    inputRevision = model.inputRevision
                    previousLaunchFrame = nil
                    transition = UUID()
                    inputSince = .infinity
                    frameTime = .distantPast
                    if !geometryChanged, feedback.pending != nil, confirmation != nil {
                        // A missed capture suspends input. Keep only the baseline
                        // for the completed gesture, never its touch or queued input.
                        publishedSample = ScreenSample()
                        confirmation?.captureInterrupted()
                    } else {
                        clearObservation()
                    }
                    pacing = ScreenPacing()
                    if let newGeometry { setScreenGeometry(newGeometry) }
                    else { cursor = GlideCursor(width:cursor.width,height:cursor.height) }
                    renderer = SkydiveRenderer(width:cursor.width,height:cursor.height)
                    frameGate.signal()
                }
                let state = GlideControlState.evaluate(
                    sameDevice: device != nil && model.session?.id == device?.id,
                    channelOpen: data.readyState == .open,
                    background: streaming && leftApp == model.backgrounded && Date() > shareAfter,
                    inputReady: model.inputReady,
                    freshFrame: frame.map { valid($0) && $0.metadata.receivedAt > shareAfter } ?? false)
                if streaming && leftApp == model.backgrounded && Date() > shareAfter {
                    let reason: ControlIssue?
                    if quietInput { reason = .silent }
                    else if checking { reason = .safety }
                    else if !model.inputReady { reason = .touch }
                    else if state == .paused { reason = .screen }
                    else { reason = nil }
                    let currentIssue = wait.update(reason,now:ProcessInfo.processInfo.systemUptime)
                    if currentIssue != issue { issue = currentIssue }
                } else { wait = ControlWait() }
                // App transitions and pending feedback aren't capture stalls.
                var stall: GlideDiagnostics.StallReason?
                if state == .paused && streaming && Date() > shareAfter &&
                   leftApp == model.backgrounded && (frame == nil || frame.map(valid) == false) {
                    if !model.inputReady { stall = .inputUnavailable }
                    else if let frame { stall = isFresh(frame) ? .invalidGeometryOrRevision : .staleFrame }
                    else { stall = .missingFrame }
                }
                diagnostics.tick(stall: stall)
                switch state {
                case .disconnected:
                    stop(data.readyState == .open ? "Phone control disconnected." : "Live channel closed.",
                         data.readyState == .open ? .phoneDisconnected : .channelClosed)
                    return
                case .paused:
                    // A late frame must not erase the cursor between down and up.
                    if !model.inputReady || (frame != nil && frame?.glideGeometry == nil) {
                        cancelContact()
                        if frameTime != .distantPast {
                            transition = UUID()
                            frameGate.signal()
                            cursor = GlideCursor(width:cursor.width,height:cursor.height)
                        }
                    }
                    frameTime = .distantPast
                    // Keep vision live through a short PNG delay. A view-only frame
                    // never opens the input gate or confirms a pending action.
                    guard displayCapturePreviewOnly, let preview = displayCaptureFrame,
                          let png = model.latestFrame, streaming, leftApp == model.backgrounded,
                          !touching, !actionInFlight, model.inputReady, valid(preview),
                          displayCaptureRevision == model.inputRevision,
                          preview.metadata.receivedAt > processed,
                          GlideControlState.canPreview(stream: preview.metadata.receivedAt,
                                                       paired: png.metadata.receivedAt, after: shareAfter, now: Date()),
                          pacing.shouldRender(preview.metadata.receivedAt, urgent: false) else { continue }
                    let stamp = preview.metadata.receivedAt
                    let start = ProcessInfo.processInfo.systemUptime
                    if inputSince != .infinity {
                        transition = UUID()
                        inputSince = .infinity
                        frameGate.signal()
                    }
                    let verifiedTransition = transition
                    guard let result = await renderer.prepare(preview.image, time: stamp, compareWith: nil),
                          !Task.isCancelled, verifiedTransition == transition, streaming, leftApp == model.backgrounded,
                          !touching, !actionInFlight, model.inputReady, valid(preview),
                          data.readyState == .open, model.session?.id == device?.id,
                          model.latestFrame?.metadata.receivedAt == png.metadata.receivedAt,
                          GlideControlState.canPreview(stream: stamp, paired: png.metadata.receivedAt,
                                                       after: shareAfter, now: Date()) else { continue }
                    processed = stamp
                    let rtc = RTCVideoFrame(buffer: RTCCVPixelBuffer(pixelBuffer: result.buffer), rotation: ._0,
                                            timeStampNs: Int64(ProcessInfo.processInfo.systemUptime * 1e9))
                    source.capturer(capturer, didCapture: rtc)
                    diagnostics.render(since: start, skipped: false)
                    diagnostics.frame(age: -stamp.timeIntervalSinceNow)
                case .ready:
                    guard let f = frame, f.metadata.receivedAt > processed else { continue }
                    let stamp = f.metadata.receivedAt
                    let prior = sampled
                    guard stamp > sampled else { continue }
                    sampled = stamp
                    // Exclude the screenshot already in flight at a sharing boundary.
                    guard prior > shareAfter || feedback.pending != nil else { continue }
                    guard !actionInFlight, feedback.canSample(previous:prior,frame:stamp) else { continue }
                    let urgent = feedback.pending != nil || touching || frameTime <= max(lastAction,shareAfter)
                    guard pacing.shouldRender(stamp,urgent:urgent) else { continue }
                    let started = ProcessInfo.processInfo.systemUptime
                    let before = transition
                    // Always submit the first new frame after input, during a drag,
                    // or refresh a still screen after 250 ms of recent activity.
                    let compare = feedback.pending == nil && !touching && frameTime > max(lastAction,shareAfter)
                        && stamp.timeIntervalSince(frameTime) < (stamp.timeIntervalSince(lastAction) < 2 ? 0.25 : 1)
                    let pending = feedback.pending
                    // A superseded stream frame can help confirm a launch when
                    // animation stops. Only the newer frame can reopen input.
                    var extra: (RemoteDisplayFrame, ScreenSample)?
                    if !displayCapturePreviewOnly, stamp == displayCaptureFrame?.metadata.receivedAt,
                       let previous = previousLaunchFrame, valid(previous),
                       model.previousFrameTime <= previous.metadata.receivedAt,
                       confirmation?.canCompareLaunchFrame(previous.metadata.receivedAt,after:prior,
                           boundary:max(shareAfter,lastAction),before:stamp) == true,
                       let prepared = await renderer.prepare(previous.image,time:previous.metadata.receivedAt,compareWith:nil) {
                        extra = (previous,prepared.sample)
                    }
                    let result = await renderer.prepare(f.image,time:stamp,compareWith:compare ? frameTime : nil,
                                                        tapTarget:feedback.target,reference:frameTime)
                    guard !Task.isCancelled, before == transition, streaming,
                          leftApp == model.backgrounded, stamp > shareAfter,
                          model.inputReady, model.session?.id == device?.id,
                          data.readyState == .open, valid(f), model.latestFrame.map(valid) == true else { continue }
                    guard !actionInFlight, pending == feedback.pending, stamp > lastAction, let result else { continue }
                    pacing.rendered(duplicate:result.duplicate)
                    if pending != nil {
                        var priorObservation = prior
                        if let (previous,sample) = extra, valid(previous),
                           model.previousFrameTime <= previous.metadata.receivedAt,
                           previous.metadata.receivedAt > max(shareAfter,lastAction) {
                            _ = confirmation?.accepts(sample,at:previous.metadata.receivedAt,background:leftApp)
                            // The renderer may have coalesced both post-launch images
                            // into this pass. Count the verified first observation too.
                            priorObservation = previous.metadata.receivedAt
                        }
                        let accepted = confirmation?.accepts(result.sample,at:stamp,switchChanged:result.switchChanged,background:leftApp) == true
                        if !accepted || !feedback.ready(previous:priorObservation,frame:stamp,switchChanged:result.switchChanged) {
                            processed = stamp
                            diagnostics.render(since:started,skipped:true,moving:true)
                            continue
                        }
                    }
                    if result.duplicate && frameTime > lastAction && !touching {
                        processed = stamp
                        diagnostics.render(since:started,skipped:true)
                        continue
                    }
                    let pixel = result.buffer
                    processed = stamp
                    diagnostics.render(since:started,skipped:false)
                    publishedSample = result.sample
                    let rtc = RTCVideoFrame(buffer:RTCCVPixelBuffer(pixelBuffer:pixel),rotation:._0,
                        timeStampNs:Int64(ProcessInfo.processInfo.systemUptime*1e9))
                    source.capturer(capturer,didCapture:rtc)
                    replies?.releaseReceipts()
                    if let lift = feedback.pending {
                        if confirmation?.recovered == true { diagnostics.recoverySettled() }
                        confirmedAction = lift
                        confirmation = nil
                        feedback.published(at:ProcessInfo.processInfo.systemUptime)
                    }
                    frameTime = stamp
                    if inputSince == .infinity {
                        inputSince = ProcessInfo.processInfo.systemUptime
                        _ = rejectedView.published(at:inputSince)
                    }
                    frameGate.signal()
                    diagnostics.frame(age:-frameTime.timeIntervalSinceNow)
                }
            }
        }
        feedbackPump = Task(priority:.userInitiated) { [weak self] in
            for await item in listener.feedbackStream {
                guard !Task.isCancelled, let self else { return }
                self.receiveFastFeedback(item.feedback,arrival:item.arrival)
            }
        }
        for await bytes in listener.stream {
            try Task.checkCancellation()
            guard lease === inputLease, lease.begin() else { throw CancellationError() }
            defer { lease.complete() }
            try await receive(bytes.data,model,arrival:bytes.arrival)
        }
        try Task.checkCancellation()
        stop("Channel closed.", .channelClosed)
    }

    /// The live channel and its receipts survive a local transport outage. Invalidate every
    /// pending gesture and observation. Only publication of a fresh frame reopens input.
    private func restoreControl(_ old: DeviceSession, model: ProbeModel, route: UInt64,
                                capture: LiveDisplayCapture, data: RTCDataChannel) async -> Bool {
        recoveringPhone = true
        capture.publishWandFrames(false)
        launcher.cancelLaunch()
        cancelContact()
        transition = UUID()
        clearObservation()
        displayCaptureFrame = nil
        frameTime = .distantPast
        frameGate.signal()
        issue = .touch
        diagnostics.phoneRecoveryStarted()
        let restored = await model.recoverLivePhone(old, route: route, capture: capture) {
            self.active && self.displayCapture === capture && data.readyState == .open &&
            !self.sharingTimeout.expired(speaking: self.streaming && self.timing.recentSpeech(at: ProcessInfo.processInfo.systemUptime))
        }
        guard !Task.isCancelled, active, displayCapture === capture else { return false }
        guard data.readyState == .open else {
            stop("Live channel closed.", .channelClosed)
            return false
        }
        guard !sharingTimeout.expired(speaking: streaming && timing.recentSpeech(at: ProcessInfo.processInfo.systemUptime)) else {
            stop("Sharing ended due to inactivity.")
            return false
        }
        guard let restored, restored.id == model.session?.id, restored.device.id == old.device.id,
              capture.usable, model.inputReady, let geometry = model.latestFrame?.glideGeometry else {
            stop("Phone control disconnected. Tap Start sharing to reconnect.", .phoneDisconnected)
            return false
        }
        device = restored
        inputRevision = model.inputRevision
        transition = UUID()
        clearObservation()
        setScreenGeometry(geometry)
        if streaming { shareAfter = Date() }
        recoveringPhone = false
        capture.publishWandFrames(streaming)
        issue = nil
        diagnostics.phoneRecoverySucceeded()
        return true
    }

    private func receiveFastFeedback(_ feedback: FastFeedback, arrival: Double) {
        guard active else { return }
        switch feedback {
        case .ignore: return
        case .label(let progress):
            if !checking, arrival >= acceptingNotesSince { display(progress,arrival:arrival) }
        case .inkBatch(let commands):
            diagnostics.batch()
            var batchReply: SessionNote?
            func flushReply() {
                guard let reply = batchReply else { return }
                batchReply = nil
                guard !recovery.suppresses(reply,at:arrival) else { return }
                display(reply,arrival:arrival)
                ReplyInbox.shared.receive(SavedReply(id:UUID(),date:Date(),note:reply))
            }
            defer { flushReply() }
            let allowed = streaming && arrival >= acceptingNotesSince
            for (index,cmd) in commands.enumerated() {
                if let result = receipts[cmd.id] { replies?.append(result); continue }
                let began = ProcessInfo.processInfo.systemUptime
                let handled = allowed && applyInk(cmd,arrival:arrival)
                if handled {
                    if let reply = cmd.note {
                        if reply.kind == .done {
                            // Suppress routine action confirmations; acknowledge silently.
                        } else {
                            if let prior = batchReply, reply.kind == .reply {
                                batchReply = prior.appending(reply)
                            } else {
                                flushReply()
                                batchReply = reply
                            }
                            if !ReplyPipeline.nextInkCommandCoalesces(in:commands,after:index,receipts:receipts,allowed:allowed) {
                                flushReply()
                            }
                        }
                    } else if cmd.isClear && ReplyPipeline.shouldClearNote(note) {
                        display(nil)
                    }
                }
                if handled && cmd.drawing != nil { diagnostics.record(.feedback,.processed,since:began,arrival:arrival,notice:.drawing) }
                if !handled { diagnostics.record(.feedback,allowed ? .unsupported : .paused,since:began,arrival:arrival) }
                var result: [String:Any] = ["command_id":cmd.id,"status":handled ? "succeeded" : "failed",
                    "timestamp":Int((ProcessInfo.processInfo.systemUptime-origin)*1e6)]
                if !handled { result["code"] = "execution_failed" }
                receipts[cmd.id] = result
                replies?.append(result)
            }
            flushReply()
        }
    }

    private func setScreenGeometry(_ geometry: GlideScreenGeometry) {
        screenGeometry = geometry
        let pixels = geometry.displayedPixels
        cursor = GlideCursor(width:720,height:2 * Int((360 * Double(pixels.height) / Double(pixels.width)).rounded()))
    }

    private func isFresh(_ frame: RemoteDisplayFrame) -> Bool {
        GlideControlState.captureIsFresh(frame.metadata.receivedAt,now:Date())
    }

    private func valid(_ frame: RemoteDisplayFrame) -> Bool {
        guard displayCapture?.usable == true, frameModel?.inputRevision == inputRevision,
              let geometry = frame.glideGeometry else { return false }
        return geometry == screenGeometry && isFresh(frame)
    }

    private struct ProtectedButton: Error {}

    /// A local label check only. Service confirmation and safety events always take precedence.
    private func checkContact(at point: CGPoint, model: ProbeModel) async throws {
        if allowsTransactions && UserDefaults.standard.bool(forKey: TransactionPermission.chatGPTKey) {
            return
        }
        let session = generation, revision = transition
        guard let frame = model.latestFrame, valid(frame), frame.metadata.receivedAt > lastAction,
              let transport = device?.id, model.session?.id == transport else { throw GlideError("Screen changed.") }

        // Recognize just the target row at native resolution. Vision boxes are relative to this crop.
        let height = CGFloat(frame.image.height)
        let bounds = CGRect(x: 0, y: 0, width: CGFloat(frame.image.width), height: height)
        let row = CGRect(x: 0, y: (point.y - 0.08) * height, width: bounds.width, height: height * 0.16)
            .integral.intersection(bounds)
        guard let crop = frame.image.cropping(to: row) else { throw GlideError("Cannot read button.") }
        let labels = try await MuseScreenReader.texts(in: crop)
        try Task.checkCancellation()
        guard generation == session, transition == revision, streaming, !checking, !recoveringPhone,
              leftApp, model.backgrounded, model.inputReady, device?.id == transport, model.session?.id == transport,
              valid(frame), GlideControlState.captureIsFresh(frameTime,now:Date()),
              let latest = model.latestFrame, valid(latest) else { throw GlideError("Screen changed.") }
        if latest.metadata.receivedAt != frame.metadata.receivedAt {
            guard let before = MuseGrid(frame.image), let now = MuseGrid(latest.image),
                  now.change(from: before) < MuseGrid.replaced,
                  now.change(from: before, around: point.y) < MuseGrid.sameRow else { throw GlideError("Screen changed.") }
        }
        let screenLabels = labels.map { label in
            MuseText(label.text, CGRect(x: label.box.minX, y: (row.minY + label.box.minY * row.height) / height,
                                        width: label.box.width, height: label.box.height * row.height / height))
        }
        if TransactionPermission.matches(at: point, in: screenLabels) { throw ProtectedButton() }
    }

    private func receive(_ bytes: Data, _ model: ProbeModel, arrival: Double) async throws {
        failure = .invalidEvent
        guard let event = try JSONSerialization.jsonObject(with:bytes) as? [String:Any] else { return }
        if let progress = SessionNote.label(event) {
            if !checking, arrival >= acceptingNotesSince { display(progress,arrival:arrival) }
            return
        }
        switch event["type"] as? String {
        case "computer.safety.started": clearDrawing(); cancelContact(); checking = true; return
        case "computer.safety.finished":
            guard event["outcome"] as? String != "blocked" else { failure = .safetyBlocked; throw GlideError("OpenAI blocked the action.") }
            checking = false; return
        case "error":
            diagnostics.serviceError(event,arrival:arrival)
            if callRecovery.recover(event, checkingSafety: checking) {
                // Keep receipts. An error is never permission to replay an action.
                launcher.cancelLaunch()
                cancelContact()
                transition = UUID()
                cursor = GlideCursor(width:cursor.width,height:cursor.height)
                clearObservation()
                frameTime = .distantPast
                if streaming { shareAfter = Date() }
                frameGate.signal()
                return
            }
            failure = .serviceError
            throw GlideError(diagnostics.lastServiceCode.message(afterAction:recordedFirstPhoneAction))
        case "session.created":
            callRecovery.accepted = true; return
        case "session.closed":
            failure = .serviceEnded
            throw GlideError("Inky ended the session.")
        case "computer.commands":
            callRecovery.accepted = true
            diagnostics.batch()
        default: return
        }
        let updates = (event["updates"] as? [[String:Any]] ?? []).filter { $0["op"] as? String == "ready" }
        var batchReply: SessionNote?
        func flushReply() {
            guard let reply = batchReply else { return }
            batchReply = nil
            guard !recovery.suppresses(reply,at:arrival) else { return }
            display(reply,arrival:arrival)
            ReplyInbox.shared.receive(SavedReply(id:UUID(),date:Date(),note:reply))
        }
        defer { flushReply() }
        for (index,item) in updates.enumerated() {
            try Task.checkCancellation()
            guard let id = item["command_id"] as? String, !id.isEmpty,
                  let body = item["command"] as? [String:Any] else { throw GlideError("Invalid command.") }
            if let result = receipts[id] { replies?.append(result); continue }
            let kind = body["type"] as? String
            if kind != "computer.ink" { flushReply() }
            let began = ProcessInfo.processInfo.systemUptime
            let launch = QuickLaunch.parse(body)
            let actionKind: GlideReport.Kind
            if launch != nil { actionKind = .launch }
            else { actionKind = GlideCursor.requestsHome(body) ? .home : .init(command:kind) }
            // Text replies never enter the touch or keyboard decoder.
            if kind == "computer.ink" || kind == "computer.annotations.clear" {
                let cmd = InkCommand(id:id, body:body)
                let reply = cmd.note
                let allowed = streaming && arrival >= acceptingNotesSince
                let handled = allowed && applyInk(cmd,arrival:arrival)
                if handled {
                    if let reply {
                        if reply.kind == .done {
                            // Suppress routine action confirmations; acknowledge silently.
                        } else {
                            if let prior = batchReply, reply.kind == .reply {
                                batchReply = prior.appending(reply)
                            } else {
                                flushReply()
                                batchReply = reply
                            }
                            if !ReplyPipeline.nextInkCoalesces(in:updates,after:index,receipts:receipts,allowed:allowed) {
                                flushReply()
                            }
                        }
                    } else if cmd.isClear && ReplyPipeline.shouldClearNote(note) { display(nil) }
                }
                if handled && cmd.drawing != nil { diagnostics.record(.feedback,.processed,since:began,arrival:arrival,notice:.drawing) }
                if !handled { diagnostics.record(.feedback,allowed ? .unsupported : .paused,since:began,arrival:arrival) }
                var result: [String:Any] = ["command_id":id,"status":handled ? "succeeded" : "failed",
                    "timestamp":Int((ProcessInfo.processInfo.systemUptime-origin)*1e6)]
                if !handled { result["code"] = "execution_failed" }
                receipts[id] = result
                replies?.append(result)
                continue
            }
            if kind == "computer.confirm" {
                diagnostics.record(actionKind,.ended,since:began)
                failure = .confirmation
                throw GlideError("Stopped for a request requiring confirmation.") }
            if kind == "computer.hangup" {
                diagnostics.record(actionKind,.ended,since:began)
                stop("Voice assistant ended the call.", .hangup); return
            }
            if streaming && arrival >= acceptingNotesSince {
                sharingTimeout.activity()
                measureResponse(at: arrival, playback: false)
            }
            var linkPath: GlideReport.LinkPath?
            var pickupMs: Int?
            var serviceMs: Int?
            var awaitView = false
            var unconfirmed = false
            var scrollStep: GlideReport.Scroll?
            var screenDelay: TimeInterval?
            var tapPoint: CGPoint?
            var tapped = false
            var navigated = false
            var verticalScroll = false
            var issue: GlideReport.Result = .paused
            let before = inputs
            var receipt: [String:Any] = ["command_id":id,"status":"succeeded"]
            do {
                let current = transition
                let foregroundHandoff = (actionKind == .home || launch != nil) && !leftApp
                guard !recoveringPhone, let transport = device?.id, transport == model.session?.id,
                      streaming, leftApp == model.backgrounded,
                      launch != nil || GlideCursor.permitsCommand(body, outsideApp:leftApp) else { throw GlideError("Screen control paused.") }
                guard arrival >= inputSince, feedback.accepts(arrival:arrival,kind:kind) else {
                    issue = .oldView
                    // Force one fresh observation for the rejected batch. Do not
                    // retry input or let already queued commands extend the wait.
                    if inputSince.isFinite, !checking, feedback.pending == nil, !touching,
                       rejectedView.request(arrival:arrival,now:began) {
                        shareAfter = max(shareAfter,Date())
                        frameTime = .distantPast
                        inputSince = .infinity
                        cursor = GlideCursor(width:cursor.width,height:cursor.height)
                    }
                    if arrival >= acceptingNotesSince, !checking, !touching, displayCapture != nil {
                        awaitView = inputSince == .infinity || feedback.pending != nil
                    }
                    throw GlideError("Waiting for a command based on the new screen.")
                }
                // The server can batch a tap and subsequent typing. Give the next
                // frame time to arrive instead of rejecting all but the first input.
                let until = ContinuousClock.now.advanced(by:.milliseconds(1200))
                try await frameGate.wait(until:until) {
                    frameTime <= max(lastAction,shareAfter) && transition == current
                }
                diagnostics.frameWait(since:began)
                // A live provider still has the original instructions after revocation.
                // Require a new session before accepting any more input in that case.
                guard !allowsExtreme || extremeActive else {
                    issue = .safetyCheck
                    throw GlideError("Action permissions changed. Start sharing again.")
                }
                issue = transition != current ? .screenChanged : (!model.inputReady ? .inputUnavailable : .frameTimeout)
                guard transition == current, streaming, leftApp == model.backgrounded,
                      frameTime > max(lastAction,shareAfter), let geometry = screenGeometry,
                      model.latestFrame.map(valid) == true else { throw GlideError("Screen changed.") }
                issue = actionKind == .unknown ? .unsupported : .invalidAction
                guard !editBarrier.blocks(body,arrival:arrival,extreme:allowsExtreme) else {
                    issue = .oldView
                    deferEditHint()
                    throw GlideError("Check the field before typing.")
                }
                let verticalDrag = cursor.isVerticalDrag
                let reference = dragReference ?? publishedSample
                if kind == "computer.wait" || kind == "computer.sleep" {
                    let seconds = (body["duration"] ?? body["seconds"]) as? Double ?? ((body["ms"] as? Double ?? 250) / 1000)
                    try await Task.sleep(for:.seconds(min(2,max(0,seconds))))
                } else if kind == "computer.inspect" {
                    // Frames are sent continuously by the capture task.
                } else if let events = try cursor.contact(body) {
                    issue = checking ? .safetyCheck : .inputUnavailable
                    guard !checking, leftApp, model.backgrounded, let device, model.inputReady,
                          model.session?.id == device.id, model.latestFrame.map(valid) == true else {
                        throw GlideError("Touch unavailable.")
                    }
                    issue = .deliveryFailed
                    if !touching {
                        if case let .touch(x,y,.began)? = events.first {
                            issue = .screenChanged
                            try await checkContact(at: CGPoint(x:x,y:y), model: model)
                            issue = .deliveryFailed
                        }
                        dragReference = reference
                        contactStart = ProcessInfo.processInfo.systemUptime
                        lastMovement = 0
                    }
                    // Let vertical lists stop under the finger. Keep paging
                    // gestures quick and retain the longer icon drop hold.
                    let longPress = began-contactStart >= 0.5
                    if kind == "computer.release", lastMovement > 0, longPress || verticalDrag {
                        let remaining = (longPress ? 0.16 : 0.12) - (began-lastMovement)
                        if remaining > 0 { try await Task.sleep(for:.seconds(remaining)) }
                        guard transition == current, touching else { throw GlideError("Drag cancelled.") }
                    }
                    touching = true
                    resetTouchTimeout()
                    let motionStart = ContinuousClock.now
                    for (i,event) in events.enumerated() {
                        // Schedule against the start of this segment so transport
                        // delays do not compound with an extra delay at every point.
                        if i > 0 {
                            try await Task.sleep(until:motionStart.advanced(by:.milliseconds(i*22)),clock:.continuous)
                        }
                        try Task.checkCancellation()
                        guard transition == current, streaming, leftApp, model.backgrounded, model.inputReady,
                              model.session?.id == device.id, model.latestFrame.map(valid) == true else {
                            throw GlideError("Touch interrupted.")
                        }
                        try await device.command(geometry.command(for:event))
                    }
                    try Task.checkCancellation()
                    guard transition == current else { throw GlideError("Touch interrupted.") }
                    inputs += 1
                    if kind == "computer.move" { lastMovement = ProcessInfo.processInfo.systemUptime }
                    if kind == "computer.release" {
                        navigated = true
                        dragReference = nil
                        verticalScroll = verticalDrag
                        touching = false
                        contactTimeout?.cancel()
                        lastAction = Date()
                    }
                } else if let launch {
                    issue = checking ? .safetyCheck : .inputUnavailable
                    guard !checking, !touching, cursor.dragStart == nil, model.inputReady,
                          let device, model.session?.id == device.id, model.latestFrame.map(valid) == true,
                          Date().timeIntervalSince(frameTime) < 1.5,
                          !failedLaunches.contains(launch) else { throw GlideError("Launch unavailable.") }
                    // An open callback acknowledges the handoff only. Require a fresh
                    // view before accepting another command, even across scene changes.
                    actionInFlight = true
                    defer { actionInFlight = false }
                    let sessionID = generation
                    let (opened,path) = try await launcher.openApp(launch) {
                        streaming && displayCapture?.usable == true && !checking && generation == sessionID && model.session?.id == device.id
                    }
                    linkPath = path
                    pickupMs = launcher.pickupMs
                    serviceMs = launcher.serviceMs
                    try Task.checkCancellation()
                    guard sessionID == generation, streaming else { throw GlideError("Session changed.") }
                    if path.blocksRepeat { failedLaunches.insert(launch) }
                    issue = .deliveryFailed
                    guard opened || path.needsVerification else { throw GlideError("Use visual navigation.") }
                    // A timed-out request may still have foregrounded the app.
                    // Keep the navigation fence until a post-launch image is sent.
                    if opened { inputs += 1 }
                    else {
                        unconfirmed = true
                        failedInputs += 1
                        receipt["status"] = "failed"
                        receipt["code"] = "execution_failed"
                    }
                    navigated = true
                    lastAction = Date()
                    shareAfter = lastAction
                    frameTime = .distantPast
                } else if GlideCursor.requestsHome(body) {
                    issue = checking ? .safetyCheck : .inputUnavailable
                    guard !checking, let device, model.session?.id == device.id, model.inputReady,
                          frameTime > lastAction,
                          Date().timeIntervalSince(frameTime) < 1.5, model.latestFrame.map(valid) == true
                    else { throw GlideError("Home unavailable.") }
                    issue = .deliveryFailed
                    actionInFlight = true
                    defer { actionInFlight = false }
                    try await device.command(.buttonTap(.home))
                    try Task.checkCancellation()
                    inputs += 1
                    lastAction = Date()
                    navigated = true
                    shareAfter = lastAction
                    frameTime = .distantPast
                    cursor = GlideCursor(width:cursor.width,height:cursor.height)
                } else if let edit = LiveEditKey(body,extreme:extremeActive) {
                    issue = checking ? .safetyCheck : .inputUnavailable
                    guard !checking, !touching, leftApp, model.backgrounded, model.inputReady,
                          let device, model.session?.id == device.id, model.latestFrame.map(valid) == true,
                          GlideControlState.captureIsFresh(frameTime,now:Date()) else {
                        throw GlideError("Keyboard unavailable.")
                    }
                    let input: (DeviceKey, KeyModifiers) = switch edit {
                    case .enter: (.return, [])
                    case .backspace: (.delete, [])
                    case .tab: (.tab, [])
                    case .escape: (.escape, [])
                    case .left: (.leftArrow, [])
                    case .right: (.rightArrow, [])
                    case .up: (.upArrow, [])
                    case .down: (.downArrow, [])
                    case .selectAll: (.character("a"), [.command])
                    case .undo: (.character("z"), [.command])
                    }
                    actionInFlight = true
                    defer { actionInFlight = false }
                    issue = .deliveryFailed
                    try await KeyRelease.send { try await device.command(.keyTap(input.0,modifiers:input.1)) }
                    try Task.checkCancellation()
                    inputs += 1
                    lastAction = Date()
                    cursor = GlideCursor(width:cursor.width,height:cursor.height)
                    // Return can commit a form. Wait for a changed screen before
                    // acknowledging it, as with a tap on the submit button.
                    navigated = edit == .enter
                } else if let action = try cursor.decode(body) {
                    issue = checking ? .safetyCheck : .inputUnavailable
                    guard !checking, let device, frameTime > lastAction,
                          GlideControlState.captureIsFresh(frameTime,now:Date()) else { throw GlideError("Input unavailable.") }
                    if case let .tap(x,y) = action { tapped = true; tapPoint = CGPoint(x:x,y:y) }
                    issue = .deliveryFailed
                    if case let .swipe(x,y,endX,endY,_) = action {
                        navigated = true
                        if kind == "computer.scroll" {
                            let distance = abs(endY-y)
                            if abs(endX-x) > distance { scrollStep = .horizontal }
                            else if distance < 0.15 { scrollStep = endY < y ? .fineDown : .fineUp }
                            else if distance < 0.4 { scrollStep = endY < y ? .normalDown : .normalUp }
                            else { scrollStep = endY < y ? .largeDown : .largeUp }
                        }
                        verticalScroll = kind != "computer.hotkey" && abs(endY-y) > abs(endX-x)
                    }
                    // Keep partial gestures and text out of the next actionable view.
                    actionInFlight = true
                    defer { actionInFlight = false }
                    let contextIsValid = { @MainActor in
                        self.transition == current && self.streaming && self.leftApp && model.backgrounded && model.inputReady &&
                        (!self.allowsExtreme || self.extremeActive) &&
                        // Publication is frozen until delivery completes. Validate the
                        // latest capture, including orientation and input revision.
                        model.session?.id == device.id && model.latestFrame.map(self.valid) == true
                     }
                    if let tapPoint {
                        issue = .screenChanged
                        try await checkContact(at: tapPoint, model: model)
                        issue = .deliveryFailed
                    }
                    if let parts = LiveText.keyboardActions(for: action) {
                        for part in parts {
                            try await PhoneInputDelivery.deliver(part,settleVertical:kind != "computer.hotkey",acknowledgesKeyRelease:true,contextIsValid:contextIsValid,send:{ event in
                                let command = try geometry.command(for:event)
                                if case .character = event {
                                    try await KeyRelease.send { try await device.command(command) }
                                } else {
                                    try await device.command(command)
                                }
                            })
                        }
                    } else if case let .typeText(text) = action {
                        guard contextIsValid() else { throw GlideError("Screen changed.") }
                        try await PairedLauncher.withStagedText(text) {
                            guard contextIsValid() else { throw GlideError("Screen changed.") }
                            try await KeyRelease.send {
                                try await device.command(.keyTap(.character("v"), modifiers: [.command]))
                            }
                        }
                    }
                    try Task.checkCancellation()
                    inputs += 1; lastAction = Date()
                }
                try Task.checkCancellation()
                guard !recoveringPhone, transport == model.session?.id, transport == device?.id else {
                    issue = .screenChanged
                    throw GlideError("Phone control changed.")
                }
                // An encode begun before lift may finish late. Drop queued images
                // before awaiting post-action feedback, preserving the native barrier.
                if streaming && (navigated || tapped || (inputs > before && !touching)) {
                    displayCapture?.fenceChatGPTInput()
                }
                // Do not let a queued Return, click or second text portion act on
                // the pre-edit draft. Publication of the next image reopens input.
                if allowsExtreme, inputs > before, !navigated, [.text,.press,.hotkey].contains(actionKind) {
                    inputSince = .infinity
                }
                if inputs > before && streaming {
                    if note?.kind == .help || note?.kind == .done { display(nil) }
                }
                if (navigated || tapped) && streaming {
                    if note == nil {
                        display(SessionNote(.progress,verticalScroll ? "Scrolling…" : "Checking the screen…"))
                    }
                    let sentAt = lastAction
                    confirmedAction = nil
                    let handoff = launch != nil || GlideCursor.requestsHome(body)
                    let motion: ScreenConfirmation.Kind = verticalScroll || scrollStep != nil ? .scroll : .navigation
                    defer { if handoff { previousLaunchFrame = nil } }
                    confirmation = ScreenConfirmation(before:reference,kind:tapped ? .tap : (handoff ? .launch : motion),
                                                      foregroundHome:foregroundHandoff)
                    feedback.began(at:lastAction,tap:tapped,target:tapPoint)
                    if navigated { cursor = GlideCursor(width:cursor.width,height:cursor.height) }
                    // Wait for a post-input image before acknowledging a tap or lift. If
                    // capture stalls, retain the guard against stale input.
                    let timeout = ContinuousClock.now.advanced(by:.milliseconds(2600))
                    try await frameGate.wait(until:timeout) {
                        feedback.pending != nil && streaming
                    }
                    // Slow captures may not have produced a comparable pair yet.
                    // Allow one bounded recovery for any input, waking on publication.
                    if feedback.pending == sentAt, streaming, confirmation?.needsRecovery == true {
                        try await frameGate.wait(until:timeout.advanced(by:.milliseconds(2600))) {
                            feedback.pending == sentAt && streaming
                        }
                    }
                    if feedback.pending != nil && streaming {
                        let unchanged = confirmation?.unchanged == true
                        if !unchanged { diagnostics.navigationTimeout() }
                        // Do not certify a no-op or replay it. Require a new observation
                        // before accepting any further input, including queued commands.
                        confirmation = nil
                        feedback.published(at:ProcessInfo.processInfo.systemUptime)
                        inputSince = .infinity
                        shareAfter = Date()
                        frameTime = .distantPast
                        issue = unchanged ? .noVisibleChange : .frameTimeout
                        throw GlideError("No visible response to input.")
                    }
                    guard confirmedAction == sentAt, streaming else {
                        issue = .screenChanged
                        throw GlideError("Observation interrupted.")
                    }
                    // Delivery alone does not prove the previous problem cleared.
                    lastHelp = nil
                    recovery = ScreenRecovery()
                    screenDelay = Date().timeIntervalSince(sentAt)
                }
                let outcome: GlideReport.Result = unconfirmed ? .deliveryFailed : (inputs > before ? .accepted : .processed)
                diagnostics.record(actionKind,outcome,since:began,arrival:arrival,scroll:scrollStep,
                                   link:linkPath,pickupMs:pickupMs,serviceMs:serviceMs)
                if let screenDelay {
                    if tapped { diagnostics.tapFrame(delay:screenDelay) }
                    else { diagnostics.navigationFrame(delay:screenDelay) }
                }
                if outcome == .accepted {
                    if [.click,.launch,.home].contains(actionKind) {
                        editBarrier.focused(arrival:arrival,confirmed:ProcessInfo.processInfo.systemUptime)
                    }
                    if [.text,.press,.launch,.home].contains(actionKind) {
                        editHint?.cancel()
                        editHint = nil
                    }
                    callRecovery.actionSucceeded()
                    if actionKind != .move { keyFailures.reset() }
                }
                if outcome == .accepted && !recordedFirstPhoneAction {
                    recordedFirstPhoneAction = true
                    SkyPhoneAnalytics.trackSessionMilestone(.firstPhoneAction,elapsed:ProcessInfo.processInfo.systemUptime-origin)
                }
            } catch {
                try Task.checkCancellation()
                cancelContact()
                if error is ProtectedButton {
                    issue = .safetyCheck
                    display(SessionNote(.help,"Inky blocked this tap. Check ChatGPT → Protection."))
                }
                if let delivery = error as? PhoneInputDelivery.Failure {
                    switch delivery {
                    case .contextChanged: issue = .contextChanged
                    case .invalidAction: issue = .invalidAction
                    }
                }
                diagnostics.record(actionKind,issue,since:began,arrival:arrival,scroll:scrollStep,link:linkPath,
                                   pickupMs:pickupMs,serviceMs:serviceMs,
                                   rejectedPress:actionKind == .press && issue == .invalidAction ? .init(body) : nil)
                if streaming && arrival >= acceptingNotesSince && !checking {
                    switch issue {
                    case .invalidAction where actionKind == .press:
                        editBarrier.rejected(now:ProcessInfo.processInfo.systemUptime)
                        deferEditHint()
                    case .invalidAction where actionKind == .hotkey:
                        // Keep the failed receipt. Allow a fresh-screen fallback before interrupting.
                        if launch == nil, keyFailures.missed(at: ProcessInfo.processInfo.systemUptime) {
                            display(SessionNote(.help,"That key isn’t available. Which on-screen control should I use?"))
                        }
                    case .unsupported where actionKind != .click, .invalidAction where actionKind != .click:
                        if launch == nil { display(SessionNote(.help,"That control isn’t available. What should I try instead?")) }
                    case .invalidAction, .inputUnavailable, .frameTimeout, .screenChanged, .noVisibleChange,
                         .deliveryFailed where launch == nil:
                        if note?.kind == .progress { display(nil) }
                        if recovery.missed(at:ProcessInfo.processInfo.systemUptime) {
                            display(SessionNote(.help,"Check the last action on your phone before continuing."))
                        }
                    default: break
                    }
                }
                // Keep stale commands blocked. Use the previously accepted
                // failure receipt without replaying input on a changed screen.
                if issue != .oldView { failedInputs += 1 }
                receipt["status"] = "failed"
                receipt["code"] = "execution_failed"
            }
            receipt["timestamp"] = Int((ProcessInfo.processInfo.systemUptime-origin)*1e6)
            receipts[id] = receipt; replies?.append(receipt,afterFrame:awaitView)
        }
    }
}
