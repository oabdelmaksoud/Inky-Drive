#!/bin/bash
set -eu
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

# Exercise the production coordinator. Only the iOS participants are replaced.
sed 's/^import UIKit$/import Foundation/' Examples/CellUseDemo/ParallelStartup.swift > "$tmp/startup.swift"
cat > "$tmp/check.swift" <<'SWIFT'
import Foundation

enum GlideReconnectError: Error { case unavailable }
enum Failure: Error { case phone, picker }
enum StartTrace { static func note(_ stage: String) {} }

// AsyncStream lets the test release one side at a time. Cancellation also
// wakes a suspended read, so the test never has to race an artificial delay.
@MainActor final class Gate {
    let (events, release) = AsyncStream<Void>.makeStream()
    var entered = false
    var cancelled = false
    var completed = false

    func wait() async throws {
        entered = true
        for await _ in events { break }
        cancelled = Task.isCancelled
        try Task.checkCancellation()
        completed = true
    }

    func open() { release.yield(()) }
}

@MainActor final class LiveDisplayCapture {
    static var next = Gate()
    static var current: LiveDisplayCapture?
    static var fail = false
    let approval = next
    var usable = false
    var closed = false
    init() {
        precondition(Self.current == nil, "Only one picker per start")
        Self.current = self
    }
    func prepareForLiveSession() async throws {
        try await approval.wait()
        if Self.fail { throw Failure.picker }
        usable = true
    }
    func close() { closed = true; usable = false }
}

@MainActor final class ProbeModel {
    struct Session { var id = 1 }
    struct Route { var manualStartGeneration: UInt64 = 7 }
    let phone = Gate()
    var session: Session?
    var localConnection = Route()
    var warm = false, fail = false, backgrounded = false, closing = false
    var beforeRecheck: () -> Void = {}
    var confirmations = 0
    func restorePhone(confirmSwitch: @MainActor () async -> Bool, check: (Int) -> Void) async throws {
        if !warm {
            let allowed = await confirmSwitch()
            precondition(allowed)
            check(1)
            check(2)
            try await phone.wait()
        }
        if fail { throw Failure.phone }
        session = Session()
    }
    func stillReady() async -> Bool {
        beforeRecheck()
        return true
    }
}

@MainActor final class Trial {
    let model = ProbeModel()
    let approval = Gate()
    var readyCount = 0
    var handedOff = false
    init() {
        LiveDisplayCapture.current = nil
        LiveDisplayCapture.next = approval
        LiveDisplayCapture.fail = false
    }
    func start() async -> Task<LiveDisplayCapture, Error> {
        let task = Task {
            let screen = try await ParallelStartup().prepare(model, confirmSwitch: {
                self.model.confirmations += 1
                return true
            }, onRouteReady: {
                precondition(self.model.warm || self.model.confirmations == 1)
                self.readyCount += 1
            })
            precondition(self.approval.completed && (self.model.warm || self.model.phone.completed))
            self.handedOff = true
            return screen
        }
        while !approval.entered || (!model.warm && !model.phone.entered) { await Task.yield() }
        precondition(!handedOff && readyCount == 1)
        return task
    }
    func checkClosed() {
        precondition(!handedOff && LiveDisplayCapture.current?.closed == true)
    }
}

@main @MainActor struct Tests {
    static func successfulStart(warm: Bool = false, phoneFirst: Bool) async throws {
        let t = Trial()
        t.model.warm = warm
        let task = await t.start()
        if phoneFirst {
            t.model.phone.open()
            while t.model.session == nil { await Task.yield() }
            precondition(!t.handedOff)
            t.approval.open()
        } else {
            t.approval.open()
            while !t.approval.completed { await Task.yield() }
            precondition(!t.handedOff)
            t.model.phone.open()
        }
        let capture = try await task.value
        precondition(t.handedOff && t.readyCount == 1 && capture.usable && !capture.closed)
        precondition(t.model.confirmations == (warm ? 0 : 1))
        capture.close()
    }

    static func dismissalCancelsPhone() async throws {
        let t = Trial()
        LiveDisplayCapture.fail = true
        let task = await t.start()
        t.approval.open()
        do { _ = try await task.value; fatalError("Picker rejection ignored") }
        catch is ParallelStartup.PickerDismissed {}
        precondition(t.model.phone.cancelled)
        t.checkClosed()
    }

    static func cancellationClosesStream(phoneFirst: Bool) async throws {
        let t = Trial()
        let task = await t.start()
        let first = phoneFirst ? t.model.phone : t.approval
        first.open()
        while !first.completed { await Task.yield() }
        task.cancel()
        do { _ = try await task.value; fatalError("Cancelled start succeeded") }
        catch is CancellationError {}
        t.checkClosed()
    }

    static func rejectChangedSession(_ change: @escaping (ProbeModel) -> Void) async throws {
        let t = Trial()
        t.model.beforeRecheck = { [unowned model = t.model] in change(model) }
        let task = await t.start()
        t.approval.open()
        t.model.phone.open()
        do { _ = try await task.value; fatalError("Stale session accepted") }
        catch GlideReconnectError.unavailable {}
        t.checkClosed()
    }

    static func phoneFailureClosesPicker() async throws {
        let t = Trial()
        t.model.fail = true
        let task = await t.start()
        t.model.phone.open()
        do { _ = try await task.value; fatalError("Phone failure ignored") }
        catch Failure.phone {}
        t.checkClosed()
        while !t.approval.cancelled { await Task.yield() }
    }

    static func main() async throws {
        let watchdog = Task.detached {
            try await Task.sleep(for: .seconds(10))
            fatalError("Parallel startup deadlocked")
        }
        defer { watchdog.cancel() }
        try await successfulStart(phoneFirst: true)
        try await successfulStart(phoneFirst: false)
        try await successfulStart(warm: true, phoneFirst: true)
        print("Both startup orders, single picker, route preparation and warm start passed")
        try await dismissalCancelsPhone()
        try await cancellationClosesStream(phoneFirst: true)
        try await cancellationClosesStream(phoneFirst: false)
        try await phoneFailureClosesPicker()
        print("Picker dismissal, parent cancellation and failed phone cleanup passed")
        try await rejectChangedSession { $0.session?.id += 1 }
        try await rejectChangedSession { $0.localConnection.manualStartGeneration += 1 }
        try await rejectChangedSession { $0.backgrounded = true }
        try await rejectChangedSession { $0.closing = true }
        try await rejectChangedSession { _ in LiveDisplayCapture.current?.close() }
        print("Stale phone, route, background, closing and revoked capture rejected")
    }
}
SWIFT
swiftc -swift-version 6 "$tmp/startup.swift" "$tmp/check.swift" -o "$tmp/check"
"$tmp/check"
