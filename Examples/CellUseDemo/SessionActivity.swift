@preconcurrency import ActivityKit
import Foundation
import MuseLink

@MainActor final class SessionActivity {
    private var current: Activity<SkydiveAttributes>?
    private var attributes = SkydiveAttributes()
    var isActive: Bool { Self.isLive(current) }

    #if DEBUG
    func checkSharingIsland() async {
        let capture = LiveDisplayCapture()
        StartTrace.note("Sharing Island started")
        defer {
            capture.close()
            end()
            StartTrace.note("Sharing Island ended")
        }
        do {
            try await Task.sleep(for: .milliseconds(700))
            // The picker returns only after capture is usable and Inky is in front.
            try await capture.open(deliver: { _, _ in }, onGap: {}, fail: {})
            try Task.checkCancellation()
            guard capture.running else { return }
            start()
            update(.sharing)
            let samples = ["Done", "Paris", "Tokyo", "New York",
                           "This longer reply should open in the inbox without a clipped word."]
            for (index, text) in samples.enumerated() {
                guard !Task.isCancelled, capture.running, let note = SessionNote(.reply, text)?.preview,
                      requestReply(note) else { return }
                for _ in 0..<24 {
                    try await Task.sleep(for: .milliseconds(150))
                    guard capture.running else { return }
                    if isActive, current?.content.state.feedbackNote == note { break }
                }
                guard isActive, current?.content.state.feedbackNote == note else { return }
                StartTrace.note("Sharing Island \(index) active")
                for _ in 0..<16 {
                    try await Task.sleep(for: .milliseconds(500))
                    guard capture.running, isActive, current?.content.state.feedbackNote == note else { return }
                }
            }
            StartTrace.note("Sharing Island complete")
        } catch {
            StartTrace.note("Sharing Island stopped")
        }
    }

    // Compare the actual model reply with ActivityKit's copy, not our local pending state.
    func checkFreeReply(_ text: String) async -> Bool {
        guard !Task.isCancelled, let note = SessionNote(.reply, text)?.preview, requestReply(note) else { return false }
        for _ in 0..<24 {
            do { try await Task.sleep(for: .milliseconds(150)) } catch { return false }
            if isActive, current?.content.state.feedbackNote == note {
                StartTrace.note("Free reply on Island")
                do { try await Task.sleep(for: .seconds(10)) } catch { return false }
                return isActive && current?.content.state.feedbackNote == note
            }
        }
        return false
    }

    func checkPreview() async {
        try? await Task.sleep(for: .milliseconds(600))
        guard !Task.isCancelled, let sample = SessionNote(.reply, "12") else { return }
        start()
        defer { end() }
        try? await Task.sleep(for: .seconds(1))
        guard !Task.isCancelled, requestReply(sample) else {
            StartTrace.note("island check unavailable")
            return
        }
        for _ in 0..<20 {
            try? await Task.sleep(for: .milliseconds(150))
            if isActive && current?.content.state.feedbackNote == sample {
                StartTrace.note("island check active with reply")
                // Exercise the same transitions as note expiry and voice resumption.
                update(.ready)
                update(.sharing)
                showProgress("Step 2 of 4")
                try? await Task.sleep(for: .seconds(3))
                if current?.content.state.progress == .step(2, 4),
                   current?.content.state.feedbackNote == sample {
                    StartTrace.note("island check progress retained reply")
                }
                update(.sharing)
                try? await Task.sleep(for: .seconds(4))
                setIssue(.screen)
                try? await Task.sleep(for: .seconds(2))
                setIssue(nil)
                try? await Task.sleep(for: .seconds(16))
                update(.sharing)
                try? await Task.sleep(for: .seconds(5))
                if !Task.isCancelled, isActive, current?.content.state.feedbackNote == sample {
                    StartTrace.note("island check retained reply")
                }
                return
            }
        }
        StartTrace.note("island check update timed out")
    }
    #endif

    private var state = SkydiveAttributes.ContentState()
    private var dispatch = IslandDispatchState()
    private var sessionActive = false
    private var stateObserver: Task<Void, Never>?
    private var startRetry: Task<Void, Never>?
    private var pending: Task<Void, Never>?
    private var progressTask: Task<Void, Never>?
    private var lastProgressAt = -Double.infinity

    static func clearPreviousSessions() {
        for activity in Activity<SkydiveAttributes>.activities {
            Task { await activity.end(nil, dismissalPolicy: .immediate) }
        }
    }

    static func alertTitle(for kind: SessionNote.Kind) -> String {
        switch kind {
        case .reply: return "Inky"
        case .done: return "Inky · Done"
        case .help: return "Inky needs help"
        case .progress: return "Inky"
        }
    }

