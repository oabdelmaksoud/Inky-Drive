import CoreML
import MuseLink
import UIKit
import Vision

/// Reads text and makes pictures away from the main thread.
enum MuseScreenReader {
    /// Throws when reading fails: an empty answer would look like a page with nothing to protect.
    static func texts(in image: CGImage, compact: Bool = false) async throws -> [MuseText] {
        try await Task.detached(priority: .userInitiated) {
            try recognize(compact ? replyImage(image) : image)
        }.value
    }

    /// Only for read-only answers. Vision's normalized boxes stay aligned with the full-size grid.
    /// Touch safety checks always recognize the original pixels.
    private static func replyImage(_ image: CGImage) -> CGImage {
        let longest = max(image.width, image.height)
        guard longest > 1440 else { return image }
        let scale = 1440 / CGFloat(longest)
        let size = CGSize(width: (CGFloat(image.width) * scale).rounded(), height: (CGFloat(image.height) * scale).rounded())
        guard size.width > 0, size.height > 0 else { return image }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in
            UIImage(cgImage: image).draw(in: CGRect(origin: .zero, size: size))
        }.cgImage ?? image
    }

    /// `size` is the screen in points, so a place in the picture is the same place in a command.
    static func jpeg(of image: CGImage, size: CGSize) async -> Data? {
        await Task.detached(priority: .userInitiated) {
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            format.opaque = true
            return UIGraphicsImageRenderer(size: size, format: format).jpegData(withCompressionQuality: 0.7) { _ in
                UIImage(cgImage: image).draw(in: CGRect(origin: .zero, size: size))
            }
        }.value
    }

    /// Count only labels in the keypad itself, excluding any digit in the result display.
    /// Vision sometimes misses the clear key after AC becomes C, so allow an operator
    /// to locate the same grid. Positions select crops and never supply a missing label.
    static func calculatorKeys(in image: CGImage, seen: [MuseText], verifyDigits: Bool = false) async -> [MuseText] {
        let width = CGFloat(image.width), height = CGFloat(image.height)
        guard height > width, !Task.isCancelled else { return [] }
        let dx: CGFloat = 0.235, dy = 0.227 * width / height
        let middle: CGFloat = 0.382
        let anchors = seen.compactMap { text -> CGFloat? in
            let p = text.center
            switch text.text.uppercased() {
            case "AC", "АC", "AС", "АС", "C", "С":
                return abs(p.x - middle) < 0.03 ? p.y : nil
            case "%": return abs(p.x - (middle + dx)) < 0.03 ? p.y : nil
            case "+/_", "+/−", "+/-", "±":
                return abs(p.x - (middle - dx)) < 0.03 ? p.y - 4 * dy : nil
            default: return nil
            }
        }
        let anchor = anchors.first(where: { (0.35...0.51).contains($0) })
        let standard = verifyDigits && abs(dy - 0.105) < 0.001
        guard anchor != nil || standard else { return [] }
        let top = anchor ?? 0.465
        func contradicts(_ item: MuseText, _ expected: String) -> Bool {
            item.text.count == 1 && item.text.first?.isNumber == true && item.text != expected
        }
        var found: [MuseText] = []
        var missing: [(String, CGPoint)] = []
        var crops: [(String, Int, Int)] = []
        var candidates: [(String, Int, Int)] = []
        for (row, line) in ["789", "456", "123", " 0 "].enumerated() {
            for (column, key) in line.enumerated() where key != " " {
                let x = middle + CGFloat(column - 1) * dx
                let y = top + CGFloat(row + 1) * dy
                let nearby = seen.filter { abs($0.center.x - x) < dx * 0.17 && abs($0.center.y - y) < dy * 0.17 }
                let expected = String(key)
                if standard {
                    let standardY = 0.465 + CGFloat(row + 1) * 0.105
                    if !seen.contains(where: {
                        abs($0.center.x - x) < dx * 0.17 && abs($0.center.y - standardY) < dy * 0.17 && contradicts($0, expected)
                    }) { candidates.append((expected, column - 1, row + 1)) }
                }
                if verifyDigits && nearby.contains(where: { contradicts($0, expected) }) { continue }
                if let hit = nearby.first(where: { $0.text == expected }) {
                    found.append(hit)
                } else {
                    if verifyDigits { crops.append((expected, column - 1, row + 1)) }
                    if nearby.isEmpty { missing.append((expected, CGPoint(x: x, y: y))) }
                }
            }
        }
        if anchor == nil || found.count < 3 {
            // AC can disappear after the first digit. Independently identify the
            // standard grid using only glyphs and backgrounds in this frame.
            guard standard else { return [] }
            let verified = await Task.detached(priority: .userInitiated) { [candidates] in
                calculatorSymbols(in: image, top: 0.465, middle: middle, dx: dx, dy: dy,
                                  digits: candidates, requireGrid: true)
            }.value
            return Task.isCancelled ? [] : verified
        }
        let extra = await Task.detached(priority: .userInitiated) { [missing, crops] in
            let symbols = calculatorSymbols(in: image, top: top, middle: middle, dx: dx, dy: dy, digits: crops)
            return symbols + missing.compactMap { expected, point -> MuseText? in
                guard !symbols.contains(where: { $0.text == expected }) else { return nil }
                let side = width * 0.14
                let rect = CGRect(x: point.x * width - side / 2, y: point.y * height - side / 2,
                                  width: side, height: side).integral
                guard let tile = image.cropping(to: rect) else { return nil }
                let request = VNRecognizeTextRequest()
                request.recognitionLevel = .fast
                request.usesLanguageCorrection = false
                request.recognitionLanguages = ["en-US"]
                do { try perform(request, on: tile) } catch { return nil }
                guard let items = request.results, items.count == 1,
                      let digit = items[0].topCandidates(1).first, digit.confidence >= 0.9,
                      digit.string == expected else { return nil }
                let b = items[0].boundingBox
                let box = CGRect(x: (rect.minX + b.minX * rect.width) / width,
                                 y: (rect.minY + (1 - b.maxY) * rect.height) / height,
                                 width: b.width * rect.width / width, height: b.height * rect.height / height)
                guard box.contains(point) else { return nil }
                return MuseText(digit.string, box)
            }
        }.value
        return Task.isCancelled ? [] : found + extra
    }

    /// Small, isolated symbols often disappear from full-screen OCR. Match the
    /// ink of each key on this frame only, including the distinction between C
    /// and AC. Each row is a 16-bit mask, top to bottom, low bit at the left.
    private static func calculatorSymbols(in image: CGImage, top: CGFloat, middle: CGFloat,
                                          dx: CGFloat, dy: CGFloat, digits: [(String, Int, Int)],
                                          requireGrid: Bool = false) -> [MuseText] {
        let shapes: [(String, [UInt16])] = [
            ("C",  [0,0,0,0,384,1984,1120,32,32,1120,1984,384,0,0,0,0]),
            ("AC", [0,0,0,0,3088,15920,8504,296,376,9084,16068,3072,0,0,0,0]),
            ("%",  [0,0,0,32,1136,592,848,368,3200,2752,6720,3616,1024,0,0,0]),
            ("÷",  [0,0,0,0,0,256,0,4064,2016,0,256,0,0,0,0,0]),
            ("×",  [0,0,0,0,0,1120,704,384,896,1600,1056,0,0,0,0,0]),
            ("−",  [0,0,0,0,0,0,0,2016,4064,0,0,0,0,0,0,0]),
            ("+",  [0,0,0,0,256,256,256,2016,4064,256,256,256,0,0,0,0]),
            ("=",  [0,0,0,0,0,0,2016,0,0,2016,0,0,0,0,0,0])
        ]
        // Compare against every digit, not just the digit expected at this position.
        let numerals: [(String, [UInt16])] = [
            ("0", [0,0,0,0,384,960,608,1632,1632,608,832,384,0,0,0,0]),
            ("1", [0,0,0,0,0,384,320,256,256,256,256,0,0,0,0,0]),
            ("2", [0,0,0,0,384,960,576,512,256,128,960,960,0,0,0,0]),
            ("3", [0,0,0,0,384,960,512,896,768,1536,832,384,0,0,0,0]),
            ("4", [0,0,0,0,256,768,896,576,576,992,768,0,0,0,0,0]),
            ("5", [0,0,0,0,896,960,64,960,1536,1536,960,384,0,0,0,0]),
            ("6", [0,0,0,0,384,704,64,992,1632,1600,960,384,0,0,0,0]),
            ("7", [0,0,0,0,960,960,768,256,384,128,192,0,0,0,0,0]),
            ("8", [0,0,0,0,384,576,576,960,576,1632,960,384,0,0,0,0]),
            ("9", [0,0,0,0,384,960,1632,1600,1984,1536,960,384,0,0,0,0])
        ]
        let width = CGFloat(image.width), height = CGFloat(image.height), side = width * 0.14
        let operators = ["÷", "×", "−", "+", "="]
        let keys = [("C", 0, 0), ("%", 1, 0)] + operators.enumerated().map { ($0.element, 2, $0.offset) }
        // Register crops to the standard portrait grid when OCR is within a few pixels.
        // The actual key color and glyph must still match on this frame.
        let origin = abs(top - 0.465) < 0.008 ? 0.465 : top
        let step = abs(dy - 0.105) < 0.001 ? 0.105 : dy
        func match(_ expected: String, _ column: Int, _ row: Int) -> MuseText? {
            let digit = expected.first?.isNumber == true
            let x = middle + CGFloat(column) * dx, y = origin + CGFloat(row) * step
            let rect = CGRect(x: x * width - side / 2, y: y * height - side / 2, width: side, height: side).integral
            guard let tile = image.cropping(to: rect) else { return nil }
            var pixels = [UInt8](repeating: 0, count: 16 * 16 * 4)
            let rendered = pixels.withUnsafeMutableBytes { bytes -> Bool in
                guard let context = CGContext(data: bytes.baseAddress, width: 16, height: 16,
                    bitsPerComponent: 8, bytesPerRow: 64, space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
                context.interpolationQuality = .high
                context.draw(tile, in: CGRect(x: 0, y: 0, width: 16, height: 16))
                return true
            }
            guard rendered else { return nil }
            var rows = [UInt16](repeating: 0, count: 16), background = 0
            for i in 0..<256 {
                let r = Int(pixels[i*4]), g = Int(pixels[i*4+1]), b = Int(pixels[i*4+2])
                if digit {
                    if min(r, g, b) > 125 { rows[i / 16] |= 1 << (i % 16) }
                    else if min(r, g, b) >= 28 && max(r, g, b) <= 68 { background += 1 }
                } else if column == 2 ? b > 95 : r > 145 {
                    rows[i / 16] |= 1 << (i % 16)
                } else if column == 2 ? r > 225 && (110...190).contains(g) && b < 50 :
                            (70...130).contains(r) && (70...130).contains(g) && (70...130).contains(b) {
                    background += 1
                }
            }
            guard background > 180 else { return nil }
            // OCR anchors jitter slightly, so permit one row of translation.
            let ranked = (digit ? numerals : shapes).map { label, shape in
                let distance = (-1...1).map { shift in
                    (1..<15).reduce(0) { sum, i in sum + (rows[i + shift] ^ shape[i]).nonzeroBitCount }
                }.min() ?? 256
                return (label, distance)
            }.sorted { $0.1 < $1.1 }
            let (label, distance) = ranked[0]
            let count = rows.reduce(0) { $0 + $1.nonzeroBitCount }
            if digit && (background < 200 || distance + 3 > ranked[1].1) { return nil }
            guard distance * 4 <= count, distance < ranked[1].1,
                  label == expected || (expected == "C" && label == "AC") else { return nil }
            return MuseText(label, CGRect(x: x - 0.05, y: y - dy * 0.21, width: 0.1, height: dy * 0.42))
        }
        let symbols = keys.compactMap { match($0.0, $0.1, $0.2) }
        if requireGrid && symbols.filter({ operators.contains($0.text) }).count < 3 { return [] }
        guard symbols.count >= 2 else { return symbols }
        let verified = digits.compactMap { match($0.0, $0.1, $0.2) }
        if requireGrid {
            let rows = Set(verified.map { Int((($0.center.y - origin) / step).rounded()) })
            guard verified.count >= 6, rows.count >= 3 else { return [] }
        }
        return symbols + verified
    }

    /// Read only the result strip, never a keypad button or Island reply.
    static func calculatorDisplay(in image: CGImage, seen: [MuseText], keys: [MuseText]) async -> String? {
        guard CalculatorDisplay.isKeypad(keys), image.height > image.width, !Task.isCancelled else { return nil }
        return await Task.detached(priority: .userInitiated) { () -> String? in
            let region = CalculatorDisplay.region
            let width = CGFloat(image.width), height = CGFloat(image.height)
            let rect = region.applying(CGAffineTransform(scaleX: width, y: height)).integral
            guard let strip = image.cropping(to: rect) else { return nil }
            var pixels = [UInt8](repeating: 0, count: 80 * 16)
            let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
                guard let context = CGContext(data: buffer.baseAddress, width: 80, height: 16,
                    bitsPerComponent: 8, bytesPerRow: 80, space: CGColorSpaceCreateDeviceGray(),
                    bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
                context.interpolationQuality = .high
                context.draw(strip, in: CGRect(x: 0, y: 0, width: 80, height: 16))
                return true
            }
            guard drawn else { return nil }
            let ink = pixels.indices.filter { pixels[$0] > 115 }
            guard let left = ink.map({ $0 % 80 }).min(), left > 0 else { return nil }
            let firstInk = CGFloat(left) / 80
            let line = seen.filter { region.contains($0.center) }
            if let read = CalculatorDisplay.read(line, firstInk: firstInk) { return read }
            guard line.count <= 1 else { return nil }
            // Vision often omits a lone zero or calls it a letter. Require the
            // actual zero shape and a blank remainder of the line in that case.
            if left >= 64, line.isEmpty || ["o", "O"].contains(line.first?.text ?? "") {
                let zero: [UInt16] = [0,0,0,0,0,896,1088,3168,2080,2080,3168,1088,896,0,0,0]
                var rows = [UInt16](repeating: 0, count: 16)
                for i in ink { rows[i / 80] |= 1 << (i % 80 - 64) }
                if rows.indices.reduce(0, { $0 + (rows[$1] ^ zero[$1]).nonzeroBitCount }) <= 3 { return "0" }
            }
            guard line.isEmpty else { return nil }
            let start = left >= 64 ? floor(width * 0.8) : 0
            let crop = CGRect(x: start, y: rect.minY, width: width - start, height: rect.height)
            guard let tile = image.cropping(to: crop) else { return nil }
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .fast
            request.usesLanguageCorrection = false
            request.recognitionLanguages = ["en-US"]
            do { try perform(request, on: tile) } catch { return nil }
            guard let items = request.results, items.count == 1,
                  let text = items[0].topCandidates(1).first, text.confidence >= 0.5 else { return nil }
            let b = items[0].boundingBox
            let box = CGRect(x: (start + b.minX * crop.width) / width,
                             y: (crop.minY + (1 - b.maxY) * crop.height) / height,
                             width: b.width * crop.width / width, height: b.height * crop.height / height)
            return CalculatorDisplay.read([MuseText(text.string, box)], firstInk: firstInk)
        }.value
    }

    private static func recognize(_ image: CGImage) throws -> [MuseText] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.automaticallyDetectsLanguage = true
        let supported = (try? request.supportedRecognitionLanguages()) ?? []
        let preferred = (Locale.preferredLanguages + ["ar", "ja"]).compactMap { wanted in
            supported.first { $0.split(separator: "-").first == wanted.split(separator: "-").first }
        }
        request.recognitionLanguages = (["en-US"] + preferred).reduce(into: [String]()) { list, language in
            if !list.contains(language) { list.append(language) }
        }
        try perform(request, on: image)
        return (request.results ?? []).compactMap { item in
            guard let best = item.topCandidates(1).first, best.confidence >= 0.3 else { return nil }
            let box = item.boundingBox
            return MuseText(best.string, CGRect(x: box.minX, y: 1 - box.maxY, width: box.width, height: box.height))
        }
    }

    private static func perform(_ request: VNRecognizeTextRequest, on image: CGImage) throws {
        // iOS refuses graphics work from an app that is behind another one, and Muse always works from there.
        for (stage, devices) in try request.supportedComputeStageDevices {
            let usable = devices.first { if case .neuralEngine = $0 { true } else { false } }
                ?? devices.first { if case .cpu = $0 { true } else { false } }
            if let usable { request.setComputeDevice(usable, for: stage) }
        }
        try VNImageRequestHandler(cgImage: image, orientation: .up).perform([request])
    }
}
