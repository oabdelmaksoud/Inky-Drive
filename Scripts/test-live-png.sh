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
let start = Date()
let data = SharedScreenPNG.encode(input.makeImage()!)!
let ms = Int(-start.timeIntervalSinceNow * 1000)
let source = CGImageSourceCreateWithData(data as CFData, nil)!
let decoded = CGImageSourceCreateImageAtIndex(source, 0, nil)!
precondition(decoded.width == w && decoded.height == h)
let output = surface()
output.draw(decoded, in:CGRect(x:0,y:0,width:w,height:h))
precondition(memcmp(input.data!,output.data!,w * h * 4) == 0)
print("Shared PNG dimensions and exact pixels preserved, encoded in \(ms) ms")
SWIFT
swiftc -swift-version 6 "$tmp/main.swift" -o "$tmp/check"
"$tmp/check"
