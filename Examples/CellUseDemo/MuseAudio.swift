import AVFoundation
import Foundation
import MuseLink

/// The microphone and speaker of a Muse call: 16-bit mono sound at the rate Muse uses.
@MainActor
final class MuseAudio {
    /// Muse sends a reply faster than it is spoken. More than this waiting means something is wrong.
    private static let longestQueue = MuseVoiceFormat.rate * 120

    private var engine: AVAudioEngine?
    private var player: AVAudioPlayerNode?
    private var hearing: Task<Void, Never>?
    private var observers: [NSObjectProtocol] = []
    private var observation = UUID()
    private var recovery: Task<Void, Never>?
    private var interrupted = false
    private var activated = false
    private var queued = 0
    private var playback = UUID()
    private var onSound: (@MainActor (Data) -> Void)?
    private var onInterruption: (@MainActor () -> Void)?
    private var onFailure: (@MainActor () -> Void)?

    /// Must be called with the app in front: iOS lets a recording go on behind other apps, but not start there.
    func start(onSound: @escaping @MainActor (Data) -> Void,
               onInterruption: @escaping @MainActor () -> Void,
               onFailure: @escaping @MainActor () -> Void) throws {
        stop()
        self.onSound = onSound
        self.onInterruption = onInterruption
        self.onFailure = onFailure
        do {
            let session = AVAudioSession.sharedInstance()
            // Mixing keeps the call alive when Muse opens an app that plays sound.
            try session.setCategory(.playAndRecord, mode: .voiceChat,
                                    options: [.defaultToSpeaker, .allowBluetoothHFP, .mixWithOthers])
            activated = true
            try session.setActive(true)
            try open()
            observe()
        } catch {
            stop()
            throw error
        }
    }

