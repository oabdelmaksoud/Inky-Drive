#!/bin/bash
set -eu
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cat > "$tmp/main.swift" <<'SWIFT'
import AppKit
import MetalKit
import simd
let device = MTLCreateSystemDefaultDevice()!
let source = NSImage(contentsOfFile:"Examples/CellUseDemo/SkydiveHero.png")!.cgImage(forProposedRect:nil,context:nil,hints:nil)!
let glass = try SkydiveGlass(device:device,image:source,samples:1)
let size = 360
let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.bgra8Unorm,width:size,height:size,mipmapped:false)
descriptor.usage = .renderTarget
descriptor.storageMode = .shared
let target = device.makeTexture(descriptor:descriptor)!
descriptor.pixelFormat = .depth32Float
descriptor.storageMode = .private
let depth = device.makeTexture(descriptor:descriptor)!
var poses = [[UInt8]]()
let times: [Float] = [0,3,7,2.4,3,0,0]
let tapTimes: [Float] = [-1,-1,-1,-1,-1,0.50,1.12]
@MainActor func render(_ t: Float, voice: Float = 0, playTime: Float = -1,
            swim: InkySwim? = nil, canvas: SIMD2<Float> = SIMD2(1,1)) -> [UInt8] {
    let pass = MTLRenderPassDescriptor()
    let color = pass.colorAttachments[0]!
    color.texture = target
    color.clearColor = MTLClearColorMake(0.93,0.96,1,1)
    color.loadAction = .clear
    color.storeAction = .store
    pass.depthAttachment.texture = depth
    pass.depthAttachment.loadAction = .clear
    pass.depthAttachment.clearDepth = 1
    let buffer = glass.queue.makeCommandBuffer()!
    glass.draw(buffer.makeRenderCommandEncoder(descriptor:pass)!, time:t, listening:0,
               orientation:simd_quatf(real:1,imag:.zero), offset:.zero, voice:voice,
               playTime:playTime, swim:swim, canvas:canvas)
    buffer.commit()
    buffer.waitUntilCompleted()
    precondition(buffer.status == .completed)
    var data = [UInt8](repeating:0,count:size*size*4)
    target.getBytes(&data,bytesPerRow:size*4,from:MTLRegionMake2D(0,0,size,size),mipmapLevel:0)
    return data
}
for (i,t) in times.enumerated() {
    var data = render(t, voice:i == 4 ? 1 : 0, playTime:tapTimes[i])
    let image = data.withUnsafeMutableBytes { bytes in
        CGContext(data:bytes.baseAddress,width:size,height:size,bitsPerComponent:8,bytesPerRow:size*4,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedFirst.rawValue|CGBitmapInfo.byteOrder32Little.rawValue)!.makeImage()!
    }
    if CommandLine.arguments.count>1 {
        try NSBitmapImageRep(cgImage:image).representation(using:.png,properties:[:])!.write(to:URL(fileURLWithPath:CommandLine.arguments[1]+"/pose-\(i).png"))
    }
    precondition(data[(size*size/2+size/2)*4+2] < 120)
    poses.append(data)
}
// Count dark eye pixels in the upper portion, excluding the blue tentacles.
func eyes(_ bytes:[UInt8]) -> Int {
    stride(from:0,to:size*size*4/2,by:4).filter {
        bytes[$0+1] < 85 && bytes[$0+2] < 65
    }.count
}
precondition(eyes(poses[0]) > 500 && eyes(poses[3]) < eyes(poses[0])/2)
precondition(poses[1] != poses[4], "Voice must move the mesh at a fixed time")
// The upward hop keeps the inverted eyes high, but flips them to the left.
func leftEyes(_ bytes:[UInt8]) -> Int {
    stride(from:0,to:size*size*4/2,by:4).filter {
        ($0/4)%size < size/2 && bytes[$0+1] < 85 && bytes[$0+2] < 65
    }.count
}
precondition(leftEyes(poses[0]) < 100 && leftEyes(poses[5]) > 400, "Tap must rotate the face")
precondition(eyes(poses[6]) > eyes(poses[0])/3 && eyes(poses[6]) < eyes(poses[0])*9/10,
             "A wink should leave one eye open")
print("Verified Inky blink, voice response, tumble and wink on Metal")

for width: Float in [320,430,768] {
    let diameter = min(142, width * 0.33).rounded()
    func pose(_ t: Float) -> InkySwim { InkySwim.pose(at:t, width:width, diameter:diameter) }
    precondition(pose(0).x == 0 && !pose(0).facingLeft)
    precondition(abs(pose(8).x) < 0.01 && pose(8).facingLeft)
    precondition(pose(16).x == 0 && !pose(16).facingLeft)
    for tick in 1...480 {
        let t = Float(tick)/30
        let a = pose(t-1/30), b = pose(t)
        precondition(abs(a.x-b.x) < width/20 && abs(a.y-b.y) < diameter/20)
        precondition(abs(b.y) < diameter/6 && abs(b.tilt) < 0.3)
        if a.facingLeft != b.facingLeft { precondition(abs(b.x) > width/2 + diameter/2) }
    }
    for t: Float in [4,5,8,11,12] {
        let p = pose(t)
        let pixels = render(t, swim:p, canvas:SIMD2(width, diameter*1.2))
        let columns = stride(from:0,to:pixels.count,by:4).filter { pixels[$0+2] < 150 }.map { ($0/4)%size }
        switch t {
        case 4,11: precondition(columns.isEmpty, "Inky must hide completely")
        case 5: precondition(p.facingLeft && columns.max() == size-1 && columns.min()! > size/2)
        case 12: precondition(!p.facingLeft && columns.min() == 0 && columns.max()! < size/2)
        default: precondition(columns.contains(size/2))
        }
    }
}
print("Verified continuous swimming, hidden turns and visible peeks at 320, 430 and 768 points")
SWIFT
swiftc -swift-version 6 Examples/CellUseDemo/SkydiveGlass.swift "$tmp/main.swift" -o "$tmp/check"
"$tmp/check" "$@"