    private static func alertConfiguration(for note: SessionNote) -> AlertConfiguration {
        let title = alertTitle(for: note.kind)
        return AlertConfiguration(title: "\(title)", body: "\(note.text)", sound: .default)
    }

    private static func relevanceScore(for state: SkydiveAttributes.ContentState) -> Double {
        if state.feedbackNote?.needsAlert == true { return 100 }
        if state.issue != nil { return 80 }
        return state.sharingActive ? 60 : 20
    }

    private static func isLive(_ activity: Activity<SkydiveAttributes>?) -> Bool {
        guard let activity else { return false }
        return activity.activityState == .active || activity.activityState == .stale
    }

    func setBackgrounded(_ value: Bool) {
        dispatch.setBackgrounded(value)
        if !value && sessionActive {
            ensureActive()
        }
    }

    func start(assistant: Assistant = .current) {
        let provider: SkydiveAttributes.Provider? = switch assistant {
        case .chatGPT: .chatGPT
        case .muse: .muse
        case .apple: .iphone
        case .cloud:
            switch CloudSettings.selected {
            case .claude: .claude
            case .gemini: .gemini
            case .openAI: .openAI
            case .openRouter: .openRouter
            case nil: nil
            }
        }
        start(provider: provider)
    }

    func start(provider: SkydiveAttributes.Provider?) {
        // Keep the same identity if ActivityKit needs a replacement during this session.
        if !sessionActive { attributes.provider = provider }
        sessionActive = true
        startRetry?.cancel()
        startRetry = nil
        if Self.isLive(current) { return }
        detachDeadActivity()
        state = .init()
        dispatch.clearAlertState()
        if !requestActivity() {
            scheduleStartRetry()
        }
    }

    func ensureActive() {
        guard sessionActive else { return }
        if Self.isLive(current) { return }
        detachDeadActivity()
        requestActivity()
    }

