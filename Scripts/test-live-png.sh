#!/bin/bash
set -eu
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cat >"$tmp/main.swift" <<'SWIFT'
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
SWIFT
sed -n '/^private enum SharedScreenPNG {/,/^}/p' Examples/CellUseDemo/LiveDisplayCapture.swift >>"$tmp/main.swift"
cat >>"$tmp/main.swift" <<'SWIFT'
let w = 1320, h = 2868
func surface() -> CGContext {
    CGContext(data:nil,width:w,height:h,bitsPerComponent:8,bytesPerRow:w * 4,
              space:CGColorSpace(name: CGColorSpace.sRGB)!,
              bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue)!
}
let input = surface()
for y in 0..<h {
    input.setFillColor(red:CGFloat(y%256)/255,green:0.4,blue:0.6,alpha:1)
    input.fill(CGRect(x:0,y:y,width:w,height:1))
}
@MainActor func check(_ name: String) {
    let image = input.makeImage()!
    let start = Date()
    let data = SharedScreenPNG.encode(image)!
    let ms = Int(-start.timeIntervalSinceNow * 1000)
    let source = CGImageSourceCreateWithData(data as CFData, nil)!
    let decoded = CGImageSourceCreateImageAtIndex(source, 0, nil)!
    precondition(decoded.width == w && decoded.height == h)
    let output = surface()
    output.draw(decoded, in:CGRect(x:0,y:0,width:w,height:h))
    precondition(memcmp(input.data!,output.data!,w * h * 4) == 0)
    print("Shared PNG \(name) dimensions and exact pixels preserved, encoded in \(ms) ms")
}
check("simple")
// A full-width synthetic cover with gradients and deterministic fine grain.
let pixels = input.data!.assumingMemoryBound(to: UInt32.self)
var seed: UInt32 = 42
for y in 350..<1650 {
    for x in 0..<w {
        seed = 1664525 &* seed &+ 1013904223
        let red = UInt32(x*x/550 + y*2) & 255
        let green = UInt32(y*y/430 + x) & 255
        let blue = UInt32(y*3 + x/2) & 255
        let grain = (seed >> 8) & 0x030303
        pixels[y*w + x] = (0xff000000 | red | (green << 8) | (blue << 16)) ^ grain
    }
}
check("artwork")
SWIFT
swiftc -O -swift-version 6 "$tmp/main.swift" -o "$tmp/check"
"$tmp/check"
