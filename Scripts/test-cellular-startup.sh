#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
src=Examples/CellUseDemo
# Supply the app state on macOS, and compile the real monitor and error types.
cat > "$tmp/path.swift" <<'SWIFT'
import Foundation
@MainActor final class UIApplication {
    enum State { case active, inactive, background }
    static let shared = UIApplication()
    var applicationState = State.active
}
SWIFT
sed -n '/^enum PhoneCheck:/,/^}/p; /^enum GlideReconnectError:/,/^}/p; /^enum DiscoveryIssue:/,/^}/p' "$src/GlideReconnect.swift" >> "$tmp/path.swift"
sed '/^struct CellularStartupView/,$d' "$src/CellularStartup.swift" >> "$tmp/path.swift"
swiftc -swift-version 6 -typecheck "$tmp/path.swift"
{
sed '/^        static func sample()/,/^        }$/c\
        @MainActor static func sample() async -> Self { await Task.yield(); return Fixture.path }
' "$tmp/path.swift"
cat Sources/MuseLink/OfflineLaunch.swift
sed -n '/^extension CellularStartup {/,/^}/p' "$src/CellularStartup.swift" | sed 's/model: ProbeModel/model: Fixture/g;s/UserDefaults.standard.string(forKey: "glide.lastPhone")/Fixture.phoneID/g'
cat <<'SWIFT'
@MainActor enum StartTrace {
    static var stages: [String] = []
    static func note(_ stage: String) { stages.append(stage) }
SWIFT
sed -n '/^    static func kind(/,/^    }$/p' "$src/StartTrace.swift"
cat <<'SWIFT'
}
@MainActor enum ChatGPTReachability {
    enum Result: String { case reachable, unreachable }
    static var result = Result.reachable
    static var probes = 0
    static var duringProbe: (() -> Void)?
    static func waitForService() async -> Result {
        probes += 1
        await Task.yield()
        duringProbe?()
        return result
    }
}
@main @MainActor final class Fixture {
    static var path = CellularStartup.Path.unknown
    static var phoneID: String? = "saved"
    var usingExistingRoute = true, failedAtPhone = false
    var result: String? = "succeeded"
    var failureStage: PhoneCheck?
    enum CellularProgress { case connecting }
    var cellularProgress: CellularProgress?
    var retainedWiFiRetry = false
    var duringVerification: (() -> Void)?
    func verification(for id: String) async -> (Int, String)? {
        duringVerification?()
        return result.map { (1, $0) }
    }
    enum Status { case connected, disconnected }
    enum Recovery { case vpn, verification, none }
    var recovery: Recovery = .none
    var status = Status.connected
    var startState: String { "ready=\(readyToStream)" }
    var cellularStep: CellularStartup? = .pause
    var cellularMessage = "", problem = ""
    var restoreFailed = false
    var reconnect: Task<Void,Never>?
    var model: Fixture { self }
    var live: Fixture { self }
    var account: Fixture { self }
    var localConnection: Fixture { self }
    var manualStartGeneration: UInt64 = 0
    var session: Fixture? { hasSession ? self : nil }
    var id = 1
    var requiresAccessRecheck = false
    func clearVPNWarning() {}
    var closing = false, active = false, discoveryActive = false, hasSession = false
    var checkingAccess = false, busy = false, signedIn = true, skydiveAccessDenied = false
    var needsAccessDecision = false, needsInitialCheck = false, backgrounded = false
    var readyToStream = false, fail = false
    var opens = 0, starts = 0
    func stop() async { hasSession = false; readyToStream = false }
    func restorePhone(check: (PhoneCheck) -> Void = { _ in }) async throws {
        opens += 1
        if let failureStage {
            check(failureStage)
            throw DiscoveryIssue.verificationFailed
        }
        if fail { throw GlideReconnectError.tunnel }
        hasSession = true
        readyToStream = true
    }
    var reusable = false
    func allowCellularRestart() { reusable = true }
    func checkVPNReachability() {}
    func usage() async {}
    func start(_ model:Fixture,_ account:Fixture,meter:Task<Void,Never>,tappedAt:Double) { starts += 1 }
SWIFT
sed -n '/^    func stillReady(/,/^    }$/p' "$src/StartTrace.swift"
sed -n '/^    private func waitForActiveStart()/,/^    private func startSession(/{ /private func startSession(/!p; }' "$src/GlideHome.swift" | sed 's/UserDefaults.standard.string(forKey:"glide.lastPhone")/Fixture.phoneID/g'
cat <<'SWIFT'
    func tap(_ value: CellularStartup.Path) async {
        Fixture.path = value
        continueCellularStartup()
        await reconnect?.value
    }
    static func main() async {
        for d in RouteObservation.Default.allCases {
            for order in [true,false] {
                var p = RouteObservation()
                if order { p.update(path:d,at:0) }
                p.update(wifi:true,at:0)
                if !order { p.update(path:d,at:0) }
                precondition(p.canTap(at:0) == (d == .wifi))
                precondition(p.canTap(at:0,recovering:false))
                p.update(wifi:true,path:d,at:7.99)
                precondition(p.canTap(at:8))
                precondition((p.hint(at:8) == .retry) == (d == .wifi))
                p.update(path:.wifi,at:8.05)
                precondition(p.hint(at:8.05) == .retry)
                p.update(wifi:false,at:8.1)
                precondition(p.hint(at:8.1) == .original && p.canTap(at:8.1))
            }
        }
        for scenario in ["cancelDuringCheck","changedPhone","backgrounded","routeLost"] {
            let f = Fixture()
            path = .wifi
            f.result = "timeout"
            f.usingExistingRoute = false
            f.failureStage = .discovery
            f.duringVerification = { [unowned f] in
                switch scenario {
                case "changedPhone": Fixture.phoneID = "another"
                case "backgrounded": f.backgrounded = true
                case "routeLost": f.status = .disconnected
                default: f.cancelCellularStartup()
                }
            }
            f.continueCellularStartup(true)
            await f.reconnect?.value
            precondition(!f.retainedWiFiRetry && f.cellularStep == nil && f.opens == 1 && f.starts == 0)
            Fixture.phoneID = "saved"
        }
        for scenario in ["success","repeat","cancel","stable","rejected","shared","frame"] {
            let f = Fixture()
            path = .wifi
            f.result = "timeout"
            f.usingExistingRoute = false
            f.failureStage = scenario == "frame" ? .firstFrame : .discovery
            f.usingExistingRoute = scenario == "shared"
            if scenario == "rejected" { f.result = "rejected" }
            f.continueCellularStartup(scenario != "stable")
            await f.reconnect?.value
            precondition(f.opens == 1 && f.starts == 0)
            if ["stable","rejected","shared","frame"].contains(scenario) {
                precondition(f.cellularStep == nil)
                continue
            }
            precondition(f.cellularStep == .pause && f.retainedWiFiRetry)
            if scenario == "cancel" {
                f.cancelCellularStartup()
                precondition(f.cellularStep == nil && f.opens == 1)
                continue
            }
            if scenario == "success" { f.failureStage = nil }
            f.continueCellularStartup(true)
            await f.reconnect?.value
            precondition(f.opens == 2 && f.starts == 0)
            precondition(scenario == "success" ? f.cellularStep == .resume : f.cellularStep == nil)
        }
        let retryGuide = CellularStartup.pause.guidance(wifi: true)
        precondition(retryGuide.title == "Retry on Wi-Fi" && retryGuide.note == nil)
        precondition(!retryGuide.steps.contains("Airplane"))
        let offline = CellularStartup.pause.guidance(wifi: false)
        precondition(offline.title == CellularStartup.pauseTitle && offline.note == CellularStartup.pauseNote)
        let online = CellularStartup.resume.guidance(wifi: true)
        precondition(!online.steps.contains("Airplane") && online.steps.contains("Start sharing"))
        let restore = CellularStartup.resume.guidance(wifi: false)
        precondition(restore.steps.contains("If you’re offline"))
        precondition(online.note == restore.note && online.note!.contains("microphone"))
        let automatic = Fixture()
        path = .wifi
        automatic.continueCellularStartup(automatic: true)
        await automatic.reconnect?.value
        precondition(automatic.opens == 0 && automatic.cellularStep == .pause)
        automatic.cellularProgress = .connecting
        automatic.continueCellularStartup(automatic: true)
        await automatic.reconnect?.value
        precondition(automatic.opens == 1 && automatic.cellularStep == .resume)
        typealias Path = CellularStartup.Path
        precondition(Path(wifi:true,cellular:true) == .wifi)
        precondition(Path(wifi:false,cellular:true) == .cellular)
        precondition(Path(wifi:false,cellular:false) == .offline)
        precondition(Path(wifi:nil,cellular:true) == .unknown)
        for status in ["transport","timeout","unreachable"] { precondition(CellularStartup.eligible(status)) }
        for status in ["rejected","failed","succeeded","started",nil] { precondition(!CellularStartup.eligible(status)) }
        precondition(CellularStartup.mayBeCellular(DiscoveryIssue.verificationFailed, isPhoneFault:false))
        for issue in [DiscoveryIssue.verificationRejected, .localNetworkDenied] {
            precondition(!CellularStartup.mayBeCellular(issue, isPhoneFault:false))
        }
        precondition(CellularStartup.mayBeCellular(GlideReconnectError.unavailable, isPhoneFault:false))
        precondition(!CellularStartup.mayBeCellular(GlideReconnectError.missingTunnel, isPhoneFault:false))
        precondition(!CellularStartup.mayBeCellular(GlideReconnectError.unavailable, isPhoneFault:true))
        let missing = GlideReconnectError.SharedFirstFrameTimeout(phoneID: "saved")
        precondition(CellularStartup.mayBeCellular(missing, isPhoneFault:false))
        precondition(!CellularStartup.mayBeCellular(missing, isPhoneFault:true))
        let shared = Fixture()
        for status in ["succeeded", nil, "rejected", "failed", "started"] {
            shared.result = status
            let offer = await CellularStartup.offerWiFiRetry(missing, model: shared)
            precondition(offer == (status == "succeeded" || status == nil))
        }
        shared.result = "succeeded"
        shared.usingExistingRoute = false
        let ownOffer = await CellularStartup.offerWiFiRetry(missing, model: shared)
        precondition(!ownOffer)
        shared.usingExistingRoute = true
        let wrong = GlideReconnectError.SharedFirstFrameTimeout(phoneID: "another")
        let otherOffer = await CellularStartup.offerWiFiRetry(wrong, model: shared)
        precondition(!otherOffer)
        let ok = Fixture()
        let network = Fixture()
        network.hasSession = true
        network.readyToStream = true
        Fixture.path = .wifi
        let ordinary = await network.readyForChatGPT()
        precondition(ordinary && ChatGPTReachability.probes == 0)
        Fixture.path = .cellular
        let reachable = await network.readyForChatGPT()
        precondition(reachable && ChatGPTReachability.probes == 1)
        for fault in ["noInternet", "vpnChanged", "sessionChanged", "accessChanged", "cancelled"] {
            let sample = Fixture()
            await sample.tap(.offline)
            ChatGPTReachability.result = fault == "noInternet" ? .unreachable : .reachable
            ChatGPTReachability.duringProbe = {
                switch fault {
                case "vpnChanged": sample.manualStartGeneration += 1
                case "sessionChanged": sample.id += 1
                case "accessChanged": sample.requiresAccessRecheck = true
                case "cancelled": sample.cancelCellularStartup()
                default: break
                }
            }
            await sample.tap(.cellular)
            precondition(sample.starts == 0 && !sample.hasSession && sample.cellularStep == nil)
            if fault == "noInternet" { precondition(sample.problem.contains("Cellular Data")) }
        }
        ChatGPTReachability.duringProbe = nil
        ChatGPTReachability.result = .reachable
        UIApplication.shared.applicationState = .background
        await ok.tap(.offline)
        precondition(ok.opens == 0 && ok.cellularStep == .pause)
        UIApplication.shared.applicationState = .active
        await ok.tap(.cellular)
        precondition(ok.cellularMessage.contains("Airplane Mode") && ok.cellularMessage.contains("Cellular Data"))
        await ok.tap(.unknown)
        precondition(ok.opens == 0)
        await ok.tap(.offline)
        precondition(ok.opens == 1 && ok.starts == 0 && ok.cellularStep == .resume)
        await ok.tap(.offline)
        precondition(ok.starts == 0 && ok.cellularMessage.contains("Start sharing"))
        await ok.tap(.cellular)
        await ok.tap(.cellular)
        precondition(ok.reusable && ok.starts == 1 && ok.cellularStep == nil)
        for status in ["transport", "timeout", "unreachable"] {
            precondition(CellularStartup.needsOfflineWiFiRetry(.verificationFailed, borrowed:true, status:status))
            precondition(!CellularStartup.needsOfflineWiFiRetry(.verificationFailed, borrowed:false, status:status))
            precondition(!CellularStartup.needsOfflineWiFiRetry(.verificationRejected, borrowed:true, status:status))
            precondition(!CellularStartup.needsOfflineWiFiRetry(.localNetworkDenied, borrowed:true, status:status))
        }
        for status in ["failed", "rejected", "started", "succeeded", nil] {
            precondition(!CellularStartup.needsOfflineWiFiRetry(.verificationFailed, borrowed:true, status:status))
        }
        let retry = Fixture()
        retry.cellularStep = .pauseOfflineOnly
        retry.recovery = .verification
        await retry.tap(.wifi)
        await retry.tap(.cellular)
        precondition(retry.opens == 0 && retry.starts == 0 && retry.recovery == .verification)
        await retry.tap(.offline)
        precondition(retry.opens == 1 && retry.starts == 0 && retry.recovery == .none)
        await retry.tap(.wifi)
        precondition(retry.starts == 1 && retry.cellularStep == nil)
        let wifi = Fixture()
        await wifi.tap(.wifi)
        await wifi.tap(.wifi)
        precondition(!wifi.reusable && wifi.starts == 1)
        let delayed = Fixture()
        await delayed.tap(.offline)
        delayed.readyToStream = false
        Task { @MainActor in
            do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
            delayed.readyToStream = true
        }
        await delayed.tap(.cellular)
        precondition(delayed.starts == 1 && !delayed.restoreFailed)
        for reason in ["stale","denied","vpn","cancel","duringCheck","failed"] {
            let f = Fixture()
            f.fail = reason == "failed"
            await f.tap(.offline)
            switch reason {
            case "stale": f.readyToStream = false
            case "denied": f.skydiveAccessDenied = true
            case "vpn": f.status = .disconnected
            case "cancel":
                f.cancelCellularStartup()
                precondition(f.problem.contains("turn off Airplane Mode") && f.problem.contains("Cellular Data back on"))
            case "duringCheck": f.continueCellularStartup(); f.cancelCellularStartup()
            default: break
            }
            await f.reconnect?.value
            await f.tap(.cellular)
            precondition(f.starts == 0 && !f.hasSession && f.cellularStep == nil, reason)
            if reason == "stale" { precondition(f.restoreFailed) }
            if reason == "failed" {
                precondition(f.recovery == .vpn)
                precondition(StartTrace.stages.last == "offline connect failed: reconnect.tunnel")
            }
        }
        print("Cellular startup passed: path selection, retry eligibility, foreground and offline control, voice startup, cancellation, VPN recovery, delayed and stale frames.")
    }
}
SWIFT
} > "$tmp/tests.swift"
swiftc -swift-version 6 -parse-as-library "$tmp/tests.swift" -o "$tmp/tests"
"$tmp/tests"
