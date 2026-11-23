import Foundation
import GRDB

/// Unix milliseconds, the time format used in every table.
public func nowMillis() -> Int64 { Int64((Date().timeIntervalSince1970 * 1000).rounded()) }
public func newID() -> String { UUID().uuidString.lowercased() }

public enum Permission: String, Codable, Sendable, CaseIterable {
    case standard
    /// Runs commands in its project; risky ones (push, PRs, deleting, outside the project) ask first
    /// (PRD 7.18).
    case developer
    case full
}

public enum ThreadSource: String, Codable, Sendable {
    case chat, task, routine, workflow, test, channel
    /// A Side Question about another chat (PRD 7.3.6): hidden from tabs, lists and search, and removed
    /// when its pane tab closes. Its runs are recorded with source `chat`.
    case side
    /// Run rows only: a next-prompt suggestion call (PRD 7.24), shown on the Usage page as "Suggestions".
    case suggestion
}

public enum RunStatus: String, Codable, Sendable {
    case queued, running, done, error, stopped
}

// MARK: - Agent

public struct Agent: Codable, Sendable, Hashable, Identifiable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "agent"

    public var id: String
    /// nil means Personal (no client space).
    public var spaceId: String?
    public var name: String
    public var title: String
    public var summary: String
    public var avatar: String
    public var color: String
    public var provider: ProviderID
    public var model: String
    public var effort: String?
    public var accountId: String?
    public var instructions: String
    public var permission: Permission
    public var pinnedToDock: Bool
    public var workspaceDir: String
    public var createdAt: Int64
    public var updatedAt: Int64
    /// Chat list row menu (PRD 7.3.1): pinned tiles, Mark Unread, Mute (no notifications), Hide.
    public var pinned: Bool
    public var muted: Bool
    public var hidden: Bool
    public var markedUnread: Bool
    /// Position in its space section when the list is sorted Manual; nil sorts after ordered rows.
    public var listOrder: Int?
    // Agent Settings (PRD 7.3.4, Phase 11)
    /// Fill of the person's bubbles in this agent's own chats; nil uses the default bubble.
    public var chatColor: String?
    /// Models to continue on when the agent's own model hits a usage limit, in order.
    public var backupModels: [BackupModel]
    /// On: a limit before any text asks which backup to use. Off: switch to the first available one.
    public var askBeforeSwitching: Bool
    /// What a message sent during a run does.
    public var whileWorking: WhileWorking
    /// Folders the agent may use besides its workspace and Shared (absolute paths).
    public var extraFolders: [String]
    /// Folders the agent must not read or change (absolute paths).
    public var excludedFolders: [String]
    /// Agent Starts New Chats: a long main chat is summarized into memories and restarted.
    public var autoNewChat: Bool
    /// Show the Plan before Long Tasks.
    public var showPlanFirst: Bool
    public var notifyLevel: NotifyLevel
    /// Computer Use (PRD 7.16): the tool server offers screenshot, click and type tools. Off by default.
    public var computerUse: Bool
    // Coding (PRD 7.18)
    /// The git repo the agent codes in; nil means no project (coding off).
    public var projectPath: String?
    /// New coding chats start in a new worktree (else in the checkout).
    public var worktreeByDefault: Bool
    /// Paths relative to the repo copied into each new worktree (never `.env` files).
    public var worktreeCopyFiles: [String]
    /// Command prefixes this agent may run without asking (Always Allow), e.g. "git push".
    public var allowedCommands: [String]
    /// Developer Claude agents: run in Claude Code's auto mode, where its classifier lets routine actions
    /// run and blocks risky ones; whatever it would ask about still comes to Crewbase's Allow card.
    public var autoMode: Bool

    public init(
        id: String = newID(), spaceId: String? = nil, name: String, title: String = "", summary: String = "",
        avatar: String = "🤖", color: String = "#2DD4BF", provider: ProviderID = .claude,
        model: String? = nil, effort: String? = "medium", accountId: String? = nil,
        instructions: String = "", permission: Permission = .standard, pinnedToDock: Bool = false,
        workspaceDir: String, createdAt: Int64 = nowMillis(), updatedAt: Int64 = nowMillis(),
        pinned: Bool = false, muted: Bool = false, hidden: Bool = false, markedUnread: Bool = false,
        listOrder: Int? = nil, chatColor: String? = nil, backupModels: [BackupModel] = [],
        askBeforeSwitching: Bool = true, whileWorking: WhileWorking = .default, extraFolders: [String] = [],
        excludedFolders: [String] = [], autoNewChat: Bool = false, showPlanFirst: Bool = false,
        notifyLevel: NotifyLevel = .all, computerUse: Bool = false, projectPath: String? = nil,
        worktreeByDefault: Bool = true, worktreeCopyFiles: [String] = [], allowedCommands: [String] = [],
        autoMode: Bool = false
    ) {
        self.autoMode = autoMode
        self.computerUse = computerUse
        self.projectPath = projectPath
        self.worktreeByDefault = worktreeByDefault
        self.worktreeCopyFiles = worktreeCopyFiles
        self.allowedCommands = allowedCommands
        self.chatColor = chatColor
        self.backupModels = backupModels
        self.askBeforeSwitching = askBeforeSwitching
        self.whileWorking = whileWorking
        self.extraFolders = extraFolders
        self.excludedFolders = excludedFolders
        self.autoNewChat = autoNewChat
        self.showPlanFirst = showPlanFirst
        self.notifyLevel = notifyLevel
        self.pinned = pinned
        self.muted = muted
        self.hidden = hidden
        self.markedUnread = markedUnread
        self.listOrder = listOrder
        self.id = id
        self.spaceId = spaceId
        self.name = name
        self.title = title
        self.summary = summary
        self.avatar = avatar
        self.color = color
        self.provider = provider
        self.model = model ?? provider.info.defaultModel
        self.effort = effort
        self.accountId = accountId
        self.instructions = instructions
        self.permission = permission
        self.pinnedToDock = pinnedToDock
        self.workspaceDir = workspaceDir
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

// MARK: - Thread

public struct ChatThread: Codable, Sendable, Hashable, Identifiable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "thread"
    public static let defaultTitle = "New Chat"
    /// A new thread is named after its first message, cut to this many characters.
    public static let titleLength = 40

    public var id: String
    public var agentId: String
    public var title: String
    public var provider: ProviderID?
    public var sessionId: String?
    public var source: ThreadSource
    /// Set on an agent's own thread inside a channel (source `channel`).
    public var channelId: String?
    public var createdAt: Int64
    public var updatedAt: Int64
    /// A transcript the next run without a session starts with (Branch from Here); cleared once the
    /// thread has a session.
    public var seedTranscript: String?
    // Coding chats (PRD 7.18)
    /// The folder runs start in: the worktree, or the repo for a coding chat in the checkout.
    public var workDir: String?
    /// The repo the coding chat belongs to.
    public var projectPath: String?
    public var branch: String?
    public var baseBranch: String?
    /// Set when Crewbase made a worktree for this chat (removed with Remove Worktree).
    public var worktreePath: String?
    /// The pull request opened from this chat, once known.
    public var prURL: String?
    /// A coding chat a channel lead handed work to: the channel it reports back to.
    public var handoffChannelId: String?
    /// Lead review rounds so far in a handoff (capped at `CodingHandoff.maxRounds`).
    public var handoffRound: Int

    public var isCoding: Bool { projectPath != nil }

    public init(id: String = newID(), agentId: String, title: String = ChatThread.defaultTitle,
                provider: ProviderID?, sessionId: String? = nil, source: ThreadSource = .chat,
                channelId: String? = nil, createdAt: Int64 = nowMillis(), updatedAt: Int64 = nowMillis(),
                seedTranscript: String? = nil, workDir: String? = nil, projectPath: String? = nil,
                branch: String? = nil, baseBranch: String? = nil, worktreePath: String? = nil, prURL: String? = nil,
                handoffChannelId: String? = nil, handoffRound: Int = 0) {
        self.seedTranscript = seedTranscript
        self.workDir = workDir
        self.projectPath = projectPath
        self.branch = branch
        self.baseBranch = baseBranch
        self.worktreePath = worktreePath
        self.prURL = prURL
        self.handoffChannelId = handoffChannelId
        self.handoffRound = handoffRound
        self.id = id
        self.agentId = agentId
        self.title = title
        self.provider = provider
        self.sessionId = sessionId
        self.source = source
        self.channelId = channelId
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

// MARK: - Message

public struct Step: Codable, Sendable, Hashable {
    public var name: String
    public var detail: String
    public init(name: String, detail: String) {
        self.name = name
        self.detail = detail
    }
}

public enum PlanStatus: String, Codable, Sendable, Hashable {
    case pending
    case inProgress = "in_progress"
    case completed
}

/// One item of the plan an agent keeps with its todo tool (Claude's TaskCreate/TaskUpdate or TodoWrite,
/// Codex's `todo_list`), shown as the plan checklist above the reply.
public struct PlanItem: Codable, Sendable, Hashable {
    /// The CLI's own id (Claude's task id), used to apply updates; nil when the CLI has none.
    public var id: String?
    public var text: String
    /// "Running the tests": what the item reads like while it is in progress.
    public var activeForm: String?
    public var status: PlanStatus

    public init(id: String? = nil, text: String, activeForm: String? = nil, status: PlanStatus = .pending) {
        self.id = id
        self.text = text
        self.activeForm = activeForm
        self.status = status
    }

    /// The item's label: its active form while in progress (when the run is working), else its text.
    public func label(working: Bool) -> String {
        if working, status == .inProgress, let activeForm, !activeForm.isEmpty { return activeForm }
        return text
    }
}

extension Array where Element == PlanItem {
    public var completedCount: Int { filter { $0.status == .completed }.count }
    /// The item being worked on: the first one in progress.
    public var currentItem: PlanItem? {
        first { $0.status == .inProgress }
    }
}

public struct MessageMeta: Codable, Sendable, Hashable {
    public var streaming: Bool?
    public var steps: [Step]?
    /// The latest plan the run kept with its todo tool, if it kept one.
    public var plan: [PlanItem]?
    public var attachments: [String]?
    public var runId: String?
    public var model: String?
    public var provider: ProviderID?
    public var status: RunStatus?
    /// A short, one-line description of a failed run.
    public var error: String?
    /// The CLI's stderr tail behind `error`, shown under "Show Details".
    public var errorDetail: String?
    public var durationMs: Int64?
    /// A usage limit stopped the run before it wrote anything: the chat asks which backup to use.
    public var limit: LimitNotice?
    /// The backup model the reply continued on ("Switched to <model>").
    public var switchedTo: String?
    /// What a user message is: nil for a normal message, `reaction` for the note a reaction sends.
    public var kind: MessageKind?
    /// The message a user message replies to (Reply in the message actions).
    public var replyTo: MessageReplyRef?
    /// A finished reply: the suggested next prompt (PRD 7.24), from the CLI or a fast-model call.
    public var suggestion: String?

    public init(streaming: Bool? = nil, steps: [Step]? = nil, attachments: [String]? = nil,
                runId: String? = nil, model: String? = nil, provider: ProviderID? = nil,
                status: RunStatus? = nil, error: String? = nil, errorDetail: String? = nil,
                durationMs: Int64? = nil, limit: LimitNotice? = nil, switchedTo: String? = nil,
                kind: MessageKind? = nil, replyTo: MessageReplyRef? = nil, plan: [PlanItem]? = nil) {
        self.plan = plan
        self.kind = kind
        self.replyTo = replyTo
        self.limit = limit
        self.switchedTo = switchedTo
        self.streaming = streaming
        self.steps = steps
        self.attachments = attachments
        self.runId = runId
        self.model = model
        self.provider = provider
        self.status = status
        self.error = error
        self.errorDetail = errorDetail
        self.durationMs = durationMs
    }
}

public enum MessageKind: String, Codable, Sendable, Hashable {
    /// "Reacted 👍 to: …", sent to the agent when the person reacts.
    case reaction
}

/// The message a reply quotes.
public struct MessageReplyRef: Codable, Sendable, Hashable {
    public var messageId: String
    /// "You" or the agent's name.
    public var author: String
    public var excerpt: String

    public init(messageId: String, author: String, excerpt: String) {
        self.messageId = messageId
        self.author = author
        self.excerpt = excerpt
    }
}

public enum MessageRole: String, Codable, Sendable {
    case user, assistant
    /// A divider line in the chat (New Chat, a fresh session); not sent to the agent.
    case system
}

public struct ChatMessage: Codable, Sendable, Hashable, Identifiable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "message"

    public var id: String
    public var threadId: String
    public var role: MessageRole
    public var content: String
    public var meta: MessageMeta
    public var createdAt: Int64

    public init(id: String = newID(), threadId: String, role: MessageRole, content: String,
                meta: MessageMeta = MessageMeta(), createdAt: Int64 = nowMillis()) {
        self.id = id
        self.threadId = threadId
        self.role = role
        self.content = content
        self.meta = meta
        self.createdAt = createdAt
    }

    public var isStreaming: Bool { meta.streaming == true }
}

// MARK: - Run

public struct RunRecord: Codable, Sendable, Hashable, Identifiable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "run"

    public var id: String
    public var agentId: String
    /// The agent's space when the run started; later moves do not rewrite history.
    public var spaceId: String?
    public var threadId: String
    public var accountId: String?
    public var source: ThreadSource
    public var provider: ProviderID
    public var model: String
    public var status: RunStatus
    public var error: String?
    public var costUsd: Double
    public var inputTokens: Int
    public var outputTokens: Int
    public var cacheRead: Int
    public var cacheWrite: Int
    public var skills: [String]
    public var startedAt: Int64
    public var finishedAt: Int64?
    /// The agent's name when the run started, so usage can still label it after the agent is deleted.
    public var agentName: String
    /// The space's name when the run started (nil for Personal).
    public var spaceName: String?

    public init(id: String = newID(), agentId: String, spaceId: String? = nil, threadId: String,
                accountId: String? = nil, source: ThreadSource, provider: ProviderID, model: String, status: RunStatus = .running,
                error: String? = nil, costUsd: Double = 0, inputTokens: Int = 0, outputTokens: Int = 0,
                cacheRead: Int = 0, cacheWrite: Int = 0, skills: [String] = [],
                startedAt: Int64 = nowMillis(), finishedAt: Int64? = nil, agentName: String = "",
                spaceName: String? = nil) {
        self.id = id
        self.agentName = agentName
        self.spaceName = spaceName
        self.agentId = agentId
        self.spaceId = spaceId
        self.threadId = threadId
        self.accountId = accountId
        self.source = source
        self.provider = provider
        self.model = model
        self.status = status
        self.error = error
        self.costUsd = costUsd
        self.inputTokens = inputTokens
        self.outputTokens = outputTokens
        self.cacheRead = cacheRead
        self.cacheWrite = cacheWrite
        self.skills = skills
        self.startedAt = startedAt
        self.finishedAt = finishedAt
    }
}

