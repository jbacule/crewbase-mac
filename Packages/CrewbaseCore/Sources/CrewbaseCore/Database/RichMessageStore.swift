import Foundation
import GRDB

// Phase 12 (PRD 7.3.6): reactions, pinned messages, files an agent attached, delete with undo, and
// Branch from Here.

/// Who reacted to or attached something: the person or the agent.
public enum MessageActor: String, Codable, Sendable, Hashable {
    case user, agent
}

public struct MessageReaction: Codable, Sendable, Hashable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "messageReaction"
    public var messageId: String
    public var emoji: String
    public var actor: MessageActor
    public var createdAt: Int64

    public init(messageId: String, emoji: String, actor: MessageActor, createdAt: Int64 = nowMillis()) {
        self.messageId = messageId
        self.emoji = emoji
        self.actor = actor
        self.createdAt = createdAt
    }
}

public struct MessagePin: Codable, Sendable, Hashable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "messagePin"
    public var messageId: String
    public var threadId: String
    public var pinnedAt: Int64

    public init(messageId: String, threadId: String, pinnedAt: Int64 = nowMillis()) {
        self.messageId = messageId
        self.threadId = threadId
        self.pinnedAt = pinnedAt
    }
}

public enum AttachmentKind: String, Codable, Sendable, Hashable {
    case image, file

    public static let imageExtensions: Set<String> = ["png", "jpg", "jpeg", "gif", "webp", "heic", "heif", "tif",
                                                      "tiff", "bmp", "svg"]

    public static func of(_ path: String) -> AttachmentKind {
        imageExtensions.contains((path as NSString).pathExtension.lowercased()) ? .image : .file
    }

    /// Raster images a vision model can read (`codex -i`); SVG is text, not one of these.
    public static func isRaster(_ path: String) -> Bool {
        let ext = (path as NSString).pathExtension.lowercased()
        return imageExtensions.contains(ext) && ext != "svg"
    }
}

/// A file shown under a message: one an agent attached with `attach_file`.
public struct MessageAttachment: Codable, Sendable, Hashable, Identifiable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "messageAttachment"
    public var id: String
    public var messageId: String
    /// Absolute path.
    public var path: String
    public var name: String
    public var size: Int64
    public var kind: AttachmentKind
    public var addedBy: MessageActor
    public var createdAt: Int64

    public init(id: String = newID(), messageId: String, path: String, name: String? = nil, size: Int64 = 0,
                kind: AttachmentKind? = nil, addedBy: MessageActor = .agent, createdAt: Int64 = nowMillis()) {
        self.id = id
        self.messageId = messageId
        self.path = path
        self.name = name ?? (path as NSString).lastPathComponent
        self.size = size
        self.kind = kind ?? AttachmentKind.of(path)
        self.addedBy = addedBy
        self.createdAt = createdAt
    }
}

public enum Reactions {
    /// The React grid, in order (PRD 7.3.6).
    public static let palette = ["👍", "👎", "❤️", "😂", "🎉", "😮", "🔥", "👏", "🙏", "🤔", "👀", "✅", "🚀", "💯"]

    /// The short message a reaction sends to the agent: "Reacted 👍 to: <first line>".
    public static func note(emoji: String, quoting content: String) -> String {
        "Reacted \(emoji) to: \(excerpt(content))"
    }

    /// The first non-empty line, without Markdown heading or list markers, cut to `limit` characters.
    public static func excerpt(_ content: String, limit: Int = 120) -> String {
        let line = content.split(separator: "\n", omittingEmptySubsequences: true)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty && !$0.hasPrefix("```") } ?? ""
        var text = line
        while let first = text.first, "#>-*".contains(first) { text.removeFirst() }
        text = text.trimmingCharacters(in: .whitespaces)
        return text.count > limit ? String(text.prefix(limit - 1)) + "…" : text
    }
}

/// One emoji's badge under a message.
public struct ReactionSummary: Sendable, Hashable, Identifiable {
    public var emoji: String
    public var count: Int
    public var mine: Bool
    public var byAgent: Bool
    public var id: String { emoji }
}

/// Everything besides the messages that a chat view shows for one thread.
public struct ThreadExtras: Sendable, Equatable {
    public var reactions: [String: [MessageReaction]] = [:]
    public var attachments: [String: [MessageAttachment]] = [:]
    /// Newest first.
    public var pins: [MessagePin] = []

    public init(reactions: [String: [MessageReaction]] = [:], attachments: [String: [MessageAttachment]] = [:],
                pins: [MessagePin] = []) {
        self.reactions = reactions
        self.attachments = attachments
        self.pins = pins
    }

