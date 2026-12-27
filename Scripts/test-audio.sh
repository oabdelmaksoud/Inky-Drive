#!/bin/bash
set -eu
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cat > "$tmp/main.swift" <<'SWIFT'
import Foundation
func sample(_ packets:Int, _ seconds:Double, energy:Double = 0) -> MediaCounters {
    var c = MediaCounters()
    c.include(type:"outbound-rtp",values:["kind":"audio" as NSString,"packetsSent":NSNumber(value:packets)])
    c.include(type:"outbound-rtp",values:["kind":"video" as NSString,"packetsSent":100 as NSNumber])
    c.include(type:"media-source",values:["kind":"audio" as NSString,"totalSamplesDuration":NSNumber(value:seconds),"totalAudioEnergy":NSNumber(value:energy)])
    return c
}
var meter = VoiceMeter()
let zero = [0,0,0,0,0]
precondition(meter.sample(0) == zero)
precondition(meter.sample(0x100012348) == [2,4,8,3,1])
precondition(meter.sample(0x600012348) == [2,4,8,3,1])
precondition(meter.sample(0x600012348) == zero)
precondition(meter.sample(0xB00000000) == zero)
print("Voice meter center, sustained speech, stale input and silence passed")
var motion = SharingWaveMotion()
let quietOffset = motion.offset(at: 0.5, direction: 1)
motion.advance(0x100000008)
precondition(motion.level > 0.7)
let onset = motion.offset(at: 0.5, direction: 1)
for tick in 2...30 {
    motion.advance((UInt64(tick) << 32) | 0x88)
    for direction: CGFloat in [-1, 1] {
        for i in 0...96 {
            let y = motion.offset(at: CGFloat(i) / 96, direction: direction)
            precondition(abs(y) <= 0.951)
            if i == 0 || i == 96 { precondition(abs(y) < 0.001) }
        }
    }
}
precondition(onset != quietOffset && motion.offset(at: 0.5, direction: 1) != onset)
for _ in 0..<30 { motion.advance((30 << 32) | 0x88) }
precondition(motion.level < 0.002)
print("Sharing wave attack, motion, bounds and stale input release passed")
var island = IslandEnvelope()
precondition(island.update(zero) == nil)
precondition(island.update([1,1,1,1,1]) == nil)
let peak = [0,0,8,0,0]
precondition(island.update(peak) == [2,4,8,4,2])
for _ in 0..<600 { precondition(island.update(peak) == nil) }
precondition(island.update(zero) == nil)
precondition(island.update(zero) == zero)
precondition(island.update(zero) == nil)
// Stale outer-only history must not re-trigger after silence.
precondition(island.update([2,0,0,0,0]) == nil)
// Fresh onset triggers immediately on newest 40 ms window.
precondition(island.update([0,0,2,0,0]) == [1,1,2,1,1])
// Soft-to-loud fast attack catches loud vowel within 2 ticks (80 ms).
precondition(island.update([0,2,8,0,0]) == nil)
let attacked = island.update([2,8,8,0,0])
precondition(attacked != nil && attacked![2] == 8)
// Crisp release clears in 2 quiet ticks (80 ms) even while 60-100 ms outer slots still hold old speech.
precondition(island.update([8,0,0,8,8]) == nil)
precondition(island.update([0,0,0,0,8]) == zero)
// Anti-flooding check: adversarial alternating input stays bounded (>= 2 ticks = 80 ms between updates).
var flood = IslandEnvelope()
var published = [Int]()
for tick in 0..<250 {
    let active = (tick % 3) == 0
    let frame = active ? [0,8,8,0,0] : zero
    if flood.update(frame) != nil { published.append(tick) }
}
precondition(!published.isEmpty && published.count <= 125)
for i in 1..<published.count { precondition(published[i] - published[i-1] >= 2) }
print("Island envelope fast attack, crisp release, noise gate and anti-flooding passed")
let initial = sample(0,0)
precondition(initial.audioPackets == 0 && initial.videoPackets == 100 && initial.energy == 0)
var health = AudioHealth(now:0)
precondition(health.update(initial,now:0.4) == .pending)
precondition(health.update(sample(45,0.9),now:1) == .pending)
precondition(health.update(sample(100,2),now:2) == .restart)
precondition(health.update(sample(145,2.899),now:3) == .pending)
precondition(health.update(sample(200,4),now:4) == .quiet)
precondition(health.update(sample(250,5,energy:0.01),now:5) == .flowing)
precondition(health.update(sample(300,6,energy:0.01),now:6) == .flowing)
precondition(health.update(sample(350,6,energy:0.01),now:9) == .stalled)
var stalled = AudioHealth(now:0)
precondition(stalled.update(initial,now:0.1) == .pending)
precondition(stalled.update(sample(100,0),now:3) == .restart)
precondition(stalled.update(sample(120,1,energy:0.001),now:4) == .flowing)
var noVideo = AudioHealth(now:0)
precondition(noVideo.update(MediaCounters(reportsVideo:true),now:7) == .noVideo)
var muted = AudioHealth(now:0)
precondition(muted.update(initial,now:0.5) == .pending)
precondition(muted.update(sample(0,4),now:4) == .restart)
precondition(muted.update(sample(0,8),now:8) == .stalled)
var resumed = AudioHealth(now:50)
precondition(resumed.update(sample(10,5),now:50.1) == .pending)
precondition(resumed.update(sample(10,5),now:50.5) == .pending)
precondition(resumed.update(sample(15,5.5,energy:0.001),now:51) == .flowing)
var direct = AudioHealth(now:0)
var baseline = sample(0,0)
baseline.rawSignal = false
baseline.deliveredFrames = 0
precondition(direct.update(baseline,now:0.1) == .pending)
var audible = sample(45,0.9)
audible.rawSignal = true
audible.deliveredFrames = 43200
precondition(direct.update(audible,now:1) == .flowing)
var frozen = sample(200,4,energy:0.1)
frozen.rawSignal = true
frozen.deliveredFrames = 43200
precondition(direct.update(frozen,now:4) == .restart)
var silent = AudioHealth(now:0)
precondition(silent.update(baseline,now:0.1) == .pending)
frozen.rawSignal = false
precondition(silent.update(frozen,now:2) == .restart)
// A startup click can latch rawSignal for the entire session. A real pause
// and even a single nonzero sample must interrupt consecutive digital zeros.
func pcm(_ second: Int, nonzero: UInt) -> MediaCounters {
    var current = sample(50 * second, Double(second), energy:0.01)
    current.rawSignal = true
    current.deliveredFrames = UInt(second) * 48_000
    current.nonzeroFrames = nonzero
    return current
}
var late = AudioHealth(now:0)
precondition(late.update(pcm(0,nonzero:0),now:0) == .pending)
precondition(late.update(pcm(1,nonzero:1),now:1) == .flowing)
for second in 2...6 {
    precondition(late.update(pcm(second,nonzero:1),now:Double(second)) == .flowing)
}
for second in 7...14 {
    precondition(late.update(pcm(second,nonzero:UInt(second)),now:Double(second)) == .flowing)
    precondition(!late.digitalSilence)
}
for second in 15...19 {
    precondition(late.update(pcm(second,nonzero:14),now:Double(second)) == .flowing)
}
precondition(late.update(pcm(20,nonzero:14),now:20) == .restart && late.digitalSilence)
precondition(late.update(pcm(21,nonzero:15),now:21) == .flowing && !late.digitalSilence)
for second in 22...26 {
    precondition(late.update(pcm(second,nonzero:15),now:Double(second)) == .flowing)
}
for second in 27...35 {
    precondition(late.update(pcm(second,nonzero:15),now:Double(second)) == .quiet && late.digitalSilence)
}
precondition(late.update(pcm(36,nonzero:16),now:36) == .flowing && !late.digitalSilence)
print("Latched startup signal, brief pauses, quiet PCM, later digital silence, bounded restart and recovery passed")
var limited = AudioHealth(now:0)
precondition(limited.update(MediaCounters(audioPackets:1),now:0.1) == .pending)
precondition(limited.update(MediaCounters(audioPackets:2),now:0.5) == .flowing)
print("Audio counters, quiet input, stalled source, no outbound packets, recovery, resume and missing optional stats passed")
SWIFT
swiftc -swift-version 6 Examples/CellUseDemo/AudioHealth.swift "$tmp/main.swift" -o "$tmp/test"
"$tmp/test"

