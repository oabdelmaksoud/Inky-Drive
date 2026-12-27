import Observation
import Testing
@testable import MuseLink

@MainActor @Observable private final class TouchState {
    var ready = false
    var connected = true
    var state: MuseTouchReadiness.State { connected ? (ready ? .ready : .waiting) : .stopped }
}

@MainActor struct MuseTouchReadinessTests {
    @Test func rechecksAfterObservedChange() async throws {
        let source = TouchState()
        var observed: [MuseTouchReadiness.State] = []
        let ready = try await MuseTouchReadiness.wait(until: .now + .seconds(10)) {
            let state = source.state
            if observed.isEmpty {
                Task { @MainActor in source.ready = true }
            }
            observed.append(state)
            return state
        }
        #expect(observed.first == .waiting)
        #expect(observed.last == .ready)
        #expect(ready)
    }

    @Test func sessionLossWinsOverReadiness() async throws {
        let source = TouchState()
        var observed: [MuseTouchReadiness.State] = []
        let ready = try await MuseTouchReadiness.wait(until: .now + .seconds(10)) {
            let state = source.state
            if observed.isEmpty {
                Task { @MainActor in source.connected = false; source.ready = true }
            }
            observed.append(state)
            return state
        }
        #expect(observed.first == .waiting)
        #expect(observed.last == .stopped)
        #expect(source.ready)
        #expect(!ready)
    }

    @Test func neverAdmitsAfterDeadlineOrCancellation() async throws {
        let expired = try await MuseTouchReadiness.wait(until: .now) { .ready }
        #expect(!expired)
        let timeout = try await MuseTouchReadiness.wait(until: .now + .milliseconds(20)) { .waiting }
        #expect(!timeout)
        let wait = Task { try await MuseTouchReadiness.wait(until: .now + .seconds(10)) { .waiting } }
        await Task.yield()
        wait.cancel()
        await #expect(throws: CancellationError.self) { try await wait.value }
    }
}
