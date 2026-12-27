import Foundation

/// A check on model-proposed Calculator taps. This never issues phone actions.
enum AppleArithmetic {
    private static let numbers = [
        "zero", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine",
        "ten", "eleven", "twelve", "thirteen", "fourteen", "fifteen", "sixteen", "seventeen",
        "eighteen", "nineteen", "twenty", "twenty one", "twenty two", "twenty three",
        "twenty four", "twenty five", "twenty six", "twenty seven", "twenty eight", "twenty nine"
    ]

    static func digits(_ taps: String) -> [String]? {
        let clauses = InkyRoutine.key(taps).replacingOccurrences(
            of: #"\s*(?:[,.;]\s*(?:and\s+)?(?:then\s+)?|\s+and\s+(?:then\s+)?|\s+then\s+)"#,
            with: "\n", options: .regularExpression).split(separator: "\n")
        guard (1...8).contains(clauses.count) else { return nil }
        var result: [String] = []
        for clause in clauses {
            guard let match = clause.wholeMatch(of: #/(?:tap|press|click) (?:the )?(half of |square root of |double |twice )?([a-z0-9 -]+)/#) else { return nil }
            let operand = String(match.2).replacingOccurrences(of: "-", with: " ")
            guard let value = Int(operand) ?? numbers.firstIndex(of: operand), (0...81).contains(value) else { return nil }
            let digit: Int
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
            guard digit < 10 else { return nil }
            result.append(String(digit))
        }
        return result
    }
}
