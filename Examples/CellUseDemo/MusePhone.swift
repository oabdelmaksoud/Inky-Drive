import CellUse
import DeviceHubClient
import DeviceHubCore
import DeviceHubMedia
import MuseLink
import UIKit

/// Carries out Muse's commands on the paired phone, one at a time.
@MainActor final class MusePhone {
    private struct Look {
        let frame: RemoteDisplayFrame
        let geometry: GlideScreenGeometry
        let coordinates: MuseCoordinates
        /// The text read from the picture. Every safety check that asks "is there text here?" keeps to this.
        let seen: [MuseText]
        /// Names iOS gave to things the picture shows no text for, such as icon buttons.
        let named: [MuseText]
        /// Verified keys from this frame, including keys missed by whole-screen OCR.
        let calculatorKeys: [MuseText]
        var texts: [MuseText] {
            let original = seen + named
            return original + calculatorKeys.filter { !original.contains($0) }
        }
        var planningTexts: [MuseText] {
            WandEvidence.planningLabels(texts, keys: calculatorKeys)
        }
        func exactButtons(_ label: String) -> [MuseText] {
            if label.count == 1, label.first?.isNumber == true,
               let keys = MuseText.calculatorMatches(label, keys: calculatorKeys) {
                return keys
            }
            return InkyRoutine.exact(label, in: texts)
        }
        func tapMatches(_ label: String) -> [MuseText] {
            MuseText.calculatorMatches(label, keys: calculatorKeys)
                ?? MuseText.matches(label, in: seen, thenNamed: named)
        }
        let grid: MuseGrid?
    }

    private let safety = MuseSafety()
    private var taps = RepeatedTapGuard()
    var autonomy = ActionAutonomy.balanced
    var approve: (@MainActor (String, Bool, ContinuousClock.Instant) async throws -> Void)?
    var fenceInput: (@MainActor () -> Void)?
    /// The page the next action is meant for: what Muse was last told, or in a plan the page after the last step.
    private var page: MuseGrid?
    /// What this command read for its reply. It becomes `page` only once the reply goes out.
    private var told: MuseGrid?
    /// Nothing is sent after this, or it would still happen when Muse has already given up on the command.
    private var lastInput = ContinuousClock.now
    /// Kept for settling and reading the page once the action is done.
    private static let replyTime = 5.0
    let times: MuseTimes
    /// Ends the command that is under way for good: resuming doesn't continue it.
    var isPaused = false {
        didSet {
            guard isPaused, !oldValue else { return }
            pauses += 1
            launcher.cancelLaunch()
            guard let running else { return }
            running.cancel()
            Task { [device] in try? await device.command(.releaseAllInput) }
        }
    }
    private var pauses = 0
    private var running: Task<MuseReply, Never>?
    private static let paused = "the owner has paused Inky. Wait until they resume"
    private let model: ProbeModel
    private let device: DeviceSession
    private let apple: Bool
    private let onDevice: Bool
    /// A launch hint only controls OCR resolution. Every target still requires evidence from this frame.
    private var expectsKeypad = false
    private let autoApproveAll: Bool
    private let allowsTransactions: @MainActor () -> Bool
    private let sharing: () -> Bool
    private let upload: (Data, String) async -> Bool
    private let launcher = PairedLauncher()
    /// Set once any part of the current command has reached the phone. From then on Muse must not simply repeat it.
    private var inputSent = false { didSet { if inputSent { sentAnything = true } } }
    /// The same for the whole command, across the steps of a plan.
    private var sentAnything = false
    /// Text may be waiting to be sent. Stays set for the session: a draft survives going Home and coming back.
    private var hasTyped = false
    private static let imagePath = "gadget-data/iphone-screen.jpg"

    init(model: ProbeModel, device: DeviceSession, times: MuseTimes, apple: Bool, onDevice: Bool, autoApproveAll: Bool = false,
         allowsTransactions: @escaping @MainActor () -> Bool = { false },
         sharing: @escaping () -> Bool,
         upload: @escaping (Data, String) async -> Bool) {
        self.model = model
        self.times = times
        self.device = device
        self.apple = apple
        // Apple and cloud routes both use the Apple command adapter.
        self.onDevice = onDevice
        self.autoApproveAll = autoApproveAll
        self.allowsTransactions = allowsTransactions
        self.sharing = sharing
        self.upload = upload
    }

    func cancel() { isPaused = true; launcher.cancelLaunch() }

    /// `seconds` is how long Muse still waits for the reply.
    func handle(_ command: MuseCommand, within seconds: Double) async -> MuseReply {
        // Health is answered while an action runs, so it must not touch that action's state.
        if command == .health { return health() }
        guard !isPaused else { return .fail(Self.paused) }
        guard running == nil else { return .fail("another action is in progress") }
        #if DEBUG
        if InkyTrial.current == .navigation {
            switch command {
            case .screen(image: false, upload: false): break
            case .run(let plan) where plan.steps.count == 1 && plan.exactLabels:
                switch plan.steps[0] {
                case .open(let names) where names.map(InkyRoutine.key) == ["settings"] && times.steps["step open"] == nil: break
                case .tap(let names) where names.map(InkyRoutine.key) == ["general"] && times.steps["step tap"] == nil: break
                case .see(let names) where names.count == 1 && ["about", "software update"].contains(InkyRoutine.key(names[0])): break
                default: return .fail("Only the Settings navigation check is enabled.")
                }
            default: return .fail("Only the Settings navigation check is enabled.")
            }
        }
        if AppleAssistant.calculatorCheck {
            switch command {
            case .screen(image: false, upload: false): break
            case .run(let plan) where plan.steps.count == 1:
                switch plan.steps[0] {
                case .open(let apps) where apps.map({ $0.lowercased() }) == ["calculator"]: break
                case .tap(let labels) where plan.exactLabels && labels.count == 1 &&
                    labels[0].count == 1 && "0123456789".contains(labels[0]): break
                default: return .fail("Only Calculator digit checks are enabled.")
                }
            default: return .fail("Only Calculator digit checks are enabled.")
            }
        }
        #endif
        inputSent = false
        sentAnything = false
        told = nil
        lastInput = ContinuousClock.now.advanced(by: .seconds(seconds - Self.replyTime))
        let pausesBefore = pauses
        let start = ContinuousClock.now
        defer { if case .run = command { times.add("plan", since: start) } else { times.add("single command", since: start) } }
        let pageBefore = page
        let work = Task { await carryOut(command, within: seconds) }
        running = work
        let reply = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
        running = nil
        // What was read before the pause isn't handed over after it.
        guard pauses == pausesBefore else {
            return sentAnything ? .fail(Self.partly + Self.paused, ["input_sent": true]) : .fail(Self.paused)
        }
        // Without a reading in the reply, Muse still goes by the page it knew before.
        page = told ?? pageBefore
        return reply
    }

