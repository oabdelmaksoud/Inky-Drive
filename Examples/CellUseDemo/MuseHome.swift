import ImageIO
import MuseLink
import SwiftUI
import UIKit

struct MuseHome: View {
    let model: ProbeModel
    let assistant: Assistant
    @AppStorage("skymuse.cloud.provider") private var cloudProvider = ""
    @State private var tools = false
    @State private var live: MuseLive
    @State private var vpnChoice = VPNChoice(.session)
    @State private var editingModels = false
    @State private var sheet: Sheet?
    @State private var problem = ""
    @State private var startAfterGuide = false
    @State private var pendingAssistant: Assistant?
    @AppStorage(Assistant.key) private var selectedAssistant = Assistant.chatGPT
    @State private var inbox: ReplyInbox
    @AppStorage("glide.connectedOnce") private var returning = false
    @AppStorage(PhoneSetupRecovery.key) private var recovery = PhoneSetupRecovery.none
    @Environment(\.scenePhase) private var phase
    @Environment(\.dynamicTypeSize) private var textSize
    @AppStorage private var sawGuide: Bool
    @AppStorage(Assistant.automaticSharingKey) private var allowsMuse = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric private var orbSize = 164.0
    private let ink = AssistantStyle.ink
    private let blue = AssistantStyle.blue

    init(model: ProbeModel, assistant: Assistant) {
        self.model = model
        self.assistant = assistant
        _sawGuide = AppStorage(wrappedValue: false, assistant == .cloud ? "skymuse.cloud.sawGuide" : assistant == .apple ? "skymuse.automatic.sawGuide" : "glide.sawSharingGuide")
        _live = State(initialValue: MuseLive(assistant))
        _inbox = State(initialValue: assistant.replies.inbox)
    }

    private var name: String { assistant.name }
    private var isAutomatic: Bool { assistant == .apple || assistant == .cloud }

    private enum Sheet: String, Identifiable {
        case pair, scanner, phone, settings, guide
        var id: String { rawValue }
    }

    private var phoneReady: Bool {
        (recovery == .none || recovery == .verification) && ((returning && model.localConnection.hasEmbeddedProvider) || model.phoneReady)
    }

    private var playingReply: Bool {
        live.talk.appleVoice?.playing == true || live.talk.appleVoice?.speakerMuted == true
    }
    private var isListening: Bool {
        isConnected && live.talk.phase == .on && !live.talk.muted && !playingReply &&
        !live.talk.hearsNothing && !live.talk.isWaiting
    }
    private var isConnected: Bool { live.phase == .live && !live.recoveringPhone && live.linkState == .connected && live.trouble == nil && !live.isPaused }
    private var showsReply: Bool {
        isConnected && !live.talk.reply.isEmpty && !live.talk.hearsNothing && !live.talk.isWaiting
    }

    private var title: String {
        switch live.phase {
        case .preparing: return "Getting ready…"
        case .off where live.isReady && !model.localConnection.hasEmbeddedProvider && !model.phoneReady:
            return "Inky VPN missing"
        case .off: return assistant == .cloud && !live.isReady ? "Choose a provider" : !live.isReady ? (isAutomatic ? "Automatic Mode isn’t ready" : "Connect Muse") : phoneReady ? "Ready to dive?" : "Connect this iPhone"
        case .live: break
        }
        if live.recoveringPhone { return live.isPaused ? "Paused · Reconnecting…" : "Reconnecting…" }
        if live.isPaused { return "Paused" }
        if let trouble = live.trouble { return trouble == .sharing ? "\(name) can’t see your screen" : "Touch isn’t ready" }
        switch live.linkState {
        case .connected: break
        case .waiting: return "Reconnecting…"
        default: return "Connecting…"
        }
        if live.talk.hearsNothing { return "No sound detected" }
        if live.talk.isWaiting { return "Working" }
        if showsReply { return "Reply" }
        return switch live.talk.phase {
        case .on: playingReply ? "Speaking" : live.talk.muted ? "Microphone muted" : "Listening"
        case .starting: "Connecting…"
        case .off: "Microphone off"
        }
    }

