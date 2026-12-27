import DeviceHubClient
import Foundation
import MuseLink
import Observation
import UIKit

/// One session with Muse or Apple: the paired phone, screen sharing and the assistant, started and stopped together.
@MainActor @Observable final class MuseLive {
    enum Phase { case off, preparing, live }

    let assistant: Assistant
    /// Shared with Automatic only for the duration of a routed request.
    let link: MuseLink
    /// Automatic uses local speech recognition and the on-device command path.
    let apple: AppleAssistant?
    let talk: MuseTalk
    private(set) var phase = Phase.off
    private(set) var message = ""
    private(set) var needsPhoneSetup = false
    static let autoApprovalKey = ActionApprovalRoute.muse.key
    private var sessionApproval: SessionApproval?
    private var transactionApproval: SessionApproval?
    private var currentTransactionKey: String? {
        currentApprovalKey.map { TransactionPermission.key(for: $0) }
    }
    var sessionTransactionApproval: Bool {
        transactionApproval?.allows(key: currentTransactionKey, generation: link.pairingGeneration) == true
    }
    var sessionAutoApproval: Bool {
        sessionApproval?.allows(key: currentApprovalKey, generation: link.pairingGeneration) == true
    }

    static func approvalKey(for assistant: Assistant, provider: CloudProvider?, allowsMuse: Bool) -> String? {
        switch assistant {
        case .muse: autoApprovalKey
        case .apple: allowsMuse ? ActionApprovalRoute.iphoneWithMuse.key : ActionApprovalRoute.iphone.key
        case .cloud: provider.map { ActionApprovalRoute.cloud($0).key }
        case .chatGPT: nil
        }
    }

    private var currentApprovalKey: String? {
        let allowsMuse = UserDefaults.standard.bool(forKey: Assistant.automaticSharingKey)
        if assistant == .muse || (assistant == .apple && allowsMuse) {
            guard link.paired else { return nil }
        }
        return Self.approvalKey(for: assistant, provider: CloudSettings.selected, allowsMuse: allowsMuse)
    }

    private(set) var autoApproveAll = false

    func setAutoApproval(_ enabled: Bool) {
        guard assistant == .muse, phase == .off, !enabled || link.paired else { return }
        autoApproveAll = enabled
        UserDefaults.standard.set(enabled, forKey: Self.autoApprovalKey)
    }

    var autonomy: ActionAutonomy {
        didSet {
            UserDefaults.standard.set(autonomy.rawValue, forKey: Self.autonomyKey(assistant))
            phone?.autonomy = autonomy
            pending = nil
        }
    }

    struct Approval: Identifiable {
        let id = UUID()
        let action: String
        let returnToApp: Bool
        var accepted = false
    }
    private(set) var pending: Approval?

    func decide(_ id: UUID, allow: Bool) {
        guard pending?.id == id, UIApplication.shared.applicationState == .active else { return }
        if allow { pending?.accepted = true } else { pending = nil }
    }

    /// Only the foreground app can accept. A notification never contains the action or an approval button.
    private func ask(_ action: String, returnToApp: Bool, until deadline: ContinuousClock.Instant) async throws {
        let request = Approval(action: action, returnToApp: returnToApp)
        guard pending == nil, phase == .live, !isPaused else { throw CancellationError() }
        pending = request
        defer { if pending?.id == request.id { pending = nil } }
        assistant.replies.notifyStatus("Open Inky to review one action.")
        while ContinuousClock.now < deadline, phase == .live, !isPaused, pending?.id == request.id {
            try Task.checkCancellation()
            if pending?.accepted == true { return }
            try await Task.sleep(for: .milliseconds(100))
        }
        throw MuseCommandError(MuseSafety.howToAllow)
    }
    /// Muse can't hear, see or touch anything until this is lifted. The session itself stays open.
    var isPaused = false {
        didSet {
            if isPaused { pending = nil }
            talk.muted = isPaused || recoveringPhone
            phone?.isPaused = isPaused
            capture?.publishWandFrames(phase == .live && !isPaused && !recoveringPhone)
        }
    }
    /// Why Muse can't control the phone at the moment, during a session.
    private(set) var trouble: MusePhone.Trouble?
    private(set) var recoveringPhone = false

