import AVFoundation
import FoundationModels
import MuseLink
import Speech
import SwiftUI

/// What a session needs from the one who answers. Muse answers over the network, Apple's model on the iPhone.
@MainActor
protocol AssistantLink: AnyObject {
    var state: MuseLink.State { get }
    func startVoice(_ handlers: MuseVoiceHandlers) -> Bool
    func speak(_ pcm: Data)
    func endVoice()
    func startMessages(_ handlers: MuseMessageHandlers) -> Bool
    func say(_ wav: Data)
    func dropUnsent() -> Bool
    func endMessages()
    /// Something that was asked is still being done here.
    var isWorking: Bool { get }
}

extension MuseLink: AssistantLink {
    var isWorking: Bool { false }
}

/// Automatic mode transcribes locally and routes each complete request once.
@MainActor @Observable
final class AppleAssistant: AssistantLink {
    private(set) var state = MuseLink.State.idle
    /// What it is doing with the request now.
    private(set) var progress = ""
    private var check: (routine: InkyRoutine, index: Int, expires: ContinuousClock.Instant)?
    private var lastAnswer: String?
    @ObservationIgnored private var summary = WandTaskSummary()
    @ObservationIgnored var onCommand: (@MainActor (MuseCommand, Double) async -> MuseReply)?
    @ObservationIgnored let times: MuseTimes
    @ObservationIgnored private var handlers: MuseMessageHandlers?
    @ObservationIgnored private var locale = Locale(identifier: "en_US")
    @ObservationIgnored private var preparing: Task<Void, Never>?
    @ObservationIgnored private var hearing: Task<Void, Never>?
    /// Counts sentences, so that only the last one clears `hearing`.
    @ObservationIgnored private var saying = 0
    @ObservationIgnored private var working: Task<Void, Never>?
    @ObservationIgnored private var requests: [(words: String, wav: Data)] = []
    @ObservationIgnored private let muse: MuseLink
    @ObservationIgnored private var turn: AutomaticRoute?
    /// Changes when everything asked so far is dropped, so that nothing of it can come back.
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var retiring: Task<Void, Never>?
    @ObservationIgnored private var interruption = VoiceInterruption()
    @ObservationIgnored var silenceReply: (() -> Void)?
    private static let mostRequests = 3
    private static let patience = Duration.seconds(25)

    private let cloud: Bool

    init(times: MuseTimes, muse: MuseLink, cloud: Bool = false) {
        self.cloud = cloud
        self.times = times
        self.muse = muse
    }

    /// Why it can't be used, or nil.
    static var obstacle: String? {
        switch SystemLanguageModel.default.availability {
        case .available: nil
        case .unavailable(.deviceNotEligible): "This iPhone doesn’t support Apple Intelligence."
        case .unavailable(.appleIntelligenceNotEnabled): "Turn on Apple Intelligence in the iPhone’s Settings, then come back."
        case .unavailable(.modelNotReady): "Apple Intelligence is still getting ready. Keep the iPhone on Wi-Fi and power, and try later."
        case .unavailable: "Apple Intelligence isn’t available right now."
        }
    }

    // MARK: - Session

    func connect() {
        guard preparing == nil else { return }
        state = .connecting
        preparing = Task { [weak self] in
            do {
                let locale = try await AppleEars.prepare()
                try Task.checkCancellation()
                self?.locale = locale
                self?.state = .connected
            } catch {
                guard !Task.isCancelled else { return }
                self?.state = .rejected("Apple’s speech recognition isn’t ready. Connect to the internet once so that iOS can download it, then try again.")
            }
        }
    }

    func disconnect() {
        check = nil
        lastAnswer = nil
        preparing?.cancel()
        preparing = nil
        endMessages()
        state = .idle
    }

    func startMessages(_ handlers: MuseMessageHandlers) -> Bool {
        guard state == .connected, self.handlers == nil else { return false }
        self.handlers = handlers
        return true
    }

