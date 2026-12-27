#!/bin/bash
set -eu
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cat > "$tmp/check.swift" <<'SWIFT'
import CoreGraphics
import CoreImage
import CoreVideo
import Foundation

@main struct Test {
    static func picture(_ change:Bool, row:Int = 0, status:Bool = false, green:Bool = false, spinner:Int = 0,
                        panel:Int = 0) -> CGImage {
        let c = CGContext(data:nil,width:64,height:128,bitsPerComponent:8,bytesPerRow:256,
                          space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue)!
        c.setFillColor(CGColor(gray:0.5,alpha:1))
        c.fill(CGRect(x:0,y:0,width:64,height:128))
        if panel > 0 {
            c.setFillColor(CGColor(gray:1,alpha:1))
            c.fill(CGRect(x:4,y:panel,width:45,height:40))
        }
        if spinner > 0 {
            c.setFillColor(CGColor(gray:1,alpha:1))
            c.fill(CGRect(x:spinner,y:66,width:3,height:3))
        }
        if green {
            c.setFillColor(CGColor(red:0.1,green:0.85,blue:0.1,alpha:1))
            c.fill(CGRect(x:52,y:62,width:9,height:4))
        }
        if row > 0 {
            c.setFillColor(CGColor(gray:1,alpha:1))
            c.fill(CGRect(x:4,y:row,width:20,height:8))
        }
        if status {
            c.setFillColor(CGColor(gray:1,alpha:1))
            c.fill(CGRect(x:12,y:126,width:14,height:2))
        }
        if change {
            c.setFillColor(CGColor(gray:1,alpha:1))
            c.fill(CGRect(x:42,y:78,width:1,height:1))
        }
        return c.makeImage()!
    }
    static func bytes(_ frame: PreparedScreen) -> Data {
        let pixels = frame.buffer
        precondition(CVPixelBufferLockBaseAddress(pixels,.readOnly) == kCVReturnSuccess)
        defer { CVPixelBufferUnlockBaseAddress(pixels,.readOnly) }
        var result = Data()
        for y in 0..<CVPixelBufferGetHeight(pixels) {
            let row = CVPixelBufferGetBaseAddress(pixels)!.advanced(by:y*CVPixelBufferGetBytesPerRow(pixels))
            result.append(row.assumingMemoryBound(to:UInt8.self),count:4*CVPixelBufferGetWidth(pixels))
        }
        return result
    }

    static func checkCapture() async {
        let reference = CIContext(options:[.cacheIntermediates:false,.useSoftwareRenderer:true])
        let renderer = SkydiveRenderer(width:48,height:96)
        for format in [kCVPixelFormatType_32BGRA,kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
                       kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange] {
            var buffer: CVPixelBuffer?
            precondition(CVPixelBufferCreate(nil,64,128,format,
                [kCVPixelBufferIOSurfacePropertiesKey:[:] as [String:Any]] as CFDictionary,&buffer) == kCVReturnSuccess)
            let image = CIImage(cgImage:picture(true,row:12,green:true))
            reference.render(image,to:buffer!,bounds:image.extent,colorSpace:CGColorSpace(name:CGColorSpace.sRGB)!)
            let source = CIImage(cvPixelBuffer:buffer!)
            let old = reference.createCGImage(source,from:source.extent)!
            let stamp = Date()
            var pacing = CapturePacing(fps: 24)
            let first = CapturePacing.Frame(pixels: source, stamp: stamp, displayed: nil)
            let last = CapturePacing.Frame(pixels: source, stamp: stamp+0.02, displayed: stamp+0.01)
            precondition(pacing.offer(first, now: 0) == 0)
            precondition(pacing.take(now: 0)?.stamp == stamp)
            precondition(pacing.offer(first, now: 0.01)! > 0)
            precondition(pacing.offer(last, now: 0.02) == nil)
            let newest = pacing.take(now: 0.042)!
            precondition(newest.stamp == last.stamp && newest.displayed == last.displayed)
            precondition(pacing.take(now: 0.043) == nil)
            precondition(pacing.offer(first, now: 0.044)! > 0)
            pacing.interrupt()
            precondition(pacing.take(now: 0.045) == nil)
            precondition(pacing.offer(last, now: 0.046) == 0)
            let expected = await renderer.prepare(old,time:stamp,compareWith:nil)!
            let actual = await renderer.prepare(newest.materialize()!,time:stamp,compareWith:nil)!
            precondition(bytes(expected) == bytes(actual))
            let same = await renderer.prepare(old,time:stamp+0.1,compareWith:stamp)!
            precondition(same.duplicate)
        }
        print("BGRA and full/video-range YUV output and duplicate checks passed")
    }

