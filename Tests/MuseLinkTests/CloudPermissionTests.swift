import Foundation
import MuseLink
import Testing

struct CloudPermissionTests {
    private let guide = "skymuse.cloud.sawGuide"

    private func isolated(_ test: (UserDefaults) -> Void) throws {
        let suite = "CloudPermissionTests." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        test(defaults)
    }

    @Test func existingSelectionNeedsMatchingModelAndKey() throws {
        try isolated { defaults in
            defaults.set("OpenRouter", forKey: "skymuse.cloud.provider")
            defaults.set("openrouter/free", forKey: "skymuse.cloud.model.OpenRouter")
            let permission = CloudPermission(provider: .openRouter, defaults: defaults)
            #expect(permission.allows(model: "openrouter/free", hasKey: true))
            #expect(!permission.allows(model: "openrouter/free", hasKey: false))
            #expect(!permission.allows(model: "other/model", hasKey: true))
            #expect(!permission.allows(model: "openrouter/free ", hasKey: true))
        }
    }

    @Test func emptyModelCannotEnableSharing() throws {
        try isolated { defaults in
            let permission = CloudPermission(provider: .claude, defaults: defaults)
            permission.save(model: "")
            #expect(!permission.isSelected)
            defaults.set("Claude", forKey: "skymuse.cloud.provider")
            for value in ["", "  "] {
                defaults.set(value, forKey: "skymuse.cloud.model.Claude")
                #expect(!permission.allows(model: value, hasKey: true))
            }
        }
    }

    @Test func guideResetsOnlyForChangedSelection() throws {
        try isolated { defaults in
            let first = CloudPermission(provider: .claude, defaults: defaults)
            let next = CloudPermission(provider: .gemini, defaults: defaults)
            first.save(model: "one")
            defaults.set(true, forKey: guide)
            first.save(model: "one")
            #expect(defaults.bool(forKey: guide))
            first.save(model: "two")
            #expect(!defaults.bool(forKey: guide))
            #expect(!first.allows(model: "one", hasKey: true))
            defaults.set(true, forKey: guide)
            next.save(model: "two")
            #expect(!defaults.bool(forKey: guide))
            #expect(!first.allows(model: "two", hasKey: true))
            #expect(next.allows(model: "two", hasKey: true))
        }
    }

    @Test func revocationOnlyAffectsSelectedProviderAndRetainsModel() throws {
        try isolated { defaults in
            let active = CloudPermission(provider: .openAI, defaults: defaults)
            active.save(model: "one")
            defaults.set(true, forKey: guide)
            #expect(!CloudPermission(provider: .claude, defaults: defaults).revoke())
            #expect(defaults.bool(forKey: guide))
            #expect(active.isSelected)
            #expect(active.revoke())
            #expect(!active.revoke())
            #expect(!active.allows(model: "one", hasKey: true))
            #expect(defaults.object(forKey: guide) == nil)
            #expect(defaults.string(forKey: "skymuse.cloud.model.OpenAI API") == "one")
        }
    }
}
