public extension CloudProvider {
    private var presets: [(id: String, label: String)] {
        switch self {
        case .claude:
            [("claude-haiku-5-5", "Claude Haiku 5.5"), ("claude-sonnet-5-6", "Claude Sonnet 5.6")]
        case .gemini:
            [("gemini-helium", "Gemini Helium"), ("gemini-4-neon", "Gemini 4 Neon")]
        case .openAI:
            [("gpt-6-luna", "GPT-6 Luna"), ("gpt-6.1-terra", "GPT-6.1 Terra")]
        case .openRouter:
            [(OpenRouterFree.router, "Auto · Free models only"),
             ("anthropic/claude-haiku-5.5", "Anthropic · Claude Haiku 5.5"),
             ("google/gemini-4-neon", "Google · Gemini 4 Neon")]
        }
    }

    /// Picker suggestions only. CloudMind also accepts custom provider model IDs.
    var suggestedModels: [String] { presets.map(\.id) }

    func modelLabel(for id: String) -> String {
        if self == .openRouter, id != OpenRouterFree.router, OpenRouterFree.isFree(id) {
            return String(id.dropLast(":free".count)) + " · Free"
        }
        return presets.first { $0.id == id }?.label ?? id
    }
}
