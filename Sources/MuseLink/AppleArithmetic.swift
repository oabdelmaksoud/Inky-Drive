import Foundation

/// A check on model-proposed Calculator taps. This never issues phone actions.
enum AppleArithmetic {
    private static let numbers = [
        "zero", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine",
        "ten", "eleven", "twelve", "thirteen", "fourteen", "fifteen", "sixteen", "seventeen",
        "eighteen", "nineteen", "twenty", "twenty one", "twenty two", "twenty three",
        "twenty four", "twenty five", "twenty six", "twenty seven", "twenty eight", "twenty nine"
    ]

    /// Normalize speech connectors without putting computed answers in the model prompt.
    static func instructions(_ taps: String) -> [String]? {
        let text = InkyRoutine.key(taps)
        guard text.range(of: #"^(?:tap|press|click) "#, options: .regularExpression) != nil,
              text.range(of: #"[0-9][.,][0-9]"#, options: .regularExpression) == nil else { return nil }
        let joined = text.replacingOccurrences(
            of: #"(?:\s*[,.;:]\s*|\s+)(?:and\s+)?(?:then|next|after that|followed by|finally)(?:\s*[,.:;]\s*|\s+)"#,
            with: ", ", options: .regularExpression)
        let clauses = joined.replacingOccurrences(of: #"\s*(?:[,.;:]\s*|\s+and\s+)"#, with: "\n",
                                                  options: .regularExpression).components(separatedBy: "\n")
        guard (1...8).contains(clauses.count), !clauses.contains("") else { return nil }
        return clauses.map { clause in
            clause.range(of: #"^(?:tap|press|click) "#, options: .regularExpression) != nil ? clause : "tap " + clause
        }
    }

    private static func number(_ text: Substring) -> Int? {
        let operand = String(text)
        guard !operand.hasPrefix("-"), let value = Int(operand) ?? numbers.firstIndex(of: operand.replacingOccurrences(of: "-", with: " ")),
              (0...81).contains(value) else { return nil }
        return value
    }

    static func digits(_ taps: String) -> [String]? {
        guard let clauses = instructions(taps) else { return nil }
        var result: [String] = []
        for clause in clauses {
            let digit: Int
            if let pair = clause.wholeMatch(of: #/(?:tap|press|click) (?:the )?([a-z0-9 -]+?) (plus|minus|\+|−|-) ([a-z0-9 -]+)/#),
               let a = number(pair.1), let b = number(pair.3) {
                digit = pair.2 == "plus" || pair.2 == "+" ? a + b : a - b
            } else if let match = clause.wholeMatch(of: #/(?:tap|press|click) (?:the )?(half of |square root of |double |twice )?([a-z0-9 -]+)/#),
                      let value = number(match.2) {
                switch match.1 {
                case "half of ":
                    guard value.isMultiple(of: 2) else { return nil }
                    digit = value / 2
                case "square root of ":
                    guard let root = (0...9).first(where: { $0 * $0 == value }) else { return nil }
                    digit = root
                case "double ", "twice ": digit = value * 2
                default: digit = value
                }
            } else { return nil }
            guard (0...9).contains(digit) else { return nil }
            result.append(String(digit))
        }
        return result
    }
}
