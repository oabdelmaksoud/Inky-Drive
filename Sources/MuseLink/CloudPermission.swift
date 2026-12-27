import Foundation

/// The saved choice already records consent. Other providers can keep their model and key.
public struct CloudPermission {
    private static let choice = "skymuse.cloud.provider"
    private static let guide = "skymuse.cloud.sawGuide"
    private let provider: CloudProvider
    private let defaults: UserDefaults
    private var modelKey: String { "skymuse.cloud.model." + provider.rawValue }

    public init(provider: CloudProvider, defaults: UserDefaults = .standard) {
        self.provider = provider
        self.defaults = defaults
    }

    public var isSelected: Bool {
        defaults.string(forKey: Self.choice) == provider.rawValue
    }

    public func allows(model: String, hasKey: Bool) -> Bool {
        hasKey && isSelected && !model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && defaults.string(forKey: modelKey) == model
    }

    public func save(model: String) {
        guard !model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        guard !isSelected || defaults.string(forKey: modelKey) != model else { return }
        defaults.set(model, forKey: modelKey)
        defaults.set(provider.rawValue, forKey: Self.choice)
        defaults.removeObject(forKey: Self.guide)
    }

    @discardableResult
    public func revoke() -> Bool {
        guard isSelected else { return false }
        defaults.removeObject(forKey: Self.choice)
        defaults.removeObject(forKey: Self.guide)
        return true
    }
}
