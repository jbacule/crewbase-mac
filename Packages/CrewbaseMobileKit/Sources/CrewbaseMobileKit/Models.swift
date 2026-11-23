import Foundation

// The phone's view of the Mac (PRD 7.20). These mirror the Mac's records with only what the phone
// shows, so the Mac's database schema can change without breaking paired phones.

public struct MSpace: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var name: String
    public var color: String
    public var icon: String
    public var sortOrder: Int

    public init(id: String, name: String, color: String, icon: String, sortOrder: Int) {
        self.id = id
        self.name = name
        self.color = color
        self.icon = icon
        self.sortOrder = sortOrder
    }
}

public enum MAgentStatus: String, Codable, Sendable {
    case idle, working, needsYou
}

public struct MAgent: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    /// nil is Personal.
    public var spaceId: String?
    public var name: String
    public var title: String
    public var avatar: String
    public var color: String
    public var model: String
    public var isCoding: Bool
    public var status: MAgentStatus
    public var lastMessage: String?
    public var lastAt: Int64?
    public var pinned: Bool
    public var muted: Bool
    public var unread: Bool
    /// The agent's main chat, nil until it has one.
    public var mainThreadId: String?

    public init(id: String, spaceId: String?, name: String, title: String, avatar: String, color: String,
                model: String, isCoding: Bool, status: MAgentStatus, lastMessage: String?, lastAt: Int64?,
                pinned: Bool, muted: Bool, unread: Bool, mainThreadId: String?) {
        self.id = id
        self.spaceId = spaceId
        self.name = name
        self.title = title
        self.avatar = avatar
        self.color = color
        self.model = model
        self.isCoding = isCoding
        self.status = status
        self.lastMessage = lastMessage
        self.lastAt = lastAt
        self.pinned = pinned
        self.muted = muted
        self.unread = unread
        self.mainThreadId = mainThreadId
    }
}

public struct MChannel: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var spaceId: String?
    public var name: String
    public var title: String
    public var memberIds: [String]
    public var leadId: String?
    public var busy: Bool
    public var lastMessage: String?
    public var lastAt: Int64?
    public var pinned: Bool
    public var muted: Bool
    public var unread: Bool

    public init(id: String, spaceId: String?, name: String, title: String, memberIds: [String], leadId: String?,
                busy: Bool, lastMessage: String?, lastAt: Int64?, pinned: Bool, muted: Bool, unread: Bool) {
        self.id = id
        self.spaceId = spaceId
        self.name = name
        self.title = title
        self.memberIds = memberIds
        self.leadId = leadId
        self.busy = busy
        self.lastMessage = lastMessage
        self.lastAt = lastAt
        self.pinned = pinned
        self.muted = muted
        self.unread = unread
    }
}

/// A thread tab of an agent: its main chat, another chat or a coding chat.
public struct MThread: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var agentId: String
    public var title: String
    public var isMain: Bool
    public var busy: Bool
    public var updatedAt: Int64
    // Coding chats (PRD 7.18)
    public var projectName: String?
    public var branch: String?
    public var worktree: Bool
    public var prURL: String?

    public init(id: String, agentId: String, title: String, isMain: Bool, busy: Bool, updatedAt: Int64,
                projectName: String? = nil, branch: String? = nil, worktree: Bool = false, prURL: String? = nil) {
        self.id = id
        self.agentId = agentId
        self.title = title
        self.isMain = isMain
        self.busy = busy
        self.updatedAt = updatedAt
        self.projectName = projectName
        self.branch = branch
        self.worktree = worktree
        self.prURL = prURL
    }

    public var isCoding: Bool { branch != nil }
}

public struct MStep: Codable, Sendable, Hashable {
    public var name: String
    public var detail: String
    public init(name: String, detail: String) {
        self.name = name
        self.detail = detail
    }
}

/// One item of the plan checklist an agent keeps with its todo tool.
public struct MPlanItem: Codable, Sendable, Hashable {
    public enum Status: String, Codable, Sendable {
        case pending, inProgress, completed
    }
    public var text: String
    /// "Running the tests": what the item reads like while it is in progress.
    public var activeForm: String?
    public var status: Status

    public init(text: String, activeForm: String? = nil, status: Status = .pending) {
        self.text = text
        self.activeForm = activeForm
        self.status = status
    }

    /// Its active form while in progress (when the run is working), else its text.
    public func label(working: Bool) -> String {
        if working, status == .inProgress, let activeForm, !activeForm.isEmpty { return activeForm }
        return text
    }
}

public struct MFile: Codable, Sendable, Hashable, Identifiable {
    /// The Mac's path; the phone asks for it with `fetchFile`.
    public var path: String
    public var name: String
    public var size: Int64
    public var isImage: Bool
    public var id: String { path }

    public init(path: String, name: String, size: Int64, isImage: Bool) {
        self.path = path
        self.name = name
        self.size = size
        self.isImage = isImage
    }
}

public struct MReaction: Codable, Sendable, Hashable {
    public var emoji: String
    public var count: Int
    public var mine: Bool
    public init(emoji: String, count: Int, mine: Bool) {
        self.emoji = emoji
        self.count = count
        self.mine = mine
    }
}