# Exercise the callback's actual PCM classification on mono samples.
cat > "$tmp/pcm.c" <<'C'
#include <stdbool.h>
#include <stdint.h>
#include <assert.h>
typedef uint32_t UInt32;
struct Input { int16_t *_pcm; };
static void check(int16_t *samples, UInt32 count, UInt32 expected, bool expectedAudible) {
    struct Input input = {samples}, *d = &input;
C
sed -n '/^    UInt32 nonzero = 0;/,/^    }$/p' Examples/CellUseDemo/SkydiveAudio.m >> "$tmp/pcm.c"
cat >> "$tmp/pcm.c" <<'C'
    assert(nonzero == expected && audible == expectedAudible);
}
int main(void) {
    check((int16_t[]){0,0,0},3,0,false);
    check((int16_t[]){0,1,-1,3,-3,0},6,4,false);
    check((int16_t[]){0,4,-4,INT16_MIN,0},5,3,true);
}
C
cc -std=c11 "$tmp/pcm.c" -o "$tmp/pcm"
"$tmp/pcm"

cat > "$tmp/wave.c" <<'C'
#include "Waveform.h"
#include <assert.h>
#include <stdio.h>
int main(void) {
    Waveform w = {0};
    int16_t audio[4800] = {0};
    const int16_t amplitude[] = {60,110,-200,350,INT16_MIN};
    for (int i=0; i<4800; i++) audio[i] = amplitude[i/960];
    assert(waveformAppend(&w,audio,959)==0);
    assert(waveformAppend(&w,audio+959,1)==0x100000001ULL);
    assert(waveformAppend(&w,audio+960,3840)==0x500012348ULL);
    int16_t quiet[4800] = {0};
    assert(waveformAppend(&w,quiet,4800)==0xa00000000ULL);
    for (int i=0;i<4800;i++) audio[i]=0;
    audio[4750]=32767;
    assert((waveformAppend(&w,audio,4800)&15)>0);
    Waveform muse = {0};
    assert(waveformAppendMuse(&muse,audio,479)==0);
    assert(waveformAppendMuse(&muse,audio+479,1)==(1ULL<<32));
    assert((waveformAppendMuse(&muse,audio+480,4320)&15)>0);
    puts("20 ms PCM windows at both sample rates, split callbacks, clipping, quiet and short bursts passed");
}
C
cc -std=c11 -IExamples/CellUseDemo "$tmp/wave.c" -o "$tmp/wave"
"$tmp/wave"
