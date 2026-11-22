import Foundation
import GRDB

/// `attach_file` and `react` (PRD 7.3.6). Both are scoped to the running agent: files only from its
/// own workspace or `~/Crewbase/Shared`, reactions only on messages in its own threads.
public struct MessageTools: Sendable {
    public let database: AppDatabase
    public let agentId: String
    /// The run's thread and reply (`CREWBASE_THREAD_ID`, `CREWBASE_MESSAGE_ID`).
    public let threadId: String?
    public let messageId: String?

    /// Files larger than this are not attached.
    public static let maxFileSize: Int64 = 200 * 1024 * 1024

    public init(database: AppDatabase, agentId: String, threadId: String? = nil, messageId: String? = nil) {
        self.database = database
        self.agentId = agentId
        self.threadId = threadId
        self.messageId = messageId
    }

    public static let attachFile = ToolSpec(
        name: "attach_file",
        description: "Show the person a file you made (an image, chart, SVG, PDF or document) under your reply in the chat. The file must be in your workspace or the shared folder; give its path (absolute, or relative to your workspace).",
        parameters: [("path", "The file's path.")])
    public static let react = ToolSpec(
        name: "react",
        description: "React to one of the person's messages with an emoji, like a chat app reaction. Use it sparingly, when a reaction fits better than words. Allowed: " + Reactions.palette.joined(separator: " "),
        parameters: [("emoji", "One emoji from the allowed list.")],
        optional: [("message_id", "The message to react to; by default the person's latest message in this chat.")])

    public static let all = [attachFile, react]

    public static func handles(_ name: String) -> Bool { all.contains { $0.name == name } }

    public func tools() -> [ToolSpec] { Self.all }

    public func call(_ name: String, arguments: [String: String]) -> ToolReply {
        do {
            switch name {
            case Self.attachFile.name: return try attach(arguments["path"] ?? "")
            case Self.react.name: return try reactTo(arguments["message_id"], emoji: arguments["emoji"] ?? "")
            default: return ToolReply("Unknown tool: \(name)", isError: true)
            }
        } catch {
            return ToolReply("Error: \(error.localizedDescription)", isError: true)
        }
    }

    // MARK: attach_file

    func attach(_ raw: String) throws -> ToolReply {
        guard let agent = try database.agent(id: agentId) else { return ToolReply("Agent not found.", isError: true) }
        var path = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !path.isEmpty else { return ToolReply("Give the file's path.", isError: true) }
        if path.hasPrefix("file://"), let url = URL(string: path) { path = url.path }
        if path.hasPrefix("~/") { path = NSHomeDirectory() + String(path.dropFirst(1)) }
        if !path.hasPrefix("/") { path = agent.workspaceDir + "/" + path }
        let resolved = URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath()
        let roots = [agent.workspaceDir, database.paths.sharedDir.path]
        guard ImagePolicy.isInside(resolved.path, roots: roots) else {
            return ToolReply("Only files in your workspace (\(agent.workspaceDir)) or the shared folder can be attached.",
                             isError: true)
        }
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: resolved.path, isDirectory: &isDir), !isDir.boolValue else {
            return ToolReply("No file at \(resolved.path).", isError: true)
        }
        let size = ((try? FileManager.default.attributesOfItem(atPath: resolved.path)[.size]) as? NSNumber)?.int64Value ?? 0
        guard size <= Self.maxFileSize else { return ToolReply("That file is too large to attach.", isError: true) }
        guard let reply = try currentReply() else {
            return ToolReply("There is no reply of yours to attach the file to.", isError: true)
        }
        let existing = try database.attachments(messageId: reply.id)
        if existing.contains(where: { $0.path == resolved.path }) {
            return ToolReply("\(resolved.lastPathComponent) is already attached.")
        }
        try database.addAttachment(MessageAttachment(messageId: reply.id, path: resolved.path, size: size, addedBy: .agent))
        return ToolReply("Attached \(resolved.lastPathComponent). It shows under your reply.")
    }

    /// The reply being written: the run's own message, else this agent's latest streaming reply.
    func currentReply() throws -> ChatMessage? {
        if let messageId, let (message, _) = try database.ownedMessage(messageId, agentId: agentId),
           message.role == .assistant {
            return message
        }
        return try database.writer.read { db in
            try ChatMessage.fetchOne(db, sql: """
                SELECT m.* FROM message m JOIN thread t ON t.id = m.threadId
                WHERE t.agentId = ? AND m.role = 'assistant' AND m.meta LIKE '%"streaming":true%'
                ORDER BY m.createdAt DESC LIMIT 1
                """, arguments: [agentId])
        }
    }

    // MARK: react

    func reactTo(_ rawId: String?, emoji raw: String) throws -> ToolReply {
        let emoji = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Reactions.palette.contains(emoji) else {
            return ToolReply("Use one of: " + Reactions.palette.joined(separator: " "), isError: true)
        }
        let target: ChatMessage
        if let id = rawId?.trimmingCharacters(in: .whitespacesAndNewlines), !id.isEmpty {
            guard let (message, _) = try database.ownedMessage(id, agentId: agentId) else {
                return ToolReply("No message with that id in your chats.", isError: true)
            }
            target = message
        } else {
            guard let threadId, let latest = try database.writer.read({ db in
                try ChatMessage.filter(Column("threadId") == threadId && Column("role") == MessageRole.user.rawValue)
                    .order(Column("createdAt").desc, Column("rowid").desc).fetchOne(db)
            }), try database.ownedMessage(latest.id, agentId: agentId) != nil else {
                return ToolReply("There is no message of the person's to react to here.", isError: true)
            }
            target = latest
        }
        try database.addReaction(messageId: target.id, emoji: emoji, actor: .agent)
        return ToolReply("Reacted \(emoji).")
    }
}
