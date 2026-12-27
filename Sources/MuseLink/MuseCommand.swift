import CoreGraphics
import Foundation

public struct MuseCommandError: LocalizedError, Equatable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

/// The body of a `link.result`. It holds JSON values only and never changes after it is made.
public struct MuseReply: @unchecked Sendable {
    public let body: [String: Any]
    public static func ok(_ payload: [String: Any] = [:]) -> MuseReply {
        MuseReply(body: ["ok": true, "payload": payload])
    }
    public static func fail(_ error: String, _ payload: [String: Any]? = nil) -> MuseReply {
        var body: [String: Any] = ["ok": false, "error": error]
        if let payload { body["payload"] = payload }
        return MuseReply(body: body)
    }
    public var succeeded: Bool { body["ok"] as? Bool == true }
}

public enum MuseTarget: Equatable, Sendable {
    case point(x: Double, y: Double)
    case label(String, index: Int)
}

public enum MuseKey: String, CaseIterable, Sendable {
    case enter, backspace, escape, tab, space, up, down, left, right
    case selectAll = "cmd+a"
    case undo = "cmd+z"

    init?(name: String) {
        let folded = name.lowercased().filter { !$0.isWhitespace }
        switch folded {
        case "return": self = .enter
        case "delete": self = .backspace
        case "esc": self = .escape
        case "command+a": self = .selectAll
        case "command+z": self = .undo
        default: self.init(rawValue: folded)
        }
    }
}

public enum MuseSwipe: Equatable, Sendable {
    /// Which way the content is followed: `down` shows what is further down the page.
    case direction(Direction)
    case points(fromX: Double, fromY: Double, toX: Double, toY: Double)
    public enum Direction: String, Sendable {
        case down, up, left, right
        /// Start and end of the finger in 0...1 of the screen.
        public var path: (from: CGPoint, to: CGPoint) {
            switch self {
            case .down: (CGPoint(x: 0.5, y: 0.70), CGPoint(x: 0.5, y: 0.30))
            case .up: (CGPoint(x: 0.5, y: 0.30), CGPoint(x: 0.5, y: 0.70))
            case .left: (CGPoint(x: 0.72, y: 0.5), CGPoint(x: 0.28, y: 0.5))
            case .right: (CGPoint(x: 0.28, y: 0.5), CGPoint(x: 0.72, y: 0.5))
            }
        }
    }
}

public enum MuseCommand: Equatable, Sendable {
    case health
    case screen(image: Bool, upload: Bool)
    case tap(MuseTarget, double: Bool, holdSeconds: Double?)
    case type(String, into: MuseTarget?, clear: Bool, enter: Bool)
    case key(MuseKey)
    case swipe(MuseSwipe)
    case open(String)
    case home
    case back
    case run(MusePlan)

    public static func parse(_ name: String, _ params: [String: Any]) throws -> MuseCommand {
        let input = Input(params)
        switch name {
        case "device.health": return .health
        case "phone.screen":
            return .screen(image: try input.flag("include_image", default: false), upload: try input.flag("upload", default: false))
        case "phone.tap":
            guard let target = try input.target() else { throw MuseCommandError("give x and y, or a label") }
            let hold = try input.number("long_press_ms")
            if let hold, !(100...2000).contains(hold) { throw MuseCommandError("long_press_ms must be 100 to 2000") }
            let double = try input.flag("double", default: false)
            guard !(double && hold != nil) else { throw MuseCommandError("double and long_press_ms cannot be combined") }
            return .tap(target, double: double, holdSeconds: hold.map { $0 / 1000 })
        case "phone.type":
            let text = try input.text("text", limit: 4096)
            guard !text.unicodeScalars.contains(where: {
                [.control, .lineSeparator, .paragraphSeparator].contains($0.properties.generalCategory)
            }) else { throw MuseCommandError("text must be a single line") }
            return .type(text, into: try input.target(), clear: try input.flag("clear", default: false),
                         enter: try input.flag("enter", default: false))
        case "phone.key":
            guard let key = MuseKey(name: try input.text("key", limit: 40)) else {
                throw MuseCommandError("key must be one of " + MuseKey.allCases.map(\.rawValue).joined(separator: ", "))
            }
            return .key(key)
        case "phone.swipe": return .swipe(try input.swipe())
        case "phone.open": return .open(try input.text("name", limit: 80))
        case "phone.home": return .home
        case "phone.back": return .back
        case "phone.run":
            do { return .run(try PlanText.parse(try input.text("plan", limit: 4096))) }
            catch let error as PlanText.ParseError {
                throw MuseCommandError("plan line \(error.line): \(error.reason.rawValue)")
            }
        default: throw MuseCommandError("unknown command")
        }
    }

    private struct Input {
        let params: [String: Any]
        init(_ params: [String: Any]) { self.params = params }

        private func value(_ key: String) -> Any? { params[key].flatMap { $0 is NSNull ? nil : $0 } }

        func flag(_ key: String, default fallback: Bool) throws -> Bool {
            guard let raw = value(key) else { return fallback }
            guard let flag = raw as? Bool else { throw MuseCommandError("\(key) must be true or false") }
            return flag
        }

        func number(_ key: String) throws -> Double? {
            guard let raw = value(key) else { return nil }
            guard let number = raw as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(), number.doubleValue.isFinite else {
                throw MuseCommandError("\(key) must be a number")
            }
            return number.doubleValue
        }

        func text(_ key: String, limit: Int) throws -> String {
            guard let text = value(key) as? String, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw MuseCommandError("\(key) must be text")
            }
            guard text.utf8.count <= limit else { throw MuseCommandError("\(key) is too long") }
            return text
        }

        func target() throws -> MuseTarget? {
            let x = try number("x"), y = try number("y")
            if value("label") != nil {
                guard x == nil, y == nil else { throw MuseCommandError("give either x and y, or a label") }
                let index = try number("index") ?? 0
                guard (0...100).contains(index), index == index.rounded() else { throw MuseCommandError("index must be 0 or more") }
                return .label(try text("label", limit: 160), index: Int(index))
            }
            switch (x, y) {
            case (nil, nil): return nil
            case let (x?, y?): return .point(x: x, y: y)
            default: throw MuseCommandError("x and y go together")
            }
        }

        func swipe() throws -> MuseSwipe {
            let points = try ["from_x", "from_y", "to_x", "to_y"].map(number)
            if value("direction") != nil {
                guard points.allSatisfy({ $0 == nil }) else { throw MuseCommandError("give either a direction or points") }
                guard let direction = MuseSwipe.Direction(rawValue: try text("direction", limit: 10).lowercased()) else {
                    throw MuseCommandError("direction must be down, up, left or right")
                }
                return .direction(direction)
            }
            let given = points.compactMap { $0 }
            guard given.count == 4 else { throw MuseCommandError("give a direction, or from_x, from_y, to_x and to_y") }
            return .points(fromX: given[0], fromY: given[1], toX: given[2], toY: given[3])
        }
    }
}