    @discardableResult
    private func requestActivity() -> Bool {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return false }
        // End any lingering activities from a previous session before requesting a fresh one.
        let stale = Activity<SkydiveAttributes>.activities
        for old in stale {
            Task { await old.end(nil, dismissalPolicy: .immediate) }
        }
        let content = ActivityContent(
            state: state,
            staleDate: nil,
            relevanceScore: Self.relevanceScore(for: state)
        )
        guard let created = try? Activity.request(
            attributes: attributes,
            content: content,
            pushType: nil
        ) else { return false }
        current = created
        observeState(of: created)
        return true
    }

    private func observeState(of activity: Activity<SkydiveAttributes>) {
        stateObserver?.cancel()
        stateObserver = Task { [weak self] in
            for await activityState in activity.activityStateUpdates {
                guard !Task.isCancelled, let self, self.current === activity else { return }
                if activityState == .dismissed || activityState == .ended {
                    self.detachDeadActivity()
                    return
                }
            }
        }
    }

    private func detachDeadActivity() {
        clearProgress()
        stateObserver?.cancel()
        stateObserver = nil
        current = nil
        pending?.cancel()
        pending = nil
        dispatch.resetSession()
    }

    private func scheduleStartRetry() {
        startRetry?.cancel()
        startRetry = Task { [weak self] in
            for delayMs in [150, 500] {
                do { try await Task.sleep(for: .milliseconds(delayMs), clock: .continuous) } catch { return }
                guard !Task.isCancelled, let self, self.sessionActive, !Self.isLive(self.current) else { return }
                if self.requestActivity() {
                    return
                }
            }
        }
    }

    func setMissedUpdate(_ missed: Bool) {
        guard state.hasUnreadUpdate != missed else { return }
        state.hasUnreadUpdate = missed
        publish()
    }

    // A short-lived status never replaces a reply or triggers an alert. Limit rapid
    // label changes to a single update per second and discard a stale status.
    func showProgress(_ text: String) {
        guard sessionActive, state.sharingActive, state.feedbackNote?.kind != .help else { return }
        let progress = SkydiveAttributes.Progress(text)
        progressTask?.cancel()
        let delay = max(0, lastProgressAt + 1 - ProcessInfo.processInfo.systemUptime)
        progressTask = Task { [weak self] in
            if delay > 0 {
                do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            }
            guard !Task.isCancelled else { return }
            if let self, self.state.progress != progress {
                self.state.progress = progress
                self.lastProgressAt = ProcessInfo.processInfo.systemUptime
                self.publish()
            }
            do { try await Task.sleep(for: .seconds(8)) } catch { return }
            guard !Task.isCancelled, let self else { return }
            self.state.progress = nil
            self.progressTask = nil
            self.publish()
        }
    }

    private func clearProgress() {
        progressTask?.cancel()
        progressTask = nil
        state.progress = nil
    }

    func update(_ phase: SkydiveAttributes.Phase) {
        let previous = state
        clearProgress()
        defer { if state != previous { publish() } }
        guard phase != state.phase else { return }
        // In-app note expiry and voice readiness are independent of the last answer.
        if state.feedbackNote?.kind == .reply {
            switch phase {
            case .ready, .sharing: return
            case .feedback(let note) where !note.needsAlert: return
            default: break
            }
        }
        let wasAlert = state.feedbackNote?.needsAlert == true
        state.phase = phase
        if !phase.sharingActive {
            dispatch.clearAlertState()
            state.issue = nil
        } else if wasAlert {
            dispatch.clearAlertState()
        }
    }

    func dismissPreview(_ preview: SessionNote) {
        guard state.feedbackNote == preview else { return }
        dispatch.clearAlertState()
        state.phase = .sharing
        publish()
    }

    func setIssue(_ issue: ControlIssue?) {
        guard state.issue != issue else { return }
        // Temporary control warnings are an overlay, independent of the last reply.
        state.issue = issue
        guard Self.isLive(current) else { return }
        publish()
    }

    // Preempt any in-flight progress update so the reply alert hits
    // ActivityKit immediately with top relevance and no clobbering follow-up.
    func requestReply(_ note: SessionNote) -> Bool {
        clearProgress()
        if !Self.isLive(current) {
            ensureActive()
        }
        state.phase = .feedback(note)
        guard let current, Self.isLive(current) else { return false }
        let now = ProcessInfo.processInfo.systemUptime
        let plan = dispatch.enqueueReply(note, now: now)
        if plan.preemptNonAlert {
            pending?.cancel()
            pending = nil
        }
        if plan.startLoop {
            startPublishLoop(for: current, generation: plan.generation, urgent: true)
        }
        return true
    }

    private func publish() {
        guard let current, Self.isLive(current) else { return }
        let plan = dispatch.scheduleNonAlert()
        guard plan.startLoop else { return }
        startPublishLoop(for: current, generation: plan.generation, urgent: false)
    }

    private func startPublishLoop(
        for current: Activity<SkydiveAttributes>,
        generation: UInt64,
        urgent: Bool
    ) {
        let priority: TaskPriority = urgent ? .userInitiated : .medium
        pending = Task(priority: priority) { [weak self] in
            guard let self else { return }
            while !Task.isCancelled, self.current === current, self.dispatch.generation == generation {
                let nextReply = self.dispatch.takeNextReply()
                let alert: AlertConfiguration?
                let sent: SkydiveAttributes.ContentState
                let score: Double
                if let nextReply {
                    var replyState = self.state
                    replyState.phase = .feedback(nextReply)
                    if self.dispatch.pendingReply == nil {
                        self.state = replyState
                    }
                    sent = replyState
                    score = 100
                    alert = Self.alertConfiguration(for: nextReply)
                } else {
                    sent = self.state
                    score = Self.relevanceScore(for: sent)
                    alert = nil
                }
                await current.update(
                    ActivityContent(state: sent, staleDate: nil, relevanceScore: score),
                    alertConfiguration: alert
                )
                guard !Task.isCancelled, self.current === current, self.dispatch.generation == generation else { return }
                if nextReply != nil {
                    self.dispatch.didFinishAlert(now: ProcessInfo.processInfo.systemUptime)
                }
                if self.dispatch.pendingReply == nil {
                    if self.state == sent { break }
                }
            }
            if self.current === current, self.dispatch.generation == generation {
                self.dispatch.finishLoop(generation: generation)
                self.pending = nil
            }
        }
    }

    func end(issue: ControlIssue? = nil) {
        clearProgress()
        sessionActive = false
        startRetry?.cancel()
        startRetry = nil
        stateObserver?.cancel()
        stateObserver = nil
        let wasAlert = dispatch.pendingIsAlert
        dispatch.resetSession()
        guard let current else {
            pending?.cancel()
            pending = nil
            return
        }
        self.current = nil
        let previous = pending
        pending = nil
        if !wasAlert { previous?.cancel() }
        Task {
            await previous?.value
            if let issue {
                var final = SkydiveAttributes.ContentState(phase: .paused)
                final.issue = issue
                await current.end(
                    ActivityContent(state: final, staleDate: nil, relevanceScore: 80),
                    dismissalPolicy: .after(Date().addingTimeInterval(15))
                )
            } else {
                await current.end(nil, dismissalPolicy: .immediate)
            }
        }
    }
}
