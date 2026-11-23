import Foundation
import GRDB
import OSLog

private let nextPromptLog = Logger(subsystem: "app.crewbase.mac", category: "next-prompt")

// MARK: - Settings (PRD 7.24)

/// An agent's own Suggest Next Prompt choice.
public enum NextPromptMode: String, Codable, Sendable, CaseIterable {
    /// Follow Settings › General.
    case `default`
    case on
    case off
}

/// Suggest Next Prompt: the global switch (Settings › General, on by default) and each agent's override
/// (Agent Settings). Stored as one JSON value under `NextPromptSettings.key`.
public struct NextPromptSettings: Codable, Sendable, Equatable {
    public static let key = "nextPrompt"

    public var enabled: Bool
    /// Agent id → its override; agents not listed follow `enabled`.
    public var agents: [String: NextPromptMode]

    public init(enabled: Bool = true, agents: [String: NextPromptMode] = [:]) {
        self.enabled = enabled
        self.agents = agents
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        agents = (try? c.decodeIfPresent([String: NextPromptMode].self, forKey: .agents)) ?? [:]
    }

    public func mode(agentId: String) -> NextPromptMode { agents[agentId] ?? .default }

    public func isOn(agentId: String) -> Bool {
        switch mode(agentId: agentId) {
        case .default: enabled
        case .on: true
        case .off: false
        }
    }

    public mutating func setMode(_ mode: NextPromptMode, agentId: String) {
        agents[agentId] = mode == .default ? nil : mode
    }
}

extension AppDatabase {
    public func nextPromptSettings() -> NextPromptSettings {
        (try? setting(NextPromptSettings.key, as: NextPromptSettings.self)) ?? NextPromptSettings()
    }

    public func saveNextPromptSettings(_ settings: NextPromptSettings) throws {
        try setSetting(NextPromptSettings.key, settings)
    }
}

// MARK: - Input

/// The repo state a coding chat's suggestion may use: its branch, uncommitted changes and open PR.
public struct NextPromptRepo: Sendable, Hashable {
    public var branch: String?
    public var uncommittedChanges: Bool
    public var prURL: String?

    public init(branch: String?, uncommittedChanges: Bool, prURL: String?) {
        self.branch = branch
        self.uncommittedChanges = uncommittedChanges
        self.prURL = prURL
    }

    /// Reads the branch and `git status` of a coding chat's working folder.
    public static func read(thread: ChatThread) -> NextPromptRepo? {
        guard thread.isCoding else { return nil }
        let dir = thread.worktreePath ?? thread.workDir ?? thread.projectPath
        let status = dir.flatMap { try? Worktree.git(["status", "--porcelain"], cwd: $0) }
        let branch = thread.branch ?? dir.flatMap(Worktree.currentBranch)
        return NextPromptRepo(branch: branch, uncommittedChanges: !(status ?? "").isEmpty, prURL: thread.prURL)
    }
}

/// What a suggestion call reads: only the last request, the reply's text and, for coding chats, the repo.
public struct NextPromptRequest: Sendable, Hashable {
    public var lastRequest: String
    public var reply: String
    public var repo: NextPromptRepo?

    public init(lastRequest: String, reply: String, repo: NextPromptRepo? = nil) {
        self.lastRequest = lastRequest
        self.reply = reply
        self.repo = repo
    }
}

// MARK: - Prompt and cleanup

public enum NextPrompt {
    /// The fast-model call's time limit. The PRD asks for 5 seconds, but most of a call is the CLI starting:
    /// `claude --safe-mode` took 3.3 to 6.1 s and `codex exec` 4.5 to 5.8 s end to end (2.1.330, 0.167), so
    /// 5 s dropped about a third of them. It runs after the reply either way.
    public static func timeout(for provider: ProviderID) -> TimeInterval { 8 }

    /// How long to wait after Claude's `result` for the CLI's own `prompt_suggestion`.
    public static let cliWait: TimeInterval = 8

    /// The most words a suggestion may have (the PRD's "about 12", with a little slack).
    public static let maxWords = 16

    /// Providers that get a fast-model call when their CLI supplies no suggestion.
    public static func fallbackModel(for provider: ProviderID) -> String? {
        switch provider {
        case .claude, .codex: provider.info.testModel
        case .gemini, .opencode: nil
        }
    }

    public static let instructions = """
        You predict the next message a person will type to their AI agent, right after the agent's latest \
        reply: the natural follow-up, such as a next step, a change, a check or a related request (for example \
        "Run the tests again", "Open a PR and merge it" or "Now make it handle negative numbers"). Write it as \
        the person would type it: short and direct, at most 12 words, in the language the person writes in. \
        Don't thank or praise the agent. Always output exactly one such message and nothing else: no quotes, \
        no labels, no explanation.
        """