    @ObservationIgnored private var model: ProbeModel?
    @ObservationIgnored private var phone: MusePhone?
    @ObservationIgnored private var capture: LiveDisplayCapture?
    @ObservationIgnored private var work: Task<Void, Never>?
    @ObservationIgnored private var dropouts: MuseDropouts?

    /// Phone control can't connect while the iPhone is on cellular data. It connects while the phone is offline and
    /// then stays connected, so without Wi-Fi the owner is led through going offline for a moment.
    private(set) var offlineStep: CellularStartup?
    private(set) var offlineProgress: CellularProgress?
    private(set) var offlineNote = ""
    private(set) var offlineBusy = false
    /// Off after a start that failed, or a declined sharing prompt would come back again and again.
    private(set) var offlineGoesOn = true
    @ObservationIgnored private var offlineWork: Task<Void, Never>?
    /// This attempt uses a connection that was made offline. Without Wi-Fi it can't be made again, so a start
    /// that fails before it is live keeps it and returns to the guide.
    @ObservationIgnored private var startedOffline = false

    init(_ assistant: Assistant) {
        self.assistant = assistant
        let times = MuseTimes()
        link = MuseLink()
        apple = assistant != .muse ? AppleAssistant(times: times, muse: link, cloud: assistant == .cloud) : nil
        talk = MuseTalk(link: apple ?? link, assistant: assistant, times: times)
        // Allowed for each on its own: one that makes more mistakes must not inherit it.
        autonomy = UserDefaults.standard.string(forKey: Self.autonomyKey(assistant)).flatMap(ActionAutonomy.init(rawValue:)) ?? .balanced
        if assistant == .muse, link.paired {
            #if DEBUG
            // Apply the installation choice once. An explicit off or pairing reset wins.
            if ProcessInfo.processInfo.arguments.contains("--enable-muse-auto-approval"),
               UserDefaults.standard.object(forKey: Self.autoApprovalKey) == nil {
                UserDefaults.standard.set(true, forKey: Self.autoApprovalKey)
                StartTrace.note("Muse auto approval enabled")
            }
            #endif
            autoApproveAll = UserDefaults.standard.bool(forKey: Self.autoApprovalKey)
        }
    }

    private func bind(_ device: DeviceSession, model: ProbeModel, capture: LiveDisplayCapture) {
        let approval = sessionApproval
        let phone = MusePhone(model: model, device: device, times: talk.times, apple: apple != nil,
                              onDevice: assistant == .apple, autoApproveAll: approval != nil,
                              allowsTransactions: { [weak self] in self?.sessionTransactionApproval == true },
                              sharing: { [weak capture] in capture?.usable == true },
                              upload: { [weak self] jpeg, path in await self?.link.upload(jpeg, to: path) ?? false })
        self.phone = phone
        if assistant == .apple {
            phone.fenceInput = { [weak capture] in capture?.fenceWandInput() }
        }
        phone.autonomy = autonomy
        phone.isPaused = isPaused
        phone.approve = { [weak self, weak phone] action, returnToApp, deadline in
            guard let self, let phone, self.phone === phone else { throw CancellationError() }
            try await self.ask(action, returnToApp: returnToApp, until: deadline)
        }
        let handle: @MainActor @Sendable (MuseCommand, Double) async -> MuseReply = { [weak self, weak phone] command, seconds in
            guard let self, let phone, self.phone === phone, !Task.isCancelled else { return .fail("the session has ended") }
            if let approval, !approval.allows(key: currentApprovalKey, generation: link.pairingGeneration) {
                return .fail("Approval settings changed. Restart sharing.")
            }
            if command != .health { talk.noteCommand() }
            if apple == nil && command != .health && !isPaused { talk.activity.showProgress("Working") }
            return await phone.handle(command, within: seconds)
        }
        if let apple { apple.onCommand = handle } else { link.onCommand = handle }
    }

    static func autonomyKey(_ assistant: Assistant) -> String {
        "skymuse.autonomy." + assistant.rawValue
    }

    var isReady: Bool {
        if assistant == .cloud { return CloudSettings.ready }
        return apple == nil ? link.paired : AppleAssistant.obstacle == nil
    }
    var linkState: MuseLink.State { apple?.state ?? link.state }

