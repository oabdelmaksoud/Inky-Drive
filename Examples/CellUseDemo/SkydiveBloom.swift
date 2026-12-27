import AVFoundation
import MetalKit
import SwiftUI
import simd

struct MuseSyncedAvatar: View {
    let image: UIImage
    let clip: URL?
    let size: CGFloat
    let visible: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var phase

    var body: some View {
        ZStack {
            Image(uiImage: image).resizable().scaledToFit()
            if visible, phase == .active, !reduceMotion, let clip, clip.isFileURL {
                MuseClipView(url: clip).id(clip)
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.23, style: .continuous))
        .shadow(color: .blue.opacity(0.12), radius: 12, y: 8)
        .frame(width: size, height: size * 1.2)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Muse")
        .accessibilityAddTraits(.isImage)
        .accessibilityIdentifier("skydive.orb")
        .allowsHitTesting(false)
    }
}

private struct MuseClipView: UIViewRepresentable {
    let url: URL

    final class Surface: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
        var video: AVPlayerLayer { layer as! AVPlayerLayer }
        var preparation: Task<Void, Never>?
        var looper: AVPlayerLooper?
        var status: NSKeyValueObservation?

        func stop() {
            preparation?.cancel()
            status = nil
            video.player?.pause()
            looper?.disableLooping()
            looper = nil
            video.player = nil
        }
    }

    func makeUIView(context: Context) -> Surface {
        let surface = Surface()
        surface.isOpaque = false
        surface.video.videoGravity = .resizeAspect
        surface.preparation = Task { @MainActor [weak surface] in
            // Only carry video into the loop. MuseTalk owns the phone's audio session.
            let asset = AVURLAsset(url: url)
            let silent = AVMutableComposition()
            guard let source = try? await asset.loadTracks(withMediaType: .video).first,
                  let range = try? await source.load(.timeRange),
                  range.duration.isNumeric, range.duration.seconds > 0,
                  let transform = try? await source.load(.preferredTransform),
                  let track = silent.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid),
                  !Task.isCancelled, let surface else { return }
            do {
                try track.insertTimeRange(range, of: source, at: .zero)
            } catch { return }
            track.preferredTransform = transform
            let player = AVQueuePlayer()
            player.isMuted = true
            player.preventsDisplaySleepDuringVideoPlayback = false
            player.allowsExternalPlayback = false
            let loop = AVPlayerLooper(player: player, templateItem: AVPlayerItem(asset: silent))
            surface.looper = loop
            surface.video.player = player
            surface.status = loop.observe(\.status, options: [.initial, .new]) { [weak surface] loop, _ in
                if loop.status == .failed {
                    Task { @MainActor in surface?.stop() }
                }
            }
            player.play()
        }
        return surface
    }

    func updateUIView(_ view: Surface, context: Context) {}

    static func dismantleUIView(_ view: Surface, coordinator: ()) { view.stop() }
}

struct SkydiveBloom: View {
    let size: CGFloat
    let listening: Bool
    let visible: Bool
    enum Artwork: String {
        case bloom = "SkyMuse", muse = "Muse", claude = "Clawd", inky = "Inky"
    }
    let artwork: Artwork
    let idle: Bool
    var sample: (@MainActor () -> UInt64)? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var phase
    @State private var fallback = false

    @State private var tapped = Date.distantPast

    private var canMove: Bool { visible && phase == .active && !reduceMotion }

    @State private var walkStart = Date()

