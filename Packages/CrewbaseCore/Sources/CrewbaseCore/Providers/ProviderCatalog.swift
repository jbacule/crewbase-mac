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
    /// Environment variable that points the CLI at an account's config folder; nil when the provider
    /// has no multi-account support in Crewbase.
    public var accountEnv: String?
    /// Shown when the CLI is missing.
    public var installHint: String
    public var models: [ModelOption]
    public var defaultModel: String
    public var efforts: [String]

    /// The cheap model used by Test Connection.
    public var testModel: String {
        switch id {
        case .claude: "claude-haiku-5-5"
        case .codex: "gpt-6-luna"
        default: defaultModel
        }
    }

    /// Takes new user messages while a run works (PRD 7.25): Claude Code reads stream-json input from stdin
    /// between steps (checked on 2.1.330). `codex exec` (0.167) has no such input: `codex queue` stores a
    /// message for the thread, but a running `exec` never reads it. Gemini and OpenCode run once per prompt.
    public var liveInput: Bool { id == .claude }

    /// Codex does not report rate-limit usage in `exec --json` or `login status` (checked on 0.167.0).
    public var reportsRateLimits: Bool { id == .claude }

    public func modelName(_ id: String) -> String {
        models.first { $0.id == id }?.name ?? id
    }

    /// The model name without the provider's name in front ("Sonnet 5.5"), for tight spaces.
    public func shortModelName(_ id: String) -> String {
        let full = modelName(id)
        let prefix = name + " "
        guard full.hasPrefix(prefix), full.count > prefix.count else { return full }
        return String(full.dropFirst(prefix.count))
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
        accountEnv: "CLAUDE_CONFIG_DIR", installHint: "curl -fsSL https://claude.ai/install.sh | bash",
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
            accountEnv: "CODEX_HOME", installHint: "npm install -g @openai/codex",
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
            accountEnv: nil, installHint: "npm install -g @google/gemini-cli",
            models: [ModelOption(id: "default", name: "CLI Default")],
            defaultModel: "default", efforts: []
        ),
        .opencode: ProviderInfo(
            id: .opencode, name: "OpenCode", binary: "opencode", runtime: "OpenCode CLI",
            mode: .plainText, resumable: false, nativeSkills: false, apiKeyEnv: nil,
            accountEnv: nil, installHint: "npm install -g opencode-ai",
            models: [ModelOption(id: "default", name: "CLI Default")],
            defaultModel: "default", efforts: []
        ),
    ]
}