    private func open() throws {
        let engine = AVAudioEngine()
        let player = AVAudioPlayerNode()
        let input = engine.inputNode
        // Removes Muse's own voice from what the microphone hears. It changes the input format, so it comes first.
        try input.setVoiceProcessingEnabled(true)
        // Reduce other apps' playback while someone is talking, then let it recover.
        input.voiceProcessingOtherAudioDuckingConfiguration = .init(enableAdvancedDucking: true, duckingLevel: .max)
        let source = input.outputFormat(forBus: 0)
        guard source.sampleRate > 0, source.channelCount > 0,
              let wire = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: Double(MuseVoiceFormat.rate), channels: 1, interleaved: true),
              let spoken = AVAudioFormat(standardFormatWithSampleRate: Double(MuseVoiceFormat.rate), channels: 1),
              let converter = AVAudioConverter(from: source, to: wire) else { throw GlideError("No microphone is available.") }
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: spoken)
        let (sounds, sink) = AsyncStream<Data>.makeStream(bufferingPolicy: .bufferingNewest(10))
        input.installTap(onBus: 0, bufferSize: AVAudioFrameCount(source.sampleRate / 50), format: source,
                         block: Self.tap(converter, wire, sink))
        self.engine = engine
        self.player = player
        try engine.start()
        hearing = Task { [weak self] in
            for await sound in sounds {
                guard !Task.isCancelled else { return }
                self?.onSound?(sound)
            }
        }
    }

    /// Made outside the main actor: the system calls it on its own audio thread.
    nonisolated private static func tap(_ converter: AVAudioConverter, _ wire: AVAudioFormat,
                                        _ sink: AsyncStream<Data>.Continuation) -> AVAudioNodeTapBlock {
        { buffer, _ in
            let frames = Double(buffer.frameLength) * wire.sampleRate / buffer.format.sampleRate
            guard let out = AVAudioPCMBuffer(pcmFormat: wire, frameCapacity: AVAudioFrameCount(frames) + 64) else { return }
            let once = Once(buffer)
            var error: NSError?
            let status = converter.convert(to: out, error: &error) { _, state in
                guard let next = once.take() else { state.pointee = .noDataNow; return nil }
                state.pointee = .haveData
                return next
            }
            guard status != .error, out.frameLength > 0, let samples = out.int16ChannelData else { return }
            sink.yield(Data(bytes: samples[0], count: Int(out.frameLength) * 2))
        }
    }

    /// The converter asks again until it is told there is no more. It asks on the thread that called it.
    private final class Once: @unchecked Sendable {
        private var buffer: AVAudioPCMBuffer?
        init(_ buffer: AVAudioPCMBuffer) { self.buffer = buffer }
        func take() -> AVAudioPCMBuffer? {
            defer { buffer = nil }
            return buffer
        }
    }

    var hasQueuedPlayback: Bool { queued > 0 }

    func play(_ pcm: Data, onPlayback: () -> Void) {
        let frames = pcm.count / 2
        guard let engine, engine.isRunning, let player, frames > 0 else { return }
        guard queued + frames <= Self.longestQueue,
              let buffer = AVAudioPCMBuffer(pcmFormat: player.outputFormat(forBus: 0), frameCapacity: AVAudioFrameCount(frames)),
              let output = buffer.floatChannelData?[0] else { fail(); return }
        buffer.frameLength = AVAudioFrameCount(frames)
        var audible = false
        pcm.withUnsafeBytes { bytes in
            for index in 0..<frames {
                let sample = Int16(littleEndian: bytes.loadUnaligned(fromByteOffset: index * 2, as: Int16.self))
                if sample > 58 || sample < -58 { audible = true }
                output[index] = Float(sample) / 32768
            }
        }
        queued += frames
        let current = playback
        player.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.playback == current else { return }
                self.queued -= frames
            }
        }
        if !player.isPlaying { player.play() }
        if audible && player.isPlaying { onPlayback() }
    }

    /// Silences Muse at once.
    func interrupt() {
        playback = UUID()
        queued = 0
        player?.stop()
    }

    /// Closes the microphone now and lets Muse finish its last words.
    func finish() async {
        onSound = nil
        onFailure = nil
        // A headphone change must not open the microphone again. Without its engine the last words just end.
        stopObserving()
        hearing?.cancel()
        engine?.inputNode.removeTap(onBus: 0)
        let current = engine
        let limit = ContinuousClock.now.advanced(by: .seconds(10))
        while queued > 0, engine === current, current?.isRunning == true, ContinuousClock.now < limit {
            do { try await Task.sleep(for: .milliseconds(50)) } catch { break }
        }
        if engine === current { stop() }
    }

    func stop() {
        onSound = nil
        onFailure = nil
        stopObserving()
        close()
        guard activated else { return }
        activated = false
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    private func stopObserving() {
        observation = UUID()
        recovery?.cancel()
        recovery = nil
        interrupted = false
        onInterruption = nil
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
    }

    private func close() {
        hearing?.cancel()
        hearing = nil
        interrupt()
        player = nil
        guard let engine else { return }
        self.engine = nil
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
    }

    private func fail() {
        let report = onFailure
        stop()
        report?()
    }

    /// Only rebuild a previously authorized recording. A subsequent interruption,
    /// finishing playback or Stop cancels all pending work before it can reopen.
    private func recover() {
        guard recovery == nil, !interrupted, onSound != nil else { return }
        recovery = Task { [weak self] in
            for delay in [250, 500, 1000] {
                do { try await Task.sleep(for: .milliseconds(delay)) } catch { return }
                guard !Task.isCancelled, let self, !interrupted, onSound != nil else { return }
                do {
                    try AVAudioSession.sharedInstance().setActive(true)
                    try open()
                    recovery = nil
                    return
                } catch { close() }
            }
            self?.fail()
        }
    }

    private func observe() {
        let center = NotificationCenter.default
        let session = observation
        // Connecting headphones stops the engine. The recording was already allowed, so it can go on.
        observers.append(center.addObserver(forName: .AVAudioEngineConfigurationChange, object: nil, queue: .main) { [weak self] note in
            let changed = (note.object as AnyObject?).map(ObjectIdentifier.init)
            Task { @MainActor in
                guard let self, let engine = self.engine, changed == ObjectIdentifier(engine), !engine.isRunning else { return }
                // Closed in between, or finishing: nothing may open it again.
                guard self.onSound != nil else { self.stop(); return }
                self.onInterruption?()
                self.close()
                self.recover()
            }
        })
        observers.append(center.addObserver(forName: AVAudioSession.didBecomeInactiveNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, observation == session, onSound != nil else { return }
                interrupted = true
                recovery?.cancel()
                onInterruption?()
                close()
                // Some interruptions never receive a resumption notification.
                recovery = Task { [weak self] in
                    do { try await Task.sleep(for: .seconds(30)) } catch { return }
                    self?.fail()
                }
            }
        })
        observers.append(center.addObserver(forName: AVAudioSession.resumptionRecommendationNotification, object: nil, queue: .main) { [weak self] note in
            let context = note.userInfo?[AVAudioSession.resumptionContextKey] as? AVAudioSession.ResumptionContext
            let resume = context?.recommendation == .shouldResume
            Task { @MainActor [weak self] in
                guard let self, observation == session, interrupted else { return }
                guard resume else { fail(); return }
                interrupted = false
                recovery?.cancel()
                recovery = nil
                recover()
            }
        })
        observers.append(center.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in if self?.observation == session { self?.fail() } }
        })
    }
}
