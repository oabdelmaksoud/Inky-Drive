import Foundation

/// Tracks a single action. The first frame may be in flight, so it is only a
/// comparison sample until a second frame arrives or the transport delay passes.
public struct MuseSettling {
    private let cutoff: Date
    private var last: MuseGrid?
    private var quietSince: ContinuousClock.Instant?
    public private(set) var stamp = Date.distantPast
    public private(set) var eligible = false

    public init(after action: Date) {
        cutoff = action.addingTimeInterval(0.1)
    }

    public mutating func observe(_ received: Date, previous: Date, at now: ContinuousClock.Instant,
                                 grid: @autoclosure () -> MuseGrid?) -> Bool {
        guard received > cutoff, received >= stamp else { return false }
        if received == stamp {
            guard eligible, let quietSince else { return false }
            return now - quietSince >= .milliseconds(500)
        }
        let next = grid()
        defer { stamp = received; last = next; quietSince = now }
        eligible = (previous > cutoff && previous < received) || received > cutoff.addingTimeInterval(0.4)
        guard eligible, previous == stamp, let last, let next else { return false }
        return next.change(from: last) <= MuseGrid.still
    }
}

extension MuseSettling {
    /// Only a read-only reply may use the first eligible frame after the normal settling window.
    public struct ReplyWindow {
        public let deadline: ContinuousClock.Instant
        private let normalEnd: ContinuousClock.Instant

        public init(start: ContinuousClock.Instant, replyDeadline: ContinuousClock.Instant) {
            normalEnd = start + .milliseconds(2500)
            deadline = min(normalEnd + .seconds(1), replyDeadline - .milliseconds(1500))
        }

        public func canReadUnsettled(at now: ContinuousClock.Instant, frame: Date?, check: MuseSettling) -> Bool {
            now >= normalEnd && now < deadline && check.eligible && check.stamp == frame
        }
    }
}