    static let requestLimit = 2_000
    static let replyLimit = 4_000

    /// The user message of the call.
    public static func prompt(for request: NextPromptRequest) -> String {
        var parts = ["<last_request>\n\(clip(request.lastRequest, requestLimit, tail: false))\n</last_request>",
                     "<reply>\n\(clip(request.reply, replyLimit, tail: true))\n</reply>"]
        if let repo = request.repo {
            var lines: [String] = []
            if let branch = repo.branch { lines.append("Branch: \(branch)") }
            lines.append("Uncommitted changes: \(repo.uncommittedChanges ? "yes" : "no")")
            lines.append("Open pull request: \(repo.prURL ?? "none")")
            parts.append("<repo>\n\(lines.joined(separator: "\n"))\n</repo>")
        }
        parts.append("The person's next message:")
        return parts.joined(separator: "\n\n")
    }

    /// The text, cut to `limit` characters: its start, or its end when `tail` (a reply's end says most).
    private static func clip(_ text: String, _ limit: Int, tail: Bool) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > limit else { return trimmed }
        return tail ? "…" + String(trimmed.suffix(limit)) : String(trimmed.prefix(limit)) + "…"
    }

    /// One line the composer can show, or nil: quotes, labels and trailing chatter removed; empty, NONE and
    /// over-long answers dropped.
    public static func clean(_ raw: String?) -> String? {
        guard var text = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        text = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? text
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        for label in ["Next message:", "Next prompt:", "Suggestion:", "User:", "Person:"]
        where text.lowercased().hasPrefix(label.lowercased()) {
            text = String(text.dropFirst(label.count)).trimmingCharacters(in: .whitespaces)
        }
        let quotes: Set<Character> = ["\"", "'", "“", "”", "‘", "’", "`", "«", "»"]
        while let first = text.first, let last = text.last, text.count >= 2, quotes.contains(first), quotes.contains(last) {
            text = String(text.dropFirst().dropLast()).trimmingCharacters(in: .whitespaces)
        }
        if text.hasPrefix("- ") || text.hasPrefix("* ") { text = String(text.dropFirst(2)) }
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // "NONE", or a sentence explaining why the answer is NONE.
        guard !text.isEmpty, text.uppercased().trimmingCharacters(in: .punctuationCharacters) != "NONE",
              !text.split(whereSeparator: { !$0.isLetter }).contains("NONE") else { return nil }
        // "Thanks, that works. Now add tests" → "Now add tests".
        let praise = ["thanks", "thank you", "great", "perfect", "nice", "that works", "looks good", "awesome"]
        if let end = text.range(of: #"[.!] "#, options: .regularExpression), end.upperBound < text.endIndex,
           praise.contains(where: { text.lowercased().hasPrefix($0) }) {
            text = String(text[end.upperBound...])
        }
        // "Thanks, now add tests" → "Now add tests".
        for opener in ["Thanks, ", "Thank you, ", "Thanks! ", "Great, ", "Perfect, ", "Nice, "]
        where text.hasPrefix(opener) && text.count > opener.count {
            let rest = text.dropFirst(opener.count)
            text = rest.prefix(1).uppercased() + rest.dropFirst()
        }
        let words = text.split(whereSeparator: \.isWhitespace)
        guard words.count <= maxWords, text.count <= 140 else { return nil }
        return text
    }

    /// `claude --safe-mode -p … --output-format json`: no tools, settings, hooks, MCP or saved session.
    /// Safe mode starts in about 2.5 seconds instead of 6 (2.1.330).
    public static func claudeArguments(prompt: String, model: String) -> [String] {
        ["--safe-mode", "-p", prompt, "--output-format", "json", "--model", model,
         "--system-prompt", instructions, "--tools", "", "--setting-sources", "", "--strict-mcp-config",
         "--no-session-persistence"]
    }

    /// `codex exec --json --ephemeral` with the person's config, rules, apps and browser tools left out,
    /// no reasoning, and the instructions as the model instructions file.
    public static func codexArguments(prompt: String, model: String, instructionsFile: String) -> [String] {
        let escaped = instructionsFile.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        return ["exec", "--json", "--ephemeral", "--ignore-user-config", "--ignore-rules", "--skip-git-repo-check",
                "-s", "read-only", "-m", model, "-c", "model_reasoning_effort=\"none\"",
                "-c", "model_instructions_file=\"\(escaped)\"",
                "--disable", "apps", "--disable", "browser_use", "--disable", "computer_use", prompt]
    }
}

// MARK: - Fast-model call

/// Makes the one fast-model call behind a suggestion, on the agent's own account, and records it on the
/// Usage page (source `suggestion`). Any failure or timeout returns nil.
public struct NextPromptService: Sendable {
    let database: AppDatabase
    let detector: ProviderDetector
    let secrets: any SecretStore

