import Foundation
import Testing
@testable import MuseLink

struct MuseSettlingTests {
    let action = Date(timeIntervalSince1970: 1000)
    let now = ContinuousClock.now
    let page = MuseGrid(cells: Array(repeating: 0, count: MuseGrid.columns * MuseGrid.rows))

    @Test func onlySecondMatchingFrameCanSettleImmediately() {
        var check = MuseSettling(after: action)
        let first = action.addingTimeInterval(0.15)
        #expect(check.observe(action, previous: .distantPast, at: now, grid: page) == false)
        #expect(check.observe(first, previous: action, at: now, grid: page) == false)
        #expect(check.observe(first, previous: action, at: now + .seconds(1), grid: page) == false)
        #expect(!check.eligible)
        #expect(check.observe(action.addingTimeInterval(0.3), previous: first, at: now + .seconds(1), grid: page) == true)
    }

    @Test func changedOrSkippedFramesRequireAnotherCheck() {
        var check = MuseSettling(after: action)
        let first = action.addingTimeInterval(0.2)
        let second = action.addingTimeInterval(0.3)
        let other = MuseGrid(cells: Array(repeating: 255, count: MuseGrid.columns * MuseGrid.rows))
        #expect(check.observe(first, previous: action, at: now, grid: page) == false)
        #expect(check.observe(second, previous: first, at: now, grid: other) == false)
        #expect(check.observe(action.addingTimeInterval(0.5), previous: action.addingTimeInterval(0.4), at: now, grid: other) == false)
        #expect(check.observe(first, previous: action, at: now + .seconds(1), grid: page) == false)
    }

    @Test func sparseFramesRequireBothTransportDelayAndQuietTime() {
        var check = MuseSettling(after: action)
        let late = action.addingTimeInterval(0.6)
        #expect(check.observe(late, previous: action, at: now, grid: page) == false)
        #expect(check.eligible)
        #expect(check.observe(late, previous: action, at: now + .milliseconds(499), grid: page) == false)
        #expect(check.observe(late, previous: action, at: now + .milliseconds(500), grid: page) == true)
    }
}

extension MuseSettlingTests {
    @Test func replyReadsFirstFreshFrameAfterLaunchDelay() {
        let window = MuseSettling.ReplyWindow(start: now, replyDeadline: now + .seconds(5))
        var check = MuseSettling(after: action)
        let late = action.addingTimeInterval(2.672)
        let resumed = now + .milliseconds(2672)
        #expect(!window.canReadUnsettled(at: resumed, frame: nil, check: check))
        #expect(check.observe(late, previous: action, at: resumed, grid: page) == false)
        #expect(window.canReadUnsettled(at: resumed, frame: late, check: check))
        #expect(!window.canReadUnsettled(at: resumed, frame: action, check: check))
        #expect(!window.canReadUnsettled(at: resumed, frame: nil, check: check))
        #expect(!window.canReadUnsettled(at: now + .milliseconds(3500), frame: late, check: check))
    }

    @Test func lastPollingIntervalIsObservedAndOCRTimeIsReserved() {
        let window = MuseSettling.ReplyWindow(start: now, replyDeadline: now + .milliseconds(4200))
        #expect(window.deadline == now + .milliseconds(2700))
        var check = MuseSettling(after: action)
        let frame = action.addingTimeInterval(2.49)
        let cutoff = now + .milliseconds(2500)
        #expect(check.observe(frame, previous: action, at: cutoff, grid: page) == false)
        #expect(!window.canReadUnsettled(at: cutoff - .milliseconds(1), frame: frame, check: check))
        #expect(window.canReadUnsettled(at: cutoff, frame: frame, check: check))
        #expect(!window.canReadUnsettled(at: window.deadline, frame: frame, check: check))
    }
}
