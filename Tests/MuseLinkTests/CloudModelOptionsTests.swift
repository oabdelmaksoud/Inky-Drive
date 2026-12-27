import Testing
import MuseLink

struct CloudModelOptionsTests {
    @Test(arguments: CloudProvider.allCases)
    func suggestedAndCustomModels(_ provider: CloudProvider) throws {
        let models = provider.suggestedModels
        #expect(models.count >= 2)
        #expect(Set(models).count == models.count)
        for model in models {
            #expect(model.contains("/") == (provider == .openRouter))
            _ = try CloudMind(provider: provider, model: model, key: "mock")
            for other in CloudProvider.allCases where other != provider {
                #expect(!other.suggestedModels.contains(model))
                #expect(other.modelLabel(for: model) == model)
            }
        }
        let custom = provider == .openRouter ? "other/custom-model" : "custom-model"
        _ = try CloudMind(provider: provider, model: custom, key: "mock")
        #expect(provider.modelLabel(for: custom) == custom)
    }

    @Test(arguments: CloudProvider.allCases)
    func providerLabels(_ provider: CloudProvider) {
        let expected: [String] = switch provider {
        case .claude: ["Claude Haiku 5.5", "Claude Sonnet 5.6"]
        case .gemini: ["Gemini Helium", "Gemini 4 Neon"]
        case .openAI: ["GPT-6 Luna", "GPT-6.1 Terra"]
        case .openRouter: ["Auto · Free models only", "Anthropic · Claude Haiku 5.5", "Google · Gemini 4 Neon"]
        }
        #expect(provider.suggestedModels.map { provider.modelLabel(for: $0) } == expected)
    }
}
