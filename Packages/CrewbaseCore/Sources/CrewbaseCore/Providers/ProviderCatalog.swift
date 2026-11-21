import Foundation

/// The agent CLIs Crewbase can drive.
public enum ProviderID: String, Codable, Sendable, CaseIterable, Hashable, Identifiable {
    case claude, codex, gemini, opencode
    public var id: String { rawValue }
    public var info: ProviderInfo { ProviderInfo.all[self] ?? ProviderInfo.claude }
}

public enum OutputMode: Sendable {
    case streamJSON, jsonEvents, plainText
}

public struct ModelOption: Sendable, Hashable, Identifiable {
    public var id: String
    public var name: String
}

public struct ProviderInfo: Sendable, Hashable {
    public var id: ProviderID
    public var name: String
    public var binary: String
    public var runtime: String
    public var mode: OutputMode
    public var resumable: Bool
    public var nativeSkills: Bool
    public var apiKeyEnv: String?
    public var models: [ModelOption]
    public var defaultModel: String
    public var efforts: [String]

    public func modelName(_ id: String) -> String {
        models.first { $0.id == id }?.name ?? id
    }

    /// Keeps an effort valid when an agent moves to a provider with a different effort list.
    public func normalizedEffort(_ effort: String?) -> String? {
        guard !efforts.isEmpty else { return nil }
        if let effort, efforts.contains(effort) { return effort }
        return efforts.contains("medium") ? "medium" : efforts.first
    }

    static let claude = ProviderInfo(
        id: .claude, name: "Claude", binary: "claude", runtime: "Claude Code CLI",
        mode: .streamJSON, resumable: true, nativeSkills: true, apiKeyEnv: "ANTHROPIC_API_KEY",
        models: [
            ModelOption(id: "claude-opus-5-5", name: "Claude Opus 5.5"),
            ModelOption(id: "claude-sonnet-5-5", name: "Claude Sonnet 5.5"),
            ModelOption(id: "claude-haiku-5-5", name: "Claude Haiku 5.5"),
            ModelOption(id: "claude-fable-5-2", name: "Claude Fable 5.2"),
        ],
        defaultModel: "claude-sonnet-5-5",
        efforts: ["low", "medium", "high", "xhigh", "max"]
    )

    static let all: [ProviderID: ProviderInfo] = [
        .claude: claude,
        .codex: ProviderInfo(
            id: .codex, name: "ChatGPT", binary: "codex", runtime: "Codex CLI",
            mode: .jsonEvents, resumable: true, nativeSkills: false, apiKeyEnv: "OPENAI_API_KEY",
            models: [
                ModelOption(id: "gpt-6.2-sol", name: "GPT-6.2-Sol"),
                ModelOption(id: "gpt-6.2-astra", name: "GPT-6.2-Astra"),
                ModelOption(id: "gpt-6.1-terra", name: "GPT-6.1 Terra"),
                ModelOption(id: "gpt-6-luna", name: "GPT-6-Luna"),
            ],
            defaultModel: "gpt-6.2-sol",
            efforts: ["low", "medium", "high"]
        ),
        .gemini: ProviderInfo(
            id: .gemini, name: "Gemini", binary: "gemini", runtime: "Gemini CLI",
            mode: .plainText, resumable: false, nativeSkills: false, apiKeyEnv: "GEMINI_API_KEY",
            models: [ModelOption(id: "default", name: "CLI Default")],
            defaultModel: "default", efforts: []
        ),
        .opencode: ProviderInfo(
            id: .opencode, name: "OpenCode", binary: "opencode", runtime: "OpenCode CLI",
            mode: .plainText, resumable: false, nativeSkills: false, apiKeyEnv: nil,
            models: [ModelOption(id: "default", name: "CLI Default")],
            defaultModel: "default", efforts: []
        ),
    ]
}
