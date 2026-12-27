import Foundation
import Testing
@testable import MuseLink

struct OfflineAutoStartTests {
    private func looks(_ step: OfflineAutoStart.Step, _ networks: [OfflineAutoStart.Network]) -> [Bool] {
        var start = OfflineAutoStart(step)
        return networks.map { start.sees($0) }
    }

    @Test func connectsOnceThePhoneIsReallyOffline() {
        #expect(looks(.connect, [.cellular, .cellular, .offline, .offline]) == [false, false, false, true])
    }

    @Test func startsOnceThePhoneIsBackOnline() {
        #expect(looks(.start, [.offline, .offline, .cellular, .cellular]) == [false, false, false, true])
        #expect(looks(.start, [.wifi, .wifi]) == [false, true])
    }

    @Test func aNetworkThatOnlyPassesThroughDoesNotCount() {
        #expect(looks(.connect, [.offline, .cellular, .offline, .unknown, .offline]).allSatisfy { !$0 })
        #expect(looks(.start, [.cellular, .wifi, .cellular]).allSatisfy { !$0 })
    }

    @Test func anUnknownNetworkNeverGoesOn() {
        #expect(looks(.connect, [.unknown, .unknown, .unknown]).allSatisfy { !$0 })
        #expect(looks(.start, [.unknown, .unknown, .unknown]).allSatisfy { !$0 })
    }
}

@MainActor struct OfflineLaunchTests {
    @Test func automaticLaunchRequiresOptInAndTimesOutBeforeIntent() async throws {
        let suite = "test.automaticCellular." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let launch = OfflineLaunch()
        #expect(launch.beginAutomaticRun(defaults: defaults, onTimeout: {}) == nil)
        let external = Task {
            #expect(launch.consume(onTimeout: {}))
            launch.finish()
        }
        _ = await launch.waitForConnection(timeout: .seconds(1))
        await external.value
        #expect(defaults.object(forKey: OfflineLaunch.automaticKey) == nil)

        defaults.set(true, forKey: OfflineLaunch.automaticKey)
        var cancellations = 0
        let first = try #require(launch.beginAutomaticRun(defaults: defaults, timeout: .milliseconds(20)) {
            cancellations += 1
        })
        #expect(launch.beginAutomaticRun(defaults: defaults, onTimeout: {}) == nil)
        let deadline = ContinuousClock.now + .seconds(1)
        while launch.awaitingReturn && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        #expect(cancellations == 1)
        #expect(!launch.awaitingReturn)
        #expect(await launch.waitForConnection(timeout: .zero) == false)
        #expect(cancellations == 1)
        #expect(launch.pending == nil)

        launch.userStarted()
        #expect(launch.beginAutomaticRun(defaults: defaults, onTimeout: { cancellations += 1 }) != nil)
        launch.cancelAutomaticRun(matching: first)
        #expect(launch.awaitingReturn)
        launch.cancelAutomaticRun()
        #expect(!launch.awaitingReturn)
        let lateGuide = Task { launch.consume(onTimeout: {}) }
        let finished = await launch.waitForConnection(timeout: .milliseconds(100))
        let consumed = await lateGuide.value
        #expect(!finished && !consumed)
        #expect(cancellations == 1)
    }

    @Test func lateIntentBeforeTimerRunsIsRejectedAndTimelyReturnDisarmsTimer() async throws {
        let suite = "test.automaticCellular." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: OfflineLaunch.automaticKey)
        let launch = OfflineLaunch()
        var cancellations = 0
        #expect(launch.beginAutomaticRun(defaults: defaults, timeout: .zero, onTimeout: { cancellations += 1 }) != nil)
        #expect(await launch.waitForConnection(timeout: .seconds(1)) == false)
        #expect(cancellations == 1)
        launch.userStarted()
        #expect(launch.beginAutomaticRun(defaults: defaults, timeout: .milliseconds(40), onTimeout: { cancellations += 1 }) != nil)
        let guide = Task {
            #expect(launch.consume { cancellations += 1 })
            launch.finish()
        }
        let finished = await launch.waitForConnection(timeout: .seconds(1))
        await guide.value
        #expect(finished)
        #expect(!launch.awaitingReturn)
        #expect(cancellations == 1)
    }

    @Test func timeoutClearsUnconsumedRequest() async {
        let launch = OfflineLaunch()
        let finished = await launch.waitForConnection(timeout: .zero)
        #expect(!finished)
        #expect(!launch.consume(onTimeout: {}))
    }

    @Test func timeoutCancelsGuide() async {
        let launch = OfflineLaunch()
        var cancelled = false
        let guide = Task { launch.consume { cancelled = true } }
        let finished = await launch.waitForConnection(timeout: .milliseconds(300))
        let consumed = await guide.value
        #expect(consumed)
        #expect(!finished)
        #expect(cancelled)
    }

    @Test func cancelledIntentDisarmsGuideAndCompletedRequestStaysFinished() async {
        let launch = OfflineLaunch()
        var cancellations = 0
        for shouldCancel in [true, false] {
            launch.userStarted()
            let intent = Task { await launch.waitForConnection() }
            let deadline = ContinuousClock.now + .seconds(1)
            while launch.pending == nil && ContinuousClock.now < deadline { await Task.yield() }
            #expect(launch.consume { cancellations += 1 })
            if shouldCancel { intent.cancel() } else { launch.finish() }
            let finished = await intent.value
            #expect(finished != shouldCancel)
            #expect(cancellations == 1)
        }
    }
}
