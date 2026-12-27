import Testing
@testable import CellUseTunnel

@Suite @MainActor
struct VPNRoutePolicyTests {
    @Test func reusedRouteRequiresKnownOwnerAndOriginalCompanions() async throws {
        #expect(VPNRoutePolicy.ReusedRoute(active: [4, 8], own: 9) == nil)
        #expect(VPNRoutePolicy.ReusedRoute(active: [0, 4], own: 0) == nil)
        let baseline = try #require(VPNRoutePolicy.ReusedRoute(active: [4, 8, 9], own: 9))
        for changed: Set<UInt32> in [[], [4], [4, 8, 9], [4, 8, 12], [4, 12]] {
            let resumed = try await baseline.permitsResume(observed: changed, current: {
                Issue.record("A changed set cannot be resampled into an approval")
                return [4, 8]
            }, physicalPeer: { true }, eligible: { true })
            #expect(!resumed)
        }
    }

    @Test(arguments: ["unchanged", "appeared", "removed", "replaced", "routed", "stopped"])
    func reusedRouteChecksBothSamplesAndDestination(_ transition: String) async throws {
        let baseline = try #require(VPNRoutePolicy.ReusedRoute(active: [4, 8, 9], own: 9))
        var checks = 0
        let resumed = try await baseline.permitsResume(observed: [4, 8], current: {
            switch transition {
            case "appeared": [4, 8, 12]
            case "removed": [4]
            case "replaced": [4, 12]
            default: [4, 8]
            }
        }, physicalPeer: { transition != "routed" }, eligible: {
            checks += 1
            return checks == 1 || transition != "stopped"
        })
        #expect(resumed == (transition == "unchanged"))
        #expect(checks == 2)
    }

    @Test func cancelledResumeNeverScansAgain() async throws {
        let baseline = try #require(VPNRoutePolicy.ReusedRoute(active: [4, 9], own: 9))
        let attempt = Task { @MainActor in
            try await baseline.permitsResume(observed: [4], current: {
                Issue.record("A cancelled attempt reached a second sample")
                return [4]
            }, physicalPeer: { true }, eligible: {
                withUnsafeCurrentTask { $0?.cancel() }
                return true
            })
        }
        do {
            _ = try await attempt.value
            Issue.record("Cancelled recovery completed")
        } catch is CancellationError {}
    }