    private var portrait: some View {
        let moving = canMove && idle
        return TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !moving)) { context in
            let time = moving ? max(0, context.date.timeIntervalSince(walkStart)) : 0
            MuseWalk(image: Image("MuseReference"), time: time,
                     tapAge: moving ? context.date.timeIntervalSince(tapped) : 100)
                .frame(width: size * 2, height: size * 1.2)
                .contentShape(Circle().offset(x: MuseWalk.position(time) * size / 800, y: 0))
                .onTapGesture { tapped = Date() }
        }
        .onChange(of: moving) { _, _ in
            walkStart = Date()
            tapped = .distantPast
        }
    }

    var body: some View {
        Group {
            if artwork == .claude {
                Image("ClaudeStill").resizable().scaledToFit()
                    .frame(width: size, height: size)
            } else if artwork == .bloom {
                if fallback {
                    Image("SkyMuseOriginal").resizable().scaledToFit()
                        .frame(width: size, height: size)
                } else {
                    OriginalGlassView(animated: canMove, listening: listening, fallback: $fallback)
                        .frame(width: size * 1.2, height: size * 1.2)
                }
            } else if artwork == .muse {
                portrait
            } else if fallback {
                SkydiveEmblem(size:size)
            } else {
                GlassView(animated:canMove,
                          roaming:false,
                          listening:listening, sample:sample, fallback:$fallback)
                    .frame(width:size*1.2,height:size*1.2)
            }
        }
        .shadow(color:Color(red:0.09,green:0.29,blue:0.68).opacity(0.18),radius:15,y:12)
        .frame(width:size,height:size*1.2)
        .background {
            SkyRibbon()
                .fill(LinearGradient(colors: [.clear, .cyan.opacity(0.075), .blue.opacity(0.075), .clear],
                                     startPoint: .leading, endPoint: .trailing))
                .frame(width: size * 3.1, height: size * 1.55)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .accessibilityElement(children:.ignore)
        .accessibilityLabel(Text(artwork.rawValue))
        .accessibilityAddTraits(.isImage)
        .accessibilityIdentifier("skydive.orb")
        .allowsHitTesting(canMove && (artwork == .muse ? idle : artwork != .claude && !fallback))
    }
}

/// The paths below use the original 1920 x 1080 reference coordinates.
/// Limbs extend behind the torso so the shoulder and hip seams stay closed.
struct MuseWalk: View {
    let image: Image
    let time: Double
    let tapAge: Double

    private static func stridePhase(_ time: Double) -> (step: Double, direction: Double, rest: Double) {
        let t = (time + 1.8).truncatingRemainder(dividingBy: 12)
        let half = t.truncatingRemainder(dividingBy: 6)
        return (min(12, half / 0.3), t < 6 ? 1 : -1, half - 3.6)
    }

    static func position(_ time: Double) -> Double {
        let phase = stridePhase(time)
        return (phase.step - 6) * 56 * phase.direction
    }

    var body: some View {
        Canvas { context, bounds in
            let phase = Self.stridePhase(time)
            let x = Self.position(time)
            let fraction = phase.step - floor(phase.step)
            let lift = pow(sin(.pi * fraction), 2)
            let scale = bounds.width / 1600
            context.translateBy(x: bounds.width / 2, y: bounds.height / 2)
            context.scaleBy(x: scale, y: scale)
            context.translateBy(x: x - 611, y: -590)
            let texture = context.resolve(image)
            func paint(_ clip: Path, in layer: GraphicsContext) {
                var layer = layer
                layer.clip(to: clip)
                layer.draw(texture, in: CGRect(x: 0, y: 0, width: 1920, height: 1080))
            }
            for side in 0...1 {
                let active = Int(phase.step) % 2 == side && phase.step < 12
                // Let each foot swing through two short strides, anchored at the hip.
                let start = max(0, floor(phase.step) - (active ? 1 : 0))
                let end = phase.step >= 11 ? 12 : floor(phase.step) + (active ? 1 : 0)
                let ease = fraction * fraction * (3 - 2 * fraction)
                let shift = (start + (end - start) * ease - phase.step) * phase.direction
                var foot = context
                let slant = shift * 0.20
                foot.translateBy(x: 0, y: active ? -43 * lift : 0)
                foot.concatenate(CGAffineTransform(a: 1, b: 0, c: slant, d: 1, tx: -860 * slant, ty: 0))
                paint(side == 0 ? Self.left : Self.right, in: foot)
            }
            context.translateBy(x: 0, y: -13 * lift)
            func wave(_ age: Double) -> Double {
                let u = min(1, max(0, age / 1.6))
                return sin(.pi * u) * sin(4 * .pi * u)
            }
            let swing = tapAge < 1.6 ? wave(tapAge) : wave(phase.rest - 0.22)
            var arm = context
            arm.translateBy(x: 820, y: 547)
            arm.rotate(by: .degrees(15 * swing + 3 * sin(.pi * phase.step)))
            arm.translateBy(x: -820, y: -547)
            paint(Self.hand, in: arm)
            paint(Self.torso, in: context)
        }
    }

