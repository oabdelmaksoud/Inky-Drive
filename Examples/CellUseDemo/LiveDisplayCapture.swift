import UIKit
import Darwin
import os
import CoreImage
import ImageIO
import UniformTypeIdentifiers
@preconcurrency import ScreenCaptureKit

@_silgen_name("skyphone_live_png")
private func sendSharedPNG(_ bytes: UnsafePointer<UInt8>?, _ count: Int)
@_silgen_name("skyphone_live_png_count")
private func consumedSharedPNGs() -> UInt64

// The paired session owns geometry, foreground checks and touch readiness.
@MainActor final class LiveDisplayCapture: NSObject, SCContentSharingPickerObserver {
    private var source: SCStream?
    private var output: LiveDisplayOutput?
    private var attempt = SharingAttempt(now: ProcessInfo.processInfo.systemUptime)
    private var closed: Bool { attempt.phase == .ended }
    private var observing = false
    private var fail: (() -> Void)?
    private var onGap: (() -> Void)?
    private var deliver: ((CGImage, Date) -> Void)?
    private var watcher: Task<Void, Never>?
    private var interrupted = false
    private var sawFrame = false
    private var wandTimes: MuseTimes?
    private var chatGPTFrames: (@MainActor (Int, Int) -> Void)?
    var onFrameHealth: (@MainActor (Int, Int, Int, Int, Int) -> Void)?
    private var invalid = 0, queued = 0, expired = 0, failed = 0, inactive = 0
    private var offered = 0
    private var consumed = 0
    private var observesSurface = false
    private var publishing = false
    private var encoder: Task<Void, Never>?
    private var latest: (image: CGImage, stamp: Date)?
    private var lastSize: CGSize?
    private var lastCount: UInt64 = 0
    private var validAfter = Date.distantPast

    func enableWandFrames(_ times: MuseTimes) {
        guard !closed, !observesSurface else { return }
        wandTimes = times
        lastCount = consumedSharedPNGs()
        observeSurface()
    }

    func enableChatGPTFrames(_ report: @escaping @MainActor (Int, Int) -> Void) {
        guard !closed, !observesSurface else { return }
        chatGPTFrames = report
        lastCount = consumedSharedPNGs()
        observeSurface()
        report(0, 0)
    }

