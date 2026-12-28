import Foundation

/// Exact Calculator key names, separate from clues such as "tap two plus three".
/// A malformed key sequence must not fall through to a partial model-generated plan.
enum AppleKeySequence: Equatable {
    case invalid
    case keys([String])

    private static let digits = ["zero", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine"]
    private static let buttons = [
        "addition": "+", "plus": "+", "add": "+", "+": "+",
        "subtraction": "−", "minus": "−", "subtract": "−", "-": "−", "−": "−",
        "multiplication": "×", "multiply": "×", "multiply by": "×", "times": "×", "×": "×", "*": "×",
        "division": "÷", "divide": "÷", "divide by": "÷", "divided by": "÷", "/": "÷", "÷": "÷",
        "equals": "=", "equal": "=", "=": "=",
        "all clear": "AC", "clear all": "AC", "ac": "AC", "a c": "AC",
        "clear": "C", "c": "C"
    ]

    static func parse(_ request: String) -> Self? {
        sequence(request)?.result
    }

    static func clauses(_ request: String) -> [String]? {
        guard let parsed = sequence(request), case .keys = parsed.result else { return nil }
        return parsed.clauses
    }

    private static func sequence(_ request: String) -> (result: Self, clauses: [String])? {
        let words = InkyRoutine.key(request)
            .replacing(#/\b(tap|press|click), +/#) { "\($0.1) " }
            .replacing(#/\bthen, +/#, with: "then ")
            .replacingOccurrences(of: #"^please "#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #",? (?:please|thanks|thank you)$"#, with: "", options: .regularExpression)
        let taps = words.replacingOccurrences(
            of: #"^(?:open|launch|in) (?:the )?calculator(?: app)?(?: *[,.;:] *| )(?:and )?(?:then[,.:;]? )?(?:please )?"#,
            with: "", options: .regularExpression)
        let namedApp = taps != words
        guard taps.range(of: #"^(?:tap|press|click) "#, options: .regularExpression) != nil else { return nil }
        let parts = taps
            .replacingOccurrences(of: #"\ba\. *c\b(?:\.(?= (?:button|key)\b|,))?"#, with: "ac", options: .regularExpression)
            .replacingOccurrences(
                of: #"(?: *[,.;:] *| )(?:and )?(?:then|next|after that|followed by|finally)(?: *[,.;:] *| )| *[,.;:] *(?:and )?| and | (?=(?:tap|press|click) )"#,
                with: "\n", options: .regularExpression)
            .components(separatedBy: "\n")
        var keys = [String]()
        var clauses = [String]()
        var special = false
        for part in parts {
            let name = part.replacingOccurrences(of: #"^(?:tap|press|click) (?:on )?"#, with: "", options: .regularExpression)
            clauses.append("tap " + name)
            let target = name
                .replacingOccurrences(of: #"^the "#, with: "", options: .regularExpression)
                .replacingOccurrences(of: #" (?:key|button)$"#, with: "", options: .regularExpression)
            let value = target.replacingOccurrences(of: #"^(?:number |digit |# ?)"#, with: "", options: .regularExpression)
            if let digit = digits.firstIndex(of: value) ?? (value.count == 1 ? Int(value) : nil) {
                keys.append(String(digit))
                special = special || value != target
            } else if let op = buttons[target.replacingOccurrences(of: #" (?:sign|symbol)$"#, with: "", options: .regularExpression)] {
                keys.append(op)
                special = true
            }
        }
        // Key names inside a longer unsupported clause still signal an attempted
        // Calculator sequence. Never silently drop that clause or split a decimal.
        let marker = taps.range(of: #"\b(?:tap|press|click) (?:on )?(?:the )?(?:(?:number|digit) (?:\d|zero|one|two|three|four|five|six|seven|eight|nine)\b|(?:addition|plus|minus|subtraction|multiply|multiplication|divide|division|equals?|all clear|ac)\b|[+×÷=−])"#,
                                options: .regularExpression) != nil
        if !special && !marker {
            // Plain digits, relative taps and arithmetic clues keep their existing planner.
            guard namedApp, !keys.isEmpty, keys.count != parts.count,
                  AppleArithmetic.digits(taps) == nil else { return nil }
        }
        guard keys.count == parts.count, (1...6).contains(keys.count),
              taps.range(of: #"[0-9][.,][0-9]"#, options: .regularExpression) == nil else { return (.invalid, []) }
        return (.keys(keys), clauses)
    }
}