    private static let torso = Path { p in
        p.move(to: CGPoint(x: 384, y: 535))
        p.addCurve(to: CGPoint(x: 493, y: 221), control1: CGPoint(x: 359, y: 392), control2: CGPoint(x: 327, y: 295))
        p.addCurve(to: CGPoint(x: 813, y: 452), control1: CGPoint(x: 713, y: 143), control2: CGPoint(x: 785, y: 303))
        p.addCurve(to: CGPoint(x: 853, y: 605), control1: CGPoint(x: 821, y: 539), control2: CGPoint(x: 845, y: 546))
        p.addCurve(to: CGPoint(x: 823, y: 880), control1: CGPoint(x: 852, y: 710), control2: CGPoint(x: 882, y: 758))
        p.addCurve(to: CGPoint(x: 433, y: 888), control1: CGPoint(x: 746, y: 901), control2: CGPoint(x: 559, y: 912))
        p.addCurve(to: CGPoint(x: 385, y: 769), control1: CGPoint(x: 407, y: 841), control2: CGPoint(x: 391, y: 817))
        p.addCurve(to: CGPoint(x: 337, y: 868), control1: CGPoint(x: 354, y: 816), control2: CGPoint(x: 371, y: 831))
        p.addCurve(to: CGPoint(x: 298, y: 674), control1: CGPoint(x: 278, y: 911), control2: CGPoint(x: 226, y: 820))
        p.addCurve(to: CGPoint(x: 384, y: 535), control1: CGPoint(x: 336, y: 601), control2: CGPoint(x: 374, y: 572))
        p.closeSubpath()
    }
    private static let hand = Path { p in
        p.move(to: CGPoint(x: 765, y: 549))
        p.addCurve(to: CGPoint(x: 840, y: 337), control1: CGPoint(x: 863, y: 380), control2: CGPoint(x: 801, y: 372))
        p.addCurve(to: CGPoint(x: 961, y: 377), control1: CGPoint(x: 873, y: 270), control2: CGPoint(x: 956, y: 289))
        p.addCurve(to: CGPoint(x: 841, y: 604), control1: CGPoint(x: 971, y: 498), control2: CGPoint(x: 907, y: 548))
        p.closeSubpath()
    }
    private static let left = Path { p in
        p.move(to: CGPoint(x: 449, y: 856))
        p.addLine(to: CGPoint(x: 608, y: 835))
        p.addQuadCurve(to: CGPoint(x: 596, y: 965), control: CGPoint(x: 610, y: 951))
        p.addCurve(to: CGPoint(x: 460, y: 974), control1: CGPoint(x: 582, y: 986), control2: CGPoint(x: 469, y: 980))
        p.addQuadCurve(to: CGPoint(x: 449, y: 856), control: CGPoint(x: 445, y: 924))
        p.closeSubpath()
    }
    private static let right = Path { p in
        p.move(to: CGPoint(x: 655, y: 835))
        p.addLine(to: CGPoint(x: 800, y: 853))
        p.addQuadCurve(to: CGPoint(x: 806, y: 973), control: CGPoint(x: 815, y: 962))
        p.addQuadCurve(to: CGPoint(x: 677, y: 971), control: CGPoint(x: 749, y: 985))
        p.addQuadCurve(to: CGPoint(x: 655, y: 835), control: CGPoint(x: 664, y: 970))
        p.closeSubpath()
    }
}

private struct SkyRibbon: Shape {
    func path(in rect: CGRect) -> Path {
        let w = rect.width, h = rect.height
        var path = Path()
        path.move(to: CGPoint(x: 0, y: h))
        path.addCurve(to: CGPoint(x: w, y: 0),
                      control1: CGPoint(x: w * 0.29, y: h * 0.13),
                      control2: CGPoint(x: w * 0.69, y: h * 0.83))
        path.addCurve(to: CGPoint(x: 0, y: h),
                      control1: CGPoint(x: w * 0.73, y: h * 1.04),
                      control2: CGPoint(x: w * 0.35, y: h * 0.22))
        path.closeSubpath()
        return path
    }
}

