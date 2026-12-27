import Testing
@testable import MuseLink

struct PhoneRecoveryTests {
    private struct Session {
        let start = ContinuousClock.now
        private var recovery: PhoneRecovery

        init(decoderFailed: Bool = false) { recovery = PhoneRecovery(now: start, decoderFailed: decoderFailed) }

        mutating func check(_ milliseconds: Int, _ phase: PhoneRecovery.Phase, _ expected: PhoneRecovery.Action,
                            allowed: Bool = true, sourceLocation: SourceLocation = #_sourceLocation) {
            let action = recovery.next(allowed: allowed, phase: phase, now: start + .milliseconds(milliseconds))
            #expect(action == expected, sourceLocation: sourceLocation)
        }
    }

    @Test func decoderFailureDiscardsCachedReachabilityAndRetriesStalledControls() {
        var session = Session(decoderFailed: true)
        session.check(0, .waiting, .wait)
        session.check(200, .available, .refreshDiscovery)
        session.check(300, .discovering, .wait)
        session.check(500, .available, .connect)
        session.check(8_499, .connecting, .wait)
        session.check(8_500, .connecting, .discardStalledConnection)
        session.check(8_600, .discovering, .refreshDiscovery)
        session.check(9_000, .available, .connect)
        session.check(10_000, .ready, .resume)
    }

    @Test func stalledConnectionsStayBoundedAndCannotResumeDiscardedSession() {
        var session = Session()
        session.check(0, .available, .connect)
        session.check(8_000, .connecting, .discardStalledConnection)
        session.check(8_100, .available, .refreshDiscovery)
        session.check(8_200, .available, .connect)
        session.check(16_200, .connecting, .stop)
        session.check(16_201, .ready, .stop)

        var stale = Session()
        stale.check(0, .available, .connect)
        stale.check(8_000, .connecting, .discardStalledConnection)
        stale.check(8_100, .ready, .stop)

        var cancelled = Session()
        cancelled.check(0, .available, .connect)
        cancelled.check(8_000, .connecting, .stop, allowed: false)
        cancelled.check(8_100, .available, .stop)
    }

    @Test func waitsForFreshInputAndResumesOnlyOnce() {
        var session = Session()
        session.check(0, .waiting, .wait)
        session.check(500, .waiting, .wait)
        session.check(1_000, .available, .connect)
        session.check(1_100, .connecting, .wait)
        session.check(7_500, .connecting, .wait)
        session.check(19_999, .ready, .resume)
        session.check(19_999, .ready, .stop)
    }

    @Test func retriesOnlyOnceAfterOneSecond() {
        var session = Session()
        session.check(0, .available, .connect)
        session.check(999, .available, .wait)
        session.check(1_000, .available, .connect)
        session.check(2_000, .connecting, .wait)
        session.check(3_000, .available, .stop)
        session.check(3_001, .ready, .stop)
    }

    @Test func cancellationOrWrongTargetOverridesReadiness() {
        var session = Session()
        session.check(0, .available, .connect)
        session.check(1, .ready, .stop, allowed: false)
        session.check(2, .ready, .stop)
        session.check(1_100, .available, .stop)

        var wrongPhone = Session()
        wrongPhone.check(0, .available, .stop, allowed: false)
        wrongPhone.check(1, .available, .stop)
    }

    @Test func cannotAdoptAnUnrelatedConnection() {
        var session = Session()
        session.check(0, .ready, .stop)
        session.check(1, .available, .stop)
    }

    @Test func refreshesStaleDiscoveryWithoutExtendingTheDeadline() {
        var session = Session()
        session.check(2_999, .discovering, .wait)
        session.check(3_000, .discovering, .refreshDiscovery)
        session.check(6_000, .discovering, .wait)
        session.check(8_000, .available, .connect)
        session.check(20_000, .ready, .stop)
    }

    @Test func retriesTransientVerificationOnlyAfterSettling() {
        var session = Session()
        session.check(3_000, .discovering, .refreshDiscovery)
        session.check(3_100, .transientFailure, .wait)
        session.check(3_899, .transientFailure, .wait)
        session.check(3_900, .transientFailure, .refreshDiscovery)
        session.check(4_000, .transientFailure, .wait)
        session.check(4_800, .waiting, .wait)
        session.check(5_000, .transientFailure, .wait)
        session.check(5_800, .transientFailure, .refreshDiscovery)
        session.check(6_000, .transientFailure, .wait)
        session.check(8_000, .transientFailure, .wait)
        session.check(11_000, .discovering, .wait)
        session.check(12_000, .available, .connect)
        session.check(13_000, .ready, .resume)
    }

    @Test func onMissingSnapshotsBoundRefreshesAndRespectCancellation() {
        var session = Session()
        session.check(3_000, .discovering, .refreshDiscovery)
        session.check(7_999, .discovering, .wait)
        session.check(8_000, .discovering, .refreshDiscovery)
        session.check(13_000, .discovering, .refreshDiscovery)
        session.check(18_000, .discovering, .wait)
        session.check(20_000, .available, .stop)

        var cancelled = Session()
        cancelled.check(500, .transientFailure, .wait)
        cancelled.check(1_300, .transientFailure, .stop, allowed: false)
        cancelled.check(1_400, .available, .stop)
    }

    @Test func leavesVerificationAndActiveConnectionsAlone() {
        var session = Session()
        session.check(3_000, .waiting, .wait)
        session.check(4_000, .available, .connect)
        session.check(6_000, .connecting, .wait)
        session.check(7_000, .ready, .resume)
    }

    @Test func cannotRediscoverAfterConsentEnds() {
        var session = Session()
        session.check(3_500, .discovering, .stop, allowed: false)
        session.check(4_000, .available, .stop)
    }

    @Test func originalDeadlineWinsEvenAfterRetry() {
        var session = Session()
        session.check(15_000, .available, .connect)
        session.check(19_000, .available, .connect)
        session.check(20_000, .ready, .stop)
        session.check(20_001, .ready, .stop)

        var waiting = Session()
        waiting.check(20_000, .available, .stop)
    }
}