    private var subtitle: String {
        switch live.phase {
        case .preparing: return "Keep Inky open. When iOS asks, share your entire screen."
        case .off where live.isReady && !model.localConnection.hasEmbeddedProvider && !model.phoneReady:
            return GlideReconnectError.missingTunnelMessage
        case .off:
            if assistant == .cloud {
                return live.isReady ? CloudSettings.homeSummary : "Choose a model in Settings."
            }
            if !live.isReady { return AppleAssistant.obstacle.flatMap { isAutomatic ? $0 : nil } ?? "Connect your Muse once. Inky then remembers it." }
            guard phoneReady else { return "Set up screen sharing and touch control." }
            if isAutomatic {
                return allowsMuse && live.link.paired ? "Muse handles complex requests."
                    : "Requests stay on this iPhone."
            }
            return "Share your screen and mic with Muse."
        case .live: break
        }
        if live.recoveringPhone { return "Restoring phone control. Voice input is paused and the last request won’t be repeated." }
        if live.isPaused { return "\(name) can’t hear you, see your screen or tap until you resume." }
        if live.trouble != nil { return "\(name) can’t control your iPhone right now. If this doesn’t clear in a few seconds, tap Stop, then start again." }
        if case .waiting(let reason) = live.linkState { return reason }
        guard live.linkState == .connected else { return assistant != .muse ? "Getting speech recognition ready. The first time can take a minute." : "" }
        if live.talk.hearsNothing {
            return "If you’re speaking, close Device Hub on your Mac. If that doesn’t help, restart your iPhone."
        }
        if showsReply { return live.talk.reply }
        if live.talk.isWaiting { return live.apple.map { $0.progress + " Say “stop” to cancel." } ?? "Muse is working on what you said. You can say more." }
        return switch live.talk.phase {
        case .on: "Say what you’d like to do."
        case .starting: assistant != .muse ? "Getting speech recognition ready. The first time can take a minute." : "Connecting your voice."
        case .off: assistant != .muse ? "Tap Talk to resume." : "You can still ask in the Muse app."
        }
    }