// MARK: - Account

/// One CLI sign-in. The row with no `configDir` is "This Mac's Sign-In": the person's own CLI login,
/// run with no config folder override. Every other row owns a folder under accounts/<id>/.
public struct Account: Codable, Sendable, Hashable, Identifiable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "account"
    public static let systemLabel = "This Mac's Sign-In"

    public var id: String
    public var provider: ProviderID
    public var label: String
    public var email: String?
    public var configDir: String?
    public var isDefault: Bool
    /// The latest rate-limit snapshot from a run on this account (Claude only).
    public var rateLimit: RateLimitSnapshot?
    public var createdAt: Int64

    public init(id: String = newID(), provider: ProviderID, label: String, email: String? = nil,
                configDir: String? = nil, isDefault: Bool = false, rateLimit: RateLimitSnapshot? = nil,
                createdAt: Int64 = nowMillis()) {
        self.id = id
        self.provider = provider
        self.label = label
        self.email = email
        self.configDir = configDir
        self.isDefault = isDefault
        self.rateLimit = rateLimit
        self.createdAt = createdAt
    }

    /// True for the person's own CLI login.
    public var isSystem: Bool { configDir == nil }

    public var displayName: String {
        if !label.isEmpty { return label }
        return email ?? (isSystem ? Self.systemLabel : provider.info.name)
    }
}

