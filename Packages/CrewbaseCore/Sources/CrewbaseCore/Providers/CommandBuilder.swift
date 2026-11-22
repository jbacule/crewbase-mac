import Foundation

public struct RunCommandInput: Sendable {
    public var agent: Agent
    public var prompt: String
    public var systemPrompt: String
    public var resumeId: String?
    public var workspace: String
    /// Recent messages for providers without session resume, oldest first.
    public var history: [(role: MessageRole, content: String)]
    /// Off: Claude loads only project and local settings and no MCP servers of the person's own.
    public var useMyClaudeSetup: Bool
    /// `--mcp-config` JSON for Crewbase's tool server (Claude only).
    public var mcpConfig: String?
    /// Folders besides the workspace the agent may use (Shared and added folders), as `--add-dir`.
    public var addedDirs: [String]
    /// Folders the agent must not touch; Claude also gets `--disallowedTools` rules for them.
    public var excludedDirs: [String]
    /// Absolute paths of attached raster images. Codex gets them as `-i`; Claude reads them from the
    /// paths listed in the prompt.
    public var images: [String] = []

    public init(agent: Agent, prompt: String, systemPrompt: String, resumeId: String?, workspace: String,
                history: [(role: MessageRole, content: String)] = [], useMyClaudeSetup: Bool = false,
                mcpConfig: String? = nil, addedDirs: [String] = [], excludedDirs: [String] = []) {
        self.addedDirs = addedDirs
        self.excludedDirs = excludedDirs
        self.agent = agent
        self.prompt = prompt
        self.systemPrompt = systemPrompt
        self.resumeId = resumeId
        self.workspace = workspace
        self.history = history
        self.useMyClaudeSetup = useMyClaudeSetup
        self.mcpConfig = mcpConfig
    }
}

/// Builds CLI arguments per PRD 7.2, ported from reference/web/server/runner.js.
public enum CommandBuilder {
    public static let standardClaudeTools = ["mcp__crewbase", "Read", "Glob", "Grep", "WebSearch", "WebFetch",
                                             "Skill", "Write", "Edit"]

    public static func arguments(for input: RunCommandInput) -> [String] {
        let agent = input.agent
        switch agent.provider {
        case .claude:
            var args = ["-p", input.prompt, "--output-format", "stream-json", "--verbose",
                        "--include-partial-messages", "--model", agent.model,
                        "--append-system-prompt", input.systemPrompt]
            if let effort = agent.effort, !effort.isEmpty { args += ["--effort", effort] }
            if let mcp = input.mcpConfig { args += ["--mcp-config", mcp] }
            if !input.useMyClaudeSetup { args += ["--setting-sources", "project,local", "--strict-mcp-config"] }
            if agent.permission == .full {
                args += ["--permission-mode", "bypassPermissions"]
            } else {
                args += ["--permission-mode", "acceptEdits", "--allowedTools"] + standardClaudeTools
            }
            for dir in input.addedDirs { args += ["--add-dir", dir] }
            let deny = input.excludedDirs.flatMap(FolderAccess.claudeDenyRules(for:))
            if !deny.isEmpty { args += ["--disallowedTools"] + deny }
            if let resume = input.resumeId { args += ["--resume", resume] }
            return args

        case .codex:
            let first = input.resumeId == nil
            let text = first ? "<instructions>\n\(input.systemPrompt)\n</instructions>\n\n\(input.prompt)" : input.prompt
            var args = ["exec"]
            if !first { args.append("resume") }
            // `-i` takes several values; the next flag ends the list, so the images go before `--json`.
            for image in input.images { args += ["-i", image] }
            args += ["--json", "--skip-git-repo-check"]
            if !agent.model.isEmpty, agent.model != "default" { args += ["-m", agent.model] }
            if let effort = agent.effort, !effort.isEmpty { args += ["-c", "model_reasoning_effort=\"\(effort)\""] }
            if agent.permission == .full {
                args.append("--dangerously-bypass-approvals-and-sandbox")
            } else if first {
                args += ["-s", "workspace-write"]
            }
            if first {
                args += ["-C", input.workspace]
                for dir in input.addedDirs { args += ["--add-dir", dir] }
            } else if agent.permission != .full, !input.addedDirs.isEmpty {
                // `exec resume` has no --add-dir; the same writable roots go through the config override.
                let roots = input.addedDirs.map { "\"\($0.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\""))\"" }
                args += ["-c", "sandbox_workspace_write.writable_roots=[\(roots.joined(separator: ","))]"]
            }
            if let resume = input.resumeId { args.append(resume) }
            args.append(text)
            return args

        case .gemini, .opencode:
            let history = input.history.suffix(20).map { "\($0.role == .user ? "User" : "You"): \($0.content)" }
                .joined(separator: "\n\n")
            let text = "\(input.systemPrompt)\n\n"
                + (history.isEmpty ? "" : "## Conversation so far\n\(history)\n\n")
                + "## New message\n\(input.prompt)"
            if agent.provider == .gemini {
                // The workspace is Crewbase's own agent folder; headless runs fail in untrusted folders.
                var args = ["-p", text, "--skip-trust"]
                if agent.model != "default" { args += ["-m", agent.model] }
                if agent.permission == .full { args.append("--yolo") }
                return args
            }
            return ["run", text]
        }
    }
}

/// The client space an agent works in, as the system prompt shows it.
public struct SpacePromptContext: Sendable, Hashable {
    public var name: String
    public var brief: String
    public var memories: [String]

