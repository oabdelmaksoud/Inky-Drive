import Observation

/// Wait for a change in the real readiness gates. Notifications never authorize input.
@MainActor public enum MuseTouchReadiness {
    public enum State { case ready, waiting, stopped }

    public static func wait(until deadline: ContinuousClock.Instant,
                            state: () -> State) async throws -> Bool {
        // Recheck non-observable conditions such as screen sharing as well.
        let (events, wake) = AsyncStream<Bool>.makeStream()
        let timer = Task {
            while !Task.isCancelled {
                do { try await Task.sleep(until: min(deadline, .now + .milliseconds(100)), clock: .continuous) }
                catch { return }
                wake.yield(false)
                if ContinuousClock.now >= deadline { return }
            }
        }
        defer { timer.cancel(); wake.finish() }
        wake.yield(true)
        for await observe in events {
            try Task.checkCancellation()
            guard ContinuousClock.now < deadline else { return false }
            let current = observe ? withObservationTracking(state, onChange: { wake.yield(true) }) : state()
            switch current {
            case .ready: return true
            case .stopped: return false
            case .waiting: continue
            }
        }
        try Task.checkCancellation()
        return false
    }
}
