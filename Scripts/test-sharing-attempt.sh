#!/bin/bash
set -eu
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cat > "$tmp/main.swift" <<'SWIFT'
import Foundation
var pending = SharingMailbox<Int>()
let now = Date()
precondition(pending.offer(0, at: now))
for i in 1...10000 { precondition(!pending.offer(i, at: now)) }
precondition(pending.take().frame?.0 == 10000)
precondition(pending.offer(1, at: now))
precondition(!pending.offer(nil, at: now))
precondition(!pending.offer(2, at: now.addingTimeInterval(1)))
let batch = pending.take()
precondition(batch.gap == now && batch.frame?.0 == 2)
precondition(pending.offer(3, at: now))
precondition(!pending.offer(nil, at: now, stopped: true))
precondition(!pending.offer(4, at: now))
let end = pending.take()
precondition(end.stopped && end.frame == nil && !pending.offer(5, at: now))
var cancelled = SharingAttempt(now: 0)
precondition(cancelled.expired(now: 180))
precondition(cancelled.end())
precondition(!cancelled.select(now: 181))
for stopBeforeStart in [true, false] {
    var attempt = SharingAttempt(now: 0)
    precondition(attempt.select(now: 4))
    precondition(!attempt.select(now: 5))
    precondition(attempt.expired(now: 24))
    if !stopBeforeStart {
        precondition(attempt.start())
        precondition(!attempt.ready(active: true, capturing: true))
        precondition(attempt.observe(complete:true,at:6) == .complete)
        precondition(attempt.ready(active:true,capturing:true))
        precondition(attempt.observe(complete:false,at:8) == .interrupted)
        precondition(attempt.observe(complete:true,at:7) == .ignored)
        precondition(attempt.observe(complete:false,at:9) == .waiting)
        precondition(!attempt.ready(active:true,capturing:true))
        precondition(attempt.observe(complete:true,at:10) == .complete)
        precondition(attempt.ready(active:true,capturing:true))
        precondition(attempt.observe(complete:false,at:11) == .interrupted)
        precondition(!attempt.ready(active:true,capturing:true))
    }
    precondition(attempt.end())
    precondition(!attempt.end())
    precondition(!attempt.start())
    precondition(!attempt.select(now: 30))
    precondition(attempt.observe(complete:true,at:35) == .ignored)
    precondition(!attempt.ready(active:true,capturing:true))
    var next = SharingAttempt(now: 30)
    precondition(next.select(now: 31))
    precondition(next.observe(complete:true,at:32) == .complete)
    precondition(next.start())
    precondition(!next.ready(active:false,capturing:true))
    precondition(!next.ready(active:true,capturing:false))
    precondition(next.ready(active:true,capturing:true))
}
print("Picker cancellation, repeat selection, stop, timeouts, late events, readiness and explicit restart passed")
SWIFT
# Exercise the actual route and pause gates without requiring a device or opening the picker.
live=Examples/CellUseDemo/MuseLive.swift
sed -n '/^enum Assistant: /,/^}$/ { /var replies: AssistantReplies/!p; }' Examples/CellUseDemo/Assistant.swift >> "$tmp/main.swift"
cat >> "$tmp/main.swift" <<'SWIFT'
precondition(Assistant.allCases.map(\.name) == ["ChatGPT", "Muse"])
let suite = UUID().uuidString
let defaults = UserDefaults(suiteName: suite)!
defer { defaults.removePersistentDomain(forName: suite) }
for saved in ["chatGPT", "muse", "apple", "cloud", "openClaw"] {
    defaults.set(saved, forKey: Assistant.key)
    defaults.set(true, forKey: "glide.sawSharingGuide")
    Assistant.migrateSelection(in: defaults)
    let retained = saved == "chatGPT" || saved == "muse"
    precondition(defaults.string(forKey: Assistant.key) == (retained ? saved : "chatGPT"))
    precondition(defaults.bool(forKey: "glide.sawSharingGuide") == retained)
}
print("Assistant selection migration and sharing consent checks passed")

enum Phase: CaseIterable { case off, preparing, live }
final class FrameSink {
    var observesSurface = false
    var publishing = false
    var clears = 0
    func clearWandFrames() { clears += 1 }
    func enableWandFrames(_ times: Int) { observesSurface = true }
SWIFT
sed -n '/^    func publishWandFrames(/,/^    }/p' Examples/CellUseDemo/LiveDisplayCapture.swift >> "$tmp/main.swift"
cat >> "$tmp/main.swift" <<'SWIFT'
}
for assistant in Assistant.allCases {
    let capture = FrameSink()
    let talk = (times: 0, muted: false)
SWIFT
sed -n '/capture\.enableWandFrames(talk.times)/p' "$live" >> "$tmp/main.swift"
cat >> "$tmp/main.swift" <<'SWIFT'
    let enabled = assistant != .chatGPT
    precondition(capture.observesSurface == enabled && !capture.publishing)
    func update(_ capture: FrameSink?, _ phase: Phase, _ isPaused: Bool, _ recoveringPhone: Bool) {
SWIFT
sed -n '/capture?\.publishWandFrames(/p' "$live" >> "$tmp/main.swift"
cat >> "$tmp/main.swift" <<'SWIFT'
    }
    for phase in Phase.allCases {
        for paused in [false, true] {
            for recovering in [false, true] {
                update(capture, .live, false, false)
                let clears = capture.clears
                update(capture, phase, paused, recovering)
                let allow = enabled && phase == .live && !paused && !recovering
                precondition(capture.publishing == allow)
                if enabled && !allow { precondition(capture.clears == clears + 1) }
            }
        }
    }
}
print("Muse frame selection, pause invalidation, recovery and resume passed")
SWIFT
xcrun swiftc Examples/CellUseDemo/SharingAttempt.swift "$tmp/main.swift" -o "$tmp/test"
"$tmp/test"
