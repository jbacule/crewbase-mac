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
    /// Claude: `--prompt-suggestions`, so the CLI writes its own next-prompt suggestion after the reply.
    public var promptSuggestions = false
    /// Claude: the prompt goes to stdin as stream-json (`ClaudeStreamInput`), which stays open so messages
    /// sent while the run works reach it between steps (PRD 7.25).
    public var streamInput = false
    /// Developer agents in Auto Mode: the executable Claude Code runs as its `PreToolUse` hook
    /// (`PermissionHook`), so Crewbase's rules still apply.
    public var permissionHook: String?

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
    public static let noAttributionSettings = #"{"includeCoAuthoredBy":false,"attribution":{"commit":"","pr":""}}"#
    public static let standardClaudeTools = ["mcp__crewbase", "Read", "Glob", "Grep", "WebSearch", "WebFetch",
                                             "Skill", "Write", "Edit"]
    /// Claude's todo tools, which Developer runs turn on (`CLAUDE_CODE_ENABLE_TODO_TOOLS`) for the plan checklist.
    /// Turns on Codex's update_plan tool, which `codex exec` (0.167) leaves out by default.
    public static let codexPlanToolConfig = "tools.update_plan={enabled=true}"
    public static let planClaudeTools = ["TaskCreate", "TaskUpdate", "TaskList", "TaskGet", "TodoWrite"]
    /// Secret `.env` files no tool may change; templates (`.env.example`) stay editable.
    public static let envDenyRules: [String] = [".env", ".env.local", ".env.*.local", ".env.development",
                                                ".env.production", ".env.staging", ".env.test"]
        .flatMap { name in ["Edit(**/\(name))", "Write(**/\(name))"] }

    /// `--settings` for Developer and Full Access runs: no attribution, and Auto Mode's permission hook.
    static func settings(hook: String?) -> String {
        guard let hook,
              var object = try? JSONSerialization.jsonObject(with: Data(noAttributionSettings.utf8)) as? [String: Any]
        else { return noAttributionSettings }
        object["hooks"] = PermissionHook.settings(executable: hook)
        let data = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }

    public static func arguments(for input: RunCommandInput) -> [String] {
        let agent = input.agent
        switch agent.provider {
        case .claude:
            // Stream input: the prompt is the first stdin line; `--replay-user-messages` echoes each one back
            // when the CLI reads it, so a message sent mid-run shows where the agent picked it up.
            var args = input.streamInput
                ? ["-p", "--input-format", "stream-json", "--replay-user-messages"]
                : ["-p", input.prompt]
            args += ["--output-format", "stream-json", "--verbose",
                        "--include-partial-messages", "--model", agent.model,
                        "--append-system-prompt", input.systemPrompt]
            if let effort = agent.effort, !effort.isEmpty { args += ["--effort", effort] }
            // Claude Code signs commits and PRs by default; Crewbase's coding agents never add attribution.
            if agent.permission != .standard { args += ["--settings", CommandBuilder.settings(hook: input.permissionHook)] }
            if let mcp = input.mcpConfig { args += ["--mcp-config", mcp] }
            if !input.useMyClaudeSetup { args += ["--setting-sources", "project,local", "--strict-mcp-config"] }
            switch agent.permission {
            case .full:
                args += ["--permission-mode", "bypassPermissions"]
            case .developer:
                // Commands and writes outside the allowed tools go through Crewbase's permission tool,
                // which runs safe ones at once and asks the person about the rest (PRD 7.18). In Auto Mode,
                // Claude Code's classifier decides first; what it would still ask about reaches the same tool.
                args += ["--permission-mode", agent.autoMode ? "auto" : "acceptEdits", "--allowedTools"]
                    + standardClaudeTools + planClaudeTools
                if input.mcpConfig != nil { args += ["--permission-prompt-tool", CommandApprovalTools.claudeName] }
            case .standard:
                args += ["--permission-mode", "acceptEdits", "--allowedTools"] + standardClaudeTools
            }
            for dir in input.addedDirs { args += ["--add-dir", dir] }
            var deny = input.excludedDirs.flatMap(FolderAccess.claudeDenyRules(for:))
            // Auto mode approves edits in the project without asking Crewbase's permission tool, which is
            // where `.env` writes are refused; deny rules hold in every mode.
            if agent.permission == .developer, agent.autoMode { deny += CommandBuilder.envDenyRules }
            if !deny.isEmpty { args += ["--disallowedTools"] + deny }
            if let resume = input.resumeId { args += ["--resume", resume] }
            if input.promptSuggestions { args.append("--prompt-suggestions") }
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
            // Developer: commands may reach the network (installs, git push), still inside the sandbox.
            if agent.permission == .developer { args += ["-c", "sandbox_workspace_write.network_access=true"] }
            // `codex exec` leaves out its update_plan tool unless asked; coding agents use it for the plan
            // checklist (`todo_list` items).
            if agent.permission != .standard { args += ["-c", CommandBuilder.codexPlanToolConfig] }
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

/// Claude Code's stream-json input: one user message per line (PRD 7.25).
public enum ClaudeStreamInput {
    /// A user message line. The CLI echoes `uuid` back on the replayed message once it reads it.
    public static func line(_ text: String, uuid: String) -> Data {
        let message: [String: Any] = [
            "type": "user", "uuid": uuid,
            "message": ["role": "user", "content": [["type": "text", "text": text]]],
        ]
        var data = (try? JSONSerialization.data(withJSONObject: message)) ?? Data()
        data.append(0x0A)
        return data
    }
}

/// The repo a coding run works in, as the system prompt shows it (PRD 7.18).
public struct CodingPromptContext: Sendable, Hashable {
    public var workDir: String
    public var projectName: String
    public var branch: String?
    public var baseBranch: String?
    public var isWorktree: Bool
    /// The channel a handed-off coding chat reports back to.
    public var handoffChannel: String?
    /// Developer agents are asked to keep a plan with their todo tool, shown as the chat's plan checklist.
    public var keepsPlan: Bool

    public init(workDir: String, projectName: String, branch: String? = nil, baseBranch: String? = nil,
                isWorktree: Bool = false, handoffChannel: String? = nil, keepsPlan: Bool = false) {
        self.keepsPlan = keepsPlan
        self.workDir = workDir
        self.projectName = projectName
        self.branch = branch
        self.baseBranch = baseBranch
        self.isWorktree = isWorktree
        self.handoffChannel = handoffChannel
    }

    public static let planLine = "- Plan checklist: the person follows your progress on a live checklist built from your todo tool. When a task needs three or more steps (most coding tasks: read, change, test, commit), your first action is to create the plan: in Claude Code call TaskCreate once per step (load TaskCreate and TaskUpdate with ToolSearch `select:TaskCreate,TaskUpdate` if they're deferred; older versions have TodoWrite); in Codex call update_plan. Keep 3 to 7 short steps. Then mark each step in progress with TaskUpdate when you start it and completed when it's done. Skip the plan only for a quick answer or a one-line change."

    public var promptSection: String {
        var place = "You code in the git repo \(projectName) at \(workDir)"
        if isWorktree, let branch {
            place += ", a worktree on branch `\(branch)`" + (baseBranch.map { " made from `\($0)`" } ?? "")
                + ". Commit to this branch and don't switch branches."
        } else if let branch {
            place += ", the main checkout on `\(branch)`. Stay on this branch unless the person asks."
        } else {
            place += "."
        }
        var lines = ["\n## Coding", place, "How to work:",
            "- Work only in this repo. Don't read or change other repositories or worktrees, even beside this one; another agent may be working there.",
            "- Read the repo's CLAUDE.md, AGENTS.md or CONTRIBUTING first when there is one; its rules win over these.",
            CodingPromptContext.planLine,
            "- Make the change, then build and run the tests before you say it works. Say what you ran and the result.",
            "- For a UI change, run the app and look at the result. For web, start the dev server with start_dev_server (not in the background yourself), check pages with preview_page, then show the screenshot with attach_file. For Mac or iOS apps, build and run them and use a screenshot.",
            "- Commit with Conventional Commits: `type(scope): description`, imperative, lowercase, no trailing period, about 72 characters. Never add AI attribution or Co-Authored-By lines to commits or PRs.",
            "- Push and open the PR with `gh pr create` when the task asks for it. Pushing, opening or merging PRs, deleting files and anything outside the project show the person an Allow card automatically: just run the command. If it's denied, stop and ask.",
            "- Never read or change .env files; tell the person the variable to set instead.",
            "- End with a short summary: what changed, what you checked, and the branch or PR link."]
        if !keepsPlan { lines.removeAll { $0 == CodingPromptContext.planLine } }
        if let handoffChannel {
            lines.append("- The channel lead of \(handoffChannel) handed you this work. Your final message is posted there as your report, so keep it short and complete.")
        }
        return lines.joined(separator: "\n")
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
                             skills: [(name: String, body: String)] = [], sharedFolder: String? = nil,
                             coding: CodingPromptContext? = nil) -> String {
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
        if let coding { parts.append(coding.promptSection) }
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