    private func carryOut(_ command: MuseCommand, within seconds: Double) async -> MuseReply {
        do {
            switch command {
            case .health: return health()
            case .screen(let image, let upload): return try await screen(image: image, upload: upload)
            case .run(let plan): return try await run(plan, within: seconds)
            default:
                let before = try await grid()
                let acted = try await act(command)
                return .ok(try await result(since: acted, before: before))
            }
        } catch is CancellationError {
            return .fail("stopped by the owner")
        } catch {
            guard inputSent else { return .fail(Self.explain(error)) }
            return .fail(Self.partly + Self.explain(error), ["input_sent": true])
        }
    }

    private static let partly = "part of the action was already done, so read the screen before doing anything again: "
    private static func explain(_ error: Error) -> String {
        error is PhoneInputDelivery.Failure ? "the screen changed, so the action was stopped" : error.localizedDescription
    }

    // MARK: - Reading

    enum Trouble { case sharing, phone, touch }

    var trouble: Trouble? {
        if !sharing() { return .sharing }
        if model.session?.id != device.id { return .phone }
        return model.inputReady ? nil : .touch
    }

    private var connected: Bool { !isPaused && trouble == nil }

    /// Approval belongs to the owner, so the assistant may never touch Inky.
    private var outsideThisApp: Bool {
        model.backgrounded && UIApplication.shared.applicationState == .background
    }

    private func geometry(of frame: RemoteDisplayFrame?) -> GlideScreenGeometry? {
        guard !isPaused, let frame, sharing(), model.session?.id == device.id,
              GlideControlState.captureIsFresh(frame.metadata.receivedAt, now: Date()) else { return nil }
        return frame.glideGeometry
    }

    private func frame(after received: Date = .distantPast, before deadline: ContinuousClock.Instant = .now + .seconds(5)) async throws -> (RemoteDisplayFrame, GlideScreenGeometry) {
        while true {
            try Task.checkCancellation()
            if isPaused { throw MuseCommandError(Self.paused) }
            guard ContinuousClock.now < deadline else {
                throw MuseCommandError.frameTimeout
            }
            if let frame = model.latestFrame, frame.metadata.receivedAt > received, let geometry = geometry(of: frame) { return (frame, geometry) }
            try await Task.sleep(until: min(deadline, .now + .milliseconds(40)), clock: .continuous)
        }
    }

    private func grid() async throws -> MuseGrid? { MuseGrid(try await frame().0.image) }

    private func look(before deadline: ContinuousClock.Instant = .now + .seconds(5), forReply: Bool = false) async throws -> Look {
        let frame = try await frame(before: deadline).0
        return try await look(at: frame, before: deadline, forReply: forReply)
    }

    private func look(at frame: RemoteDisplayFrame, before deadline: ContinuousClock.Instant, forReply: Bool) async throws -> Look {
        try Task.checkCancellation()
        guard ContinuousClock.now < deadline, let geometry = geometry(of: frame),
              let coordinates = MuseCoordinates(pixelWidth: frame.image.width, pixelHeight: frame.image.height,
                                                scale: Double(UITraitCollection.current.displayScale)) else {
            throw MuseCommandError("the phone's screen could not be read")
        }
        // iOS is asked about the screen while its picture is being read. A late or failed answer just isn't used.
        let asks = ContinuousClock.now >= elementsOffUntil
        let patience = min(Self.elementsPatience, ContinuousClock.now.duration(to: deadline))
        async let reading = asks && patience > .zero ? ScreenReader.read(within: patience) : nil
        let compact = apple && forReply && !expectsKeypad
        var seen = try await texts(of: frame, compact: compact)
        let answer = await reading
        if asks {
            // A service that stays silent would add its whole patience to every look.
            elementMisses = answer == nil ? elementMisses + 1 : 0
            if elementMisses >= 2 { (elementMisses, elementsOffUntil) = (0, ContinuousClock.now.advanced(by: .seconds(30))) }
        }
        func evidence(_ labels: [MuseText]) async -> ([MuseText], ScreenMerge.Outcome, [MuseText]) {
            let (named, outcome) = ScreenMerge.additions(to: labels, from: answer, width: coordinates.width, height: coordinates.height)
            let keys = (apple || autonomy == .handsFree || autoApproveAll) && !hasTyped
                ? await MuseScreenReader.calculatorKeys(in: frame.image, seen: labels + named, verifyDigits: onDevice) : []
            return (named, outcome, keys)
        }
        var (named, outcome, calculatorKeys) = await evidence(seen)
        if onDevice && !hasTyped {
            let digits = Set((0...9).map(String.init))
            let labels = Set((seen + named).map(\.text))
            let possibleKeypad = labels.intersection(digits).count >= 3 &&
                !labels.isDisjoint(with: ["AC", "C", "%", "÷", "×", "±", "+/_", "+/-", "+/−"])
            if expectsKeypad || possibleKeypad {
                if compact, !digits.isSubset(of: calculatorKeys.map(\.text)),
                   max(frame.image.width, frame.image.height) > 1440 {
                    try Task.checkCancellation()
                    guard ContinuousClock.now < deadline, self.geometry(of: frame) != nil else {
                        throw MuseCommandError.frameExpired
                    }
                    times.add("full resolution keypad read", 0)
                    seen = try await texts(of: frame, compact: false)
                    (named, outcome, calculatorKeys) = await evidence(seen)
                }
                if calculatorKeys.isEmpty { times.add("missing keypad anchors", 0) }
                else if digits.isSubset(of: calculatorKeys.map(\.text)) { times.add("complete keypad", 0) }
                else { times.add("incomplete keypad", 0) }
            }
        }
        switch outcome {
        case .added(let count): times.add("elements: added", Double(count))
        case .disagreed: times.add("elements: didn’t match the picture", 0)
        case .nothing: times.add("elements: none", 0)
        }
        try Task.checkCancellation()
        let grid = MuseGrid(frame.image)
        guard ContinuousClock.now < deadline, self.geometry(of: frame) != nil else {
            throw MuseCommandError.frameExpired
        }
        return Look(frame: frame, geometry: geometry, coordinates: coordinates, seen: seen, named: named,
                    calculatorKeys: calculatorKeys, grid: grid)
    }

