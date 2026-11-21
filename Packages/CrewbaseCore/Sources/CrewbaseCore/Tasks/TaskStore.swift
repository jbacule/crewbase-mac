import Foundation
import GRDB

/// PRD 7.5: waiting (queued) → working → needs_you (finished, unread) → done (opened); errors → failed.
public enum TaskStatus: String, Codable, Sendable, CaseIterable {
    case waiting
    case working
    case needsYou = "needs_you"
    case done
    case failed
    case stopped

    /// The task status a finished run leaves behind.
    public init(finished run: RunStatus) {
        switch run {
        case .done: self = .needsYou
        case .error: self = .failed
        case .stopped: self = .stopped
        case .queued: self = .waiting
        case .running: self = .working
        }
    }
}

/// A background task: one prompt run in its own thread (source `task`).
public struct TaskRecord: Codable, Sendable, Hashable, Identifiable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "task"
    /// Characters kept for a task's one-line summary.
    public static let summaryLength = 160

    public var id: String
    public var agentId: String
    public var threadId: String?
    public var prompt: String
    public var status: TaskStatus
    public var summary: String
    public var createdAt: Int64
    public var updatedAt: Int64

    public init(id: String = newID(), agentId: String, threadId: String?, prompt: String,
                status: TaskStatus = .waiting, summary: String = "", createdAt: Int64 = nowMillis(),
                updatedAt: Int64 = nowMillis()) {
        self.id = id
        self.agentId = agentId
        self.threadId = threadId
        self.prompt = prompt
        self.status = status
        self.summary = summary
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    /// A one-line summary of a reply: Markdown marks removed, whitespace collapsed, at most 160 characters.
    public static func summarize(_ reply: String) -> String {
        var text = reply.replacingOccurrences(of: "```[^\\n]*", with: " ", options: .regularExpression)
        text = text.replacingOccurrences(of: "\\[([^\\]]*)\\]\\([^)]*\\)", with: "$1", options: .regularExpression)
        text = text.replacingOccurrences(of: "(?m)^\\s{0,3}(#{1,6}|>|[-*+]|\\d+\\.)\\s+", with: "",
                                         options: .regularExpression)
        text = text.replacingOccurrences(of: "[*_`~]", with: "", options: .regularExpression)
        text = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard text.count > summaryLength else { return text }
        return String(text.prefix(summaryLength - 1)).trimmingCharacters(in: .whitespaces) + "…"
    }
}

/// A finished reply for the menu bar's recent list.
public struct RecentReply: Sendable, Hashable, Identifiable {
    public var messageId: String
    public var agentId: String
    public var threadId: String
    public var preview: String
    public var createdAt: Int64
    public var id: String { messageId }
}

/// The routine that runs next, for the menu bar.
public struct UpcomingRoutine: Sendable, Hashable {
    public var name: String
    public var agentId: String
    public var nextRun: Int64
}

extension AppDatabase {
    /// Creates a task with its own thread (source `task`, titled after the prompt), status `waiting`.
    @discardableResult
    public func createTask(agentId: String, prompt: String) throws -> TaskRecord {
        let title = String(prompt.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\n", with: " ").prefix(60))
        let thread = try createThread(agentId: agentId, title: title.isEmpty ? ChatThread.defaultTitle : title,
                                      source: .task)
        let task = TaskRecord(agentId: agentId, threadId: thread.id, prompt: prompt)
        try writer.write { db in try task.insert(db) }
        return task
    }

    public func task(id: String) throws -> TaskRecord? {
        try writer.read { try TaskRecord.fetchOne($0, key: id) }
    }

    public func task(threadId: String) throws -> TaskRecord? {
        try writer.read { try TaskRecord.filter(Column("threadId") == threadId).fetchOne($0) }
    }

    /// Updates a task's status, and its summary when one is given.
    public func updateTask(id: String, status: TaskStatus, summary: String? = nil) throws {
        try writer.write { db in
            guard var task = try TaskRecord.fetchOne(db, key: id) else { return }
            task.status = status
            if let summary { task.summary = summary }
            task.updatedAt = nowMillis()
            try task.update(db)
        }
    }

    /// Tasks newest first, optionally only those with one of `statuses`.
    public func tasks(statuses: Set<TaskStatus>? = nil, limit: Int = 200) throws -> [TaskRecord] {
        try writer.read { db in
            var request = TaskRecord.order(Column("updatedAt").desc)
            if let statuses { request = request.filter(statuses.map(\.rawValue).contains(Column("status"))) }
            return try request.limit(limit).fetchAll(db)
        }
    }

    public func observeTasks(limit: Int = 200) -> AsyncThrowingStream<[TaskRecord], Error> {
        observeValue { db in try TaskRecord.order(Column("updatedAt").desc).limit(limit).fetchAll(db) }
    }

    /// The newest finished assistant replies (not test runs), newest first.
    public func recentReplies(limit: Int = 5, since: Int64? = nil) throws -> [RecentReply] {
        try writer.read { db in try Self.fetchRecentReplies(db, limit: limit, since: since) }
    }

    public func observeRecentReplies(limit: Int = 5) -> AsyncThrowingStream<[RecentReply], Error> {
        observeValue { db in try Self.fetchRecentReplies(db, limit: limit, since: nil) }
    }

    static func fetchRecentReplies(_ db: Database, limit: Int, since: Int64?) throws -> [RecentReply] {
        let rows = try Row.fetchAll(db, sql: """
            SELECT m.id AS id, m.threadId AS threadId, t.agentId AS agentId, m.content AS content,
                   m.createdAt AS createdAt
            FROM message m JOIN thread t ON t.id = m.threadId
            WHERE m.role = 'assistant' AND m.content != '' AND t.source != 'test'
              AND json_extract(m.meta, '$.streaming') IS NOT 1
              AND m.createdAt >= ?
            ORDER BY m.createdAt DESC LIMIT ?
            """, arguments: [since ?? 0, limit])
        return rows.map { row in
            RecentReply(messageId: row["id"], agentId: row["agentId"], threadId: row["threadId"],
                        preview: TaskRecord.summarize(row["content"]), createdAt: row["createdAt"])
        }
    }

    /// The active routine with the earliest next run, if any (routines arrive in Phase 5).
    public func nextRoutine() throws -> UpcomingRoutine? {
        try writer.read { db in
            guard let row = try Row.fetchOne(db, sql: """
                SELECT name, agentId, nextRun FROM routine
                WHERE active = 1 AND nextRun IS NOT NULL ORDER BY nextRun LIMIT 1
                """) else { return nil }
            return UpcomingRoutine(name: row["name"], agentId: row["agentId"], nextRun: row["nextRun"])
        }
    }
}