// MARK: - Memory

/// A saved fact. Exactly one of `agentId` (private to the agent), `spaceId` (shared by every agent in
/// the space) or `channelId` (kept in a channel, loaded only into that channel's runs) is set.
public struct Memory: Codable, Sendable, Hashable, Identifiable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "memory"
    public var id: String
    public var agentId: String?
    public var spaceId: String?
    public var channelId: String?
    public var text: String
    /// Who saved it: an agent's name, or nil when the person added it.
    public var savedBy: String?
    public var createdAt: Int64

    public init(id: String = newID(), agentId: String? = nil, spaceId: String? = nil, channelId: String? = nil,
                text: String, savedBy: String? = nil, createdAt: Int64 = nowMillis()) {
        self.id = id
        self.agentId = agentId
        self.spaceId = spaceId
        self.channelId = channelId
        self.text = text
        self.savedBy = savedBy
        self.createdAt = createdAt
    }
}

// MARK: - Space

/// A client space: groups the agents for one client and holds what they share.
public struct Space: Codable, Sendable, Hashable, Identifiable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "space"
    /// The eight swatches offered in Space Settings.
    public static let swatches = ["#2DD4BF", "#60A5FA", "#A78BFA", "#F472B6", "#FB923C", "#FBBF24", "#34D399", "#F87171"]
    public static let icons = ["building.2", "briefcase", "cart", "hammer", "leaf", "heart", "globe", "star",
                               "bolt", "paintbrush", "graduationcap", "cross.case"]

    public var id: String
    public var name: String
    public var slug: String
    public var color: String
    public var icon: String
    public var brief: String
    /// provider raw value → account id.
    public var defaultAccountByProvider: [String: String]
    /// App ids whose Global connection is not used in this space (Phase 7).
    public var globalFallbackOff: [String]
    public var sortOrder: Int
    public var archived: Bool
    public var createdAt: Int64
    public var updatedAt: Int64

    public init(id: String = newID(), name: String, slug: String, color: String = Space.swatches[0],
                icon: String = "building.2", brief: String = "", defaultAccountByProvider: [String: String] = [:],
                globalFallbackOff: [String] = [], sortOrder: Int = 0, archived: Bool = false,
                createdAt: Int64 = nowMillis(), updatedAt: Int64 = nowMillis()) {
        self.id = id
        self.name = name
        self.slug = slug
        self.color = color
        self.icon = icon
        self.brief = brief
        self.defaultAccountByProvider = defaultAccountByProvider
        self.globalFallbackOff = globalFallbackOff
        self.sortOrder = sortOrder
        self.archived = archived
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    public func defaultAccountId(for provider: ProviderID) -> String? {
        defaultAccountByProvider[provider.rawValue]
    }
}

// MARK: - Skill

public enum SkillSource: String, Codable, Sendable {
    case marketplace, custom, github
}

public struct Skill: Codable, Sendable, Hashable, Identifiable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "skill"
    public var id: String
    public var slug: String
    public var name: String
    /// One-line description; becomes the SKILL.md `description`.
    public var summary: String
    public var body: String
    public var category: String
    public var source: SkillSource
    public var createdAt: Int64

    public init(id: String = newID(), slug: String, name: String, summary: String, body: String,
                category: String = "Custom", source: SkillSource = .custom, createdAt: Int64 = nowMillis()) {
        self.id = id
        self.slug = slug
        self.name = name
        self.summary = summary
        self.body = body
        self.category = category
        self.source = source
        self.createdAt = createdAt
    }
}

// MARK: - Derived rows for the UI

public struct AgentSummary: Sendable, Hashable, Identifiable {
    public var agent: Agent
    public var lastMessage: String?
    public var lastAt: Int64?
    public var id: String { agent.id }
}

public struct SearchHit: Sendable, Hashable, Identifiable {
    public var thread: ChatThread
    public var agentName: String
    public var agentAvatar: String
    public var agentColor: String
    public var snippet: String?
    public var id: String { thread.id }
}