    public func isPinned(_ messageId: String) -> Bool { pins.contains { $0.messageId == messageId } }

    /// Badges in the order the emoji were first used.
    public func summary(for messageId: String) -> [ReactionSummary] {
        var order: [String] = []
        var out: [String: ReactionSummary] = [:]
        for reaction in (reactions[messageId] ?? []).sorted(by: { $0.createdAt < $1.createdAt }) {
            if out[reaction.emoji] == nil {
                order.append(reaction.emoji)
                out[reaction.emoji] = ReactionSummary(emoji: reaction.emoji, count: 0, mine: false, byAgent: false)
            }
            out[reaction.emoji]?.count += 1
            if reaction.actor == .user { out[reaction.emoji]?.mine = true } else { out[reaction.emoji]?.byAgent = true }
        }
        return order.compactMap { out[$0] }
    }
}

/// A deleted message and what hung off it, for Undo.
public struct DeletedMessage: Sendable, Hashable {
    public var message: ChatMessage
    public var reactions: [MessageReaction]
    public var pin: MessagePin?
    public var attachments: [MessageAttachment]
}

extension AppDatabase {
    // MARK: Reactions

    /// Adds the reaction, or removes it when that actor already reacted with that emoji. Returns true when added.
    @discardableResult
    public func toggleReaction(messageId: String, emoji: String, actor: MessageActor) throws -> Bool {
        try writer.write { db in
            let key: [String: DatabaseValueConvertible] = ["messageId": messageId, "emoji": emoji, "actor": actor.rawValue]
            if try MessageReaction.deleteOne(db, key: key) { return false }
            try MessageReaction(messageId: messageId, emoji: emoji, actor: actor).insert(db)
            return true
        }
    }

    /// Adds a reaction unless it is already there.
    public func addReaction(messageId: String, emoji: String, actor: MessageActor) throws {
        try writer.write { db in
            try MessageReaction(messageId: messageId, emoji: emoji, actor: actor).insert(db, onConflict: .ignore)
        }
    }

    public func reactions(messageId: String) throws -> [MessageReaction] {
        try writer.read { db in
            try MessageReaction.filter(Column("messageId") == messageId).order(Column("createdAt"), Column("rowid")).fetchAll(db)
        }
    }

    // MARK: Pins

    /// Pins or unpins a message. Returns true when it is now pinned.
    @discardableResult
    public func togglePin(messageId: String) throws -> Bool {
        try writer.write { db in
            if try MessagePin.deleteOne(db, key: messageId) { return false }
            guard let message = try ChatMessage.fetchOne(db, key: messageId) else { return false }
            try MessagePin(messageId: messageId, threadId: message.threadId).insert(db)
            return true
        }
    }

    public func pins(threadId: String) throws -> [MessagePin] {
        try writer.read { db in
            try MessagePin.filter(Column("threadId") == threadId).order(Column("pinnedAt").desc).fetchAll(db)
        }
    }

    // MARK: Attachments

    @discardableResult
    public func addAttachment(_ attachment: MessageAttachment) throws -> MessageAttachment {
        try writer.write { db in try attachment.insert(db) }
        return attachment
    }

    public func attachments(messageId: String) throws -> [MessageAttachment] {
        try writer.read { db in
            try MessageAttachment.filter(Column("messageId") == messageId).order(Column("createdAt")).fetchAll(db)
        }
    }

    // MARK: Extras observation

    static func fetchThreadExtras(_ db: Database, threadId: String) throws -> ThreadExtras {
        let reactions = try MessageReaction.fetchAll(db, sql: """
            SELECT r.* FROM messageReaction r JOIN message m ON m.id = r.messageId
            WHERE m.threadId = ? ORDER BY r.createdAt, r.rowid
            """, arguments: [threadId])
        let attachments = try MessageAttachment.fetchAll(db, sql: """
            SELECT a.* FROM messageAttachment a JOIN message m ON m.id = a.messageId
            WHERE m.threadId = ? ORDER BY a.createdAt
            """, arguments: [threadId])
        let pins = try MessagePin.filter(Column("threadId") == threadId).order(Column("pinnedAt").desc).fetchAll(db)
        return ThreadExtras(reactions: Dictionary(grouping: reactions, by: \.messageId),
                            attachments: Dictionary(grouping: attachments, by: \.messageId), pins: pins)
    }

    public func threadExtras(threadId: String) throws -> ThreadExtras {
        try writer.read { try Self.fetchThreadExtras($0, threadId: threadId) }
    }

    public func observeThreadExtras(threadId: String) -> AsyncThrowingStream<ThreadExtras, Error> {
        observeValue { try AppDatabase.fetchThreadExtras($0, threadId: threadId) }
    }