    func endMessages() {
        handlers = nil
        cancel()
    }

    /// There are no calls: it answers in text.
    func startVoice(_ handlers: MuseVoiceHandlers) -> Bool { false }
    func speak(_ pcm: Data) {}
    func endVoice() {}

    /// Pausing ends whatever was asked.
    func dropUnsent() -> Bool {
        let had = working != nil || hearing != nil || !requests.isEmpty
        cancel()
        return had
    }

    var isWorking: Bool { working != nil || !requests.isEmpty }

    private func cancel(keepingCorrection: Bool = false) {
        summary = WandTaskSummary()
        if !keepingCorrection { interruption = VoiceInterruption() }
        generation += 1
        requests = []
        hearing?.cancel()
        hearing = nil
        turn?.stop()
        turn = nil
        if let working {
            working.cancel()
            retiring = working
        }
        working = nil
        progress = ""
    }

    // MARK: - Requests

    func say(_ wav: Data) {
        transcribe(wav, duringSpeaker: false)
    }

    func transcribe(_ wav: Data, duringSpeaker: Bool) {
        guard handlers != nil else { return }
        let before = hearing
        let locale = locale
        let current = generation
        saying += 1
        let mine = saying
        hearing = Task { [weak self] in
            // In the order they were said.
            await before?.value
            guard !Task.isCancelled, self?.generation == current else { return }
            let start = ContinuousClock.now
            let words = try? await AppleEars.words(in: wav, locale)
            guard !Task.isCancelled, let self, generation == current, handlers != nil else { return }
            times.add("hearing", since: start)
            if saying == mine { hearing = nil }
            heard(words, wav: wav, duringSpeaker: duringSpeaker)
        }
    }

    #if DEBUG && SKYMUSE_WG_CHECK
    @ObservationIgnored private var heardOwnerCommand = false

    /// False only while transient startup conditions can still clear.
    func checkLiveCalculator() -> Bool {
        if heardOwnerCommand {
            StartTrace.note("directcheck yielding to owner")
            return true
        }
        guard handlers != nil, state == .connected, onCommand != nil,
              !isWorking, hearing == nil else { return false }
        guard ProcessInfo.processInfo.arguments.contains("--check-wifi-live"),
              !Task.isCancelled, cloud, (try? CloudSettings.freeCheckClient()) != nil else {
            StartTrace.note("directcheck command withheld")
            return true
        }
        StartTrace.note("directcheck submitting Calculator request")
        heard("In Calculator, tap the smallest even prime, then tap the square root of sixteen, then tap half of ten",
              wav: Data(), duringSpeaker: false)
        return true
    }
    #endif

    #if DEBUG
    // Exercise the same local planner independently of speech segmentation.
    // This can only be invoked by a visible button in the restricted test launch.
    func checkOrderedTaps() {
        guard Self.calculatorCheck, !cloud, handlers != nil, state == .connected,
              onCommand != nil, !isWorking, hearing == nil else { return }
        times.add("calculator example submitted", 0)
        heard("In Calculator, tap half of fourteen then tap half of ten then tap double two.",
              wav: Data(), duringSpeaker: false)
    }

    static let calculatorCheck = ProcessInfo.processInfo.arguments.contains("--inky-verify-calculator")

    func checkSequence(_ trial: InkyTrial, followUp: Bool = false) -> Bool {
        guard InkyTrial.current == trial,
              !cloud, handlers != nil, state == .connected, onCommand != nil,
              !isWorking, hearing == nil, !Task.isCancelled else { return false }
        heard(followUp ? trial.followUp : trial.request, wav: Data(), duringSpeaker: false)
        guard isWorking else { return false }
        times.add("trial request submitted", 0)
        return true
    }
    #endif