    #if DEBUG
    var orderedTrial: Bool {
        assistant == .apple && AppleAssistant.calculatorCheck &&
            ProcessInfo.processInfo.arguments.contains("--inky-ordered-trial") &&
            !UserDefaults.standard.bool(forKey: Assistant.automaticSharingKey)
    }
    #endif

    func start(_ model: ProbeModel, confirmSwitch: @escaping @MainActor () async -> Bool) {
        guard phase == .off, isReady else { return }
        sessionApproval = SessionApproval(key: currentApprovalKey, generation: link.pairingGeneration)
        transactionApproval = SessionApproval(key: currentTransactionKey, generation: link.pairingGeneration)
        if !startedOffline { OfflineLaunch.shared.userStarted() }
        phase = .preparing
        talk.prepareReport()
        message = ""
        needsPhoneSetup = false
        trouble = nil
        isPaused = false
        self.model = model
        work = Task { [weak self] in
            do { try await self?.run(model, confirmSwitch) }
            catch {
                guard !Task.isCancelled else { return }
                if await self?.offersOfflineStart(after: error, model) == true { return }
                // Cancelled while the path was checked: a newer attempt may be running.
                guard !Task.isCancelled else { return }
                self?.explain(error, model)
            }
        }
    }

    private func run(_ model: ProbeModel, _ confirmSwitch: @MainActor () async -> Bool) async throws {
        try await model.restorePhone(confirmSwitch: confirmSwitch)
        try Task.checkCancellation()
        guard model.readyToStream, var device = model.session else { throw GlideError("Inky couldn’t read your screen.") }
        clearVerificationFailure()
        let route = model.localConnection.manualStartGeneration
        let capture = LiveDisplayCapture()
        self.capture = capture
        // Let approved display frames race slow paired stills. The paired session
        // still validates foreground, geometry and touch readiness before use.
        if assistant == .muse || assistant == .cloud || assistant == .apple { capture.enableWandFrames(talk.times) }
        do {
            try await capture.open(deliver: { _, _ in }, onGap: {},
                                   fail: { [weak self] in self?.stop("Screen sharing ended.", cause: .sharingEnded) })
        } catch {
            try Task.checkCancellation()
            throw GlideError("Screen sharing didn’t start. Tap Start sharing, then approve sharing the entire screen.")
        }
        try Task.checkCancellation()
        guard model.session?.id == device.id else { throw GlideError("Phone control disconnected.") }
        // Before the owner can leave the app: the microphone can't be opened from behind another one.
        await talk.start()
        try Task.checkCancellation()
        if talk.style == .call, SessionNotifications.preferred {
            await assistant.replies.requestNotifications()
            try Task.checkCancellation()
        }
        guard model.session?.id == device.id, capture.usable else { throw GlideError("Screen sharing or phone control stopped. Tap Start sharing to try again.") }
        bind(device, model: model, capture: capture)
        phase = .live
        capture.publishWandFrames(!isPaused)
        talk.startActivity(backgrounded: UIApplication.shared.applicationState == .background)
        // While this is set the phone connection skips its development checks of every picture.
        let (signals, signal) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        model.liveFrameSignal = signal
        if let apple { apple.connect() } else { link.connect() }
        let watch = Task {
            while !Task.isCancelled {
                signal.yield(())
                do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
            }
        }
        defer { watch.cancel() }
        var troubledTicks = 0
        var waitingForTouch = false
        #if DEBUG
        let trialStart = ContinuousClock.now
        var trialPhase = 0
        var trialFinished: ContinuousClock.Instant?
        #endif
        #if DEBUG && SKYMUSE_WG_CHECK
        var testPending = assistant == .cloud && ProcessInfo.processInfo.arguments.contains("--check-wifi-live")
        let testDeadline = ContinuousClock.now + .seconds(20)
        #endif
        dropouts = MuseDropouts(times: talk.times)
        for await _ in signals {
            guard !Task.isCancelled else { return }
            if model.session?.id != device.id {
                #if DEBUG && SKYMUSE_WG_CHECK
                if ProcessInfo.processInfo.arguments.contains("--check-wifi-live") {
                    StartTrace.note("directcheck live session disconnected")
                    stop("Direct Wi-Fi disconnected.", cause: .phoneDisconnected)
                    return
                }
                #endif
                let started = ContinuousClock.now
                recoveringPhone = true
                capture.publishWandFrames(false)
                trouble = .phone
                pending = nil
                phone?.cancel()
                phone = nil
                link.onCommand = nil
                apple?.onCommand = nil
                talk.noteTrouble(.phone)
                talk.suspendForPhoneRecovery()
                link.disconnect()
                let restored = await model.recoverLivePhone(device, route: route, capture: capture) {
                    self.phase == .live && self.capture === capture && !self.talk.sharingExpired
                }
                guard !Task.isCancelled, phase == .live, self.capture === capture else { return }
                guard !talk.sharingExpired else {
                    stop("Sharing ended after two minutes of inactivity.", cause: .inactivity)
                    return
                }
                guard capture.running else {
                    stop("Screen sharing ended.", cause: .sharingEnded)
                    return
                }
                guard let restored, capture.usable, restored.id == model.session?.id else {
                    talk.times.add("phone recovery failed", since: started)
                    stop("Phone control disconnected. Tap Start sharing to reconnect.", cause: .phoneDisconnected)
                    return
                }
                device = restored
                bind(restored, model: model, capture: capture)
                waitingForTouch = false
                troubledTicks = 0
                trouble = nil
                recoveringPhone = false
                capture.publishWandFrames(!isPaused)
                talk.times.add("phone reconnected", since: started)
                if apple == nil { link.connect() }
                talk.resumeAfterPhoneRecovery(paused: isPaused)
            }
            if talk.sharingExpired {
                stop("Sharing ended after two minutes of inactivity.", cause: .inactivity)
                return
            }
            talk.tick()
            #if DEBUG
            // Runs only after the normal picker and readiness checks complete.
            if orderedTrial, let apple {
                guard !isPaused, !sessionAutoApproval, !sessionTransactionApproval, pending == nil,
                      talk.times.steps["hearing"] == nil, trialStart.duration(to: .now) < .seconds(85) else {
                    stop("Calculator check stopped.")
                    return
                }
                if let trialFinished {
                    if trialFinished.duration(to: .now) >= .seconds(5) {
                        stop("Calculator check ended.")
                        return
                    }
                } else if talk.phase == .on, capture.usable, model.inputReady, !apple.isWorking {
                    switch trialPhase {
                    case 0:
                        let request = "In Calculator, tap half of fourteen then tap the square root of nine then tap two plus three then tap double two then tap eight minus one."
                        if apple.checkCalculatorSequence(request) { trialPhase = 1 }
                    case 1:
                        guard talk.times.steps["display verified"]?.count == 1 else {
                            trialFinished = .now
                            continue
                        }
                        if apple.checkCalculatorSequence("What was the last number?") { trialPhase = 2 }
                    default:
                        if talk.reply == "Calculator showed 73547." { talk.times.add("trial recall verified", 0) }
                        trialFinished = .now
                    }
                }
            }
            #endif
            #if DEBUG && SKYMUSE_WG_CHECK
            if testPending {
                if phase != .live || isPaused || Task.isCancelled || !capture.running || ContinuousClock.now >= testDeadline {
                    testPending = false
                    StartTrace.note("directcheck command cancelled")
                } else if let apple, talk.phase == .on, capture.usable, phone != nil, model.readyToStream {
                    testPending = !apple.checkLiveCalculator()
                }
            }
            #endif
            // The native ready event can arrive just after its frame. Wake this
            // loop immediately instead of waiting for the next frame or watchdog.
            if model.inputReady { waitingForTouch = false }
            else if !waitingForTouch {
                waitingForTouch = true
                _ = withObservationTracking { model.inputReady } onChange: { signal.yield(()) }
            }
            dropouts?.note(isReady: model.inputReady, picture: model.latestFrame?.metadata.receivedAt)
            // Both can drop out for a moment while an app opens. Only what lasts is worth saying.
            let now = phone?.trouble
            troubledTicks = now == nil ? 0 : troubledTicks + 1
            let lasting = troubledTicks >= 8 ? now : nil
            if trouble != lasting {
                trouble = lasting
                if let lasting { talk.noteTrouble(lasting) }
            }
            if case .rejected(let reason) = linkState { stop(reason, cause: .rejected); return }
        }
    }