    private func texts(of frame: RemoteDisplayFrame, compact: Bool) async throws -> [MuseText] {
        let start = ContinuousClock.now
        defer { times.add("reading", since: start) }
        do { return try await MuseScreenReader.texts(in: frame.image, compact: compact) }
        catch { throw MuseCommandError("the text on the screen could not be read, so nothing can be checked") }
    }

    private func health() -> MuseReply {
        .ok(["ready": connected && geometry(of: model.latestFrame) != nil,
             "screen_sharing": sharing(), "touch": connected,
             "paused": isPaused, "skymuse_in_front": !outsideThisApp,
             "protected_actions_allowed": autoApproveAll,
             "approval_mode": autoApproveAll ? "Auto-approve all" : autonomy.rawValue])
    }

    private func calculatorDisplay(_ look: Look) async -> String? {
        guard onDevice, !look.calculatorKeys.isEmpty else { return nil }
        let value = await MuseScreenReader.calculatorDisplay(in: look.frame.image, seen: look.seen, keys: look.calculatorKeys)
        guard !Task.isCancelled, geometry(of: look.frame) != nil else { return nil }
        return value
    }

    private func screen(image: Bool, upload shouldUpload: Bool) async throws -> MuseReply {
        let look = try await look(forReply: true)
        told = look.grid
        var payload: [String: Any] = ["width": Int(look.coordinates.width), "height": Int(look.coordinates.height),
                                      "texts": look.coordinates.json(apple ? look.planningTexts : look.texts)]
        if let value = await calculatorDisplay(look) { payload["calculator_display"] = value }
        if image || shouldUpload, let jpeg = await MuseScreenReader.jpeg(of: look.frame.image,
                                                                              size: CGSize(width: look.coordinates.width, height: look.coordinates.height)) {
            if image {
                payload["format"] = "jpeg-base64"
                payload["data_base64"] = jpeg.base64EncodedString()
            }
            try Task.checkCancellation()
            let start = ContinuousClock.now
            defer { if shouldUpload { times.add("sending a picture", since: start) } }
            if shouldUpload, await upload(jpeg, Self.imagePath) { payload["vm_image_path"] = Self.imagePath }
        }
        return .ok(payload)
    }

    /// The action is already done here, so an unreadable screen is reported and never turned into a failure
    /// that would make Muse do it again.
    private func result(since acted: Date, before: MuseGrid?) async throws -> [String: Any] {
        let start = ContinuousClock.now
        do {
            let deadline = min(start + .seconds(apple ? 2 : 0), lastInput) + .seconds(Self.replyTime)
            let window = MuseSettling.ReplyWindow(start: start, replyDeadline: deadline)
            var (settled, frame) = try await postActionFrame(since: acted, until: window.deadline, reply: window)
            // A moving reply is useful to a person, but is not a safe starting
            // point for another tap. Wait for a newer quiet frame once, without
            // replaying input. Preserve time for OCR inside the action budget.
            if apple && !settled && lastInput > .now + .seconds(5) {
                times.add("waiting for settled evidence", 0)
                let retryEnd = min(lastInput, ContinuousClock.now + .seconds(2))
                (settled, frame) = try await postActionFrame(since: frame.metadata.receivedAt,
                                                             until: retryEnd, reply: nil)
                if settled { times.add("recovered settled evidence", 0) }
            }
            let look = try await look(at: frame, before: deadline, forReply: true)
            if settled { times.add("verified screen", since: start) }
            else { times.add("unsettled screen", since: start) }
            told = look.grid
            var payload: [String: Any] = ["texts": look.coordinates.json(apple ? look.planningTexts : look.texts), "settled": settled]
            if settled, let value = await calculatorDisplay(look) { payload["calculator_display"] = value }
            if let before, let now = look.grid { payload["screen_changed"] = now.change(from: before) > MuseGrid.still }
            return payload
        } catch let error as MuseCommandError {
            times.add("screen unavailable after action", since: start)
            return ["texts": [Any](), "settled": false, "note": "The action was sent, but " + error.message]
        }
    }

    /// How long a look waits for what iOS says about the screen. Reading its picture takes about as long.
    private static let elementsPatience = Duration.milliseconds(1200)
    private var elementMisses = 0
    private var elementsOffUntil = ContinuousClock.now

    /// The first and all subsequent frames share a deadline, including when the stream stalls.
    private func settle(since acted: Date, within seconds: Double = 2.5) async throws -> Bool {
        try await postActionFrame(since: acted, until: .now + .seconds(seconds), reply: nil).0
    }