    static func main() async {
        await checkCapture()
        let renderer = SkydiveRenderer(width:64,height:128)
        let t = Date()
        var pacing = ScreenPacing()
        for i in 0..<3 {
            precondition(pacing.shouldRender(t+Double(i)*0.15,urgent:false))
            pacing.rendered(duplicate:true)
        }
        precondition(!pacing.shouldRender(t+0.5,urgent:false))
        precondition(pacing.shouldRender(t+0.5,urgent:true))
        precondition(!pacing.shouldRender(t+0.5,urgent:true))
        precondition(pacing.shouldRender(t+0.51,urgent:true))
        pacing.rendered(duplicate:false)
        precondition(pacing.shouldRender(t+0.65,urgent:false))
        let first = await renderer.prepare(picture(false),time:t,compareWith:nil)
        precondition(first?.duplicate == false)
        let repeatFrame = await renderer.prepare(picture(false),time:t+0.1,compareWith:t)
        precondition(repeatFrame?.duplicate == true)
        let status = await renderer.prepare(picture(false,status:true),time:t+0.15,compareWith:t)
        precondition(status?.duplicate == true)
        let changed = await renderer.prepare(picture(true),time:t+0.2,compareWith:t)
        precondition(changed?.duplicate == false)
        let forced = await renderer.prepare(picture(true),time:t+0.3,compareWith:nil)
        precondition(forced?.duplicate == false)
        let stale = await renderer.prepare(picture(true),time:t+0.4,compareWith:t)
        precondition(stale?.duplicate == false)
        let lift = t+1
        let baseline = await renderer.prepare(picture(false,row:30),time:lift,compareWith:nil)!
        // Simulate a launch settling between two render passes. Only the
        // newest complete frame can confirm, using a distinct missed sample.
        let destination = await renderer.prepare(picture(false,row:80),time:lift+1,compareWith:nil)!
        var launch = ScreenConfirmation(before:baseline.sample,kind:.launch)
        for t in [0.0,0.1,0.2,0.8,0.9] {
            precondition(!launch.canCompareLaunchFrame(lift+t,after:lift+0.2,boundary:lift+0.1,before:lift+0.8))
        }
        precondition(!launch.canCompareLaunchFrame(lift+0.4,after:lift,boundary:lift+0.5,before:lift+0.8))
        precondition(launch.canCompareLaunchFrame(lift+0.6,after:lift+0.2,boundary:lift+0.1,before:lift+0.8))
        precondition(!launch.accepts(destination.sample,at:lift+0.6))
        precondition(!launch.canCompareLaunchFrame(lift+0.6,after:lift,boundary:lift,before:lift+0.8))
        precondition(launch.accepts(destination.sample,at:lift+0.8))
        // A Home command from Inky appeared settled after 84 ms while
        // the app was still foregrounded. These samples must not be reused.
        var home = ScreenConfirmation(before:baseline.sample,kind:.launch,foregroundHome:true)
        for t in [0.045,0.084,1.28] {
            precondition(!home.accepts(destination.sample,at:lift+t,background:false))
        }
        precondition(!home.accepts(destination.sample,at:lift+1.5,background:true))
        home.captureInterrupted()
        precondition(!home.accepts(destination.sample,at:lift+2.3,background:true))
        precondition(home.accepts(destination.sample,at:lift+2.4,background:true))
        var list = ScreenConfirmation(before:baseline.sample,kind:.scroll)
        precondition(!list.canCompareLaunchFrame(lift+0.6,after:lift,boundary:lift,before:lift+0.8))
        for x in [30,35] {
            let frame = await renderer.prepare(picture(false,row:30,spinner:x),time:lift+Double(x),compareWith:nil)!
            precondition(!list.accepts(frame.sample,at:lift+Double(x)))
        }
        precondition(list.unchanged)
        // A settled page with one animated row can recover, but at least
        // three independent frames must agree after the last interruption.
        func panel(_ location:Int, row:Int) async -> ScreenSample {
            await renderer.prepare(picture(false,row:row,panel:location),time:lift,compareWith:nil)!.sample
        }
        let one = await panel(40,row:85)
        let two = await panel(40,row:89)
        let three = await panel(40,row:93)
        for kind in [ScreenConfirmation.Kind.launch, .navigation, .scroll, .tap] {
            var gate = ScreenConfirmation(before:baseline.sample,kind:kind)
            precondition(!gate.accepts(one,at:lift))
            precondition(!gate.accepts(two,at:lift+0.5))
            gate.captureInterrupted()
            precondition(!gate.accepts(one,at:lift+0.7))
            precondition(!gate.accepts(two,at:lift+0.9))
            precondition(!gate.accepts(three,at:lift+1))
            precondition(!gate.accepts(one,at:lift+1))
            precondition(gate.accepts(one,at:lift+1.2) == (kind != .tap))
            precondition(gate.recovered == (kind != .tap))
        }
        var drifting = ScreenConfirmation(before:baseline.sample,kind:.scroll)
        for offset in 0...6 {
            let view = await panel(40 + 3*offset,row:0)
            precondition(!drifting.accepts(view,at:lift+Double(offset)*0.3))
        }
        print("Animated destination recovery, capture interruption, duplicate and drifting frame checks passed")
        for kind in [ScreenConfirmation.Kind.launch, .tap, .navigation, .scroll] {
            var gate = ScreenConfirmation(before:baseline.sample,kind:kind)
            // Identical captures, a status-only update and a blank loading
            // view must never unblock input, even after the old timeout.
            for (delay,row) in [(0.01,30),(0.11,30),(0.21,30),(0.31,0),(2.1,0),(2.2,30)] {
                let screen = await renderer.prepare(picture(false,row:row,status:true),time:lift+delay,compareWith:nil)!
                precondition(!gate.accepts(screen.sample,at:lift+delay))
            }
            precondition(!gate.unchanged)
            precondition(!gate.accepts(baseline.sample,at:lift+2.21))
            precondition(gate.unchanged)
            precondition(gate.needsRecovery == (kind == .launch))
            gate.captureInterrupted()
            precondition(!gate.unchanged)
            for (delay,row,accepted) in [(2.3,50,false),(2.59,80,false),(2.59,80,false),(2.61,80,true)] {
                let screen = await renderer.prepare(picture(false,row:row),time:lift+delay,compareWith:nil)!
                precondition(gate.accepts(screen.sample,at:lift+delay) == accepted)
                precondition(!gate.unchanged)
            }
            let next = await renderer.prepare(picture(false,row:50),time:lift+3,compareWith:nil)!
            gate.captureInterrupted()
            precondition(gate.needsRecovery)
            precondition(!gate.accepts(next.sample,at:lift+3))
            gate.captureInterrupted()
            precondition(!gate.accepts(next.sample,at:lift+4))
            precondition(gate.accepts(next.sample,at:lift+4.2))
        }
        let tick = t+5
        _ = await renderer.prepare(picture(false),time:tick,compareWith:nil)
        let point = CGPoint(x:0.88,y:0.5)
        let toggle = await renderer.prepare(picture(false,green:true),time:tick+0.2,compareWith:nil,tapTarget:point,reference:tick)
        precondition(toggle?.switchChanged == true)
        let unchanged = await renderer.prepare(picture(false,green:true),time:tick+0.4,compareWith:nil,tapTarget:point,reference:tick+0.2)
        precondition(unchanged?.switchChanged == false)
        let shifted = await renderer.prepare(picture(false,row:20),time:tick+0.6,compareWith:nil,tapTarget:point,reference:tick+0.4)
        precondition(shifted?.switchChanged == false)
        let unrelated = await renderer.prepare(picture(false,row:20,green:true),time:tick+0.8,compareWith:nil,tapTarget:CGPoint(x:0.88,y:0.3),reference:tick+0.6)
        precondition(unrelated?.switchChanged == false)
        print("Local switch change, unchanged view, scroll and unrelated switch passed")
        print("Stale frames, loading screens, motion and immediate stable change passed")
        print("Frame pool, identical screen, single-pixel change, forced update and stale reference passed")
    }
}
SWIFT
swiftc -swift-version 6 Examples/CellUseDemo/SkydiveRenderer.swift "$tmp/check.swift" -o "$tmp/check"
"$tmp/check"