    private func clearVerificationFailure() {
        if UserDefaults.standard.string(forKey: PhoneSetupRecovery.key) == PhoneSetupRecovery.verification.rawValue {
            UserDefaults.standard.removeObject(forKey: PhoneSetupRecovery.key)
        }
    }

    private func offersOfflineStart(after error: Error, _ model: ProbeModel) async -> Bool {
        StartTrace.note("\(assistant) start failed: \(StartTrace.kind(error))")
        guard !startedOffline, CellularStartup.mayBeCellular(error, isPhoneFault: model.failedAtPhone) else { return false }
        let path = await CellularStartup.Path.sample()
        StartTrace.note("path \(path.name)")
        let wifiRetry = path == .wifi ? await CellularStartup.offerWiFiRetry(error, model: model) : false
        guard path == .cellular || wifiRetry, !Task.isCancelled, phase == .preparing else { return false }
        stop(cause: .cellularRestart)
        offlineProgress = nil
        offlineNote = ""
        offlineGoesOn = true
        if wifiRetry {
            offlineStep = .pauseOfflineOnly
            StartTrace.note("Wi-Fi offline retry offered")
            return true
        }
        offlineStep = .pause
        StartTrace.note("offline start offered")
        guard isReady, CellularStartup.isFrontmost, !model.backgrounded,
              !model.failedAtPhone, model.localConnection.status == .connected else { return true }
        CellularStartup.runCellularShortcutIfEnabled { [weak self] in
            self?.offlineShortcutTimedOut(model)
        }
        if OfflineLaunch.shared.awaitingReturn { offlineProgress = .opening }
        return true
    }

