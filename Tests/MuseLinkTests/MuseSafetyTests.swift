import CoreGraphics
import Testing
@testable import MuseLink

private func text(_ value: String, x: Double = 0.4, y: Double, w: Double = 0.2, h: Double = 0.02) -> MuseText {
    MuseText(value, CGRect(x: x, y: y, width: w, height: h))
}

@Suite struct MuseSafetyTests {
    let safety = MuseSafety()

    @Test(arguments: ["Send", "Delete Account", "Buy Now", "Pay $12.00", "SIGN OUT", "Place Order", "OK", "Yes", "Get",
                      "Don’t Allow", "削除", "送信する", "إرسال", "Confirm", "Log Out", "Enter Passcode",
                      "Subscribe for $9.99 per month", "Delete 3 Photos from iCloud Library", "Yes, delete my account permanently",
                      "Yes, I want to permanently delete my account now", "Clear History and Website Data", "اشترِ الآن",
                      "Move to Trash", "Unsend", "Book", "Deactivate account", "تسجيل الخروج", "رد", "نشر", "إزالة"])
    func protectedLabels(_ label: String) {
        #expect(safety.refusal(tapOn: label) != nil)
    }

    @Test(arguments: ["Settings", "Battery", "Sender", "Payment history", "Together", "Shared with You", "Postcards", "Okinawa",
                      "Tap here to see how to send a message to friends", "General >", "7", "Books", "Pinned", "وردة"])
    func ordinaryLabels(_ label: String) {
        #expect(safety.refusal(tapOn: label) == nil)
    }

    @Test func coordinatesCannotGetAroundTheList() {
        let screen = [text("Delete Account", y: 0.5), text("General", y: 0.2)]
        #expect(safety.refusal(tapAt: CGPoint(x: 0.5, y: 0.51), in: screen) != nil)
        // The row belongs to its only text, so its empty end counts too.
        #expect(safety.refusal(tapAt: CGPoint(x: 0.95, y: 0.51), in: screen) != nil)
        // Just above the words is still the button.
        #expect(safety.refusal(tapAt: CGPoint(x: 0.5, y: 0.485), in: screen) != nil)
        #expect(safety.refusal(tapAt: CGPoint(x: 0.5, y: 0.21), in: screen) == nil)
    }

    @Test func aNeighbourInTheSameRowStaysUsable() {
        let screen = [text("Cancel", x: 0.05, y: 0.9, w: 0.15), text("Delete", x: 0.75, y: 0.9, w: 0.15)]
        #expect(safety.refusal(tapAt: CGPoint(x: 0.12, y: 0.91), in: screen) == nil)
        #expect(safety.refusal(tapAt: CGPoint(x: 0.82, y: 0.91), in: screen) != nil)
    }

    @Test func returnAndPasswordsAreProtected() {
        #expect(safety.refusalForReturn() != nil)
        #expect(safety.refusalForTyping(in: [text("Password", y: 0.4)]) != nil)
        #expect(safety.refusalForTyping(in: [text("CVV", y: 0.4)]) != nil)
        for prompt in ["PIN", "Card PIN", "Enter SIM PIN", "Enter your 6-digit PIN", "Security code", "Enter your password to continue signing in", "رمز التحقق"] {
            #expect(safety.refusalForTyping(in: [text(prompt, y: 0.4)]) != nil, "\(prompt)")
        }
        for ordinary in ["Search", "Pin chat", "Shopping list"] {
            #expect(safety.refusalForTyping(in: [text(ordinary, y: 0.4)]) == nil, "\(ordinary)")
        }
    }

    @Test func aLongSidewaysSwipeIsProtected() {
        #expect(safety.refusal(swipeFrom: CGPoint(x: 0.9, y: 0.4), to: CGPoint(x: 0.1, y: 0.4), in: []) != nil)
        #expect(MuseSafety(allowsSensitive: true).refusal(swipeFrom: CGPoint(x: 0.9, y: 0.4), to: CGPoint(x: 0.1, y: 0.4), in: []) == nil)
        for direction in [MuseSwipe.Direction.up, .down, .left, .right] {
            #expect(safety.refusal(swipeFrom: direction.path.from, to: direction.path.to, in: []) == nil)
        }
    }

    @Test func aSwipeCannotPressAProtectedButton() {
        let screen = [text("Send", y: 0.5)]
        let start = CGPoint(x: 0.45, y: 0.51)
        // On the spot, along a wide button, and just off its edge.
        for end in [CGPoint(x: 0.451, y: 0.51), CGPoint(x: 0.8, y: 0.51), CGPoint(x: 0.45, y: 0.58)] {
            #expect(safety.refusal(swipeFrom: start, to: end, in: screen) != nil)
        }
        // Scrolling a page that happens to have the button under the finger still works.
        #expect(safety.refusal(swipeFrom: start, to: CGPoint(x: 0.45, y: 0.2), in: screen) == nil)
        #expect(MuseSafety(allowsSensitive: true).refusal(swipeFrom: start, to: start, in: screen) == nil)
    }

    @Test func aBareSendArrowIsProtectedAfterTyping() {
        let screen = [text("See you at 8", x: 0.15, y: 0.6, w: 0.3), text("Search", x: 0.1, y: 0.1)]
        #expect(safety.refusal(unlabeledTapAt: CGPoint(x: 0.93, y: 0.61), in: screen) != nil)
        #expect(safety.refusal(unlabeledTapAt: CGPoint(x: 0.2, y: 0.11), in: screen) == nil)
        #expect(MuseSafety(allowsSensitive: true).refusal(unlabeledTapAt: CGPoint(x: 0.93, y: 0.61), in: screen) == nil)
    }

    @Test func aPlanIsRefusedBeforeItsFirstStep() throws {
        let plan = try PlanText.parse("ADVPILOT 1; OPEN Mail; TAP Newsletter | Delete; SEE Inbox; END")
        #expect(safety.refusal(of: plan) != nil)
        #expect(safety.refusal(of: try PlanText.parse("ADVPILOT 1; TYPE hi; ENTER; SEE hi; END")) != nil)
        #expect(safety.refusal(of: try PlanText.parse("ADVPILOT 1; OPEN Settings; TAP Battery; SEE Low Power Mode; END")) == nil)
    }

    @Test func theOwnerCanAllowThem() throws {
        let open = MuseSafety(allowsSensitive: true)
        #expect(open.refusal(tapOn: "Send") == nil)
        #expect(open.refusal(tapAt: CGPoint(x: 0.5, y: 0.51), in: [text("Send", y: 0.5)]) == nil)
        #expect(open.refusalForReturn() == nil)
        #expect(open.refusalForTyping(in: [text("Password", y: 0.4)]) == nil)
        #expect(open.refusal(of: try PlanText.parse("ADVPILOT 1; TAP Send; SEE Sent; END")) == nil)
    }
}
