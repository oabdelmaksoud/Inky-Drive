import Foundation

/// Each session keeps the period selected when it starts. Only requests,
/// commands, answers and explicit resumes renew a finite timeout.
public struct SharingTimeout {
    public enum Period: Int, CaseIterable, Sendable {
        case never = 0, one = 1, two = 2, five = 5, ten = 10, fifteen = 15, thirty = 30, hour = 60
    }

    public static let preferenceKey = "inky.listeningTimeoutMinutes"
    public static let defaultPeriod: Period = .never

    public static func savedPeriod(in defaults: UserDefaults = .standard) -> Period {
        guard let number = defaults.object(forKey: preferenceKey) as? NSNumber,
              CFGetTypeID(number) != CFBooleanGetTypeID(),
              let minutes = Int(exactly: number), let period = Period(rawValue: minutes) else {
            return defaultPeriod
        }
        return period
    }

    private let period: Period
    private var deadline: ContinuousClock.Instant?

    public init(period: Period = SharingTimeout.savedPeriod(), now: ContinuousClock.Instant = .now) {
        self.period = period
        activity(now: now)
    }

    public mutating func activity(now: ContinuousClock.Instant = .now) {
        guard period != .never else { return }
        deadline = now + .seconds(period.rawValue * 60)
    }

    /// Allow a sentence already underway to finish, even if the room stays noisy.
    public func expired(speaking: Bool, now: ContinuousClock.Instant = .now) -> Bool {
        guard let deadline else { return false }
        return now >= deadline + .seconds(speaking ? 30 : 0)
    }
}
