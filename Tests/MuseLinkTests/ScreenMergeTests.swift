import CoreGraphics
import Testing
@testable import MuseLink

struct ScreenMergeTests {
    private func element(_ name: String, _ kind: ScreenElement.Kind, _ frame: CGRect?, value: String = "", isVisible: Bool = true) -> ScreenElement {
        ScreenElement(depth: 1, kind: kind, name: name, value: value, frame: frame, isEnabled: true, isVisible: isVisible, isFocused: false, isSelected: false)
    }
    private func reading(_ elements: [ScreenElement], end: Int = 0) -> ScreenReading {
        var reading = ScreenReading("1\t\(end)\t0\n")!
        reading.elements = elements
        return reading
    }
    private func add(_ elements: [ScreenElement], end: Int = 0) -> ([MuseText], ScreenMerge.Outcome) {
        ScreenMerge.additions(to: texts, from: reading(elements, end: end), width: 400, height: 800)
    }
    /// A 400 x 800 screen with three texts that the picture and iOS agree on.
    private let texts = [MuseText("Notes", CGRect(x: 0.4, y: 0.08, width: 0.2, height: 0.03)),
                         MuseText("Shopping list", CGRect(x: 0.05, y: 0.2, width: 0.3, height: 0.03)),
                         MuseText("Ideas", CGRect(x: 0.05, y: 0.3, width: 0.2, height: 0.03))]
    private var agreeing: [ScreenElement] {
        [element("Notes", .text, CGRect(x: 150, y: 60, width: 100, height: 30)),
         element("Shopping list", .cell, CGRect(x: 0, y: 150, width: 400, height: 40)),
         element("Ideas", .cell, CGRect(x: 0, y: 230, width: 400, height: 40))]
    }

    @Test func aButtonThatShowsOnlyAnIconGetsItsName() {
        let (added, outcome) = add(agreeing + [element("New Note", .button, CGRect(x: 340, y: 740, width: 44, height: 44))])
        #expect(outcome == .added(1))
        #expect(added == [MuseText("New Note", CGRect(x: 0.85, y: 0.925, width: 0.11, height: 0.055))])
    }

    @Test func aSwitchSaysWhetherItIsOn() {
        let (added, _) = add(agreeing + [element("Airplane Mode", .toggle, CGRect(x: 320, y: 400, width: 60, height: 30), value: "0")])
        #expect(added.map(\.text) == ["Airplane Mode switch, off"])
        #expect(ScreenMerge.name(ofSwitch: "Airplane Mode switch, off") == "Airplane Mode")
        #expect(ScreenMerge.name(ofSwitch: "Airplane Mode") == nil)
    }

    @Test func onlyWhereThePictureShowsNoText() {
        // A button around a text, and a card as wide as the screen: both are already there as text, or no icon.
        let around = element("Open Ideas", .button, CGRect(x: 0, y: 230, width: 110, height: 40))
        let card = element("Promotion", .button, CGRect(x: 0, y: 500, width: 400, height: 80))
        #expect(add(agreeing + [around, card]).1 == .added(0))
    }

    @Test func aPageThatMovedIsLeftOut() {
        // Title in place, but the rows scrolled between the two reads.
        let scrolled = [agreeing[0], element("Shopping list", .cell, CGRect(x: 0, y: 230, width: 400, height: 40)),
                        element("Ideas", .cell, CGRect(x: 0, y: 310, width: 400, height: 40))]
        let (added, outcome) = add(scrolled + [element("Delete", .button, CGRect(x: 340, y: 40, width: 44, height: 44))])
        #expect(outcome == .disagreed)
        #expect(added.isEmpty)
    }

    @Test func tooLittleInCommonIsNotTrusted() {
        let compose = element("New Note", .button, CGRect(x: 340, y: 740, width: 44, height: 44))
        #expect(add([agreeing[0], compose]).1 == .disagreed)
        #expect(ScreenMerge.additions(to: texts, from: nil, width: 400, height: 800).1 == .nothing)
        // A read that stopped early may be missing what would have disagreed.
        #expect(add(agreeing + [compose], end: 1).1 == .nothing)
    }

    @Test func hiddenAndUnplacedElementsAreIgnored() {
        let hidden = element("Trash", .button, CGRect(x: 10, y: 740, width: 44, height: 44), isVisible: false)
        let unplaced = element("Q", .key, nil)
        let outside = element("More", .button, CGRect(x: 10, y: 900, width: 44, height: 44))
        #expect(add(agreeing + [hidden, unplaced, outside]).1 == .added(0))
    }

    @Test func whatThePictureShowsIsTappedBeforeWhatIsOnlyNamed() {
        let seen = [MuseText("Data Roaming", CGRect(x: 0.05, y: 0.5, width: 0.3, height: 0.03))]
        let named = [MuseText("Data Roaming switch, off", CGRect(x: 0.8, y: 0.2, width: 0.15, height: 0.04)),
                     MuseText("Roaming", CGRect(x: 0.8, y: 0.1, width: 0.1, height: 0.04))]
        #expect(MuseText.matches("Roaming", in: seen, thenNamed: named).map(\.text) == ["Roaming", "Data Roaming", "Data Roaming switch, off"])
        #expect(MuseText.matches("Data Roaming", in: seen, thenNamed: named).first == seen[0])
    }

    @Test func aNamedIconCanOnlyAddARefusal() {
        let safety = MuseSafety()
        let send = [MuseText("Send", CGRect(x: 0.85, y: 0.9, width: 0.1, height: 0.05))]
        #expect(safety.refusal(tapAt: CGPoint(x: 0.9, y: 0.92), onNamed: send) != nil)
        #expect(safety.refusal(tapAt: CGPoint(x: 0.3, y: 0.92), onNamed: send) == nil)
        #expect(safety.refusal(tapAt: CGPoint(x: 0.9, y: 0.92), onNamed: [MuseText("Compose", send[0].box)]) == nil)
        // After typing, a spot the picture shows no text for stays refused, whatever iOS calls it.
        #expect(safety.refusal(unlabeledTapAt: CGPoint(x: 0.9, y: 0.92), in: texts) != nil)
    }
}