    // MARK: Delete with Undo

    /// Deletes one chat message (its reactions, pin and attachment rows go with it) and returns what Undo
    /// needs to put it back.
    @discardableResult
    public func deleteMessage(id: String) throws -> DeletedMessage? {
        try writer.write { db in
            guard let message = try ChatMessage.fetchOne(db, key: id) else { return nil }
            let deleted = DeletedMessage(
                message: message,
                reactions: try MessageReaction.filter(Column("messageId") == id).fetchAll(db),
                pin: try MessagePin.fetchOne(db, key: id),
                attachments: try MessageAttachment.filter(Column("messageId") == id).fetchAll(db))
            _ = try ChatMessage.deleteOne(db, key: id)
            return deleted
        }
    }

    public func restoreMessage(_ deleted: DeletedMessage) throws {
        try writer.write { db in
            guard try ChatThread.exists(db, key: deleted.message.threadId) else { return }
            try deleted.message.insert(db, onConflict: .ignore)
            for reaction in deleted.reactions { try reaction.insert(db, onConflict: .ignore) }
            if let pin = deleted.pin { try pin.insert(db, onConflict: .ignore) }
            for attachment in deleted.attachments { try attachment.insert(db, onConflict: .ignore) }
        }
    }

    // MARK: Branch from Here

    /// A new side thread holding a copy of the chat up to `messageId`, then a "Branched from <Agent>"
    /// divider. Its first run starts a new session seeded with a transcript of the copied part.
    public func branchThread(fromMessageId messageId: String) throws -> ChatThread {
        try writer.write { db in
            guard let target = try ChatMessage.fetchOne(db, key: messageId),
                  let source = try ChatThread.fetchOne(db, key: target.threadId),
                  let agent = try Agent.fetchOne(db, key: source.agentId) else { throw RunQueueError.threadNotFound }
            let all = try ChatMessage.filter(Column("threadId") == source.id)
                .order(Column("createdAt"), Column("rowid")).fetchAll(db)
            let upTo = all.firstIndex { $0.id == messageId }.map { Array(all[...$0]) } ?? []
            let copied = upTo.filter { $0.role != .system && !$0.isStreaming }
            let thread = ChatThread(agentId: agent.id, title: ChatTranscript.branchTitle(source.title),
                                    provider: agent.provider, source: .chat,
                                    seedTranscript: ChatTranscript.branchSeed(messages: copied, agentName: agent.name))
            try thread.insert(db)
            for message in copied {
                var copy = message
                copy.id = newID()
                copy.threadId = thread.id
                copy.meta.streaming = nil
                try copy.insert(db)
                for attachment in try MessageAttachment.filter(Column("messageId") == message.id).fetchAll(db) {
                    var a = attachment
                    a.id = newID()
                    a.messageId = copy.id
                    try a.insert(db)
                }
            }
            try ChatMessage(threadId: thread.id, role: .system, content: ChatTranscript.branchDivider(agentName: agent.name))
                .insert(db)
            return thread
        }
    }

    public func clearSeedTranscript(threadId: String) throws {
        try writer.write { db in
            try db.execute(sql: "UPDATE thread SET seedTranscript = NULL WHERE id = ?", arguments: [threadId])
        }
    }

    // MARK: Side Question threads

    public func createSideThread(agentId: String) throws -> ChatThread {
        try createThread(agentId: agentId, title: ChatTranscript.sideQuestionTitle, source: .side)
    }

    /// Every thread of an agent, Side Question and channel threads included, oldest first.
    public func allThreads(agentId: String) throws -> [ChatThread] {
        try writer.read { db in
            try ChatThread.filter(Column("agentId") == agentId).order(Column("createdAt"), Column("rowid")).fetchAll(db)
        }
    }

    public func deleteThread(id: String) throws {
        try writer.write { db in _ = try ChatThread.deleteOne(db, key: id) }
    }

    /// Side Question threads never outlive their pane; any left over from a quit are removed at launch.
    @discardableResult
    public func deleteSideThreads() throws -> Int {
        try writer.write { db in
            try ChatThread.filter(Column("source") == ThreadSource.side.rawValue).deleteAll(db)
        }
    }

    /// The thread a message belongs to and that thread's agent, when the agent owns it.
    func ownedMessage(_ messageId: String, agentId: String) throws -> (ChatMessage, ChatThread)? {
        try writer.read { db in
            guard let message = try ChatMessage.fetchOne(db, key: messageId),
                  let thread = try ChatThread.fetchOne(db, key: message.threadId),
                  thread.agentId == agentId else { return nil }
            return (message, thread)
        }
    }
}
