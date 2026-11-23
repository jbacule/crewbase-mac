import Foundation
import GRDB

// MARK: - Records (PRD 6)

/// One shared chat with several agents (PRD 7.3.3).
public struct Channel: Codable, Sendable, Hashable, Identifiable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "channel"
    public static let memberRange = 2...8

    public var id: String
    /// nil means Personal.
    public var spaceId: String?
    public var name: String
    /// One line on what the channel does.
    public var title: String
    /// Added to every member's channel preamble.
    public var instructions: String
    /// Answers messages that aren't for anyone in particular. nil (or a removed agent) means the first member.
    public var leadAgentId: String?
    /// On: `save_memory` in a channel run stores the memory in the channel.
    public var keepMemories: Bool
    public var createdAt: Int64
    public var updatedAt: Int64
    /// When the person last looked at the channel; agent replies after it make the channel unread.
    public var lastReadAt: Int64
    /// Chat list row menu (PRD 7.3.1).
    public var pinned: Bool
    public var muted: Bool
    public var hidden: Bool
    public var markedUnread: Bool
    /// Position in its space section when the list is sorted Manual; nil sorts after ordered rows.
    public var listOrder: Int?

    public init(id: String = newID(), spaceId: String? = nil, name: String, title: String = "",
                instructions: String = "", leadAgentId: String? = nil, keepMemories: Bool = false,
                createdAt: Int64 = nowMillis(), updatedAt: Int64 = nowMillis(), lastReadAt: Int64 = nowMillis(),
                pinned: Bool = false, muted: Bool = false, hidden: Bool = false, markedUnread: Bool = false,
                listOrder: Int? = nil) {
        self.pinned = pinned
        self.muted = muted
        self.hidden = hidden
        self.markedUnread = markedUnread
        self.listOrder = listOrder
        self.id = id
        self.spaceId = spaceId
        self.name = name
        self.title = title
        self.instructions = instructions
        self.leadAgentId = leadAgentId
        self.keepMemories = keepMemories
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.lastReadAt = lastReadAt
    }

    /// The lead among `members` (in member order): the stored lead if still a member, else the first member.
    public static func effectiveLead(_ leadAgentId: String?, members: [String]) -> String? {
        if let leadAgentId, members.contains(leadAgentId) { return leadAgentId }
        return members.first
    }
}

public struct ChannelMember: Codable, Sendable, Hashable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "channelMember"
    public var channelId: String
    public var agentId: String
    public var addedAt: Int64

    public init(channelId: String, agentId: String, addedAt: Int64 = nowMillis()) {
        self.channelId = channelId
        self.agentId = agentId
        self.addedAt = addedAt
    }
}

public enum ChannelRole: String, Codable, Sendable {
    case user, agent, system
}

/// What a `system` row marks.
public enum ChannelSystemKind: String, Codable, Sendable {
    /// "Assigned to A and B · 09:32": the lead handed the message to these members.
    case assigned
    /// New Conversation: the members forget everything before it.
    case newConversation
}

/// Why the members who answered a message were picked.
public enum ChannelRouteReason: String, Codable, Sendable {
    /// "@Name" mentions.
    case mention
    /// "@Everyone".
    case everyone
    /// A reply to one agent's message.
    case reply
    /// No mention: the lead answered itself.
    case lead
    /// No mention: the lead assigned it with `ASSIGN:`.
    case assigned
}

/// The agent message a person's message replies to, as the bubble quotes it.
public struct ChannelReplyRef: Codable, Sendable, Hashable {
    public var messageId: String
    public var agentId: String?
    public var agentName: String
    /// The first line of the quoted message.
    public var excerpt: String

    public init(messageId: String, agentId: String?, agentName: String, excerpt: String) {
        self.messageId = messageId
        self.agentId = agentId
        self.agentName = agentName
        self.excerpt = excerpt
    }
}

public struct ChannelMessageMeta: Codable, Sendable, Hashable {
    public var runId: String?
    public var model: String?
    public var provider: ProviderID?
    public var status: RunStatus?
    public var error: String?
    public var errorDetail: String?
    public var durationMs: Int64?
    public var steps: [Step]?
    /// The agent as it was when it replied, so history reads well after the agent is deleted.
    public var agentName: String?
    public var agentAvatar: String?
    public var agentColor: String?
    /// `system` rows.
    public var kind: ChannelSystemKind?
    public var assigned: [String]?
    /// `user` rows: why these members answered, the agents the message was delivered to (they have seen
    /// everything up to it), and the message it replies to.
    public var reason: ChannelRouteReason?
    public var delivered: [String]?
    public var replyTo: ChannelReplyRef?
    /// A coding handoff (PRD 7.18): the member's coding chat this row is about.
    public var codingThreadId: String?
    /// Which round of the lead's review this row belongs to.
    public var handoffRound: Int?
    /// `agent` rows: the suggested next prompt for the channel (PRD 7.24), on its latest reply.
    public var suggestion: String?