    private func postActionFrame(since acted: Date, until deadline: ContinuousClock.Instant,
                                 reply: MuseSettling.ReplyWindow?) async throws -> (Bool, RemoteDisplayFrame) {
        fenceInput?()
        let start = ContinuousClock.now
        defer { times.add("settling", since: start) }
        var check = MuseSettling(after: acted)
        while true {
            try Task.checkCancellation()
            if isPaused { throw MuseCommandError(Self.paused) }
            let now = ContinuousClock.now
            guard sharing(), model.session?.id == device.id else { break }
            if reply != nil && now >= deadline { break }
            if let frame = model.latestFrame, geometry(of: frame) != nil {
                let received = frame.metadata.receivedAt
                if now >= deadline {
                    if check.eligible && check.stamp == received { return (false, frame) }
                    break
                }
                let first = !check.eligible
                let stable = check.observe(received, previous: model.previousFrameTime, at: now, grid: MuseGrid(frame.image))
                if first && check.eligible { times.add("waiting for a picture", since: start) }
                let observed = ContinuousClock.now
                guard observed < deadline else { break }
                if reply?.canReadUnsettled(at: observed, frame: received, check: check) == true {
                    return (false, frame)
                }
                if stable { return (true, frame) }
            }
            guard now < deadline else { break }
            try await Task.sleep(until: min(deadline, now + .milliseconds(40)), clock: .continuous)
        }
        throw MuseCommandError.frameTimeout
    }

    // MARK: - Acting

    /// The phone connection turns touch off for a moment when another app comes to the front or a picture fails, and
    /// on again with the next good picture. That is no reason to fail. True when it had to wait.
    private func waitUntilReady() async throws -> Bool {
        guard !connected else { return false }
        let start = ContinuousClock.now
        defer { times.add("waiting for touch", since: start) }
        let deadline = min(lastInput, start + .seconds(6))
        let ready = try await MuseTouchReadiness.wait(until: deadline) {
            guard !isPaused, model.session?.id == device.id else { return .stopped }
            return connected ? .ready : .waiting
        }
        try Task.checkCancellation()
        if isPaused { throw MuseCommandError(Self.paused) }
        guard ready, connected, ContinuousClock.now < deadline else {
            throw MuseCommandError("the phone is not ready. Check device.health")
        }
        return true
    }

    /// Another app may have come to the front meanwhile. A place, a key or typed text belongs to the page Muse saw.
    /// Home and opening an app work from anywhere.
    private func requireNothingNew(for command: MuseCommand) async throws {
        /// Where a finger lands, and whether keys go to whatever has the focus.
        var finger: Double?
        var usesFocus = false
        switch command {
        case .home, .open, .health, .screen, .run: return
        // A text is looked up again, so it may have moved.
        case .tap(.label, _, _), .type(_, .label, _, _), .back: break
        case .tap(.point(let x, let y), _, _), .type(_, .point(let x, let y), _, _), .swipe(.points(let x, let y, _, _)):
            finger = try await coordinates().normalized(x: x, y: y).y
        case .swipe(.direction(let direction)): finger = direction.path.from.y
        case .type(_, nil, _, _), .key: usesFocus = true
        }
        guard let page, let now = try await grid(),
              now.change(from: page) < (usesFocus ? MuseGrid.still : MuseGrid.replaced),
              finger.map({ now.change(from: page, around: $0) < MuseGrid.sameRow }) ?? true else {
            throw MuseCommandError("the screen changed while touch was off, so nothing was done. Read the screen first")
        }
    }

    private func requireTime() throws {
        guard ContinuousClock.now < lastInput else {
            throw MuseCommandError("this took too long, so it was stopped. Read the screen")
        }
    }

    /// Returns when the last touch or key was sent.
    private func act(_ command: MuseCommand) async throws -> Date {
        if try await waitUntilReady() { try await requireNothingNew(for: command) }
        switch command {
        case .home:
            try await approveNavigation("Go to the Home Screen")
            try requireTime()
            expectsKeypad = false
            inputSent = true
            try await device.command(.buttonTap(.home))
        case .open(let name): try await open([name])
        case .back: try await goBack()
        case .tap(let target, let double, let hold): try await tap(target, double: double, hold: hold)
        case .type(let text, let target, let clear, let enter):
            try await type(text, into: target, clear: clear)
            if enter {
                guard try await settle(since: Date(), within: 4) else {
                    throw MuseCommandError("typing finished but the screen was still moving, so Return was not pressed")
                }
                try await press(.enter)
            }
        case .key(let key): try await press(key)
        case .swipe(.direction(let direction)): try await swipe(direction.path.from, direction.path.to)
        case .swipe(.points(let fromX, let fromY, let toX, let toY)):
            let coordinates = try await coordinates()
            try await swipe(try coordinates.normalized(x: fromX, y: fromY), try coordinates.normalized(x: toX, y: toY))
        case .health, .screen, .run: throw MuseCommandError("not an action")
        }
        return Date()
    }

    private func coordinates() async throws -> MuseCoordinates {
        let image = try await frame().0.image
        guard let value = MuseCoordinates(pixelWidth: image.width, pixelHeight: image.height,
                                          scale: Double(UITraitCollection.current.displayScale)) else {
            throw MuseCommandError("the phone's screen could not be read")
        }
        return value
    }

    private func requiresApproval(_ effect: ActionAutonomy.Effect) -> Bool {
        if autoApproveAll {
            times.add("action auto approved", 0)
            if case .protected = effect { times.add("protected action auto approved", 0) }
        }
        return autonomy.asks(effect, autoApproveAll: autoApproveAll)
    }

    private func approveNavigation(_ description: String) async throws {
        if requiresApproval(.navigation) {
            guard let approve else { throw MuseCommandError(MuseSafety.howToAllow) }
            try await approve(description, false, min(lastInput, .now + .seconds(30)))
        } else if !autoApproveAll {
            return
        }
        try Task.checkCancellation()
        guard connected else { throw MuseCommandError("phone control disconnected") }
    }