    private func heard(_ words: String?, wav: Data, duringSpeaker: Bool) {
        if duringSpeaker && words == nil { return }
        guard let words else {
            if working == nil { handlers?.failed("Apple’s speech recognition didn’t work. Say it again.") }
            return
        }
        let request = words.trimmingCharacters(in: .whitespacesAndNewlines)
        guard request.contains(where: { $0.isLetter || $0.isNumber }) else {
            if !duringSpeaker && working == nil { handlers?.ignored() }
            return
        }
        let decision = interruption.hear(request, duringSpeaker: duringSpeaker, now: ProcessInfo.processInfo.systemUptime)
        #if DEBUG
        // Ambient speech must never add a task to an unattended check.
        if InkyTrial.current != nil, !wav.isEmpty {
            cancel()
            return
        }
        #endif
        #if DEBUG && SKYMUSE_WG_CHECK
        if !wav.isEmpty, decision != .ignore { heardOwnerCommand = true }
        #endif
        switch decision {
        case .ignore: return
        case .request: break
        case .stop, .clarify, .hold, .replace:
            check = nil
            silenceReply?()
            cancel(keepingCorrection: decision == .hold)
            switch decision {
            case .hold: handlers?.said("Paused. Say continue within twenty seconds to use the corrected command.")
            case .clarify: handlers?.said("Stopped. Say the next action, including what to tap or open.")
            case .replace(let command):
                // The recording includes a canceled intent. Only the replacement text belongs to this turn.
                requests.append((command, Data()))
                next()
            default:
                if duringSpeaker { handlers?.ignored() } else { handlers?.said("Stopped.") }
            }
            return
        }
        guard requests.count < Self.mostRequests else {
            handlers?.failed("Too many requests at once. Wait until these are done, or say “stop”.")
            return
        }
        requests.append((request, wav))
        next()
    }

    private func next() {
        guard working == nil, !requests.isEmpty else { return }
        let request = requests.removeFirst()
        let current = generation
        progress = "On it."
        let previous = retiring
        retiring = nil
        working = Task { [weak self] in
            // Cancellation can still be releasing input or dismissing an approval.
            await previous?.value
            guard let self, !Task.isCancelled, generation == current else { return }
            do {
                let result = try await respond(to: request.words, wav: request.wav)
                guard !Task.isCancelled, generation == current else { return }
                finish()
                switch result {
                case .said(let text):
                    lastAnswer = text
                    handlers?.said(text)
                case .ignored: handlers?.ignored()
                }
            } catch {
                guard !Task.isCancelled, generation == current else { return }
                summary = WandTaskSummary()
                finish()
                handlers?.failed(Self.explain(error))
            }
            if generation == current { next() }
        }
    }