    func offlineShortcutTimedOut(_ model: ProbeModel) {
        guard offlineStep == .pause else { return }
        guard offlineProgress != nil else { cancelOfflineStart(model); return }
        offlineWork?.cancel()
        offlineProgress = nil
        offlineGoesOn = false
        offlineStep = .pauseOfflineOnly
        offlineNote = "The shortcut didn’t finish. Check Cellular Data before continuing manually."
    }

    /// Opens the guide for a shortcut that has already taken the phone offline.
    func beginOfflineStart() {
        guard phase == .off else { return }
        if offlineStep == .pause, offlineProgress == .opening {
            offlineProgress = .connecting
            return
        }
        guard offlineStep == nil else { return }
        offlineProgress = nil
        StartTrace.note("offline start from the shortcut")
        message = ""
        offlineNote = ""
        offlineGoesOn = true
        offlineStep = .pause
    }

    /// The button of the offline guide: connect while offline, then start once the phone is back online.
    func continueOfflineStart(_ model: ProbeModel) {
        guard let step = offlineStep, !offlineBusy, phase == .off, CellularStartup.isFrontmost else { return }
        offlineBusy = true
        offlineNote = ""
        offlineWork = Task { [weak self] in
            defer { self?.offlineBusy = false }
            let path = await CellularStartup.Path.sample()
            guard let self, !Task.isCancelled, offlineStep == step else { return }
            StartTrace.note("offline step \(step) on \(path.name)")
            if step == .resume {
                guard path == .cellular || path == .wifi else {
                    offlineNote = "Once you’re back online, tap Start sharing again."
                    return
                }
                StartTrace.note("resume: \(model.startState)")
                guard await model.stillReady() else {
                    StartTrace.note("connection lost before resume: \(model.startState)")
                    // Cancelled meanwhile: that has already closed the connection and said why.
                    if !Task.isCancelled {
                        endOfflineStart(model, "Phone control was interrupted when the connection changed. Tap Start sharing to try again.")
                    }
                    return
                }
                guard !Task.isCancelled, offlineStep == .resume, CellularStartup.isFrontmost else { return }
                offlineProgress = nil
                offlineStep = nil
                startedOffline = true
                start(model) { false }
                return
            }
            guard step.accepts(path) else {
                offlineNote = step == .pauseOfflineOnly ? "Turn off both Wi-Fi and Cellular Data, then retry."
                    : "Stay in Airplane Mode with Wi-Fi off, or turn off Cellular Data. Then retry."
                return
            }
            do {
                try await model.restorePhone()
                guard !Task.isCancelled, offlineStep == step, model.readyToStream, CellularStartup.isFrontmost else { throw CancellationError() }
                clearVerificationFailure()
                StartTrace.note("connected offline: \(model.startState)")
                // A paired Automatic session needs the cellular shortcut to finish restoring data.
                // Local-only sessions can remain offline.
                if step != .pauseOfflineOnly && assistant == .apple && !(link.paired && UserDefaults.standard.bool(forKey: Assistant.automaticSharingKey)) {
                    offlineProgress = nil
                    offlineStep = nil
                    startedOffline = true
                    start(model) { false }
                } else {
                    offlineStep = .resume
                }
            } catch {
                guard !Task.isCancelled else { return }
                StartTrace.note("offline connect failed: \(StartTrace.kind(error))")
                let vpn = (error as? GlideReconnectError) == .tunnel
                endOfflineStart(model, vpn ? "The local VPN isn’t connected. Turn on the \(AppVPN.name) VPN in Settings → VPN, then try again."
                                           : "Phone control couldn’t connect while offline. Go back online and try again, or join Wi-Fi.")
            }
        }
    }

