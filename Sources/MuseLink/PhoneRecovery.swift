import Foundation

/// One interruption of a live control session. The caller verifies the phone,
/// route and sharing permission on every observation, including the last one.
public struct PhoneRecovery {
    public enum Phase { case waiting, discovering, transientFailure, available, connecting, ready }
    public enum Action: Equatable { case wait, refreshDiscovery, connect, discardStalledConnection, resume, stop }

    private let deadline: ContinuousClock.Instant
    private var nextAttempt: ContinuousClock.Instant
    private var attempts = 0
    private var refreshes = 0
    private var refreshAfter: ContinuousClock.Instant
    private var retryAfter: ContinuousClock.Instant?
    private var attemptDeadline: ContinuousClock.Instant?
    private var needsFreshBrowser: Bool
    private var finished = false

    public init(now: ContinuousClock.Instant = .now, decoderFailed: Bool = false) {
        needsFreshBrowser = decoderFailed
        refreshAfter = now + .seconds(3)
        deadline = now + .seconds(20)
        nextAttempt = now
    }

    public mutating func next(allowed: Bool, phase: Phase, now: ContinuousClock.Instant = .now) -> Action {
        guard !finished, allowed, now < deadline else {
            finished = true
            return .stop
        }
        if phase != .transientFailure { retryAfter = nil }
        switch phase {
        case .waiting:
            return .wait
        case .connecting:
            // A replacement may appear connected without ever producing input or a frame.
            // Reserve time for a fresh browser and one more attempt within the original budget.
            guard let attemptDeadline, now >= attemptDeadline else { return .wait }
            guard attempts < 2, now + .seconds(2) < deadline else {
                finished = true
                return .stop
            }
            self.attemptDeadline = nil
            needsFreshBrowser = true
            refreshAfter = now
            return .discardStalledConnection
        case .discovering, .transientFailure:
            guard refreshes < 3 else { return .wait }
            if phase == .transientFailure {
                // A new verification can supersede the failure during this settling interval.
                guard let retryAfter else {
                    self.retryAfter = now + .milliseconds(800)
                    return .wait
                }
                guard now >= retryAfter else { return .wait }
            } else if now < refreshAfter { return .wait }
            refreshes += 1
            needsFreshBrowser = false
            retryAfter = nil
            refreshAfter = now + .seconds(5)
            return .refreshDiscovery
        case .available:
            guard attempts < 2 else {
                finished = true
                return .stop
            }
            if needsFreshBrowser {
                guard refreshes < 3 else { finished = true; return .stop }
                needsFreshBrowser = false
                refreshes += 1
                refreshAfter = now + .seconds(5)
                return .refreshDiscovery
            }
            guard now >= nextAttempt else { return .wait }
            attempts += 1
            attemptDeadline = now + .seconds(8)
            nextAttempt = now + .seconds(1)
            return .connect
        case .ready:
            finished = true
            return attemptDeadline != nil ? .resume : .stop
        }
    }
}
