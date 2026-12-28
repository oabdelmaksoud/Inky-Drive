import Testing
@testable import MuseLink

struct AppleEverydayTests {
    @Test(arguments: [
        "Open Clock then tap Timers. How many hours and minutes?",
        "How much should I send to split the bill?",
        "When should I leave for my train?",
        "How many minutes are on the screen?",
        "My friends split the bill yesterday.",
        "How many hours and minutes are left on my timer?",
        "What was the last number?"
    ])
    func preservesPhoneAndConversationRouting(_ request: String) {
        #expect(!AppleEveryday.recognizes(request))
    }

    @Test func independentlyChecksSpokenQuestions() {
        for (question, value) in [
            ("If my train leaves at nine thirty and the walk takes twenty minutes and I need to arrive ten minutes early, what time should I leave?", "9:00"),
            ("When should we leave if our flight departs at 12:15 AM and our drive takes 45 minutes and we want to arrive 30 minutes early?", "11:00 PM the previous day"),
            ("How much does each person pay if we split ninety dollars three ways and add six dollars each?", "$36"),
            ("What is the cost per person if four friends split a fifty-dollar bill equally and each friend adds a three-dollar tip?", "$15.50"),
            ("If I split a $120 dinner bill equally between six people and add a $4 tip per person, how much does each person pay?", "$24"),
            ("How many hours and minutes are in one hundred and fifty minutes?", "2 hours and 30 minutes"),
            ("Convert 61 minutes into hours and minutes", "1 hour and 1 minute")
        ] {
            #expect(AppleEveryday.recognizes(question))
            #expect(AppleEveryday.checked(value, for: question) == value)
            #expect(AppleEveryday.checked("incorrect", for: question) == "Local calculation gives \(value).")
        }
    }

    @Test(arguments: [
        "How much does each person pay if we split $80 between 0 people and add $1 each?",
        "How much does each person pay if we split $80 between 3 people and add $1 each?",
        "How much does each person pay if we split $80 between 4 people and add $4 total?",
        "How much does each person pay if we split $80 between 4 people and add $1 each plus tax?",
        "Convert 123456789123456789123456789 minutes into hours and minutes",
        "Convert 45.5 minutes into hours and minutes",
        "When should I leave if my bus departs at 16:99 and the walk takes ten minutes and I need to arrive five minutes early?"
    ])
    func noCorrectionFromUnverifiedInput(_ request: String) {
        #expect(AppleEveryday.checked("model answer", for: request) == "model answer")
    }
}