    public init(database: AppDatabase, detector: ProviderDetector, secrets: any SecretStore = KeychainStore()) {
        self.database = database
        self.detector = detector
        self.secrets = secrets
    }

    /// - Parameters:
    ///   - agent: whose provider and account the call uses (a channel's lead).
    ///   - threadId: recorded on the run row (a channel's lead thread).
    public func suggest(agent: Agent, threadId: String, request: NextPromptRequest) async -> String? {
        guard let model = NextPrompt.fallbackModel(for: agent.provider) else { return nil }
        let provider = agent.provider
        let status = await detector.status(provider)
        guard let path = status.path else { return nil }
        let dir = database.paths.supportDir.appendingPathComponent("tmp/next-prompt", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        var caller = agent
        caller.model = model
        caller.effort = nil
        let account = try? database.resolveAccount(for: caller)
        let env = RunEnvironment.assemble(base: await detector.runEnvironment(), provider: provider, account: account,
                                          apiKey: secrets.apiKey(for: provider), agentId: nil)
        let prompt = NextPrompt.prompt(for: request)
        let args: [String]
        switch provider {
        case .codex:
            let file = dir.appendingPathComponent("instructions.md")
            if (try? String(contentsOf: file, encoding: .utf8)) != NextPrompt.instructions {
                try? NextPrompt.instructions.write(to: file, atomically: true, encoding: .utf8)
            }
            args = NextPrompt.codexArguments(prompt: prompt, model: model, instructionsFile: file.path)
        default:
            args = NextPrompt.claudeArguments(prompt: prompt, model: model)
        }

        let spaceName = try? agent.spaceId.flatMap { try database.space(id: $0)?.name }
        var record = RunRecord(agentId: agent.id, spaceId: agent.spaceId, threadId: threadId, accountId: account?.id,
                               source: .suggestion, provider: provider, model: model, agentName: agent.name,
                               spaceName: spaceName)
        let started = nowMillis()
        let output = try? await ProcessRunner.capture(path, args, env: env, cwd: dir,
                                                       timeout: NextPrompt.timeout(for: provider))
        let elapsed = nowMillis() - started

        var text: String?
        var error: String?
        switch provider {
        case .codex:
            var state = RunState()
            _ = CodexEventParser().consumeAll(output?.stdout ?? "", into: &state)
            text = state.error == nil ? state.text : nil
            error = state.error
            record.inputTokens = state.usage.input
            record.outputTokens = state.usage.output
            record.cacheRead = state.usage.cacheRead
            record.cacheWrite = state.usage.cacheWrite
            record.costUsd = state.costUsd
        default:
            let parsed = OneShotClaudeResult.parse(output?.stdout ?? "")
            text = parsed?.isError == false ? parsed?.text : nil
            error = parsed?.isError == true ? parsed?.text : nil
            record.inputTokens = parsed?.usage.input ?? 0
            record.outputTokens = parsed?.usage.output ?? 0
            record.cacheRead = parsed?.usage.cacheRead ?? 0
            record.cacheWrite = parsed?.usage.cacheWrite ?? 0
            record.costUsd = parsed?.costUsd ?? 0
        }
        let cleaned = NextPrompt.clean(text)
        let timedOut = Double(elapsed) >= NextPrompt.timeout(for: provider) * 1000 - 50
        if cleaned == nil, error == nil {
            error = timedOut ? "Timed out" : (output == nil ? "Couldn't start" : (text == nil ? "No reply" : nil))
        }
        nextPromptLog.info("Suggestion via \(provider.rawValue, privacy: .public):\(model, privacy: .public) in \(elapsed) ms: \(cleaned == nil ? "none" : "ok", privacy: .public) \(error ?? "", privacy: .public)")

        // A call that never reached the model costs nothing and isn't worth a Usage row.
        guard output != nil, record.inputTokens + record.outputTokens > 0 || cleaned != nil else { return cleaned }
        record.status = cleaned != nil || error == nil ? .done : .error
        record.error = cleaned == nil ? error : nil
        record.startedAt = started
        record.finishedAt = nowMillis()
        try? await database.writer.write { [record] db in try record.insert(db) }
        return cleaned
    }
}

extension AppDatabase {
    /// Saves a channel's suggestion on its latest reply (for the phone); false when a newer row came in.
    @discardableResult
    public func setChannelSuggestion(channelId: String, messageId: String, text: String) throws -> Bool {
        try writer.write { db in
            guard var message = try ChannelMessage.fetchOne(db, key: messageId),
                  let last = try ChannelMessage.filter(Column("channelId") == channelId)
                      .order(Column("createdAt").desc).fetchOne(db),
                  last.id == messageId else { return false }
            message.meta.suggestion = text
            try message.update(db)
            return true
        }
    }
}