    private func respond(to words: String, wav: Data) async throws -> AppleWork.Result {
        if !cloud, let answer = summary.reply(to: words) {
            times.add("task summary requested", 0)
            return .said(answer)
        }
        let library = InkyLibrary.shared
        var shortcut = WandShortcut.parse(words)
        if shortcut != .repeatAnswer { summary = WandTaskSummary() }
        switch shortcut {
        case .run: shortcut = WandShortcut.parse(words, savedNames: library.routines.map(\.name))
        case .recall: shortcut = WandShortcut.parse(words, savedNames: library.memories.map(\.name))
        default: break
        }
        switch shortcut {
        case .repeatAnswer:
            times.add("answer replay requested", 0)
            guard let lastAnswer else { return .said("There isn’t a previous answer in this session.") }
            times.add("answer replayed", 0)
            return .said(lastAnswer)
        case .recall(let name):
            guard let memory = InkyLibrary.shared.memories.first(where: { $0.name == name }) else {
                return .said("I don’t have that preference saved in Inky tools.")
            }
            times.add("memory recalled", 0)
            return .said(memory.value)
        case .clarify:
            return .said("Say just the shortcut and its name, like “Run routine General settings”.")
        case .run, .resume:
            let saved = check
            check = nil
            let routine: InkyRoutine
            let start: Int?
            if case .run(let name) = shortcut {
                guard let item = InkyLibrary.shared.routines.first(where: { InkyRoutine.key($0.name) == name }) else {
                    return .said("I couldn’t find that routine. Check its name in Inky tools.")
                }
                routine = item
                start = nil
            } else {
                guard let saved, saved.expires > .now else {
                    return .said("There’s no recent screen check to resume.")
                }
                routine = saved.routine
                start = saved.index
            }
            guard !InkyLibrary.shared.teaching else { return .said("Finish learning before running a routine.") }
            times.add(start == nil ? "routine started" : "routine resumed", 0)
            let answer = try await routine.run(fromCheck: start, checkpoint: { index in
                self.check = index.map { (routine, $0, ContinuousClock.now + .seconds(60)) }
            }, progress: { self.progress = $0 }) { plan in
                let reply = try await self.command(.run(plan), 60)
                if case .see = plan.steps.last {
                    guard reply.succeeded, let payload = reply.body["payload"] as? [String: Any],
                          payload["settled"] as? Bool == true, payload["outcome"] as? String == "verified" else { return reply }
                    self.times.add("routine check verified", 0)
                }
                if !self.cloud, reply.succeeded { self.summary.record(plan) }
                return reply
            }
            if check == nil && answer.hasPrefix("Finished.") {
                times.add("routine finished", 0)
                summary.finish()
            } else {
                times.add("routine incomplete", 0)
                summary = WandTaskSummary()
            }
            return .said(answer)
        case nil: check = nil
        }
        if cloud {
            #if DEBUG && SKYMUSE_WG_CHECK
            if ProcessInfo.processInfo.arguments.contains("--check-wifi-live"),
               try CloudSettings.freeCheckClient() == nil { throw CloudFailure.configuration }
            #endif
            let mind = try AutomaticRoute.cloudMind(for: words, phone: Self.phone(), provider: CloudSettings.client)
            if mind != nil { progress = "Asking " + CloudSettings.providerName + "." }
            let start = ContinuousClock.now
            do {
                var localDigits = false
                let result = try await work(mind, usedLocalDigits: { localDigits = true }).run(words)
                times.add(mind == nil || localDigits ? "wand local completed" : "wand cloud completed", since: start)
                return result
            } catch let failure as CloudFailure {
                switch failure {
                case .response: times.add("wand cloud invalid response", since: start)
                case .limit: times.add("wand cloud limit", since: start)
                case .unavailable: times.add("wand cloud unavailable", since: start)
                default: break
                }
                throw failure
            }
        }
        if !wav.isEmpty, !AppleWork.isScreenCheck(words), muse.paired, UserDefaults.standard.bool(forKey: Assistant.automaticSharingKey),
           let onCommand, AutomaticRoute.needsRemoteHelp(words, phone: Self.phone()) {
            let route = AutomaticRoute(link: muse)
            turn = route
            defer { if turn === route { turn = nil } }
            progress = "Asking Muse."
            let start = ContinuousClock.now
            let answer = try await route.ask(wav, consent: {
                UserDefaults.standard.bool(forKey: Assistant.automaticSharingKey)
            }, command: onCommand)
            if let answer {
                times.add("automatic Muse", since: start)
                return answer
            }
            times.add("automatic local fallback", since: start)
        }
        try Task.checkCancellation()
        progress = "On it."
        let result = try await work().run(words)
        try Task.checkCancellation()
        summary.finishIfConfirmed(result)
        return result
    }

    private func finish() {
        working = nil
        progress = ""
    }