private struct GlassView: UIViewRepresentable {
    let animated: Bool
    let roaming: Bool
    let listening: Bool
    let sample: (@MainActor () -> UInt64)?
    @Binding var fallback: Bool

    func makeCoordinator() -> Driver { Driver() }

    func makeUIView(context:Context) -> MTKView {
        let view = MTKView(frame:.zero,device:MTLCreateSystemDefaultDevice())
        view.isOpaque = false
        view.backgroundColor = .clear
        view.clearColor = MTLClearColorMake(0,0,0,0)
        view.colorPixelFormat = .bgra8Unorm
        view.depthStencilPixelFormat = .depth32Float
        view.preferredFramesPerSecond = 30
        view.isPaused = true
        guard let device = view.device, let image = UIImage(named:"SkydiveHero")?.cgImage else {
            Task { @MainActor in fallback = true }
            return view
        }
        view.sampleCount = device.supportsTextureSampleCount(4) ? 4 : 1
        let driver = context.coordinator
        view.delegate = driver
        let pan = UIPanGestureRecognizer(target:driver,action:#selector(Driver.pan(_:)))
        pan.delegate = driver
        pan.maximumNumberOfTouches = 1
        view.addGestureRecognizer(pan)
        let tap = UITapGestureRecognizer(target:driver,action:#selector(Driver.tap(_:)))
        tap.delegate = driver
        tap.require(toFail:pan)
        view.addGestureRecognizer(tap)
        driver.setup = Task {
            do {
                let glass = try await SkydiveGlass.load(device:device,image:image,samples:view.sampleCount)
                guard !Task.isCancelled else { return }
                driver.glass = glass
                view.isPaused = !driver.animated
                view.draw()
            } catch {
                if !Task.isCancelled { fallback = true }
            }
        }
        return view
    }

    func updateUIView(_ view:MTKView,context:Context) {
        let driver = context.coordinator
        if !animated && driver.animated {
            driver.resetMotion()
            view.preferredFramesPerSecond = 30
        }
        driver.animated = animated
        driver.roaming = roaming
        driver.listening = listening
        driver.sample = animated && listening ? sample : nil
        view.isPaused = !animated || driver.glass == nil
        if view.isPaused && driver.glass != nil { view.draw() }
    }

    static func dismantleUIView(_ view:MTKView, coordinator:Driver) {
        view.isPaused = true
        view.delegate = nil
        coordinator.setup?.cancel()
        coordinator.sample = nil
        coordinator.glass = nil
    }

    @MainActor final class Driver: NSObject, MTKViewDelegate, UIGestureRecognizerDelegate {
        var roaming = false {
            didSet { if !roaming { swimTime = 0; swim = nil } }
        }
        private var swimTime: Float = 0
        private var swim: InkySwim?
        var animated = false
        var listening = false
        var sample: (@MainActor () -> UInt64)?
        var glass: SkydiveGlass?
        var setup: Task<Void,Never>?
        private var last: CFTimeInterval?
        private var time: Float = 0
        private var strength: Float = 0
        private var voice: Float = 0
        private var targetVoice: Float = 0
        private var lastSnapshot: UInt64 = 0
        private var lastSampleTime: CFTimeInterval = 0
        private static let identity = simd_quatf(real:1,imag:.zero)
        private var orientation = Driver.identity
        private var spin = SIMD2<Float>.zero
        private var pull = SIMD2<Float>.zero
        private var previous = SIMD2<Float>.zero
        private var dragging = false
        private var released: Float?
        private var playStarted: CFTimeInterval?

        func resetMotion() {
            swimTime = 0
            swim = nil
            time = 0
            strength = 0
            voice = 0
            targetVoice = 0
            lastSnapshot = 0
            lastSampleTime = 0
            orientation = Self.identity
            spin = .zero
            pull = .zero
            dragging = false
            released = nil
            playStarted = nil
            last = nil
        }

        private func updateVoice(now: CFTimeInterval, dt: Float) {
            // The two newest 20 ms levels can repeat across 60 Hz gesture frames.
            if let snapshot = sample?(), snapshot != lastSnapshot {
                lastSnapshot = snapshot
                lastSampleTime = now
                let peak = max(snapshot & 15, (snapshot >> 4) & 15)
                targetVoice = min(1, max(0, (Float(peak) - 1) / 6))
            } else if sample == nil || now - lastSampleTime > 0.08 {
                targetVoice = 0
            }
            let rate: Float = targetVoice > voice ? 32 : 7
            voice += (targetVoice - voice) * (1 - exp(-rate * dt))
        }

        // The mesh uses artwork coordinates, with positive Y pointing down.
        private func rotate(_ delta: SIMD2<Float>) {
            let angle = length(delta)
            guard angle > 0 else { return }
            let axis = SIMD3(-delta.y, delta.x, 0) / angle
            orientation = simd_normalize(simd_quatf(angle:angle,axis:axis) * orientation)
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            guard animated, let view = gestureRecognizer.view else { return false }
            let location = touch.location(in: view)
            let x = view.bounds.midX + CGFloat(swim?.x ?? 0)
            let y = view.bounds.midY + CGFloat(swim?.y ?? 0)
            return hypot(location.x-x,location.y-y) <= view.bounds.height*0.52
        }

        @objc func tap(_ gesture: UITapGestureRecognizer) {
            guard animated, glass != nil, !dragging, playStarted == nil, gesture.state == .ended else { return }
            playStarted = CACurrentMediaTime()
        }

        @objc func pan(_ gesture: UIPanGestureRecognizer) {
            guard animated, let view = gesture.view as? MTKView, view.bounds.height > 0 else { return }
            let width = Float(view.bounds.height)
            let translation = gesture.translation(in:view)
            let travel = SIMD2(Float(translation.x),Float(translation.y)) / width
            if gesture.state == .began {
                playStarted = nil
                view.preferredFramesPerSecond = 60
                released = nil
                dragging = true
                previous = .zero
                spin = .zero
            }
            guard dragging else { return }
            rotate((travel - previous) * .pi)
            previous = travel
            // Clip-space displacement tops out at 2% of the view width.
            pull = travel * (0.04 / (0.18 + length(travel)))
            if gesture.state == .ended {
                let v = gesture.velocity(in:view)
                let rate = SIMD2(Float(v.x),Float(v.y)) * (.pi / width)
                spin = rate * (24 / max(24,length(rate)))
            }
            if gesture.state == .ended || gesture.state == .cancelled || gesture.state == .failed {
                dragging = false
                released = 0
            }
        }

        private func advance(_ dt: Float, in view: MTKView) {
            guard let elapsed = released else { return }
            released = elapsed + dt
            if length(spin) > 0.65 {
                let decay = exp(-2.4 * dt)
                rotate(spin * ((1 - decay) / 2.4))
                spin *= decay
            } else if elapsed > 0.25 {
                orientation = simd_slerp(orientation,Self.identity,1 - exp(-4 * dt))
                if length(orientation.imag) < 0.001 {
                    orientation = Self.identity
                    pull = .zero
                    released = nil
                    view.preferredFramesPerSecond = 30
                }
            }
        }

        func mtkView(_ view:MTKView, drawableSizeWillChange size:CGSize) {
            if view.isPaused && glass != nil { view.draw() }
        }

        func draw(in view:MTKView) {
            guard let glass, let pass = view.currentRenderPassDescriptor,
                  let drawable = view.currentDrawable, let buffer = glass.queue.makeCommandBuffer(),
                  let encoder = buffer.makeRenderCommandEncoder(descriptor:pass) else { return }
            let now = CACurrentMediaTime()
            let dt = Float(min(0.05,now-(last ?? now)))
            last = now
            if animated {
                advance(dt,in:view)
                updateVoice(now:now,dt:dt)
                strength += ((listening ? 1 : 0) - strength)*dt*4
                time += dt*(1+strength*0.32+voice*0.45)
            }
            let t = released ?? 0
            let spring = exp(-10 * t) * (cos(15 * t) + (10.0/15) * sin(15 * t))
            // The tap sequence runs on wall time, independent of voice-driven swim speed.
            var playTime: Float = -1
            if let start = playStarted {
                if now - start < 1.6 { playTime = Float(now - start) }
                else { playStarted = nil }
            }
            let canvas = SIMD2(max(1,Float(view.bounds.width)),max(1,Float(view.bounds.height)))
            if animated && roaming {
                if !dragging && playTime < 0 && (released ?? 1) > 0.45 {
                    swimTime += dt
                }
                swim = InkySwim.pose(at:swimTime,width:canvas.x,diameter:canvas.y/1.2)
            }
            glass.draw(encoder,time:time,listening:strength,orientation:orientation,offset:pull * spring,
                       voice:voice,playTime:playTime,swim:swim,canvas:canvas)
            buffer.present(drawable)
            buffer.commit()
        }
    }
}

/// Keep the Metal view in its home layout throughout the descent.
struct SkydiveArrival: ViewModifier {
    let size: CGFloat
    let viewport: CGSize
    let insets: EdgeInsets
    let skip: Bool
    @Environment(\.scenePhase) private var phase
    @State private var start: Date?
    @State private var finished = false

    private let impact = 1.42
    private var duration: Double { impact + Landing.duration }

    func body(content: Content) -> some View {
        TimelineView(.animation(paused: finished || start == nil)) { tick in
            let elapsed = start.map { tick.date.timeIntervalSince($0) } ?? 0
            let t = finished || skip ? duration : max(0, elapsed)
            let height = viewport.height + insets.top + insets.bottom
            let width = viewport.width + insets.leading + insets.trailing
            let launchSize = min(width * 0.72, height * 0.60)
            let top = insets.top
            // Center the whole lockup, including the 20pt gap and 50pt title in Launch.storyboard.
            let launchY = (height - 20 - 50) / 2
            let dive = smooth(t, 0.06, 1.04)
            let catchUp = smooth(t, 1.02, impact)
            let fade = smooth(t, 0.95, impact)
            let handoff = smooth(t, 0.16, 0.42)
            let scale = launchSize / size * (1 - dive) + 0.55 * dive + 0.45 * catchUp
            let landing = Landing(time: t - impact)
            let compression = landing.compression
            let diameter = size
            let approach = max(0, min(1, (t - impact + 0.4) / 0.4))
            let remaining = Landing.speed * 0.4 / 3 * (1 - approach * approach * approach)
            let contact = smooth(t, impact - 0.18, impact) * (1 - smooth(t, duration - 0.24, duration))
            content
                .opacity(min(1, handoff * 3))
                .overlay {
                    if handoff < 1 {
                        Image("SkyMuseOriginal").resizable().frame(width:size, height:size)
                            .opacity(1 - handoff).accessibilityHidden(true)
                    }
                }
                // Preserve volume as the soft body flattens against the landing plane.
                .scaleEffect(x: scale / sqrt(1 - compression), y: scale * (1 - compression))
                .visualEffect { view, proxy in
                    let home = proxy.frame(in: .named("home")).midY + top
                    // Match Launch.storyboard, then descend toward the actual home position.
                    let descent = (launchY - home) * (1 - dive) - diameter * remaining * dive
                    // Move the center down by half the lost height to keep the base planted.
                    return view.offset(y: descent + diameter * (compression / 2 - landing.lift))
                }
                .background {
                    if contact > 0 {
                        Ellipse()
                            .fill(Color(red: 0.07, green: 0.23, blue: 0.48))
                            .frame(width: size * (0.66 + compression), height: size * 0.065)
                            .blur(radius: size * (0.04 + landing.lift * 0.22))
                            .opacity(contact * 0.21 / (1 + 9 * landing.lift))
                            .offset(y: size * 0.50)
                            .allowsHitTesting(false)
                    }
                    if fade < 1 {
                        GeometryReader { proxy in
                            let frame = proxy.frame(in: .named("home"))
                            let targetY = frame.midY + top - diameter * remaining
                            let focusY = launchY + (targetY - launchY) * dive
                            DiveSky(time: t, dive: dive, focusY: focusY)
                                .frame(width: width, height: height)
                                .overlay(alignment: .top) {
                                    if t < 0.41 {
                                        Text("Inky")
                                            .font(.system(size: 42, weight: .bold))
                                            .foregroundStyle(.white)
                                            .frame(height: 50)
                                            .offset(y: launchY + launchSize / 2 + 20)
                                            .opacity(1 - smooth(t, 0.07, 0.41))
                                    }
                                }
                                .position(x: width / 2 - insets.leading - frame.minX, y: height / 2 - top - frame.minY)
                                .opacity(1 - fade)
                                .accessibilityHidden(true)
                                .allowsHitTesting(false)
                        }
                    }
                }
        }
        .task(id: phase) {
            guard !finished else { return }
            guard phase == .active else {
                if phase == .background || start != nil { finished = true }
                return
            }
            start = Date()
            try? await Task.sleep(for: .seconds(duration))
            finished = true
        }
        .onChange(of: skip, initial: true) { _, skip in
            if skip { finished = true }
        }
    }

    private func smooth(_ time: Double, _ start: Double, _ end: Double) -> Double {
        let u = min(1, max(0, (time - start) / (end - start)))
        return u * u * (3 - 2 * u)
    }

}

/// Distances are in icon diameters. Alternate a damped spring on contact
/// with free flight under constant gravity, losing energy on each landing.
private struct Landing {
    static let speed = 3.6
    private static let gravity = 8.8
    private static let restitution = 0.56
    private static let contactTime = 0.145
    private static let firstFlight = 2 * speed * restitution / gravity
    static let duration = 3 * contactTime + firstFlight * (1 + restitution)

    var lift = 0.0
    var compression = 0.0

    init(time: Double) {
        guard time >= 0, time < Self.duration else { return }
        var elapsed = time
        var velocity = Self.speed
        for bounce in 0...2 {
            if elapsed < Self.contactTime {
                let u = elapsed / Self.contactTime
                // The final contact dissipates the remaining energy without another takeoff.
                let spring = bounce == 2 ? u * (1 - u) * (1 - u)
                    : sin(.pi * u) * pow(Self.restitution, u) / .pi
                compression = 2 * velocity * Self.contactTime * spring
                return
            }
            elapsed -= Self.contactTime
            velocity *= Self.restitution
            let flight = 2 * velocity / Self.gravity
            if elapsed < flight {
                lift = elapsed * (velocity - Self.gravity * elapsed / 2)
                return
            }
            elapsed -= flight
        }
    }
}

private struct DiveSky: View {
    let time: Double
    let dive: Double
    let focusY: CGFloat

    var body: some View {
        Image("LaunchSky")
            .resizable().scaledToFill()
            .scaleEffect(1 + 2.8 * dive * dive, anchor: .bottom)
            .overlay {
                Canvas { context, size in
                    let origin = CGPoint(x: size.width / 2, y: focusY)
                    // Project short trails at progressively smaller depths toward the camera.
                    for i in 0..<136 {
                        let angle = Double(i) * 2.399963
                        let layer = Double(i % 7) / 6
                        let seed = sin(Double(i) * 72.359) * 43758.5453
                        let travel = time * time * (0.9 + layer) + abs(seed)
                        let z = 1 - travel.truncatingRemainder(dividingBy: 1)
                        let radius = size.width * (0.065 + 0.08 * layer)
                        func point(_ depth: Double) -> CGPoint {
                            let r = radius / max(0.02, depth)
                            return CGPoint(x: origin.x + cos(angle) * r, y: origin.y + sin(angle) * r * 1.6)
                        }
                        let head = point(z)
                        let tail = point(z + 0.32 * dive)
                        var path = Path()
                        path.move(to: tail)
                        path.addLine(to: head)
                        let light = Color.white.opacity(dive * (1 - z) * (0.45 + layer * 0.55))
                        context.stroke(path, with: .linearGradient(Gradient(colors: [.clear, light]),
                                       startPoint: tail, endPoint: head), lineWidth: 0.5 + layer * 1.5)
                    }
                }
                .blendMode(.plusLighter)
            }
            .clipped()
    }
}