    public init(runId: String? = nil, model: String? = nil, provider: ProviderID? = nil, status: RunStatus? = nil,
                error: String? = nil, errorDetail: String? = nil, durationMs: Int64? = nil, steps: [Step]? = nil,
                agentName: String? = nil, agentAvatar: String? = nil, agentColor: String? = nil,
                kind: ChannelSystemKind? = nil, assigned: [String]? = nil, reason: ChannelRouteReason? = nil,
                delivered: [String]? = nil, replyTo: ChannelReplyRef? = nil) {
        self.runId = runId
        self.model = model
        self.provider = provider
        self.status = status
        self.error = error
        self.errorDetail = errorDetail
        self.durationMs = durationMs
        self.steps = steps
        self.agentName = agentName
        self.agentAvatar = agentAvatar
        self.agentColor = agentColor
        self.kind = kind
        self.assigned = assigned
        self.reason = reason
        self.delivered = delivered
        self.replyTo = replyTo
    }
}

public struct ChannelMessage: Codable, Sendable, Hashable, Identifiable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "channelMessage"
    public var id: String
    public var channelId: String
    public var role: ChannelRole
    /// The replying agent (`agent` rows). A plain value: it outlives the agent.
    public var agentId: String?
    public var content: String
    public var meta: ChannelMessageMeta
    public var createdAt: Int64

    public init(id: String = newID(), channelId: String, role: ChannelRole, agentId: String? = nil,
                content: String, meta: ChannelMessageMeta = ChannelMessageMeta(), createdAt: Int64 = nowMillis()) {
        self.id = id
        self.channelId = channelId
        self.role = role
        self.agentId = agentId
        self.content = content
        self.meta = meta
        self.createdAt = createdAt
    }
}

/// A channel as the chat list shows it.
public struct ChannelSummary: Sendable, Hashable, Identifiable {
    public var channel: Channel
    /// Member agents in the order they were added.
    public var members: [Agent]
    /// "Name: text" of the latest message (system rows skipped).
    public var lastMessage: String?
    public var lastAt: Int64?
    /// The latest agent reply, for Unread.
    public var lastReplyAt: Int64?
    public var id: String { channel.id }

    public var leadId: String? { Channel.effectiveLead(channel.leadAgentId, members: members.map(\.id)) }
    public var isUnread: Bool { channel.markedUnread || (lastReplyAt ?? 0) > channel.lastReadAt }
}

public enum ChannelError: LocalizedError, Sendable, Equatable {
    case memberCount
    case emptyName
    case notFound

    public var errorDescription: String? {
        switch self {
        case .memberCount: "A channel has 2 to 8 members."
        case .emptyName: "Give the channel a name."
        case .notFound: "Channel not found."
        }
    }
}

// MARK: - Channels