    /// The decision is scoped to this call. Only the newly captured, checked frame can be used after approval.
    private func review(_ description: String, effect: ActionAutonomy.Effect, at point: CGPoint? = nil,
                        in original: Look) async throws -> Look {
        try requireSamePage(as: original, at: point)
        guard requiresApproval(effect) else { return original }
        guard let approve, let grid = original.grid else { throw MuseCommandError(MuseSafety.howToAllow) }
        let snapshot = ActionSnapshot(grid: grid, point: point, texts: original.texts)
        let deadline = min(lastInput, ContinuousClock.now + .seconds(30))
        if case .protected = effect { times.add("protected approval requested", 0) }
        try await approve(description, true, deadline)
        // Switching out of Inky takes a moment. Never act on the app switcher or the approval screen.
        while !outsideThisApp && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(100))
        }
        try await Task.sleep(for: .milliseconds(650))
        let frame = try await frame(after: Date(), before: deadline).0
        let fresh = try await look(at: frame, before: deadline, forReply: false)
        guard outsideThisApp, original.geometry == fresh.geometry, let current = fresh.grid,
              snapshot.matches(ActionSnapshot(grid: current, point: point, texts: fresh.texts)) else {
            throw MuseCommandError("the approved screen or target changed. Nothing was sent. Read the screen again")
        }
        try requireSamePage(as: fresh, at: point)
        return fresh
    }

    private func requireOutside() throws {
        guard outsideThisApp else {
            throw MuseCommandError("Inky itself is on the screen and cannot be touched. Use phone.home or phone.open first")
        }
    }

    private func mayTouch(_ geometry: GlideScreenGeometry) -> Bool {
        connected && outsideThisApp && self.geometry(of: model.latestFrame) == geometry
    }

    private func check(_ geometry: GlideScreenGeometry) throws {
        try Task.checkCancellation()
        try requireTime()
        guard mayTouch(geometry) else { throw PhoneInputDelivery.Failure.contextChanged }
    }

    /// The safety check read an earlier picture. A new page under the finger makes that check worthless.
    private func requireSamePage(as look: Look, at point: CGPoint? = nil) throws {
        try check(look.geometry)
        guard let now = model.latestFrame.flatMap({ MuseGrid($0.image) }), let then = look.grid,
              now.change(from: then) < MuseGrid.replaced,
              point.map({ now.change(from: then, around: $0.y) < MuseGrid.sameRow }) ?? true
        else { throw PhoneInputDelivery.Failure.contextChanged }
    }

    /// `found` is the reading that has just found the text, so that it isn't read twice.
    private func tap(_ target: MuseTarget, double: Bool, hold: Double?, found: Look? = nil) async throws {
        // Nothing is touched when the page moves under the check, so a text can be looked up again.
        // A point belongs to the page Muse saw and is never tried on another one.
        guard case .label = target else { return try await tapOnce(target, double: double, hold: hold) }
        for attempt in 0..<2 {
            do { return try await tapOnce(target, double: double, hold: hold, found: attempt == 0 ? found : nil) }
            catch PhoneInputDelivery.Failure.contextChanged where !inputSent && outsideThisApp {
                // A lost HID route can recover immediately. For page motion alone,
                // retain the settling delay. The next attempt always reads a new label.
                if try await !waitUntilReady() { try await Task.sleep(for: .milliseconds(300)) }
            }
        }
        try await tapOnce(target, double: double, hold: hold)
    }

    private func tapOnce(_ target: MuseTarget, double: Bool, hold: Double?, found: Look? = nil) async throws {
        try requireOutside()
        let look = if let found { found } else { try await look() }
        let point: CGPoint
        var labelRisk = false
        switch target {
        case .point(let x, let y):
            point = try look.coordinates.normalized(x: x, y: y)
            guard let page, let current = look.grid,
                  current.change(from: page) < MuseGrid.replaced,
                  current.change(from: page, around: point.y) < MuseGrid.sameRow else {
                throw MuseCommandError("the target may have moved. Read the screen before tapping coordinates")
            }
        case .label(let label, let index):
            labelRisk = safety.refusal(tapOn: label) != nil
            let found = exactLabels ? look.exactButtons(label) : look.tapMatches(label)
            #if DEBUG
            if InkyTrial.current == .navigation {
                let page = look.texts.map { InkyRoutine.key($0.text) }
                guard page.contains("settings"), page.contains("general"), found.count == 1,
                      !page.contains("about") else {
                    throw MuseCommandError("Settings root could not be verified.")
                }
            }
            if AppleAssistant.calculatorCheck {
                guard AppleWork.visibleCalculatorKeypad(look.planningTexts.map(\.text)),
                      found.count == 1, look.calculatorKeys.contains(found[0]) else {
                    throw MuseCommandError("Calculator keypad could not be verified.")
                }
                if ProcessInfo.processInfo.arguments.contains("--inky-ordered-trial"),
                   times.steps["step tap"] == nil, await calculatorDisplay(look) != "0" {
                    times.add("trial baseline unavailable", 0)
                    throw MuseCommandError("The test requires a verified zero display.")
                }
            }
            #endif
            if exactLabels && found.count != 1 {
                throw MuseCommandError("the saved button is missing or ambiguous")
            }
            guard found.indices.contains(index) else {
                throw MuseCommandError(found.isEmpty ? "that text is not on the screen" : "only \(found.count) texts match")
            }
            point = found[index].center
            guard MuseCoordinates.touchableRows.contains(point.y) else {
                throw MuseCommandError("the status bar and home bar cannot be touched")
            }
        }
        var label = (look.seen + look.named).first { $0.box.insetBy(dx: -0.02, dy: -0.01).contains(point) }?.text
        let sensitive = labelRisk || safety.refusal(tapAt: point, in: look.seen) != nil
            || safety.refusal(tapAt: point, onNamed: look.named) != nil
            || (hasTyped && safety.refusal(unlabeledTapAt: point, in: look.seen) != nil)
        if label == nil,
           autonomy.canUseVerifiedCalculatorKey(sensitive: sensitive, hasTyped: hasTyped, double: double, holding: hold != nil) {
            let keys = look.calculatorKeys.filter { $0.box.insetBy(dx: -0.02, dy: -0.01).contains(point) }
            if keys.count == 1, let key = keys.first {
                label = key.text
                times.add("verified calculator key", 0)
            }
        }
        let verb = hold != nil ? "Press and hold" : double ? "Double-tap" : "Tap"
        let position = "\(Int(point.x * 100))% across, \(Int(point.y * 100))% down"
        let detail = label.map { "“\($0)” at " } ?? "an unlabeled spot at "
        let requested: String? = if case .label(let text, _) = target { text } else { nil }
        let checked: Look
        if !autoApproveAll, autonomy != .guided, sensitive, allowsTransactions(),
           TransactionPermission.permitsTap(at: point, seen: look.seen, named: look.named,
                                            requested: requested, double: double, holding: hold != nil) {
            try requireSamePage(as: look, at: point)
            times.add("transaction auto approved", 0)
            checked = look
        } else {
            checked = try await review("\(verb) \(detail)\(position)", effect: sensitive || label == nil ? .protected : .navigation,
                                       at: point, in: look)
        }
        if exactLabels, case .label(let name, _) = target {
            let matches = checked.exactButtons(name)
            guard matches.count == 1, matches[0].box.contains(point) else {
                throw MuseCommandError("the saved button changed before tapping")
            }
        }
        if case .point = target, let grid = checked.grid,
           !taps.record(point: point, coordinates: checked.coordinates, grid: grid) {
            throw MuseCommandError("two nearby taps left this screen unchanged. Stop tapping here and check the result")
        }
        if let hold {
            try await holdFinger(at: point, for: hold, checked.geometry)
            return
        }
        for tap in 0..<(double ? 2 : 1) {
            if tap > 0 {
                try await Task.sleep(for: .milliseconds(90))
                try requireSamePage(as: checked, at: point)
            }
            try await deliver(.tap(x: point.x, y: point.y), checked.geometry)
        }
    }

    private func holdFinger(at point: CGPoint, for seconds: Double, _ geometry: GlideScreenGeometry) async throws {
        inputSent = true
        do {
            try await device.command(geometry.command(for: .touch(x: point.x, y: point.y, phase: .began)))
            try await Task.sleep(for: .seconds(seconds))
            try check(geometry)
            try await device.command(geometry.command(for: .touch(x: point.x, y: point.y, phase: .ended)))
        } catch {
            // Apart from this task: a cancelled one must still lift the finger.
            await Task { [device] in _ = try? await device.command(.releaseAllInput) }.value
            throw error
        }
    }

    /// Starts at the edge on a height where no protected button lies under the finger.
    private func goBack() async throws {
        try requireOutside()
        let look = try await look()
        guard let y = [0.5, 0.38, 0.62, 0.27, 0.73].first(where: {
            safety.refusal(tapAt: CGPoint(x: 0.004, y: $0), in: look.seen) == nil
        }) else { throw MuseCommandError("protected buttons cover the edge. Tap the page's own back button") }
        let checked = try await review("Go back", effect: .navigation, at: CGPoint(x: 0.004, y: y), in: look)
        try await deliver(.swipe(fromX: 0.004, fromY: y, toX: 0.7, toY: y, duration: 0.3), checked.geometry)
    }

    private func swipe(_ start: CGPoint, _ end: CGPoint) async throws {
        try requireOutside()
        let look = try await look()
        let near = abs(end.y - start.y) < MuseSafety.leavesButton
        let sensitive = safety.refusal(swipeFrom: start, to: end, in: look.seen) != nil
            || (near && safety.refusal(tapAt: start, onNamed: look.named) != nil)
            || (near && hasTyped && safety.refusal(unlabeledTapAt: start, in: look.seen) != nil)
        let description = "Swipe from (\(Int(start.x * 100))%, \(Int(start.y * 100))%) to (\(Int(end.x * 100))%, \(Int(end.y * 100))%)"
        let checked = try await review(description, effect: sensitive ? .protected : .navigation, at: start, in: look)
        try await deliver(.swipe(fromX: start.x, fromY: start.y, toX: end.x, toY: end.y, duration: 0.3), checked.geometry)
    }

    /// A retry needs a newly arrived picture so OCR has the full freshness window.
    private func retryTypingRead() async throws -> Look {
        let start = ContinuousClock.now
        let deadline = min(lastInput, start + .seconds(8))
        defer { times.add("typing screen retry", since: start) }
        for attempt in 0..<2 {
            try Task.checkCancellation()
            try requireTime()
            let reading = ContinuousClock.now
            do {
                let next = try await frame(after: Date(), before: deadline).0
                let fresh = try await look(at: next, before: deadline, forReply: false)
                guard let page, let seen = fresh.grid, let current = model.latestFrame.flatMap({ MuseGrid($0.image) }),
                      seen.change(from: page) < MuseGrid.still, current.change(from: page) < MuseGrid.still else {
                    times.add("typing retry grid mismatch", since: reading)
                    throw PhoneInputDelivery.Failure.contextChanged
                }
                return fresh
            } catch let error as MuseCommandError where error == .frameExpired {
                times.add("typing retry OCR expired", since: reading)
                guard attempt == 0, ContinuousClock.now < deadline else { throw error }
            } catch let error as MuseCommandError where error == .frameTimeout {
                times.add("typing retry frame timeout", since: reading)
                throw error
            }
        }
        throw MuseCommandError.frameExpired
    }

    private func type(_ text: String, into target: MuseTarget?, clear: Bool) async throws {
        try requireOutside()
        if let target {
            try await tap(target, double: false, hold: nil)
            // A password prompt may still be on its way, so this one is given its time.
            guard try await settle(since: Date(), within: 4) else {
                throw MuseCommandError("the screen was still moving after the tap, so no text was entered")
            }
        }
        let look: Look
        do {
            look = try await self.look()
        } catch let error as MuseCommandError where error == .frameExpired && apple && !inputSent {
            look = try await retryTypingRead()
        }
        // The text of the picture only: an icon that iOS names "Pin" is no password prompt.
        let secret = safety.refusalForTyping(in: look.seen) != nil
        let verb = clear ? "Replace the field with" : "Type"
        let detail = secret ? "\(text.count) characters in a potentially sensitive field" : "“\(text)”"
        let checked = try await review("\(verb) \(detail)", effect: secret || clear ? .protected : .edit, in: look)
        guard secret || safety.refusalForTyping(in: checked.seen) == nil else {
            throw MuseCommandError("the field now asks for a secret. Nothing was typed")
        }
        if clear {
            try await send(.character("a"), [.command], checked.geometry)
            try await send(.delete, [], checked.geometry)
        }
        hasTyped = true
        guard LiveText.needsPaste(text) else {
            try await deliver(.typeText(text), checked.geometry)
            return
        }
        try await PairedLauncher.withStagedText(text) {
            try await send(.character("v"), [.command], checked.geometry)
        }
    }

    private func press(_ key: MuseKey) async throws {
        try requireOutside()
        let effect: ActionAutonomy.Effect = switch key {
        case .enter, .backspace, .undo: .protected
        case .space: .edit
        default: .navigation
        }
        let name = key == .enter ? "Press Return, which may send or submit" : "Press " + key.rawValue
        let checked = try await review(name, effect: effect, in: try await look())
        let input: (DeviceKey, KeyModifiers) = switch key {
        case .enter: (.return, [])
        case .backspace: (.delete, [])
        case .escape: (.escape, [])
        case .tab: (.tab, [])
        case .space: (.space, [])
        case .up: (.upArrow, [])
        case .down: (.downArrow, [])
        case .left: (.leftArrow, [])
        case .right: (.rightArrow, [])
        case .selectAll: (.character("a"), [.command])
        case .undo: (.character("z"), [.command])
        }
        try await send(input.0, input.1, checked.geometry)
    }

    private func send(_ key: DeviceKey, _ modifiers: KeyModifiers, _ geometry: GlideScreenGeometry) async throws {
        try check(geometry)
        inputSent = true
        try await KeyRelease.send { try await device.command(.keyTap(key, modifiers: modifiers)) }
    }

    private func deliver(_ action: PhoneAction, _ geometry: GlideScreenGeometry) async throws {
        var typed = 0
        var complete = false
        do {
            try await PhoneInputDelivery.deliver(action, settleVertical: true, acknowledgesKeyRelease: true,
                                                 contextIsValid: { self.mayTouch(geometry) }, send: { event in
                let command = try geometry.command(for: event)
                if command != .releaseAllInput { self.inputSent = true }
                if case .character = event {
                    try await KeyRelease.send { try await self.device.command(command) }
                    typed += 1
                } else {
                    try await self.device.command(command)
                }
                complete = switch (event, action) {
                case (.tap, _), (.touch(_, _, .ended), _): true
                case (.character, .typeText(let text)): typed == text.count
                default: complete
                }
            })
        } catch PhoneInputDelivery.Failure.contextChanged where complete {
            // The last check comes after the input. A tap that opens another page or turns the screen did its job.
        }
    }

    private func open(_ names: [String]) async throws {
        for name in names {
            try await approveNavigation("Open “\(name)”")
            _ = try await waitUntilReady()
            try Task.checkCancellation()
            try requireTime()
            let start = ContinuousClock.now
            defer { times.add("opening an app", since: start) }
            // Foreground changes suspend touch while the launch reply is in flight.
            let (opened, path) = try await launcher.openApp(.installedApp(name.lowercased())) {
                !Task.isCancelled && !self.isPaused && self.sharing() && self.model.session?.id == self.device.id
            }
            if path == .appNotMatched { continue }
            if opened || (path.needsVerification && launcher.submitted) {
                let calculator = name.lowercased() == "calculator"
                expectsKeypad = onDevice && calculator
                inputSent = true
                _ = try await waitUntilReady()
                try Task.checkCancellation()
                if opened { return }
                let settings = apple && name.lowercased() == "settings"
                if (calculator || settings) && (path == .launchExpired || path == .launchTimeout) {
                    let deadline = min(lastInput, ContinuousClock.now + .seconds(3))
                    var after = Date()
                    while connected, ContinuousClock.now < deadline {
                        let picture = try await frame(after: after, before: deadline).0
                        after = picture.metadata.receivedAt
                        let labels = try await texts(of: picture, compact: false)
                        try Task.checkCancellation()
                        if connected, outsideThisApp, geometry(of: picture) != nil, ContinuousClock.now < deadline,
                           calculator ? AppleWork.visibleCalculatorKeypad(labels.map(\.text)) : WandEvidence.confirmsSettings(labels.map(\.text)) {
                            if calculator { times.add("launch verified by keypad", since: start) }
                            else { times.add("launch verified by page", since: start) }
                            return
                        }
                    }
                }
            }
            throw MuseCommandError(path.needsVerification
                ? "it is not certain that the app opened. Read the screen"
                : "apps cannot be opened by name right now. Use the Home Screen")
        }
        throw MuseCommandError("no installed app has that name")
    }

    // MARK: - Plans

    /// Fixed names only. Never include app names, labels or typed content.
    private static func stage(_ step: MusePlan.Step) -> (success: StaticString, failed: StaticString, unsettled: StaticString) {
        switch step {
        case .home: ("step home", "step failed home", "settling failed after home")
        case .open: ("step open", "step failed open", "settling failed after open")
        case .tap: ("step tap", "step failed tap", "settling failed after tap")
        case .see: ("step see", "step failed see", "settling failed after see")
        case .back: ("step back", "step failed back", "settling failed after back")
        case .scroll: ("step scroll", "step failed scroll", "settling failed after scroll")
        case .wait: ("step wait", "step failed wait", "settling failed after wait")
        case .type: ("step type", "step failed type", "settling failed after type")
        case .enter: ("step enter", "step failed enter", "settling failed after enter")
        }
    }

    // handle serializes all commands except the read-only health probe.
    private var exactLabels = false

    private func run(_ plan: MusePlan, within seconds: Double) async throws -> MuseReply {
        exactLabels = plan.exactLabels
        defer { exactLabels = false }
        // Each concrete step asks separately after resolving its actual target.
        let before = try await grid()
        let deadline = ContinuousClock.now.advanced(by: .seconds(max(10, seconds - 25)))
        var acted = Date()
        var proven = false
        for (index, step) in plan.steps.enumerated() {
            inputSent = false
            let stepStart = ContinuousClock.now
            let name = Self.stage(step)
            do {
                guard ContinuousClock.now < deadline else { throw MuseCommandError("the plan took too long") }
                proven = false
                let performed = try await perform(step, before: deadline)
                times.add(name.success, since: stepStart)
                if let done = performed {
                    acted = done
                    // Until a fresh post-action frame is available, no later step may send input.
                    page = nil
                    // The final reply already settles and reads the last action.
                    if index == plan.steps.count - 1 { continue }
                    let settling = ContinuousClock.now
                    do {
                        let limit = min(deadline, settling + .seconds(apple ? 8.0 : 2.5))
                        let (stable, frame) = try await postActionFrame(since: done, until: limit, reply: nil)
                        guard stable, geometry(of: frame) != nil else {
                            throw MuseCommandError("the screen was still moving, so the plan stopped before the next step")
                        }
                        page = MuseGrid(frame.image)
                    } catch let error as MuseCommandError {
                        times.add(name.unsettled, since: settling)
                        return .fail(Self.partly + error.message,
                                     ["outcome": "blocked", "steps_done": index + 1, "input_sent": true, "settled": false])
                    }
                } else if case .see = step { proven = true }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                times.add(name.failed, since: stepStart)
                let message = (inputSent ? Self.partly : "") + Self.explain(error)
                let sent = inputSent
                if message.contains(MuseSafety.howToAllow) {
                    return .fail(message, ["outcome": "blocked", "steps_done": index, "input_sent": sentAnything])
                }
                let payload = try await result(since: sent ? Date() : acted, before: before)
                return .fail("step \(index + 1): " + message,
                             payload.merging(["outcome": "blocked", "steps_done": index, "input_sent": sent]) { _, new in new })
            }
        }
        let payload = try await result(since: acted, before: before)
        if exactLabels, case .see(let labels) = plan.steps.last {
            let texts = (payload["texts"] as? [[String: Any]] ?? []).compactMap { item in
                (item["text"] as? String).map { MuseText($0, .zero) }
            }
            proven = labels.contains { !InkyRoutine.exact($0, in: texts).isEmpty }
        }
        return .ok(payload.merging(["outcome": proven ? "verified" : "not_verified", "steps_done": plan.steps.count]) { _, new in new })
    }

    /// Nil when the step touched nothing.
    private func perform(_ step: MusePlan.Step, before deadline: ContinuousClock.Instant) async throws -> Date? {
        switch step {
        case .home: return try await act(.home)
        case .open(let names):
            _ = try await waitUntilReady()
            try await open(names)
            return Date()
        case .tap(let labels):
            let (label, look) = try await waitFor(labels, before: deadline, forTap: true)
            // After a wait the reading is old, so the text is looked up again.
            let waited = try await waitUntilReady()
            try await tap(.label(label, index: 0), double: false, hold: nil, found: waited ? nil : look)
            return Date()
        case .see(let labels):
            page = try await waitFor(labels, before: deadline).1.grid
            return nil
        case .back: return try await act(.back)
        case .scroll(let direction): return try await act(.swipe(.direction(direction == .down ? .down : .up)))
        case .wait(let seconds):
            try await Task.sleep(for: .seconds(seconds))
            page = try await grid()
            return nil
        case .type(let text): return try await act(.type(text, into: nil, clear: false, enter: false))
        case .enter: return try await act(.key(.enter))
        }
    }

    private func waitFor(_ labels: [String], before deadline: ContinuousClock.Instant, forTap: Bool = false) async throws -> (String, Look) {
        let end = min(deadline, ContinuousClock.now.advanced(by: .seconds(6)))
        repeat {
            do {
                let readEnd = ContinuousClock.now.advanced(by: .seconds(5))
                let look = try await look(before: apple ? min(end, readEnd) : readEnd)
                if let label = labels.first(where: {
                    if exactLabels {
                        if forTap { return look.exactButtons($0).count == 1 }
                        return !InkyRoutine.exact($0, in: look.texts).isEmpty
                    }
                    return forTap ? !look.tapMatches($0).isEmpty : !MuseText.matches($0, in: look.texts).isEmpty
                }) { return (label, look) }
            } catch let error as MuseCommandError where apple && (error == .frameExpired || error == .frameTimeout) {
                try Task.checkCancellation()
                guard ContinuousClock.now < end else { throw error }
                // No tap has been sent. Read the label again within the original window.
                continue
            }
            try await Task.sleep(until: min(end, .now + .milliseconds(150)), clock: .continuous)
        } while ContinuousClock.now < end
        throw MuseCommandError("“\(labels.joined(separator: " | "))” did not appear")
    }
}