public enum MRole: String, Codable, Sendable {
    case user, agent, system
}

public struct MMessage: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var role: MRole
    /// The replying agent in a channel; nil in an agent's own chat.
    public var agentId: String?
    public var text: String
    public var steps: [MStep]
    /// The latest plan checklist of the run; nil when it kept none (and from older Macs).
    public var plan: [MPlanItem]?
    public var files: [MFile]
    public var reactions: [MReaction]
    public var streaming: Bool
    public var error: String?
    public var createdAt: Int64
    /// A finished reply's suggested next prompt (PRD 7.24); nil when there is none (and from older Macs).
    public var suggestion: String?

    public init(id: String, role: MRole, agentId: String? = nil, text: String, steps: [MStep] = [], plan: [MPlanItem]? = nil, files: [MFile] = [],
                reactions: [MReaction] = [], streaming: Bool = false, error: String? = nil, createdAt: Int64,
                suggestion: String? = nil) {
        self.suggestion = suggestion
        self.id = id
        self.role = role
        self.agentId = agentId
        self.text = text
        self.steps = steps
        self.plan = plan
        self.files = files
        self.reactions = reactions
        self.streaming = streaming
        self.error = error
        self.createdAt = createdAt
    }
}

/// Which suggested next prompt the phone's composer shows (PRD 7.24).
public enum MNextPrompt {
    /// The chat's latest message when it is a finished agent reply with a suggestion, the chat is idle and
    /// the person hasn't dismissed it; nil otherwise.
    public static func current(in messages: [MMessage], busy: Bool, dismissed: Set<String> = []) -> MMessage? {
        guard !busy, let last = messages.last, last.role == .agent, !last.streaming, last.error == nil,
              let text = last.suggestion, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !dismissed.contains(last.id) else { return nil }
        return last
    }
}

/// What the phone has open: one agent thread, or a channel.
public enum ChatRef: Codable, Sendable, Hashable {
    case thread(agentId: String, threadId: String)
    case channel(String)

    public var key: String {
        switch self {
        case let .thread(_, threadId): "t:" + threadId
        case let .channel(id): "c:" + id
        }
    }
}

public enum MNeedsYouKind: String, Codable, Sendable {
    /// A Developer agent's command waiting for Allow (PRD 7.18).
    case command
    /// Computer Use for this run (PRD 7.16).
    case computer
    /// A background task that ended with Needs You.
    case task
    /// A reply the person hasn't seen.
    case reply
}

public struct MNeedsYou: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var kind: MNeedsYouKind
    public var agentId: String
    public var threadId: String?
    public var title: String
    /// The command line or a summary.
    public var detail: String
    public var reason: String?
    /// "git push" for Always Allow, when it can be saved.
    public var rule: String?
    public var at: Int64

    public init(id: String, kind: MNeedsYouKind, agentId: String, threadId: String?, title: String, detail: String,
                reason: String? = nil, rule: String? = nil, at: Int64) {
        self.id = id
        self.kind = kind
        self.agentId = agentId
        self.threadId = threadId
        self.title = title
        self.detail = detail
        self.reason = reason
        self.rule = rule
        self.at = at
    }
}

public struct MTemplate: Codable, Sendable, Hashable, Identifiable {
    public var key: String
    public var name: String
    public var avatar: String
    public var color: String
    public var title: String
    public var isCoding: Bool
    public var id: String { key }

    public init(key: String, name: String, avatar: String, color: String, title: String, isCoding: Bool) {
        self.key = key
        self.name = name
        self.avatar = avatar
        self.color = color
        self.title = title
        self.isCoding = isCoding
    }
}

/// A message queued on the Mac while its chat works (PRD 7.25).
public struct MQueued: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var chat: ChatRef
    public var text: String
    /// Send Now handed it to the running agent, which hasn't read it yet.
    public var sending: Bool
    public var fileCount: Int

    public init(id: String, chat: ChatRef, text: String, sending: Bool = false, fileCount: Int = 0) {
        self.id = id
        self.chat = chat
        self.text = text
        self.sending = sending
        self.fileCount = fileCount
    }
}

public struct MSnapshot: Codable, Sendable, Hashable {
    public var macName: String
    public var spaces: [MSpace]
    public var agents: [MAgent]
    public var channels: [MChannel]
    public var needsYou: [MNeedsYou]
    public var templates: [MTemplate]
    public var at: Int64
    /// Messages waiting for a busy chat or channel, in order (PRD 7.25). Nil from Macs before Phase 22: the phone
    /// then shows no queued list.
    public var queued: [MQueued]?

    public init(macName: String, spaces: [MSpace], agents: [MAgent], channels: [MChannel], needsYou: [MNeedsYou],
                templates: [MTemplate], at: Int64, queued: [MQueued]? = nil) {
        self.queued = queued
        self.macName = macName
        self.spaces = spaces
        self.agents = agents
        self.channels = channels
        self.needsYou = needsYou
        self.templates = templates
        self.at = at
    }
}