extension AppDatabase {
    /// Creates a channel. The first member is the lead.
    @discardableResult
    public func createChannel(name: String, spaceId: String?, memberIds: [String], title: String = "") throws -> Channel {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw ChannelError.emptyName }
        var unique: [String] = []
        for id in memberIds where !unique.contains(id) { unique.append(id) }
        guard Channel.memberRange.contains(unique.count) else { throw ChannelError.memberCount }
        return try writer.write { db in
            let channel = Channel(spaceId: spaceId, name: trimmed, title: title, leadAgentId: unique.first)
            try channel.insert(db)
            let now = nowMillis()
            for (index, agentId) in unique.enumerated() {
                // Keep the picked order: addedAt grows by a millisecond per member.
                try ChannelMember(channelId: channel.id, agentId: agentId, addedAt: now + Int64(index)).insert(db)
            }
            return channel
        }
    }

    public func channel(id: String) throws -> Channel? {
        try writer.read { try Channel.fetchOne($0, key: id) }
    }

    public func channels() throws -> [Channel] {
        try writer.read { try Channel.order(Column("createdAt")).fetchAll($0) }
    }

    /// Saves name, title, instructions, space, lead and Keep Memories.
    public func updateChannel(_ channel: Channel) throws {
        var next = channel
        next.name = channel.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !next.name.isEmpty else { throw ChannelError.emptyName }
        next.updatedAt = nowMillis()
        try writer.write { db in try next.update(db) }
    }

    public func markChannelRead(id: String, at time: Int64 = nowMillis()) throws {
        try writer.write { db in
            try db.execute(sql: "UPDATE channel SET lastReadAt = MAX(lastReadAt, ?), markedUnread = 0 WHERE id = ?",
                           arguments: [time, id])
        }
    }

    /// Deletes the channel, its messages, its memories and its members' channel threads.
    public func deleteChannel(id: String) throws {
        try writer.write { db in
            _ = try Channel.deleteOne(db, key: id)
            try db.execute(sql: "DELETE FROM dockItem WHERE kind = 'channel' AND itemId = ?", arguments: [id])
        }
    }

    static func fetchMembers(_ db: Database, channelId: String) throws -> [Agent] {
        try Agent.fetchAll(db, sql: """
            SELECT a.* FROM agent a JOIN channelMember m ON m.agentId = a.id
            WHERE m.channelId = ? ORDER BY m.addedAt, a.createdAt
            """, arguments: [channelId])
    }

    public func channelMembers(channelId: String) throws -> [Agent] {
        try writer.read { try Self.fetchMembers($0, channelId: channelId) }
    }

    public func addChannelMember(channelId: String, agentId: String) throws {
        try writer.write { db in
            let count = try ChannelMember.filter(Column("channelId") == channelId).fetchCount(db)
            let exists = try ChannelMember.filter(Column("channelId") == channelId && Column("agentId") == agentId)
                .fetchCount(db) > 0
            guard !exists else { return }
            guard count < Channel.memberRange.upperBound else { throw ChannelError.memberCount }
            let last = try Int64.fetchOne(db, sql: "SELECT MAX(addedAt) FROM channelMember WHERE channelId = ?",
                                          arguments: [channelId]) ?? 0
            try ChannelMember(channelId: channelId, agentId: agentId, addedAt: max(nowMillis(), last + 1)).insert(db)
        }
    }

    /// Removes a member (never below 2). A removed lead passes the lead to the next member.
    public func removeChannelMember(channelId: String, agentId: String) throws {
        try writer.write { db in
            let members = try Self.fetchMembers(db, channelId: channelId).map(\.id)
            guard members.contains(agentId) else { return }
            guard members.count > Channel.memberRange.lowerBound else { throw ChannelError.memberCount }
            try db.execute(sql: "DELETE FROM channelMember WHERE channelId = ? AND agentId = ?",
                           arguments: [channelId, agentId])
            guard var channel = try Channel.fetchOne(db, key: channelId) else { return }
            if Channel.effectiveLead(channel.leadAgentId, members: members) == agentId {
                channel.leadAgentId = Channel.effectiveLead(nil, members: members.filter { $0 != agentId })
                channel.updatedAt = nowMillis()
                try channel.update(db)
            }
        }
    }

    public func setChannelLead(channelId: String, agentId: String) throws {
        try writer.write { db in
            try db.execute(sql: "UPDATE channel SET leadAgentId = ?, updatedAt = ? WHERE id = ?",
                           arguments: [agentId, nowMillis(), channelId])
        }
    }

    // MARK: Messages

    @discardableResult
    public func addChannelMessage(_ message: ChannelMessage) throws -> ChannelMessage {
        try writer.write { db in
            try message.insert(db)
            try db.execute(sql: "UPDATE channel SET updatedAt = ? WHERE id = ?", arguments: [message.createdAt, message.channelId])
        }
        return message
    }

    /// Deletes one channel message (its replies and the members' own threads are untouched).
    public func deleteChannelMessage(id: String) throws {
        try writer.write { db in _ = try ChannelMessage.deleteOne(db, key: id) }
    }

    /// Records that these agents have now seen a person's message (and everything before it).
    public func markChannelMessageDelivered(id: String, to agentIds: [String], reason: ChannelRouteReason? = nil) throws {
        try writer.write { db in
            guard var message = try ChannelMessage.fetchOne(db, key: id) else { return }
            var list = message.meta.delivered ?? []
            for agentId in agentIds where !list.contains(agentId) { list.append(agentId) }
            message.meta.delivered = list
            if let reason { message.meta.reason = reason }
            try message.update(db)
        }
    }

    public func channelMessages(channelId: String) throws -> [ChannelMessage] {
        try writer.read { db in
            try ChannelMessage.filter(Column("channelId") == channelId).order(Column("createdAt"), Column("rowid")).fetchAll(db)
        }
    }

    /// The agent's own thread in a channel (source `channel`), created on first use and resumed after that.
    public func channelThread(channelId: String, agentId: String) throws -> ChatThread {
        try writer.write { db in
            if let existing = try ChatThread.filter(Column("channelId") == channelId && Column("agentId") == agentId)
                .fetchOne(db) {
                return existing
            }
            let channel = try Channel.fetchOne(db, key: channelId)
            let agent = try Agent.fetchOne(db, key: agentId)
            let thread = ChatThread(agentId: agentId, title: "#\(channel?.name ?? "channel")", provider: agent?.provider,
                                    source: .channel, channelId: channelId)
            try thread.insert(db)
            return thread
        }
    }

    public func channelThreadIds(channelId: String) throws -> [String] {
        try writer.read { db in
            try String.fetchAll(db, sql: "SELECT id FROM thread WHERE channelId = ?", arguments: [channelId])
        }
    }

    /// Makes every member forget the channel: no CLI session to resume and no stored turns.
    private static func resetChannelThreads(_ db: Database, channelId: String) throws {
        try db.execute(sql: "DELETE FROM message WHERE threadId IN (SELECT id FROM thread WHERE channelId = ?)",
                       arguments: [channelId])
        try db.execute(sql: "UPDATE thread SET sessionId = NULL WHERE channelId = ?", arguments: [channelId])
    }

    /// New Conversation: the members forget the earlier messages, which stay visible above a divider.
    public func startNewChannelConversation(channelId: String) throws {
        try writer.write { db in
            try Self.resetChannelThreads(db, channelId: channelId)
            try ChannelMessage(channelId: channelId, role: .system, content: "",
                               meta: ChannelMessageMeta(kind: .newConversation)).insert(db)
        }
    }

    /// Delete History: the messages go and the members forget them. Members, settings and memories stay.
    public func deleteChannelHistory(channelId: String) throws {
        try writer.write { db in
            try Self.resetChannelThreads(db, channelId: channelId)
            try db.execute(sql: "DELETE FROM channelMessage WHERE channelId = ?", arguments: [channelId])
        }
    }

    // MARK: Memories

    public func channelMemories(channelId: String) throws -> [Memory] {
        try writer.read { try Memory.filter(Column("channelId") == channelId).order(Column("createdAt")).fetchAll($0) }
    }

    public func observeChannelMemories(channelId: String) -> AsyncThrowingStream<[Memory], Error> {
        observeValue { try Memory.filter(Column("channelId") == channelId).order(Column("createdAt")).fetchAll($0) }
    }

    // MARK: Observation

    static func fetchChannelSummaries(_ db: Database) throws -> [ChannelSummary] {
        let channels = try Channel.order(Column("createdAt")).fetchAll(db)
        return try channels.map { channel in
            let members = try fetchMembers(db, channelId: channel.id)
            let last = try ChannelMessage.filter(Column("channelId") == channel.id && Column("role") != ChannelRole.system.rawValue)
                .order(Column("createdAt").desc, Column("rowid").desc).fetchOne(db)
            let lastReply = try Int64.fetchOne(db, sql: """
                SELECT MAX(createdAt) FROM channelMessage WHERE channelId = ? AND role = 'agent'
                """, arguments: [channel.id])
            let preview = last.map { message -> String in
                let text = PlainPreview.of(message.content, limit: 160)
                guard message.role == .agent else { return PlainPreview.cut(text, limit: 120) }
                let name = members.first { $0.id == message.agentId }?.name ?? message.meta.agentName ?? "Agent"
                return PlainPreview.cut("\(name): \(text)", limit: 120)
            }
            return ChannelSummary(channel: channel, members: members, lastMessage: preview, lastAt: last?.createdAt,
                                  lastReplyAt: lastReply)
        }
    }

    public func channelSummaries() throws -> [ChannelSummary] {
        try writer.read { try Self.fetchChannelSummaries($0) }
    }

    public func observeChannelSummaries() -> AsyncThrowingStream<[ChannelSummary], Error> {
        observeValue { try AppDatabase.fetchChannelSummaries($0) }
    }

    public func observeChannelMessages(channelId: String) -> AsyncThrowingStream<[ChannelMessage], Error> {
        observeValue { db in
            try ChannelMessage.filter(Column("channelId") == channelId).order(Column("createdAt"), Column("rowid")).fetchAll(db)
        }
    }
}