    private func observeSurface() {
        guard !observesSurface else { return }
        observesSurface = true
        for event in [UIApplication.willResignActiveNotification, UIApplication.didEnterBackgroundNotification,
                      UIApplication.didBecomeActiveNotification, UIDevice.orientationDidChangeNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(surfaceChanged(_:)), name: event, object: nil)
        }
    }

    func publishWandFrames(_ enabled: Bool) {
        guard observesSurface, publishing != enabled else { return }
        clearWandFrames()
        publishing = enabled
    }

    // A pre-lift encode or pending native frame cannot confirm a new gesture.
    func fenceChatGPTInput() {
        guard publishing, chatGPTFrames != nil else { return }
        clearWandFrames()
    }

    func fenceWandInput() {
        guard publishing, wandTimes != nil else { return }
        clearWandFrames()
    }

    @objc private func surfaceChanged(_ notification: Notification) { clearWandFrames() }

    private func clearWandFrames() {
        guard observesSurface else { return }
        validAfter = Date()
        latest = nil
        encoder?.cancel()
        sendSharedPNG(nil, 0)
        countWandFrames()
    }

    private func countWandFrames() {
        guard wandTimes != nil || chatGPTFrames != nil else { return }
        onFrameHealth?(invalid, queued, expired, failed, inactive)
        let total = consumedSharedPNGs()
        if total > lastCount {
            if let wandTimes {
                for _ in lastCount..<total { wandTimes.add("shared PNG consumed", 0) }
            } else {
                consumed += Int(total - lastCount)
                chatGPTFrames?(offered, consumed)
            }
        }
        lastCount = total
    }

    // ScreenCaptureKit can go idle immediately after a gesture. Retain only
    // the newest waiting image and recheck its original timestamp on dequeue.
    private func offerFrame(_ image: CGImage, at date: Date) {
        guard publishing, usable else { return }
        guard UIApplication.shared.applicationState != .inactive else { inactive += 1; return }
        let size = CGSize(width: image.width, height: image.height)
        if let lastSize, lastSize != size { clearWandFrames() }
        lastSize = size
        guard date > validAfter else { return }
        guard (0...0.18).contains(-date.timeIntervalSinceNow) else { expired += 1; return }
        guard encoder == nil else {
            queued += 1
            if date > (latest?.stamp ?? .distantPast) { latest = (image, date) }
            wandTimes?.add("shared encoder busy", 0)
            return
        }
        encoder = Task.detached(priority: .userInitiated) { [weak self] in
            let data = autoreleasepool { SharedScreenPNG.encode(image) }
            await self?.finishWandFrame(data, at: date)
        }
    }

    private func finishWandFrame(_ data: Data?, at date: Date) {
        encoder = nil
        defer {
            if let next = latest {
                latest = nil
                offerFrame(next.image, at: next.stamp)
            }
        }
        guard !Task.isCancelled, publishing, usable, date > validAfter else { return }
        guard UIApplication.shared.applicationState != .inactive else { inactive += 1; return }
        guard let data else {
            failed += 1
            wandTimes?.add("shared PNG dropped", 0)
            return
        }
        guard (0...0.18).contains(-date.timeIntervalSinceNow) else {
            expired += 1
            wandTimes?.add("shared PNG dropped", 0)
            return
        }
        data.withUnsafeBytes { sendSharedPNG($0.bindMemory(to: UInt8.self).baseAddress, $0.count) }
        if let chatGPTFrames {
            offered += 1
            chatGPTFrames(offered, consumed)
        }
        wandTimes?.add("shared PNG offered", 0)
    }
    /// During an incomplete frame the stream can still be running, but input must wait.
    var running: Bool { attempt.phase == .running && source?.isCapturing == true }
    var usable: Bool { attempt.ready(active: true, capturing: source?.isCapturing == true) }

    private var preparingLive = false

    func prepareForLiveSession() async throws {
        preparingLive = true
        try await open(deliver: { _, _ in }, onGap: {}, fail: {})
    }

    func open(deliver: @escaping (CGImage, Date) -> Void, onGap: @escaping () -> Void, fail: @escaping () -> Void) async throws {
        try Task.checkCancellation()
        guard !closed else { throw CancellationError() }
        if observing {
            // Adopt exactly one already-approved stream. Earlier frames were discarded.
            guard preparingLive, usable, UIApplication.shared.applicationState == .active else {
                throw CancellationError()
            }
            preparingLive = false
            self.fail = fail
            self.onGap = onGap
            self.deliver = deliver
            return
        }
        self.fail = fail
        self.onGap = onGap
        self.deliver = deliver
        let picker = SCContentSharingPicker.shared
        guard picker.isAvailable else { throw CancellationError() }
        observing = true
        picker.add(self)
        var config = SCContentSharingPickerConfiguration()
        config.showsMicrophoneControl = false
        picker.defaultConfiguration = config
        picker.isActive = true
        picker.present(using: .display)
        var connected = false
        defer { if !connected { close() } }
        while true {
            try Task.checkCancellation()
            if closed { throw CancellationError() }
            let state = UIApplication.shared.applicationState
            guard state != .background else { throw CancellationError() }
            if usable && state == .active {
                connected = true
                return
            }
            guard !attempt.expired(now: ProcessInfo.processInfo.systemUptime) else { throw CancellationError() }
            try await Task.sleep(for: .milliseconds(100))
        }
    }
    private func abort() {
        guard !closed else { return }
        let callback = fail
        close()
        callback?()
    }
    func close() {
        guard attempt.end() else { return }
        publishWandFrames(false)
        NotificationCenter.default.removeObserver(self)
        wandTimes = nil
        chatGPTFrames = nil
        onFrameHealth = nil
        watcher?.cancel()
        watcher = nil
        deliver = nil
        fail = nil
        onGap = nil
        let picker = SCContentSharingPicker.shared
        if observing {
            picker.remove(self)
            picker.isActive = false
            observing = false
        }
        if let source { Task { try? await source.stopCapture() } }
        source = nil
        output = nil
    }
    nonisolated func contentSharingPickerStartDidFailWithError(_ error: Error) {
        Task { @MainActor in if !closed { abort() } }
    }
    nonisolated func contentSharingPicker(_ picker: SCContentSharingPicker, didCancelFor stream: SCStream?) {
        Task { @MainActor in if !closed { abort() } }
    }
    nonisolated func contentSharingPicker(_ picker: SCContentSharingPicker, didUpdateWith filter: SCContentFilter, for stream: SCStream?) {
        Task { @MainActor [self] in
            guard !closed else { return }
            guard filter.style == .display else { abort(); return }
            guard attempt.select(now: ProcessInfo.processInfo.systemUptime) else { return }
            let config = SCStreamConfiguration()
            config.capturesAudio = false
            config.width = Int(filter.contentRect.width * CGFloat(filter.pointPixelScale))
            config.height = Int(filter.contentRect.height * CGFloat(filter.pointPixelScale))
            // Leave time for PNG encoding inside the 180 ms budget, including
            // the last frame of an app transition before the screen goes idle.
            let sink = LiveDisplayOutput(livePNG: observesSurface || preparingLive) { [weak self] image, date, displayed, terminal in
                guard let self, !self.closed else { return }
                if terminal { self.abort(); return }
                switch self.attempt.observe(complete: image != nil, at: date.timeIntervalSinceReferenceDate) {
                case .ignored: return
                case .interrupted:
                    self.interrupted = true
                    self.clearWandFrames()
                    self.onGap?()
                    return
                case .waiting: self.interrupted = true; return
                case .complete:
                    self.sawFrame = true
                    self.interrupted = false
                }
                guard let image else { return }
                if self.usable {
                    if self.publishing {
                        self.wandTimes?.add("shared frame delivered", max(0, -date.timeIntervalSinceNow))
                        if let displayed {
                            self.offerFrame(image, at: displayed)
                        } else {
                            self.invalid += 1
                            self.wandTimes?.add("shared frame invalid timestamp", 0)
                        }
                    }
                    if let displayed { self.deliver?(image, displayed) }
                }
            }
            let stream = SCStream(filter:filter, configuration:config, delegate:sink)
            output = sink
            source = stream
            do {
                try stream.addStreamOutput(sink, type:.screen, sampleHandlerQueue:sink.queue)
                try await stream.startCapture()
                guard attempt.start() else { try? await stream.stopCapture(); return }
                watcher = Task { [weak self] in
                    var gaps = 0
                    while !Task.isCancelled {
                        try? await Task.sleep(for:.milliseconds(100))
                        guard let self, !self.closed else { return }
                        self.countWandFrames()
                        gaps = self.interrupted ? gaps + 1 : 0
                        if !stream.isCapturing || (self.sawFrame && gaps > 100) { self.abort(); return }
                    }
                }
            } catch { abort() }
        }
    }
}

