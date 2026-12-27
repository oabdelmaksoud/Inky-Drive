import Foundation
import Observation

/// Coordinates the foreground shortcut with whichever assistant is showing the offline guide.
@MainActor @Observable public final class OfflineLaunch {
    public static let shared = OfflineLaunch()
    public private(set) var pending: ContinuousClock.Instant?
    private var active: ContinuousClock.Instant?
    private var onTimeout: (() -> Void)?

    public static let automaticKey = "skymuse.automaticCellularShortcut"
    private var awaitingReturnUntil: ContinuousClock.Instant?
    private var returnTimer: Task<Void, Never>?
    private var cancelledReturn = false

    public var awaitingReturn: Bool { awaitingReturnUntil != nil }

    /// The intent has no request identifier. After a cancelled launch, only a fresh Start
    /// can distinguish a new user request from the previous shortcut returning late.
    public func userStarted() {
        guard !awaitingReturn, active == nil else { return }
        cancelledReturn = false
    }

    public func beginAutomaticRun(defaults: UserDefaults = .standard, timeout: Duration = .seconds(24),
                                  onTimeout: @escaping () -> Void) -> ContinuousClock.Instant? {
        guard defaults.bool(forKey: Self.automaticKey), active == nil, !awaitingReturn, !cancelledReturn else { return nil }
        let deadline = ContinuousClock.now + timeout
        awaitingReturnUntil = deadline
        self.onTimeout = onTimeout
        returnTimer = Task { [weak self] in
            do { try await Task.sleep(until: deadline, clock: .continuous) } catch { return }
            self?.expireAutomaticRun(deadline)
        }
        return deadline
    }

    private func expireAutomaticRun(_ deadline: ContinuousClock.Instant) {
        guard awaitingReturnUntil == deadline else { return }
        let cancel = onTimeout
        cancelAutomaticRun()
        cancel?()
    }

    public func cancelAutomaticRun(matching deadline: ContinuousClock.Instant? = nil) {
        guard awaitingReturn, deadline == nil || awaitingReturnUntil == deadline else { return }
        cancelledReturn = true
        clearReturnTimer()
        onTimeout = nil
    }

    private func clearReturnTimer() {
        returnTimer?.cancel()
        returnTimer = nil
        awaitingReturnUntil = nil
    }

    /// A late or cancelled shortcut must not leave an automatic connection armed.
    public func waitForConnection(timeout: Duration = .seconds(24)) async -> Bool {
        if let deadline = awaitingReturnUntil {
            // A suspended app can receive the intent before its timer is scheduled again.
            if .now >= deadline { expireAutomaticRun(deadline); return false }
            clearReturnTimer()
        }
        guard !cancelledReturn else { return false }
        let request = active ?? .now
        if active == nil {
            active = request
            pending = request
        }
        let deadline = request + timeout
        while active == request, ContinuousClock.now < deadline {
            do { try await Task.sleep(until: min(deadline, .now + .milliseconds(200)), clock: .continuous) }
            catch { break }
        }
        guard active == request else { return true }
        let cancel = onTimeout
        cancelledReturn = true
        finish()
        cancel?()
        return false
    }

    public func consume(onTimeout: @escaping () -> Void) -> Bool {
        guard let pending else { return false }
        self.pending = nil
        guard pending.duration(to: .now) <= .seconds(20) else { return false }
        self.onTimeout = onTimeout
        return true
    }

    /// Connected, or the guide has already stopped. Let the shortcut bring cellular data back.
    public func finish() {
        cancelAutomaticRun()
        pending = nil
        active = nil
        onTimeout = nil
    }
}