    private func work(_ provider: AppleWork.Mind? = nil, usedLocalDigits: @escaping () -> Void = {}) -> AppleWork {
        var screenDisplay: String?
        var latestDisplay: String?
        return AppleWork(screen: { [weak self] in
            guard let self else { throw CancellationError() }
            screenDisplay = nil
            latestDisplay = nil
            let reply = try await AppleScreenRead.read { command in
                self.progress = "Reading the screen."
                return try await self.command(command, 30)
            }
            guard reply.succeeded else { throw GlideError("Inky couldn’t read the screen. Try again.") }
            screenDisplay = (reply.body["payload"] as? [String: Any])?["calculator_display"] as? String
            latestDisplay = screenDisplay
            return Self.texts(reply)
        }, act: { [weak self] plan in
            self?.progress = "Using the phone."
            guard let reply = try await self?.command(.run(plan), 60) else { throw CancellationError() }
            let problem = reply.body["error"] as? String ?? ""
            let payload = reply.body["payload"] as? [String: Any]
            latestDisplay = payload?["calculator_display"] as? String
            if self?.cloud == false, reply.succeeded, payload?["settled"] as? Bool == true {
                self?.summary.record(plan)
            }
            let learned = InkyLibrary.shared.draft.count
            InkyLibrary.shared.observe(plan, reply: reply)
            if InkyLibrary.shared.draft.count > learned { self?.times.add("learned plan", 0) }
            if !reply.succeeded {
                if problem.contains(MuseSafety.howToAllow) { throw GlideError(AppleWork.protected) }
                if payload?["input_sent"] as? Bool == true || (payload?["steps_done"] as? Int ?? 0) > 0
                    || problem.contains("approved screen") || problem.contains("stopped by the owner") {
                    throw GlideError("I stopped. Check the screen before asking again.")
                }
            }
            return .init(worked: reply.succeeded, problem: problem, texts: Self.texts(reply),
                         settled: payload?["settled"] as? Bool, screenChanged: payload?["screen_changed"] as? Bool,
                         calculatorDisplay: latestDisplay)
        }, mind: provider ?? .init(onDevice: true, route: { [weak self] request in
            try await Self.think(self) { try await AppleMind.route(request) }
        }, answer: { [weak self] request, screen in
            try await Self.think(self) { try await AppleMind.answer(request, screen: screen) }
        }, tell: { [weak self] request in
            try await Self.think(self) { try await AppleMind.tell(request) }
        }, next: { [weak self] request, screen, done in
            let decision = try await Self.think(self) { try await AppleMind.next(request, screen: screen, done: done) }
            self?.times.add("apple model decision", 0)
            if case .act = decision { self?.times.add("apple model proposed action", 0) }
            return decision
        }), pause: { [weak self] seconds in
            self?.progress = "Apple’s AI needs a short break. Going on in \(Int(seconds)) seconds."
            self?.times.add("refused by Apple", seconds)
            try await Task.sleep(for: .seconds(seconds))
        }, fact: { QuickFact.answer($0, Self.phone()) }, note: { [weak self] miss in
            switch miss {
            case .page: self?.times.add("answer missing: page not reached", 0)
            case .screen: self?.times.add("answer missing: not on the page", 0)
            case .unclear: self?.times.add("place unclear", 0)
            case .mapped: self?.times.add("place from Inky's map", 0)
            case .tapPlanning: self?.times.add("ordered tap planning", 0)
            case .tapRejected: self?.times.add("rejected model tap", 0)
            case .keypadMissing: self?.times.add("unverified keypad", 0)
            case .digitMismatch: self?.times.add("digit mismatch", 0)
            case .displayVerified:
                self?.times.add("display verified", 0)
                if !Task.isCancelled { self?.summary.finish(verifiedDisplay: latestDisplay) }
            case .displayMismatch: self?.times.add("display mismatch", 0)
            case .observationRetry: self?.times.add("observation retry", 0)
            case .openRouterFreeStep: self?.times.add("wand OpenRouter free step", 0)
            case .localDigitPlan:
                usedLocalDigits()
                self?.times.add("local digit plan", 0)
            case .localDigitFallback:
                usedLocalDigits()
                self?.times.add("local digit fallback", 0)
            }
        }, progress: { [weak self] in self?.progress = $0 }, display: { screenDisplay })
    }

    private func command(_ command: MuseCommand, _ seconds: Double) async throws -> MuseReply {
        guard let onCommand else { throw CancellationError() }
        let reply = await onCommand(command, seconds)
        try Task.checkCancellation()
        return reply
    }

