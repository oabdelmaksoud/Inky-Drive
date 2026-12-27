import Testing
@testable import MuseLink

struct AppleArithmeticTests {
    @Test func checksEveryClause() {
        #expect(AppleArithmetic.digits("Tap half of sixteen, then tap the square root of nine, then tap double three.") == ["8","3","6"])
        #expect(AppleArithmetic.digits("press twice 2 and click the square root of twenty-five") == ["4","5"])
        #expect(AppleArithmetic.digits("tap half of 10 then tap 5") == ["5","5"])
    }
    @Test(arguments: ["tap the square root of 21", "tap half of 15", "tap 3 then buy", "tap double 5", "tap -5", "tap 9223372036854775807"])
    func neverRoundsOrPartiallyInterprets(_ command: String) {
        #expect(AppleArithmetic.digits(command) == nil)
    }
}
