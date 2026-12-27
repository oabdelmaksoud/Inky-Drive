import Foundation

/// A drawing in the shared image's pixel coordinates. Never interpreted as input.
struct ScreenInk: Equatable, Sendable {
    enum Shape: String, Sendable { case circle, box, arrow, line, pen }
    let shape: Shape
    let points: [CGPoint]

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.shape == rhs.shape && lhs.points.elementsEqual(rhs.points) { $0.x == $1.x && $0.y == $1.y }
    }

    // Reserve even malformed drawing tokens so they can't become spoken replies.
    static func isDrawing(_ body: [String: Any]) -> Bool {
        guard body["type"] as? String == "computer.ink" else { return false }
        let ink = body["ink"] as? [String: Any] ?? body
        let tool = ((ink["tool"] ?? body["tool"]) as? String)?.lowercased()
        if tool != "text1" && tool != "text" { return true }
        guard let text = (ink["text"] ?? body["text"]) as? String else { return false }
        return text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(7).lowercased() == "[[draw:"
    }

    static func parse(_ body: [String: Any]) -> ScreenInk? {
        guard body["type"] as? String == "computer.ink",
              body["ink"] == nil || body["ink"] is [String: Any] else { return nil }
        let ink = body["ink"] as? [String: Any] ?? body
        guard let tool = (ink["tool"] ?? body["tool"]) as? String else { return nil }
        if tool.lowercased() == "text1" || tool.lowercased() == "text" {
            guard let text = (ink["text"] ?? body["text"]) as? String,
                  text.utf8.count <= 8192 else { return nil }
            let token = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard token.prefix(7).lowercased() == "[[draw:", token.hasSuffix("]]") else { return nil }
            let parts = token.dropFirst(7).dropLast(2).split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2, let shape = Shape(rawValue: parts[0].lowercased()) else { return nil }
            let pairs = parts[1].split(separator: ";", maxSplits: 128, omittingEmptySubsequences: false)
            guard pairs.count <= 128 else { return nil }
            var points: [CGPoint] = []
            for pair in pairs {
                let xy = pair.split(separator: ",", omittingEmptySubsequences: false)
                guard xy.count == 2, let x = Double(xy[0].trimmingCharacters(in: .whitespaces)),
                      let y = Double(xy[1].trimmingCharacters(in: .whitespaces)) else { return nil }
                points.append(CGPoint(x: x, y: y))
            }
            return validated(shape, points)
        }

        let name = tool.lowercased()
        guard let shape = Shape(rawValue: ["rectangle":"box", "rect":"box", "ellipse":"circle"][name] ?? name) else { return nil }
        if let raw = ink["points"] {
            guard let pairs = raw as? [Any], (2...128).contains(pairs.count) else { return nil }
            let points = pairs.compactMap(point)
            guard points.count == pairs.count else { return nil }
            return validated(shape, points)
        }
        if let start = point(ink["start"]), let end = point(ink["end"]) {
            return validated(shape, [start, end])
        }
        guard let x = number(ink["x"] ?? ink["x1"]), let y = number(ink["y"] ?? ink["y1"]) else { return nil }
        let start = CGPoint(x: x, y: y)
        if let x2 = number(ink["x2"]), let y2 = number(ink["y2"]) {
            return validated(shape, [start, CGPoint(x: x2, y: y2)])
        }
        guard shape == .box || shape == .circle,
              let width = number(ink["width"]), let height = number(ink["height"]) else { return nil }
        return validated(shape, [start, CGPoint(x: x + width, y: y + height)])
    }

    private static func number(_ raw: Any?) -> Double? {
        // JSONSerialization also bridges booleans to NSNumber.
        guard let n = raw as? NSNumber, String(cString: n.objCType) != "c",
              (0...4096).contains(n.doubleValue) else { return nil }
        return n.doubleValue
    }

    private static func point(_ raw: Any?) -> CGPoint? {
        if let xy = raw as? [Any], xy.count == 2, let x = number(xy[0]), let y = number(xy[1]) {
            return CGPoint(x: x, y: y)
        }
        guard let xy = raw as? [String: Any], let x = number(xy["x"]), let y = number(xy["y"]) else { return nil }
        return CGPoint(x: x, y: y)
    }

    private static func validated(_ shape: Shape, _ points: [CGPoint]) -> ScreenInk? {
        guard (2...(shape == .pen ? 128 : 2)).contains(points.count),
              points.allSatisfy({ (0...4096).contains($0.x) && (0...4096).contains($0.y) }),
              points.contains(where: { $0.x != points[0].x || $0.y != points[0].y }) else { return nil }
        if shape == .circle || shape == .box {
            guard points[0].x != points[1].x, points[0].y != points[1].y else { return nil }
        }
        return ScreenInk(shape: shape, points: points)
    }
}
