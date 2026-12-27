import CoreGraphics
import Testing
@testable import MuseLink

struct ScreenElementsTests {
    @Test func readsWhatTheConnectionHandsOver() throws {
        let text = "240\t0\t4\n"
            + "0\t0\t2\t3\t0.0\t0.0\t430.0\t932.0\t\tSettings\n"
            + "1\t9007199254740992\t40\t3\t16.0\t200.0\t398.0\t44.0\t1\tAirplane Mode\n"
            + "1\t1\t9\t1\t380.0\t60.0\t44.0\t44.0\t\tCompose\n"
            + "2\t262144\t49\t7\t10.0\t10.0\t100.0\t30.0\t\tSearch\n"
        let reading = try #require(ScreenReading(text))
        #expect(reading.seconds == 0.24)
        #expect(reading.end == .whole)
        #expect(reading.elements.map(\.kind) == [.other, .toggle, .button, .field])
        #expect(reading.elements[1].isOn == true)
        #expect(reading.elements[1].frame == CGRect(x: 16, y: 200, width: 398, height: 44))
        // Named, but not on the screen: nothing to tap.
        #expect(!reading.elements[2].isVisible)
        // Another process's element has no place on the screen yet.
        #expect(reading.elements[3].frame == nil)
        #expect(reading.elements[3].value.isEmpty)
    }

    @Test func aNameWithTabsStaysOneName() throws {
        let reading = try #require(ScreenReading("5\t1\t1\n0\t64\t48\t3\t\t\t\t\t\tTotal\t$12.00\n"))
        #expect(reading.end == .time)
        #expect(reading.elements == [ScreenElement(depth: 0, kind: .text, name: "Total\t$12.00", value: "", frame: nil,
                                                   isEnabled: true, isVisible: true, isFocused: false, isSelected: false)])
    }

    @Test func aButtonWithTheSwitchTraitIsASwitch() {
        #expect(ScreenReading.kind(1 << 53 | 1, 9) == .toggle)
        #expect(ScreenReading.kind(1, 9) == .button)
        #expect(ScreenReading.kind(1 << 53, 49) == .field)
    }

    @Test func brokenTextIsNoReading() {
        #expect(ScreenReading("") == nil)
        #expect(ScreenReading("abc\t0\t1\n") == nil)
        #expect(ScreenReading("5\t9\t0\n") == nil)
        #expect(ScreenReading("5\t5\t0\n")?.elements.isEmpty == true)
        #expect(ScreenReading("5\t0\t1\nnot an element\n")?.elements.isEmpty == true)
    }
}