    private static func texts(_ reply: MuseReply) -> [String] {
        let payload = reply.body["payload"] as? [String: Any]
        let items = payload?["texts"] as? [[String: Any]] ?? []
        // The clock in the status bar would pass for the answer to any question about time.
        return items.filter { ($0["y"] as? Int ?? 0) > 50 }.compactMap { $0["text"] as? String }
    }

    private static func phone() -> QuickFact.Phone {
        let device = UIDevice.current
        let wasMonitoring = device.isBatteryMonitoringEnabled
        device.isBatteryMonitoringEnabled = true
        defer { device.isBatteryMonitoringEnabled = wasMonitoring }
        return QuickFact.Phone(now: .now, zone: .current, locale: .current, battery: device.batteryLevel < 0 ? nil : Double(device.batteryLevel),
                               isCharging: [.charging, .full].contains(device.batteryState),
                               isLowPower: ProcessInfo.processInfo.isLowPowerModeEnabled, system: device.systemVersion)
    }

    private struct TooSlow: Error {}

    private static func think<T: Sendable>(_ assistant: AppleAssistant?, _ question: @escaping @Sendable () async throws -> T) async throws -> T {
        assistant?.progress = "Thinking."
        let start = ContinuousClock.now
        defer { assistant?.times.add("thinking", since: start) }
        do {
            return try await withThrowingTaskGroup(of: T.self) { group in
                group.addTask { try await question() }
                group.addTask {
                    try await Task.sleep(for: patience)
                    throw TooSlow()
                }
                defer { group.cancelAll() }
                guard let answer = try await group.next() else { throw CancellationError() }
                return answer
            }
        } catch let error as CancellationError { throw error
        } catch let error as TooSlow { throw error
        } catch LanguageModelError.guardrailViolation(let details) { throw LanguageModelError.guardrailViolation(details)
        } catch LanguageModelError.refusal(let details) { throw LanguageModelError.refusal(details)
        } catch LanguageModelError.contextSizeExceeded(_) { throw GlideError("There’s too much text on the screen for Apple’s AI.")
        } catch LanguageModelError.unsupportedLanguageOrLocale(_) { throw GlideError("Apple’s AI doesn’t support that language.")
        } catch {
            if let obstacle { throw GlideError(obstacle) }
            // The first refusals often come as an unnamed error, before Apple calls them a rate limit.
            try Task.checkCancellation()
            throw AppleBusy()
        }
    }

    private static func explain(_ error: Error) -> String {
        switch error {
        case let error as CloudFailure: error.localizedDescription
        case let error as GlideError: error.localizedDescription
        case is TooSlow: "Apple’s AI didn’t answer in time. Try again."
        case LanguageModelError.guardrailViolation, LanguageModelError.refusal: "Apple’s AI declined that request or something on the screen."
        default: "Apple’s AI had a problem. Try again in a minute."
        }
    }
}

/// Apple's speech recognition on the iPhone.
enum AppleEars {
    private struct NotReady: Error {}

    /// The language to listen in. Downloads what is missing.
    static func prepare() async throws -> Locale {
        guard SpeechTranscriber.isAvailable else { throw NotReady() }
        let wanted = SystemLanguageModel.default.supportsLocale(.current) ? await SpeechTranscriber.supportedLocale(equivalentTo: .current) : nil
        let locale = wanted ?? Locale(identifier: "en_US")
        if let missing = try await AssetInventory.assetInstallationRequest(supporting: [SpeechTranscriber(locale: locale, preset: .transcription)]) {
            try await missing.downloadAndInstall()
        }
        return locale
    }