    public init(name: String, brief: String, memories: [String]) {
        self.name = name
        self.brief = brief
        self.memories = memories
    }
}

public enum SystemPromptBuilder {
    /// PRD 7.2 and 7.13: identity, date, workspace, the client brief (after the agent's title, before its
    /// instructions), instructions, the agent's memories, the client's shared memories, tool guidance
    /// and, for providers without native skills, skill bodies.
    public static func build(agent: Agent, workspace: String, memories: [String],
                             timeZone: TimeZone = .current, now: Date = Date(),
                             space: SpacePromptContext? = nil,
                             connectedApps: [String] = [], toolServerAvailable: Bool = false,
                             skills: [(name: String, body: String)] = [], sharedFolder: String? = nil) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US")
        formatter.timeZone = timeZone
        formatter.dateStyle = .full
        formatter.timeStyle = .short
        var parts: [String] = []
        parts.append("You are \(agent.name)\(agent.title.isEmpty ? "" : ", \(agent.title)"), an agent in Crewbase, a local workspace on the user's Mac.")
        if !agent.summary.isEmpty { parts.append("About you: \(agent.summary)") }
        parts.append("It is \(formatter.string(from: now)) (\(timeZone.identifier)).")
        parts.append("Your workspace folder is \(workspace). Save files you create there; the user sees them in the Library.")
        parts.append(contentsOf: folderLines(agent: agent, workspace: workspace, sharedFolder: sharedFolder))
        if let space {
            let brief = space.brief.trimmingCharacters(in: .whitespacesAndNewlines)
            parts.append("\n## Client: \(space.name)\n"
                         + (brief.isEmpty ? "You work for \(space.name). Keep this client's work separate from other clients." : brief))
        }
        if !agent.instructions.isEmpty { parts.append("\n## Instructions from the user\n\(agent.instructions)") }
        if !memories.isEmpty {
            parts.append("\n## What you remember about the user\n" + memories.map { "- \($0)" }.joined(separator: "\n"))
        }
        if let space, !space.memories.isEmpty {
            parts.append("\n## What you know about \(space.name)\n" + space.memories.map { "- \($0)" }.joined(separator: "\n"))
        }
        if agent.provider == .claude, toolServerAvailable {
            parts.append("\nWhen the user tells you a lasting preference or fact, or asks you to remember something, call the save_memory tool.")
            parts.append("You can look through your own other chats with the user: list_threads, search_threads and read_thread. When the user refers to something from another chat or thread, search there instead of guessing.")
            parts.append("To show the user a file you made (an image, chart, SVG, PDF or document), save it in your workspace and call attach_file with its path; it appears under your reply. You may react to the user's message with the react tool when an emoji says it better than words; use it sparingly.")
            if let space {
                parts.append("For lasting facts about \(space.name) (their product, people, rules or preferences), call save_space_memory instead, so every agent working for \(space.name) knows them. Use save_memory for facts about the user.")
            }
            if agent.computerUse {
                parts.append("\n## Computer Use\nYou can see and operate the user's Mac with the screenshot, list_apps, open_app, click, type, key and scroll tools. Take a screenshot first; click and scroll take pixel coordinates in the latest screenshot. Work only in the apps the user asked about, and never type passwords (password fields are refused). Before your first action in a run the user is asked to allow it; if they deny it, stop and ask what to do instead.")
            }
            if !connectedApps.isEmpty {
                parts.append("\n## Connected apps\nYou can use these apps through your crewbase tools (account in parentheses):\n"
                             + connectedApps.map { "- \($0)" }.joined(separator: "\n")
                             + "\nRead freely. Create, comment, post, move or draft only when the user asked. Gmail drafts are never sent.")
            }
        }
        parts.append("The chat shows Markdown: code blocks, tables, LaTeX math ($…$ and $$…$$), Mermaid diagrams in ```mermaid blocks, and images. When the user reacts to a message, you get a short note like \"Reacted 👍 to: …\"; acknowledge it in a few words at most.")
        if agent.showPlanFirst {
            parts.append("\n## Plans\nBefore a task with several steps (more than a quick answer or one small change), post a short numbered plan and wait for the user's go-ahead before you start.")
        }
        if !agent.provider.info.nativeSkills, !skills.isEmpty {
            parts.append("\n## Skills\nUse the matching skill when a request fits it.\n"
                         + skills.map { "### \($0.name)\n\($0.body)" }.joined(separator: "\n\n"))
        }
        return parts.joined(separator: "\n")
    }

    /// Shared and added folders the agent may use, and excluded folders it must not touch (PRD 7.3.4).
    static func folderLines(agent: Agent, workspace: String, sharedFolder: String?) -> [String] {
        var lines: [String] = []
        let added = FolderAccess.addedDirectories(shared: nil, extra: agent.extraFolders, workspace: workspace)
        if let sharedFolder {
            lines.append("Every agent can read and write the shared folder \(FolderAccess.normalized(sharedFolder)); put files there that other agents should see.")
        }
        if !added.isEmpty {
            lines.append("You may also use these folders: " + added.joined(separator: ", ") + ".")
        }
        let excluded = agent.excludedFolders.map(FolderAccess.normalized)
        if !excluded.isEmpty {
            lines.append("Off-limits: never read, list, search or change anything in these folders, even if asked: "
                         + excluded.joined(separator: ", ") + ". Say that the folder is excluded in your settings.")
        }
        return lines
    }
}
