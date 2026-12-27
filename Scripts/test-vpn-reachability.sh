#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
# Keep the actual retry and model logic. Replace network I/O and the iOS
# controller only in this throwaway fixture, never in the app target.
cat > "$tmp/check.swift" <<'SWIFT'
import Foundation
import Observation
actor Network {
    static let shared = Network()
    private var replies: [ChatGPTReachability.Result] = []
    func load(_ values: [ChatGPTReachability.Result]) { replies = values }
    func probe() -> ChatGPTReachability.Result {
        precondition(!replies.isEmpty)
        return replies.removeFirst()
    }
}
SWIFT
sed -n '/^enum AppVPN {/,/^}/p' Examples/CellUseDemo/VPNChoice.swift >> "$tmp/check.swift"
sed -n '/^enum GlideReconnectError:/,/^}/p' Examples/CellUseDemo/GlideReconnect.swift >> "$tmp/check.swift"
sed -n '/^enum ChatGPTReachability/,$p' Examples/CellUseDemo/SessionConnection.swift |
  sed '/^    static func check() async -> Result {/,/^    }$/c\
    static func check() async -> Result { await Network.shared.probe() }
' >> "$tmp/check.swift"
cat >> "$tmp/check.swift" <<'SWIFT'
@MainActor enum SkyPhoneAnalytics {
    static var count = 0
    static func vpnReachability(before: ChatGPTReachability.Result, after: ChatGPTReachability.Result, recheck: Bool) {
        count += 1
    }
}
@MainActor final class Controller {
    enum Status { case connected, disconnected }
    var status = Status.disconnected
    var hasEmbeddedProvider = true
    var manualStartGeneration: UInt64 = 0
    var usingExistingRoute = false
    var instant = false
    func connect(displayName: String, confirmSwitch: @MainActor () async -> Bool) async throws {
        if !instant { try await Task.sleep(for:.milliseconds(50)) }
        guard await confirmSwitch() else { throw CancellationError() }
        if status != .connected && !usingExistingRoute { manualStartGeneration += 1 }
        status = .connected
    }
}
@MainActor @Observable final class Model {
    let localConnection = Controller()
SWIFT
sed -n '/^    private(set) var possibleVPNConflict/,/^    func clearVPNWarning()/p' Examples/CellUseDemo/ProbeModel.swift >> "$tmp/check.swift"
sed -n '/^    func clearVPNWarning()/,/^    }$/p' Examples/CellUseDemo/ProbeModel.swift | tail -n +2 >> "$tmp/check.swift"
cat >> "$tmp/check.swift" <<'SWIFT'
    func settle() async { await connectivityCheck?.value }
}
@main struct Main {
    @MainActor static func main() async throws {
        precondition(AppVPN.requireOwnProvider && AppVPN.name == "Inky")
        let missing = Model()
        missing.localConnection.hasEmbeddedProvider = false
        do {
            try await missing.connectLocalVPN { fatalError("Unexpected VPN switch") }
            fatalError("Connected without the Inky extension")
        } catch GlideReconnectError.missingTunnel {}
        precondition(!missing.checkingVPN && missing.localConnection.manualStartGeneration == 0)
        let net = Network.shared
        await net.load([.unreachable, .reachable])
        let regained = await ChatGPTReachability.waitForService()
        precondition(regained == .reachable)
        await net.load([.unreachable])
        let timedOut = await ChatGPTReachability.waitForService(timeout: .milliseconds(100))
        precondition(timedOut == .unreachable)
        await net.load([.unreachable])
        let cancelled = Task { await ChatGPTReachability.waitForService() }
        cancelled.cancel()
        let status = await cancelled.value
        precondition(status == .unknown)
        let model = Model()
        await net.load([.reachable, .unreachable, .unreachable])
        try await model.connectLocalVPN { true }
        await model.settle()
        precondition(model.possibleVPNConflict && model.chatGPTUnreachable)
        await net.load([.reachable])
        model.checkVPNReachability()
        await model.settle()
        precondition(!model.chatGPTUnreachable && !model.possibleVPNConflict)

        let immediate = Model()
        immediate.localConnection.instant = true
        await net.load([.unreachable, .unreachable])
        try await immediate.connectLocalVPN { true }
        await immediate.settle()
        precondition(immediate.chatGPTUnreachable && !immediate.possibleVPNConflict)
        await net.load([.unreachable, .reachable])
        immediate.checkVPNReachability()
        await immediate.settle()
        precondition(!immediate.chatGPTUnreachable)
        await net.load([.unknown])
        immediate.checkVPNReachability()
        await immediate.settle()
        precondition(!immediate.chatGPTUnreachable)

        let count = SkyPhoneAnalytics.count
        try await immediate.connectLocalVPN { true }
        await immediate.settle()
        let reused = Model()
        reused.localConnection.usingExistingRoute = true
        await net.load([.reachable])
        try await reused.connectLocalVPN { true }
        await reused.settle()
        precondition(!reused.chatGPTUnreachable && !reused.checkingVPN)
        await net.load([.unreachable,.unreachable])
        immediate.checkVPNReachability()
        try await Task.sleep(for:.milliseconds(50))
        immediate.clearVPNWarning()
        await immediate.settle()
        precondition(!immediate.chatGPTUnreachable && !immediate.checkingVPN)
        await net.load([.unreachable,.unreachable])
        immediate.checkVPNReachability()
        immediate.localConnection.manualStartGeneration += 1
        await immediate.settle()
        precondition(!immediate.chatGPTUnreachable && !immediate.checkingVPN)
        precondition(SkyPhoneAnalytics.count == count)
        print("VPN reachability, retry, recovery, cancellation, reuse and stale route checks passed")
    }
}
SWIFT
swiftc -swift-version 6 -parse-as-library "$tmp/check.swift" -o "$tmp/check"
"$tmp/check"