    /// `wav` is a sentence from `MuseSpeech`: 16-bit mono sound after a header of 44 bytes.
    static func words(in wav: Data, _ locale: Locale) async throws -> String {
        let transcriber = SpeechTranscriber(locale: locale, preset: .transcription)
        let analyzer = SpeechAnalyzer(modules: [transcriber], options: .init(priority: .userInitiated, modelRetention: .processLifetime))
        guard let input = try await sound(wav, for: transcriber) else { throw NotReady() }
        async let words = transcriber.results.reduce(into: "") { $0 += String($1.text.characters) }
        let (inputs, sink) = AsyncStream<AnalyzerInput>.makeStream()
        sink.yield(input)
        sink.finish()
        // Hung recognition would block every later sentence, "stop" included.
        let limit = Task {
            try await Task.sleep(for: .seconds(15))
            await analyzer.cancelAndFinishNow()
        }
        defer { limit.cancel() }
        do {
            if let end = try await analyzer.analyzeSequence(inputs) { try await analyzer.finalizeAndFinish(through: end) }
            else { await analyzer.cancelAndFinishNow() }
        } catch {
            await analyzer.cancelAndFinishNow()
            throw error
        }
        return try await words
    }

    private static func sound(_ wav: Data, for transcriber: SpeechTranscriber) async throws -> AnalyzerInput? {
        let pcm = wav.dropFirst(44)
        let frames = AVAudioFrameCount(pcm.count / 2)
        guard frames > 0, let source = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: true),
              let wanted = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber], considering: source),
              let buffer = AVAudioPCMBuffer(pcmFormat: source, frameCapacity: frames), let samples = buffer.int16ChannelData else { return nil }
        buffer.frameLength = frames
        _ = pcm.copyBytes(to: UnsafeMutableRawBufferPointer(start: samples[0], count: Int(frames) * 2))
        guard wanted != source else { return AnalyzerInput(buffer: buffer) }
        let capacity = AVAudioFrameCount(Double(frames) * wanted.sampleRate / source.sampleRate) + 1024
        guard let converter = AVAudioConverter(from: source, to: wanted),
              let output = AVAudioPCMBuffer(pcmFormat: wanted, frameCapacity: capacity) else { return nil }
        var isTaken = false
        var problem: NSError?
        converter.convert(to: output, error: &problem) { _, status in
            guard !isTaken else { status.pointee = .endOfStream; return nil }
            isTaken = true
            status.pointee = .haveData
            return buffer
        }
        return problem == nil ? AnalyzerInput(buffer: output) : nil
    }
}

#if DEBUG
/// Fixed integration checks. Never take an app, instruction or target from launch arguments.
enum InkyTrial {
    case calculator, repeatedDigits, navigation

    static let current: Self? = {
        let args = ProcessInfo.processInfo.arguments
        guard args.contains("--inky-ordered-trial") else { return nil }
        if args.contains("--inky-verify-settings") {
            return args.contains("--inky-verify-calculator") ? nil : .navigation
        }
        guard args.contains("--inky-verify-calculator") else { return nil }
        return args.contains("--inky-repeated-digits") ? .repeatedDigits : .calculator
    }()

    var title: String {
        switch self {
        case .calculator: "Calculator test · five taps and result recall"
        case .repeatedDigits: "Calculator test · six taps and result recall"
        case .navigation: "Settings test · General and two label checks"
        }
    }

    var request: String {
        switch self {
        case .calculator: "In Calculator, tap half of fourteen then tap the square root of nine then tap two plus three then tap double two then tap eight minus one."
        case .repeatedDigits: "In Calculator, tap half of sixteen then tap four plus four then tap the square root of nine then tap double two then tap eight minus one then tap half of ten."
        case .navigation: "Open Settings, then tap General, then check About, then check Software Update."
        }
    }

    var followUp: String { self == .navigation ? "How many steps?" : "What was the last number?" }

    func verifiedRecall(_ reply: String, taps: Int) -> Bool {
        switch self {
        case .calculator: return taps == 5 && reply == "Calculator showed 73547."
        case .repeatedDigits: return taps == 6 && reply == "Calculator showed 883475."
        case .navigation: return taps <= 1 && reply == "I completed \(3 + taps) steps."
        }
    }
}
#endif