    var body: some View {
        GeometryReader { geo in
            let compact = geo.size.height < 690 || textSize >= .xxLarge
            ScrollView {
                VStack(spacing: 0) {
                    header(compact)
                    if live.phase == .off { AssistantSwitch(editingModels:$editingModels).padding(.top, 12) }
                    if !showsReply { Spacer(minLength: compact ? 12 : 30) }
                    bloom(geo.size, compact)
                        .task(id: avatarSyncKey) { await syncAvatar() }
                        .onChange(of: live.link.avatarCacheKey) { _, key in
                            guard assistant == .muse else { return }
                            if avatar?.owner != key { avatar = nil }
                            if key == nil { try? FileManager.default.removeItem(at: HomeAvatar.folder) }
                        }
                    status(geo.size, compact)
                    Spacer(minLength: compact ? 16 : 40)
                    if isListening {
                        VStack(spacing: 6) {
                            SkyListeningWave(sample: { live.talk.inputWaveform })
                            if showsReply { Text("Listening").font(.subheadline) }
                        }
                        .padding(.bottom, compact ? 12 : 28)
                    }
                    if live.phase == .off, live.isReady, phoneReady, assistant == .muse {
                        MuseStylePicker(talk: live.talk)
                            .accessibilityHint(live.talk.style.explanation)
                            .frame(maxWidth: 340).padding(.bottom, 16)
                    }
                    if live.phase == .live, live.talk.style == .call { ReplyVolumeWarning() }
                    #if DEBUG
                    if live.orderedTrial, let trial = InkyTrial.current {
                        Text(trial.title + " · stops automatically")
                            .font(.caption).padding(.bottom, 6)
                            .accessibilityIdentifier(trial == .navigation ? "inky.navigation.trial" : "inky.calculator.trial")
                    }
                    #endif
                    if live.phase == .live { sessionControls } else { primaryButton }
                    footer
                    Color.clear.frame(height: compact ? 12 : 30).accessibilityHidden(true)
                }
                .padding(.horizontal, 24)
                .frame(maxWidth: .infinity, minHeight: geo.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .multilineTextAlignment(.center).foregroundStyle(ink).tint(blue)
        .background(LinearGradient(colors: [Color(red: 0.88, green: 0.94, blue: 1), Color(red: 0.98, green: 0.99, blue: 1)],
                                   startPoint: .top, endPoint: .bottom).ignoresSafeArea())
        .preferredColorScheme(.light)
        .accessibilityHidden(vpnChoice.presented || live.offlineStep != nil || live.pending != nil)
        .allowsHitTesting(!vpnChoice.presented && live.offlineStep == nil && live.pending == nil)
        .overlay {
            if let request = live.pending {
                review(request)
            } else if let step = live.offlineStep {
                CellularStartupView(step: step, working: live.offlineBusy, message: live.offlineNote,
                                    progress: live.offlineGoesOn ? live.offlineProgress : nil, consent: offlineConsent,
                                    cancel: { live.cancelOfflineStart(model) }, proceed: { live.continueOfflineStart(model) })
                    .task(id: step) {
                        await CellularStartup.watch(step, goesOn: live.offlineGoesOn,
                                                    isFree: { CellularStartup.isFrontmost && !live.offlineBusy && live.offlineStep == step &&
                                                        !(live.offlineProgress == .opening && OfflineLaunch.shared.awaitingReturn) },
                                                    proceed: { live.continueOfflineStart(model) },
                                                    giveUp: { if live.offlineStep == .resume { live.cancelOfflineStart(model) } })
                    }
            } else if vpnChoice.presented {
                NavigationStack {
                    VPNConflictScreen(offerDownload: false) { vpnChoice.resolve($0 && phase == .active) }
                }
            }
        }
        .sensoryFeedback(.impact(weight: .light, intensity: 0.75), trigger: live.phase == .live) { was, now in !was && now }
        .sensoryFeedback(.impact(weight: .medium, intensity: 0.85), trigger: live.phase == .live) { was, now in was && !now }
        .sheet(item: $sheet, onDismiss: {
            // Change the owning home after the sheet leaves, keeping each inbox and approval mode intact.
            if let next = pendingAssistant {
                pendingAssistant = nil
                if live.phase == .off { selectedAssistant = next }
                return
            }
            guard startAfterGuide else { return }
            startAfterGuide = false
            sawGuide = true
            if phase == .active, live.phase == .off { primaryAction() }
        }) { sheet in
            switch sheet {
            case .settings:
                MuseSettings(model: model, live: live, phoneReady: phoneReady, chooseAssistant: { next in
                    guard live.phase == .off else { return }
                    pendingAssistant = next
                    self.sheet = nil
                }, pairAgain: { self.sheet = .pair })
            case .guide:
                if assistant == .apple, live.link.paired {
                    SharingGuide(disclosure: Assistant.automaticDisclosure, continueLocally: {
                        allowsMuse = false
                        startAfterGuide = true
                    }) {
                        allowsMuse = true
                        startAfterGuide = true
                    }
                } else {
                    SharingGuide(recipient: assistant.recipient, disclosure: assistant != .muse ? offlineConsent : nil) {
                        startAfterGuide = true
                    }
                }
            case .pair: MusePairSetup(link: live.link) { self.sheet = .scanner }
            case .scanner: MuseScanner(onScanned: pair)
            case .phone: NavigationStack { PhoneSetup(model: model) }
            }
        }
        .sheet(isPresented: $inbox.presented) { ReplyHistory(live: nil, inbox: inbox, assistant: assistant) }
        .onChange(of: live.link.accountChanges) { _, _ in resetPairingPermissions() }
        .onChange(of: live.link.pairingGeneration) { _, _ in
            // A new pairing for the same username keeps history but needs fresh consent.
            resetAutoApproval()
        }
        // Muse itself can end the pairing too.
        .onChange(of: live.apple?.progress) { _, value in
            if let value, !value.isEmpty, !live.isPaused { live.talk.activity.showProgress(value) }
        }
        .onChange(of: live.link.paired) { _, paired in
            if !paired { resetPairingPermissions() }
        }
        .onChange(of: live.needsPhoneSetup) { _, needed in
            if needed, phase == .active { sheet = .phone }
        }
        // The Start Inky shortcut asks to share with OpenAI, so it never starts a Muse session.
        .onChange(of: SkydiveLaunch.shared.pending, initial: true) { _, _ in
            if SkydiveLaunch.shared.consume() { problem = "The Start Inky shortcut works with ChatGPT. Tap Start sharing for \(name)." }
        }
        .onChange(of: OfflineLaunch.shared.pending, initial: true) { _, _ in beginFromShortcut() }
        .onChange(of: live.offlineStep) { _, step in if step != .pause { OfflineLaunch.shared.finish() } }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in
            if model.pairing { model.prepareForSettings() }
        }
        .onOpenURL { url in
            if url == SkydiveAttributes.replyURL { inbox.open(inbox.items.first?.id) }
        }
        .onChange(of: phase) { _, phase in
            if phase != .inactive { live.talk.activity.setBackgrounded(phase == .background) }
            if phase == .background {
                vpnChoice.resolve(false)
                if live.offlineProgress != nil && !(live.offlineStep == .pause && OfflineLaunch.shared.awaitingReturn) {
                    live.cancelOfflineStart(model)
                }
                if live.phase == .preparing { live.stop("Keep Inky open until the session has started.", cause: .startup) }
            }
            if phase == .inactive, model.pairing { model.prepareForSettings() }
            else { model.sceneChanged(isBackground: phase == .background, streamingAudio: live.phase == .live) }
        }
        .onDisappear {
            vpnChoice.resolve(false)
            if live.offlineStep != nil {
                live.cancelOfflineStart(model)
                OfflineLaunch.shared.finish()
            }
            live.stop("The session ended when the assistant view closed.", cause: .viewDisappeared)
        }
    }

    private func review(_ request: MuseLive.Approval) -> some View {
        VStack(spacing: 18) {
            Label("Review this action", systemImage: "checkmark.shield").font(.title2.bold())
            ScrollView {
                Text(verbatim: request.action).font(.headline).privacySensitive()
            }.frame(maxHeight: 220)
            if request.returnToApp {
                Text("After approving, switch back to the same screen. If it changed, Inky will stop.")
                    .foregroundStyle(.secondary)
            }
            Button("Allow once") { live.decide(request.id, allow: true) }
                .buttonStyle(.borderedProminent).disabled(phase != .active)
                .accessibilityIdentifier("muse.approveOnce")
            Button("Decline", role: .cancel) { live.decide(request.id, allow: false) }
                .accessibilityIdentifier("muse.decline")
            Button("Stop session", role: .destructive) { live.stop() }
        }
        .multilineTextAlignment(.center).padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.regularMaterial)
    }

    private func header(_ compact: Bool) -> some View {
        Text("Inky")
            .font(.title2.weight(.semibold)).padding(.top, compact ? 16 : 26).frame(maxWidth: .infinity)
        .overlay(alignment: .topLeading) {
            Button { inbox.open() } label: {
                Image(systemName: "bubble.left.and.text.bubble.right").font(.title3).padding(12)
            }
            .accessibilityLabel("Replies").accessibilityIdentifier("muse.replies").padding(.top, 14)
        }
        .overlay(alignment: .topTrailing) {
            HStack(spacing: 0) {
                if live.phase == .off && live.offlineProgress == nil && !live.offlineBusy { InkyToolsButton(model: model, presented: $tools).padding(.top, 14) }
                Button { sheet = .settings } label: {
                    Image(systemName: "gearshape").font(.title3).frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .accessibilityLabel("Settings").accessibilityIdentifier("muse.settings").padding(.top, 14)
            }
            .disabled(live.phase == .preparing)
        }
    }

    @State private var avatar: HomeAvatar?

    private var avatarSyncKey: String? {
        guard assistant == .muse, phase == .active, live.phase == .off,
              sheet == nil, !inbox.presented else { return nil }
        return live.link.avatarCacheKey
    }

    private func avatarStatus(_ value: String) {
        #if DEBUG
        try? Data(value.utf8).write(to: URL.cachesDirectory.appending(path: "MuseAvatarStatus.txt"), options: .atomic)
        #endif
    }

    private func syncAvatar() async {
        guard let key = avatarSyncKey else { return }
        if avatar?.owner != key { avatar = HomeAvatar.read(key) }
        var retry = 60
        while !Task.isCancelled, avatarSyncKey == key {
            if let saved = avatar?.saved {
                let age = Date().timeIntervalSince(saved)
                if age >= 0, age < 900 {
                    avatarStatus("cached idle=\(avatar?.idle != nil) working=\(avatar?.working != nil)")
                    try? await Task.sleep(for: .seconds(900 - age))
                    continue
                }
            }
            do {
                avatarStatus("requesting")
                let pack = try await live.link.fetchAvatar(dark: false)
                try Task.checkCancellation()
                guard avatarSyncKey == key else { return }
                if pack.incomplete, avatar != nil { throw URLError(.cannotLoadFromNetwork) }
                let next = try await HomeAvatar.save(pack, key: key) { avatarSyncKey == key }
                avatar = next
                avatarStatus("synced idle=\(next.idle != nil) working=\(next.working != nil)")
                if pack.incomplete { throw URLError(.cannotLoadFromNetwork) }
                retry = 60
            } catch {
                guard !Task.isCancelled, avatarSyncKey == key else { return }
                if let reason = error as? MuseAvatarTransportError {
                    avatarStatus("transport \(reason)")
                } else {
                    avatarStatus("failed \(String(describing: type(of: error)))")
                }
                try? await Task.sleep(for: .seconds(retry))
                retry = min(3600, retry * 2)
            }
        }
    }

    private func bloom(_ size: CGSize, _ compact: Bool) -> some View {
        let isActive = live.phase != .off
        let claude = assistant == .cloud && cloudProvider == CloudProvider.claude.rawValue
        let still = reduceMotion || claude
        let diameter = min(orbSize, size.width * (showsReply ? 0.22 : 0.33), size.height * (compact ? 0.15 : 0.25))
        let visible = sheet == nil && !inbox.presented
        return Group {
            if assistant == .muse, let avatar, avatar.owner == live.link.avatarCacheKey {
                let clip = isConnected && live.talk.isWaiting ? avatar.working ?? avatar.idle : avatar.idle
                MuseSyncedAvatar(image: avatar.image, clip: clip, size: diameter, visible: visible && !live.isPaused)
            } else {
                SkydiveBloom(size: diameter, listening: isListening, visible: visible,
                             artwork: claude ? .claude : assistant == .muse ? .muse : .inky,
                             idle: !isActive && !editingModels,
                             sample: { [live] in live.talk.inputWaveform })
            }
        }
            .scaleEffect(still ? 1 : isListening ? 1.055 : isActive ? 0.96 : 1)
            .animation(still ? nil : .spring(duration: 0.45, bounce: 0.19), value: isListening)
            .animation(still ? nil : .easeInOut(duration: 0.22), value: isActive)
            .padding(.vertical, !showsReply ? 0 : compact ? 20 : min(56, size.height * 0.07))
    }

    @ViewBuilder private func status(_ size: CGSize, _ compact: Bool) -> some View {
        if !showsReply {
            Text(title)
                .font(.largeTitle.bold()).tracking(-0.9)
                .padding(.top, compact ? 16 : 40)
                .contentTransition(.opacity).animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: title)
        }
        let words = Text(verbatim: subtitle)
            .contentTransition(.opacity).animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: subtitle)
            .font(showsReply ? .title2 : .body).lineSpacing(3).foregroundStyle(ink.opacity(showsReply ? 1 : 0.73))
            .multilineTextAlignment(.center)
            .frame(maxWidth: 320)
            .fixedSize(horizontal: false, vertical: true)
        Group {
            if showsReply, !textSize.isAccessibilitySize {
                ViewThatFits(in: .vertical) {
                    words
                    ScrollView { words }.frame(maxWidth: 320)
                }
                .frame(maxHeight: size.height * 0.26)
            } else { words }
        }
        .privacySensitive(showsReply).accessibilityIdentifier("muse.status").padding(.top, 12)
        if live.phase == .live, !live.talk.note.isEmpty {
            Text(live.talk.note).font(.subheadline).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true).frame(maxWidth: 320).padding(.top, 14)
        }
        let notice = problem.isEmpty ? live.message : problem
        if live.phase == .off, !notice.isEmpty {
            Text(notice).font(.subheadline).foregroundStyle(.red)
                .fixedSize(horizontal: false, vertical: true).frame(maxWidth: 320).padding(.top, 16)
        }
    }

    private var sessionControls: some View {
        let layout = textSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 4)) : AnyLayout(HStackLayout(spacing: 0))
        return VStack(spacing: 8) {
            #if DEBUG
            if AppleAssistant.calculatorCheck, !live.orderedTrial, assistant == .apple, !allowsMuse, isListening,
               let apple = live.apple, !apple.isWorking {
                Button("Test Calculator") { apple.checkOrderedTaps() }
                    .font(.headline).foregroundStyle(blue).frame(minHeight: 44)
                Text("Calculator only · half of 14, half of 10, double 2")
                    .font(.caption).foregroundStyle(.secondary)
            }
            #endif
            if live.talk.phase == .off, !live.isPaused, !live.recoveringPhone {
                Button { Task { await live.talk.start() } } label: { Label(isAutomatic ? "Talk" : "Talk to \(name)", systemImage: "mic").assistantControl() }
                    .accessibilityIdentifier("muse.talk")
            }
            layout {
                Button { live.isPaused.toggle() } label: {
                    Label(live.isPaused ? "Resume" : "Pause", systemImage: live.isPaused ? "play.fill" : "pause.fill")
                        .assistantControl()
                }
                .accessibilityIdentifier("muse.pause")
                Button { live.stop() } label: {
                    Label("Stop", systemImage: "stop.fill").assistantControl()
                }
                .accessibilityLabel("Stop session").accessibilityIdentifier("muse.stop")
            }
            .frame(maxWidth: 340)
            .background(blue.opacity(0.055), in: RoundedRectangle(cornerRadius: 28))
        }
        .buttonStyle(.plain)
    }

    private var primaryButton: some View {
        Button(action: primaryAction) {
            Text(primaryTitle).font(.headline).assistantPrimary()
        }
        .buttonStyle(.plain).frame(maxWidth: 340).accessibilityIdentifier("muse.primary")
    }

    private var primaryTitle: String {
        if live.phase == .preparing { return "Cancel" }
        if assistant == .cloud && !live.isReady { return "Configure provider" }
        return !live.isReady ? (isAutomatic ? "Check again" : "Connect Muse") : phoneReady ? "Start sharing" : "Set up phone control"
    }

    @ViewBuilder private var footer: some View {
        if live.phase == .off, live.isReady {
            ApprovalPreference(live: live) { provider, enabled, transactions in
                if let provider {
                    let guided = live.autonomy == .guided
                    let all = enabled.wrappedValue
                    let detail = all ? "All \(provider) actions auto-approved" :
                        guided ? "\(provider) · Guided always asks" : "\(provider) · Labeled taps only"
                    HomeTransactionControl(allowed: all || guided ? .constant(all) : transactions,
                                           detail: detail, locked: all || guided) { sheet = .settings }
                }
            }
        }
        if live.phase == .off, live.isReady, phoneReady {
            Button("How to share your screen") { sheet = .guide }.font(.footnote).frame(minHeight: 44)
        }
        if live.phase == .live {
            Label(live.isPaused ? "Paused · Nothing is shared with \(name)"
                  : assistant == .cloud ? CloudSettings.homeSummary
                  : isAutomatic ? (allowsMuse && live.link.paired ? "Automatic Mode · Muse enabled" : "On this iPhone only")
                  : live.talk.phase == .on ? "Sharing screen and microphone with Muse" : "Sharing screen with Muse",
                  systemImage: "dot.radiowaves.left.and.right")
                .font(.footnote).foregroundStyle(ink.opacity(0.75)).padding(.top, 18)
        }
        if live.isReady, live.phase == .live {
            ApprovalPreference(live: live) { provider, enabled, transactions in
                Button { sheet = .settings } label: {
                    let allowed = transactions.wrappedValue && live.autonomy != .guided
                    let mode = allowed ? "Send, buy and delete allowed" : live.autonomy.rawValue
                    Label(enabled.wrappedValue ? "All \(provider ?? "") actions auto-approved" : mode,
                          systemImage: enabled.wrappedValue || allowed ? "bolt.shield" : "checkmark.shield")
                }
                .font(.footnote).padding(.top, 10).accessibilityIdentifier("muse.sensitiveNotice")
            }
        }
    }

    private func beginFromShortcut() {
        guard OfflineLaunch.shared.consume(onTimeout: {
            live.offlineShortcutTimedOut(model)
        }) else { return }
        guard !tools, !editingModels, sheet == nil, !inbox.presented, live.isReady, phoneReady, sawGuide else {
            if live.offlineProgress != nil { live.cancelOfflineStart(model) }
            else if live.phase == .off { problem = "Finish setting up \(name) first: tap the button below." }
            OfflineLaunch.shared.finish()
            return
        }
        if live.offlineStep == .resume {
            // Already connected: the phone only has to come back online.
            OfflineLaunch.shared.finish()
        } else if live.phase == .off, live.offlineStep == nil || live.offlineStep == .pause {
            problem = ""
            live.beginOfflineStart()
        } else {
            if live.phase == .off { problem = "Finish setting up \(name) first: tap the button below." }
            OfflineLaunch.shared.finish()
        }
    }

    private var offlineConsent: String {
        if assistant == .cloud { return CloudSettings.disclosure }
        if isAutomatic {
            return allowsMuse && live.link.paired ? Assistant.automaticDisclosure
                : "Inky uses your microphone and entire screen on this iPhone. Choose Muse or Cloud in Settings for complex requests."
        }
        return "Starting a session shares your microphone and entire screen, including visible notifications, with Muse."
    }

    private func primaryAction() {
        guard !tools else { return }
        problem = ""
        if live.phase != .off { live.stop(); return }
        guard live.isReady else {
            if assistant == .cloud { sheet = .settings }
            else if isAutomatic { problem = AppleAssistant.obstacle ?? "" } else { sheet = .pair }
            return
        }
        guard phoneReady else { sheet = .phone; return }
        guard sawGuide else { sheet = .guide; return }
        live.start(model) {
            let accepted = await vpnChoice.confirm()
            if !accepted, !Task.isCancelled { recovery = .vpn }
            return accepted
        }
    }

    private func resetAutoApproval() {
        for route in [ActionApprovalRoute.muse, .iphoneWithMuse] {
            UserDefaults.standard.removeObject(forKey: TransactionPermission.key(for: route.key))
        }
        UserDefaults.standard.set(false, forKey: ActionApprovalRoute.iphoneWithMuse.key)
        if assistant == .muse {
            if live.phase != .off { live.stop() }
            live.setAutoApproval(false)
        } else {
            UserDefaults.standard.set(false, forKey: MuseLive.autoApprovalKey)
        }
    }

    private func resetPairingPermissions() {
        // A pairing can be replaced in either mode. Neither should inherit the old account's permissions.
        allowsMuse = false
        resetAutoApproval()
        if assistant != .cloud { live.autonomy = .balanced }
        for mode in [Assistant.muse, .apple] where mode != assistant {
            UserDefaults.standard.removeObject(forKey: MuseLive.autonomyKey(mode))
        }
        // Automatic history includes on-device replies from before Muse was paired.
        AssistantReplies.muse.inbox.clear()
    }

    private func pair(_ code: String) {
        do {
            try live.link.pair(scanned: code)
            problem = ""
        } catch { problem = error.localizedDescription }
    }
}