    @Test func ownedRouteNeverFallsBackToAnotherProvider() throws {
        #expect(throws: TunnelError.invalidConfiguration) {
            try VPNRoutePolicy.canReuseSharedRoute(requireOwnProvider: true, embedded: false, configuration: .standard)
        }
        #expect(try !VPNRoutePolicy.canReuseSharedRoute(requireOwnProvider: true, embedded: true, configuration: .standard))
        for embedded in [true, false] {
            #expect(try VPNRoutePolicy.canReuseSharedRoute(requireOwnProvider: false, embedded: embedded, configuration: .standard))
        }
    }

    @Test func stableCompanionCanResumeWithoutSwitching() async throws {
        var resumes = 0
        let decision = try await VPNRoutePolicy.resolve(
            candidates: { [4] }, reuse: { false }, resumeSelected: { observed in
                #expect(observed == [4])
                resumes += 1
                return true
            }, confirm: { Issue.record("Unnecessary switch"); return false })
        #expect(resumes == 1)
        #expect(decision == nil)
    }

    @Test func changedCandidatesCannotResume() async throws {
        var scans = 0
        var prompts = 0
        let result = try await VPNRoutePolicy.resolve(candidates: {
            scans += 1
            return scans == 1 ? [4] : [5]
        }, reuse: { false }, resumeSelected: { _ in
            Issue.record("Resumed across change")
            return true
        }, confirm: { prompts += 1; return true })
        #expect(prompts == 1)
        #expect(result?.permits([5]) == true)
        #expect(result?.permits([4]) == false)
    }

    @Test func failedDirectStartNeverFallsThroughToSwitch() async {
        do {
            _ = try await VPNRoutePolicy.resolve(
                candidates: { [4] }, reuse: { false },
                resumeSelected: { _ in throw TunnelError.connectionStopped },
                confirm: { Issue.record("Unexpected switch"); return true })
            Issue.record("Expected start failure")
        } catch {
            #expect(error as? TunnelError == .connectionStopped)
        }
    }

    @Test func routeSettlesBeforeDecision() async throws {
        var attempts = 0
        let decision = try await VPNRoutePolicy.resolve(candidates: { [4] }, reuse: {
            attempts += 1
            return attempts == 2
        }, confirm: { Issue.record("Prompted for a working route"); return false })
        #expect(attempts == 2)
        #expect(decision == nil)
    }

    @Test func workingRouteNeverChecksConflictOrAsksAgain() async throws {
        for _ in 0..<3 {
            let decision = try await VPNRoutePolicy.resolve(
                candidates: { Issue.record("Unexpected scan"); return [4] },
                reuse: { true },
                confirm: { Issue.record("Unexpected prompt"); return false })
            #expect(decision == nil)
        }
    }

    @Test func retiringInterfaceDoesNotPromptOrAuthorizeItsReturn() async throws {
        var scans = 0
        let decision = try await VPNRoutePolicy.resolve(candidates: {
            scans += 1
            return scans == 1 ? [4] : []
        }, reuse: { false }, confirm: { Issue.record("Stale conflict"); return true })
        #expect(decision?.permits([]) == true)
        #expect(decision?.permits([4]) == false)
    }

    @Test func changedConflictRequiresFreshConsent() async throws {
        var prompts = 0
        var scans = 0
        for _ in 0..<2 {
            let decision = try await VPNRoutePolicy.resolve(candidates: {
                scans += 1
                return scans == 1 ? [4] : [6]
            }, reuse: { false }, confirm: { prompts += 1; return true })
            #expect(decision?.permits([4]) == false)
            #expect(decision?.permits([6]) == true)
        }
        #expect(prompts == 2)
    }

    @Test func ordinaryRouteDoesNotAskOrAuthorizeANewTunnel() async throws {
        let result = try await VPNRoutePolicy.authorize([]) {
            Issue.record("Unexpected VPN prompt")
            return true
        }
        #expect(result.permits([]))
        #expect(!result.permits([4]))
    }

    @Test func keepCancelsBeforeSwitch() async {
        do {
            _ = try await VPNRoutePolicy.authorize([7]) { false }
            Issue.record("Keep should not authorize a VPN start")
        } catch {
            #expect(error is CancellationError)
        }
    }

    @Test func switchingOnlyCoversObservedInterfaces() async throws {
        var prompts = 0
        let result = try await VPNRoutePolicy.authorize([3, 4]) { prompts += 1; return true }
        #expect(prompts == 1)
        #expect(result.permits([3, 4]))
        #expect(result.permits([4]))
        #expect(!result.permits([3, 4, 5]))
        #expect(!result.permits([6]))
    }

    @Test func cancelledPromptCannotAuthorize() async {
        let task = Task {
            try await VPNRoutePolicy.authorize([3]) {
                withUnsafeCurrentTask { $0?.cancel() }
                return true
            }
        }
        do {
            _ = try await task.value
            Issue.record("Expected cancellation")
        } catch {
            #expect(error is CancellationError)
        }
    }

    #if canImport(Darwin)
    @Test func onlyKnownPhysicalSourcesPermitSelectedProfileResume() {
        for name in ["en0", "en12", "pdp_ip0"] {
            #expect(ExistingLocalRoute.physicalInterface(name))
        }
        for name in [nil, "en", "enUnknown", "pdp_ip", "utun3", "ipsec1", "ppp0", "lo0"] {
            #expect(!ExistingLocalRoute.physicalInterface(name))
        }
    }

    @Test func ignoresOrdinaryAndLinkLocalInterfaces() {
        let ipv4: [UInt8] = [10, 0, 0, 2]
        for name in ["en0", "pdp_ip0", "lo0", "awdl0"] {
            #expect(!ExistingLocalRoute.candidate(name:name, up:true, address:ipv4))
        }
        #expect(!ExistingLocalRoute.candidate(name:"utun1", up:false, address:ipv4))
        #expect(!ExistingLocalRoute.candidate(name:"utun1", up:true, address:[169,254,1,1]))
        #expect(!ExistingLocalRoute.candidate(name:"utun2", up:true, address:[0xfe,0x80] + Array(repeating:0, count:14)))
        #expect(ExistingLocalRoute.candidate(name:"utun5", up:true, address:ipv4))
        #expect(ExistingLocalRoute.candidate(name:"ipsec0", up:true, address:[0xfd] + Array(repeating:0, count:15)))
    }
    #endif
}
