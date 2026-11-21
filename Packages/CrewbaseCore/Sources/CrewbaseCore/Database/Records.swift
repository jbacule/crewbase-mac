import Foundation
import GRDB

/// Unix milliseconds, the time format used in every table.
public func nowMillis() -> Int64 { Int64((Date().timeIntervalSince1970 * 1000).rounded()) }
public func newID() -> String { UUID().uuidString.lowercased() }

public enum Permission: String, Codable, Sendable, CaseIterable {
    case standard
    case full
}

public enum ThreadSource: String, Codable, Sendable {
    case chat, task, routine, workflow, test
}

public enum RunStatus: String, Codable, Sendable {
    case queued, running, done, error, stopped
}

// MARK: - Agent

public struct Agent: Codable, Sendable, Hashable, Identifiable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "agent"

    public var id: String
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

    public init(
        id: String = newID(), name: String, title: String = "", summary: String = "",
        avatar: String = "🤖", color: String = "#2DD4BF", provider: ProviderID = .claude,
        model: String? = nil, effort: String? = "medium", accountId: String? = nil,
        instructions: String = "", permission: Permission = .standard, pinnedToDock: Bool = false,
        workspaceDir: String, createdAt: Int64 = nowMillis(), updatedAt: Int64 = nowMillis()
    ) {
        self.id = id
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

    public var id: String
    public var agentId: String
    public var title: String
    public var provider: ProviderID?
    public var sessionId: String?
    public var source: ThreadSource
    public var createdAt: Int64
    public var updatedAt: Int64

    public init(id: String = newID(), agentId: String, title: String = ChatThread.defaultTitle,
                provider: ProviderID?, sessionId: String? = nil, source: ThreadSource = .chat,
                createdAt: Int64 = nowMillis(), updatedAt: Int64 = nowMillis()) {
        self.id = id
        self.agentId = agentId
        self.title = title
        self.provider = provider
        self.sessionId = sessionId
        self.source = source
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

public struct MessageMeta: Codable, Sendable, Hashable {
    public var streaming: Bool?
    public var steps: [Step]?
    public var attachments: [String]?
    public var runId: String?
    public var model: String?
    public var provider: ProviderID?
    public var status: RunStatus?
    public var error: String?
    public var durationMs: Int64?

    public init(streaming: Bool? = nil, steps: [Step]? = nil, attachments: [String]? = nil,
                runId: String? = nil, model: String? = nil, provider: ProviderID? = nil,
                status: RunStatus? = nil, error: String? = nil, durationMs: Int64? = nil) {
        self.streaming = streaming
        self.steps = steps
        self.attachments = attachments
        self.runId = runId
        self.model = model
        self.provider = provider
        self.status = status
        self.error = error
        self.durationMs = durationMs
    }
}

public enum MessageRole: String, Codable, Sendable {
    case user, assistant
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

    public init(id: String = newID(), agentId: String, threadId: String, accountId: String? = nil,
                source: ThreadSource, provider: ProviderID, model: String, status: RunStatus = .running,
                error: String? = nil, costUsd: Double = 0, inputTokens: Int = 0, outputTokens: Int = 0,
                cacheRead: Int = 0, cacheWrite: Int = 0, skills: [String] = [],
                startedAt: Int64 = nowMillis(), finishedAt: Int64? = nil) {
        self.id = id
        self.agentId = agentId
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

// MARK: - Memory (read by the system prompt; edited in a later phase)

public struct Memory: Codable, Sendable, Hashable, Identifiable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "memory"
    public var id: String
    public var agentId: String
    public var text: String
    public var createdAt: Int64

    public init(id: String = newID(), agentId: String, text: String, createdAt: Int64 = nowMillis()) {
        self.id = id
        self.agentId = agentId
        self.text = text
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
