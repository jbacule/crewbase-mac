import Foundation
import GRDB

/// Read-only tools over the running agent's own threads, channel threads included (PRD 7.4). An agent
/// never sees another agent's threads.
public struct ThreadTools: Sendable {
    public let database: AppDatabase
    public let agentId: String

    public init(database: AppDatabase, agentId: String) {
        self.database = database
        self.agentId = agentId
    }

    public static let listThreads = ToolSpec(
        name: "list_threads",
        description: "List your own chats with the user (all your threads, including channel threads), newest first: id, title, source and when each was last updated.",
        optional: [("limit", "How many threads to list (default 20, at most 100).")], integers: ["limit"])
    public static let searchThreads = ToolSpec(
        name: "search_threads",
        description: "Search the messages in your own chats with the user for words or a phrase. Returns matching messages with their thread ids; use read_thread to read one. Use this when the user refers to something from another chat.",
        parameters: [("query", "Words or a phrase to look for.")],
        optional: [("limit", "How many matches to return (default 20, at most 100).")], integers: ["limit"])
    public static let readThread = ToolSpec(
        name: "read_thread",
        description: "Read the latest messages of one of your own threads, as \"role: text\" lines.",
        parameters: [("thread_id", "The thread id from list_threads or search_threads.")],
        optional: [("limit", "How many of the latest messages to read (default 30, at most 200).")], integers: ["limit"])

    public static let all = [listThreads, searchThreads, readThread]

    public static func handles(_ name: String) -> Bool { all.contains { $0.name == name } }

    public func tools() -> [ToolSpec] { Self.all }

    public func call(_ name: String, arguments: [String: String]) -> ToolReply {
        func limit(_ fallback: Int, max: Int) -> Int {
            min(Swift.max(Int(arguments["limit"] ?? "") ?? fallback, 1), max)
        }
        do {
            switch name {
            case Self.listThreads.name: return try list(limit: limit(20, max: 100))
            case Self.searchThreads.name: return try search(arguments["query"] ?? "", limit: limit(20, max: 100))
            case Self.readThread.name: return try read(arguments["thread_id"] ?? "", limit: limit(30, max: 200))
            default: return ToolReply("Unknown tool: \(name)", isError: true)
            }
        } catch {
            return ToolReply("Error: \(error.localizedDescription)", isError: true)
        }
    }

    static func date(_ ms: Int64) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return formatter.string(from: Date(timeIntervalSince1970: TimeInterval(ms) / 1000))
    }

    func list(limit: Int) throws -> ToolReply {
        let threads = try database.writer.read { db in
            try ChatThread.filter(Column("agentId") == agentId && Column("source") != ThreadSource.side.rawValue).order(Column("updatedAt").desc).limit(limit).fetchAll(db)
        }
        guard !threads.isEmpty else { return ToolReply("You have no threads yet.") }
        return ToolReply(threads.map { "\($0.id) · \($0.title) · \($0.source.rawValue) · updated \(Self.date($0.updatedAt))" }
            .joined(separator: "\n"))
    }

    func search(_ raw: String, limit: Int) throws -> ToolReply {
        let query = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return ToolReply("Give a query to search for.", isError: true) }
        let escaped = query.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "%", with: "\\%").replacingOccurrences(of: "_", with: "\\_")
        let rows = try database.writer.read { db in
            try Row.fetchAll(db, sql: """
                SELECT m.threadId AS threadId, t.title AS title, t.source AS source, m.role AS role,
                       m.content AS content, m.createdAt AS createdAt
                FROM message m JOIN thread t ON t.id = m.threadId
                WHERE t.agentId = :agent AND t.source != 'side' AND (m.content LIKE :p ESCAPE '\\' OR t.title LIKE :p ESCAPE '\\')
                ORDER BY m.createdAt DESC LIMIT :limit
                """, arguments: ["agent": agentId, "p": "%\(escaped)%", "limit": limit])
        }
        guard !rows.isEmpty else { return ToolReply("No messages in your threads match “\(query)”.") }
        let lines = rows.map { row -> String in
            let content: String = row["content"]
            let snippet = AppDatabase.snippet(content, around: query) ?? ""
            let title: String = row["title"]
            let source: String = row["source"]
            let threadId: String = row["threadId"]
            let role: String = row["role"]
            let at: Int64 = row["createdAt"]
            return "thread \(threadId) (“\(title)”, \(source)) · \(role) · \(Self.date(at)): \(snippet)"
        }
        return ToolReply(lines.joined(separator: "\n"))
    }

    func read(_ threadId: String, limit: Int) throws -> ToolReply {
        guard let thread = try database.thread(id: threadId), thread.agentId == agentId else {
            return ToolReply("You have no thread with that id. Use list_threads to see your threads.", isError: true)
        }
        let messages = try database.messages(threadId: threadId).filter { !$0.content.isEmpty }
        let shown = messages.suffix(limit)
        var lines = ["Thread “\(thread.title)” (\(thread.source.rawValue), \(messages.count) messages, showing the latest \(shown.count)):"]
        lines += shown.map { message in
            let text = message.content.count > 4000 ? String(message.content.prefix(4000)) + "…" : message.content
            return "\(message.role.rawValue): \(text)"
        }
        return ToolReply(lines.joined(separator: "\n"))
    }
}
