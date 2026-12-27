import Foundation

/// How long each kind of step takes in a session, to see what makes Muse slow. No words, names or pictures.
@MainActor
final class MuseTimes {
    struct Step: Codable, Equatable {
        var count = 0, total = 0.0, longest = 0.0
    }

    private(set) var steps: [String: Step] = [:]

    func add(_ name: StaticString, since start: ContinuousClock.Instant) {
        add(name, start.duration(to: .now) / .seconds(1))
    }

    func add(_ name: StaticString, _ passed: Double) {
        let step = steps["\(name)"] ?? Step()
        steps["\(name)"] = Step(count: step.count + 1, total: step.total + passed, longest: max(step.longest, passed))
    }

    func reset() { steps = [:] }
}

/// Sorts the moments without touch by how old the last picture was. That only hints at the cause: a late one points
/// to a slow or failed picture, a recent one to a change of app, a failed check or a picture that failed at once.
@MainActor
struct MuseDropouts {
    /// Pictures normally come several times a second.
    private static let late = 1.2
    let times: MuseTimes
    private var lastPicture: Date?
    private var lostAt: Date?
    private var wasLate = false

    init(times: MuseTimes) { self.times = times }

    mutating func note(isReady: Bool, picture: Date?, now: Date = .now) {
        if let picture, picture != lastPicture {
            if lostAt != nil {
                times.add("pictures during touch loss", 0)
            } else if let lastPicture {
                times.add("between pictures", picture.timeIntervalSince(lastPicture))
            }
            lastPicture = picture
        }
        if !isReady, lostAt == nil {
            lostAt = now
            wasLate = lastPicture.map { now.timeIntervalSince($0) > Self.late } ?? true
        } else if isReady, let lostAt {
            record(lostAt, now)
        }
    }

    /// One that lasts until the session ends counts too.
    mutating func finish(now: Date = .now) {
        if let lostAt { record(lostAt, now) }
    }

    private mutating func record(_ start: Date, _ end: Date) {
        let passed = end.timeIntervalSince(start)
        if wasLate { times.add("touch off, last picture late", passed) }
        else { times.add("touch off, last picture recent", passed) }
        lostAt = nil
    }
}
