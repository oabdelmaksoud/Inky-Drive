import Foundation

/// Only a request, command, answer or explicit resume renews sharing. Screenshots,
/// health checks and background sound must not keep an abandoned session alive.
public struct SharingTimeout {
    private var deadline: ContinuousClock.Instant

    public init(now: ContinuousClock.Instant = .now) {
        deadline = now + .seconds(120)
    }

    public mutating func activity(now: ContinuousClock.Instant = .now) {
        deadline = now + .seconds(120)
    }

    /// Allow a sentence already underway to finish, even if the room stays noisy.
    public func expired(speaking: Bool, now: ContinuousClock.Instant = .now) -> Bool {
        now >= deadline + .seconds(speaking ? 30 : 0)
    }
}
