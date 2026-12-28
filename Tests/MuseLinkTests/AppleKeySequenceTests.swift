import Testing
@testable import MuseLink

@Suite struct AppleKeySequenceTests {
    @Test(arguments: [
        "Open Calculator then tap eight then tap four then tap divide then tap three then tap equals",
        "Open Calculator then tap 8 then tap 4 then tap divide then tap 3 then tap equals",
        "In Calculator tap the number eight, then tap the number four, then tap the division sign, then tap the number three, then tap the equals sign.",
        "Please launch the Calculator app. Then, press 8, press 4, click /, tap 3 and then tap =.",
        "Tap 8 tap 4 tap ÷ tap 3 tap =",
        "In Calculator, please tap on eight, then tap on four, then tap divide by, then tap three, then tap equals.",
        "Tap eight, four, divide, three, equals."
    ])
    func wholeDivision(_ request: String) {
        #expect(AppleKeySequence.parse(request) == .keys(["8", "4", "÷", "3", "="]))
        #expect(AppleKeySequence.clauses(request)?.count == 5)
    }

    @Test func checksSpokenDigitIndependently() {
        let words = "In Calculator tap the addition sign, then tap the number six, then tap the equals sign."
        #expect(AppleKeySequence.parse(words) == .keys(["+", "6", "="]))
        #expect(AppleKeySequence.clauses(words) == ["tap the addition sign", "tap the number six", "tap the equals sign"])
        #expect(AppleKeySequence.parse("Tap the addition sign, then tap the number 6, then tap the equals sign") == .keys(["+", "6", "="]))
        #expect(AppleKeySequence.parse("Tap the multiplication sign then tap the number two then tap the number one then tap the equals sign") == .keys(["×", "2", "1", "="]))
        #expect(AppleKeySequence.parse("In Calculator, tap minus, tap 1 then tap = please.") == .keys(["−", "1", "="]))
        #expect(AppleKeySequence.parse("Tap the number zero.") == .keys(["0"]))
    }

    @Test func clearKeysAreDistinct() {
        for word in ["AC", "A C", "A.C.", "A. C.", "the A.C. button", "the all clear button", "clear all"] {
            #expect(AppleKeySequence.parse("In Calculator tap " + word) == .keys(["AC"]))
        }
        #expect(AppleKeySequence.parse("Tap C.") == .keys(["C"]))
        #expect(AppleKeySequence.parse("Tap clear") == .keys(["C"]))
    }

    @Test(arguments: [
        "Tap the addition sign then tap the number six or seven then tap equals",
        "In Calculator tap the number six then open Clock",
        "Open Calculator then tap eight then tap divide then",
        "In Calculator tap 8 then tap 4 then tap divide then tap",
        "Open Calculator tap 8 then tap 4 then tap ÷ (division sign) 3 = (equal sign)",
        "Tap 1.2 then tap equals", "Tap 84 then tap divide then tap 3 then tap equals",
        "Tap plus then tap 1 then tap 2 then tap 3 then tap 4 then tap 5 then tap equals",
        "Tap plus and tap 6 then tap equals then delete everything",
        "Tap the number six and seven or nine", "Tap plus and tap two minus one"
    ])
    func noPartialSequence(_ request: String) {
        #expect(AppleKeySequence.parse(request) == .invalid)
        #expect(AppleKeySequence.clauses(request) == nil)
    }

    @Test(arguments: [
        "Open Settings then tap General", "In Clock tap the number six", "Open Calculator",
        "Open Calculator then tap eight then tap four", "Tap 3", "Tap General then tap About",
        "Tap half of twelve then tap double two", "Tap two plus three", "Tap half of six then tap 4",
        "In Calculator, tap the number before five then tap the digit after six",
        "In Calculator, tap half of fourteen then tap five then tap eight minus four",
        "What happens when I tap plus?", "Don't tap AC"
    ])
    func otherPlanners(_ request: String) {
        #expect(AppleKeySequence.parse(request) == nil)
        #expect(AppleKeySequence.clauses(request) == nil)
    }
}
