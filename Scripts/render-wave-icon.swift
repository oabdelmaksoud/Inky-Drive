// Run from the project root with swift Scripts/render-wave-icon.swift.
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let output = URL(fileURLWithPath: "Examples/CellUseDemo/App.xcassets/AppIcon.appiconset/Skydive.png")
let space = CGColorSpace(name: CGColorSpace.sRGB)!
let canvas = CGContext(data: nil, width: 1024, height: 1024, bitsPerComponent: 8,
                       bytesPerRow: 4096, space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
func color(_ rgb: Int, _ opacity: CGFloat = 1) -> CGColor {
    let components = [16, 8, 0].map { CGFloat((rgb >> $0) & 255) / 255 }
    return CGColor(colorSpace: space, components: components + [opacity])!
}
func gradient(_ colors: [CGColor]) -> CGGradient {
    CGGradient(colorsSpace: space, colors: colors as CFArray, locations: nil)!
}
canvas.setFillColor(color(0xFFFFFF))
canvas.fill(CGRect(x: 0, y: 0, width: 1024, height: 1024))

// Fewer columns than the live meter keep gaps between LEDs visible on the Home Screen.
let levels = [0, 0, 1, 3, 5, 4, 2, 3, 6, 8, 6, 3, 1, 3, 4, 3, 1, 0, 0]
let leds = CGMutablePath()
for (column, rows) in levels.enumerated() {
    let x = 512 + CGFloat(column - 9) * 46
    if rows == 0 {
        let r: CGFloat = column == 0 || column == 18 ? 9 : 13
        leds.addEllipse(in: CGRect(x: x-r, y: 512-r, width: 2*r, height: 2*r))
    } else {
        for row in -rows...rows {
            let y = 512 + CGFloat(row) * 35
            leds.addRoundedRect(in: CGRect(x: x-18, y: y-12, width: 36, height: 24),
                                cornerWidth: 6, cornerHeight: 6)
        }
    }
}
canvas.addPath(leds)
canvas.clip()
let spectrum = gradient([0x00C2E5, 0x00BCF2, 0x0089FF, 0x2153FC, 0x543AFB, 0x8236F8, 0xA633EB].map { color($0) })
canvas.drawLinearGradient(spectrum, start: CGPoint(x: 100, y: 512), end: CGPoint(x: 924, y: 512),
                          options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])

let destination = CGImageDestinationCreateWithURL(output as CFURL, UTType.png.identifier as CFString, 1, nil)!
CGImageDestinationAddImage(destination, canvas.makeImage()!, nil)
precondition(CGImageDestinationFinalize(destination))