    func cancelOfflineStart(_ model: ProbeModel) {
        guard offlineStep != nil else { return }
        OfflineLaunch.shared.cancelAutomaticRun()
        StartTrace.note("offline start cancelled")
        endOfflineStart(model, "If you went offline, turn off Airplane Mode or turn Cellular Data back on.")
    }

    private func endOfflineStart(_ model: ProbeModel, _ text: String) {
        offlineWork?.cancel()
        offlineWork = nil
        offlineProgress = nil
        offlineStep = nil
        message = text
        guard phase == .off, model.hasSession || model.discoveryActive, !model.closing else { return }
        Task { await model.stop() }
    }

    /// Local and immediate: nothing here waits for Muse or the network.
    func stop(_ reason: String = "", cause: MuseTalk.EndCause = .userStop) {
        guard phase != .off else { return }
        pending = nil
        let wasLive = phase == .live
        phase = .off
        sessionApproval = nil
        transactionApproval = nil
        recoveringPhone = false
        message = reason
        dropouts?.finish()
        dropouts = nil
        talk.stop(cause)
        if apple != nil { InkyLibrary.shared.finish() }
        apple?.disconnect()
        link.disconnect()
        phone?.cancel()
        phone = nil
        work?.cancel()
        work = nil
        capture?.close()
        capture = nil
        trouble = nil
        isPaused = false
        model?.liveFrameSignal?.finish()
        model?.liveFrameSignal = nil
        let keeps = startedOffline && !wasLive && model?.readyToStream == true
        startedOffline = false
        if keeps {
            StartTrace.note("start failed, offline connection kept")
            offlineNote = reason
            offlineGoesOn = false
            offlineStep = .resume
        } else if wasLive || model?.hasSession == true {
            // Closing the phone connection also lifts any finger or key that is still down.
            model?.disconnectAfterLiveStop()
        }
        model = nil
    }

    private func explain(_ error: Error, _ model: ProbeModel) {
        var text = error.localizedDescription
        var recovery: PhoneSetupRecovery?
        if let issue = error as? DiscoveryIssue {
            text = issue.guidance
            recovery = PhoneSetupRecovery(issue: issue)
        } else if let issue = error as? GlideReconnectError {
            switch issue {
            case .missingTunnel:
                stop(GlideReconnectError.missingTunnelMessage, cause: .startup)
                return
            case .tunnel:
                text = "The local VPN isn’t connected. Turn on the \(AppVPN.name) VPN in Settings → VPN, then try again."
            case .pairing, .choose:
                text = "Set up phone control first."
                needsPhoneSetup = true
            case .network: text = "Check Local Network access for Inky, then try again. Without Wi-Fi, turn on Airplane Mode before you start."
            case .busy: text = "Phone control is busy. Try again in a moment."
            case .unavailable: text = "Phone control isn’t available. Keep your iPhone unlocked and try again."
            }
        }
        if model.lastFailure == .peerAuthenticationFailed || model.lastFailure == .pairingRejected { recovery = .pairAgain }
        if let recovery {
            UserDefaults.standard.set(recovery.rawValue, forKey: PhoneSetupRecovery.key)
            needsPhoneSetup = true
        }
        stop(text, cause: .startup)
    }
}