private final class LiveDisplayOutput: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    // Only this serial queue touches pacing or its delayed drain.
    let queue = DispatchQueue(label:"live.sck", qos:.userInitiated)
    private var pacing: CapturePacing
    private var drain: DispatchWorkItem?
    private var latestDisplay: (ticks: UInt64, deadline: DispatchTime)?
    private var vsync: DispatchWorkItem?
    private let receive: @MainActor @Sendable (CGImage?,Date,Date?,Bool) -> Void
    private let pending = OSAllocatedUnfairLock(initialState: SharingMailbox<(CGImage, Date?)>())
    init(livePNG: Bool, _ receive: @escaping @MainActor @Sendable (CGImage?,Date,Date?,Bool) -> Void) {
        pacing = CapturePacing(fps: livePNG ? 10 : 24)
        self.receive = receive
    }

    private func submit(_ image: CGImage?, at stamp: Date, displayed: Date? = nil, stopped: Bool = false) {
        guard pending.withLock({ $0.offer(image.map { ($0, displayed) }, at: stamp, stopped: stopped) }) else { return }
        Task { @MainActor in
            let batch = pending.withLock { $0.take() }
            if batch.stopped { receive(nil, Date(), nil, true); return }
            if let gap = batch.gap { receive(nil, gap, nil, false) }
            if let (image, date) = batch.frame { receive(image.0, date, image.1, false) }
        }
    }
    func stream(_ stream: SCStream, didStopWithError error: Error) {
        submit(nil, at: Date(), stopped: true)
    }
    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        let stamp = Date()
        let hostNow = mach_absolute_time()
        let info = (CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary:false) as? [[SCStreamFrameInfo:Any]])?.first
        guard let raw = info?[.status] as? NSNumber, let status = SCFrameStatus(rawValue:raw.intValue) else { return }
        if status == .idle { return }
        guard status == .complete, let pixels = sample.imageBuffer else {
            drain?.cancel()
            drain = nil
            vsync?.cancel()
            vsync = nil
            latestDisplay = nil
            pacing.interrupt()
            submit(nil, at: stamp, stopped: status == .stopped)
            return
        }
        var scale = mach_timebase_info_data_t()
        mach_timebase_info(&scale)
        let ticks = (info?[.displayTime] as? NSNumber)?.uint64Value
        let timing = GlideControlState.displayTiming(ticks: ticks, hostNow: hostNow, numerator: scale.numer,
                                                      denominator: scale.denom, now: stamp)
        // Pacing replaces the queued frame even if a drain is already scheduled.
        latestDisplay = nil
        if let ticks, let timing, timing.delay > 0 {
            latestDisplay = (ticks, .now() + timing.delay)
        }
        let frame = CapturePacing.Frame(pixels: CIImage(cvPixelBuffer:pixels), stamp: stamp, displayed: timing?.stamp)
        guard let delay = pacing.offer(frame, now: ProcessInfo.processInfo.systemUptime) else { return }
        if delay == 0 { convertLatest(); return }
        let work = DispatchWorkItem { [weak self] in self?.convertLatest() }
        drain = work
        queue.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func convertLatest() {
        drain = nil
        // At 24 fps a 50 ms display lead can outlast the next slot. Leave
        // its newest pixels queued until the scheduled frame is displayed.
        guard vsync == nil else { return }
        guard let frame = pacing.take(now: ProcessInfo.processInfo.systemUptime) else { return }
        if let display = latestDisplay, mach_absolute_time() < display.ticks {
            let work = DispatchWorkItem { [weak self] in
                guard let self else { return }
                self.vsync = nil
                if mach_absolute_time() >= display.ticks { self.convert(frame) }
                if self.drain == nil { self.convertLatest() }
            }
            vsync = work
            queue.asyncAfter(deadline: display.deadline, execute: work)
        } else {
            convert(frame)
        }
    }

    private func convert(_ frame: CapturePacing.Frame) {
        guard let image = frame.materialize() else { return }
        submit(image, at: frame.stamp, displayed: frame.displayed)
    }
}

// A fixed Up filter turns similar rows of artwork into small differences
// without trying every filter inside the 180 ms freshness budget.
private enum SharedScreenPNG {
    nonisolated static func encode(_ image: CGImage) -> Data? {
        guard !Task.isCancelled, image.width > 0, image.height > 0,
              image.width <= 16_000_000 / image.height else { return nil }
        let bytes = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(bytes, UTType.png.identifier as CFString, 1, nil)
        else { return nil }
        let options = [kCGImagePropertyPNGDictionary: [
            kCGImagePropertyPNGCompressionFilter: IMAGEIO_PNG_FILTER_UP
        ]] as CFDictionary
        CGImageDestinationAddImage(destination, image, options)
        guard CGImageDestinationFinalize(destination), bytes.length <= 24 * 1024 * 1024 else { return nil }
        return bytes as Data
    }
}