/// Keep only the current pairing's images. Cache files never contain API URLs or tokens.
private struct HomeAvatar {
    let owner: String
    let image: UIImage
    let idle: URL?
    let working: URL?
    let saved: Date

    static let folder = URL.cachesDirectory.appending(path: "MuseAvatar", directoryHint: .isDirectory)

    static func thumbnail(_ bytes: Data) -> UIImage? {
        guard let source = CGImageSourceCreateWithData(bytes as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              (1...8192).contains(width), (1...8192).contains(height),
              let frame = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 640
              ] as CFDictionary) else { return nil }
        return UIImage(cgImage: frame)
    }

    static func read(_ key: String) -> Self? {
        let file = folder.appending(path: "current")
        guard let stamp = try? String(contentsOf: file, encoding: .utf8),
              let generation = UUID(uuidString: stamp) else { return nil }
        let dir = folder.appending(path: generation.uuidString)
        guard (try? String(contentsOf: dir.appending(path: "owner"), encoding: .utf8)) == key,
              let bytes = try? Data(contentsOf: dir.appending(path: "still")),
              let image = thumbnail(bytes) else { return nil }
        func video(_ name: String) -> URL? {
            let url = dir.appending(path: name)
            return FileManager.default.fileExists(atPath: url.path) ? url : nil
        }
        let date = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        return Self(owner: key, image: image, idle: video("idle.mp4"), working: video("working.mp4"), saved: FileManager.default.fileExists(atPath: dir.appending(path: "incomplete").path) ? .distantPast : (date ?? .distantPast))
    }

    @MainActor static func save(_ pack: MuseAvatarPack, key: String, stillCurrent: () -> Bool) async throws -> Self {
        guard let image = thumbnail(pack.image) else { throw CocoaError(.fileReadCorruptFile) }
        let fm = FileManager.default
        let dir = folder.appending(path: UUID().uuidString)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.protectionKey: FileProtectionType.complete])
        var published = false
        defer { if !published { try? fm.removeItem(at: dir) } }
        let opts: Data.WritingOptions = [.atomic, .completeFileProtection]
        let idle = pack.idle == nil ? nil : dir.appending(path: "idle.mp4")
        let working = pack.working == nil ? nil : dir.appending(path: "working.mp4")
        try await Task.detached(priority: .utility) {
            try Data(key.utf8).write(to: dir.appending(path: "owner"), options: opts)
            if pack.incomplete { try Data([1]).write(to: dir.appending(path: "incomplete"), options: opts) }
            try pack.image.write(to: dir.appending(path: "still"), options: opts)
            if let idle { try pack.idle?.write(to: idle, options: opts) }
            if let working { try pack.working?.write(to: working, options: opts) }
        }.value
        try Task.checkCancellation()
        guard stillCurrent() else { throw CancellationError() }
        let result = Self(owner: key, image: image, idle: idle, working: working,
                          saved: pack.incomplete ? .distantPast : Date())
        try Data(dir.lastPathComponent.utf8).write(to: folder.appending(path: "current"), options: opts)
        published = true
        for old in (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
            where old.lastPathComponent != dir.lastPathComponent && UUID(uuidString: old.lastPathComponent) != nil {
            try? fm.removeItem(at: old)
        }
        return result
    }
}
