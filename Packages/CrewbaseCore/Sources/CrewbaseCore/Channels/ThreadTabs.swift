import Foundation
import GRDB

/// A thread tab open in an agent's chat header (PRD 7.3.2).
public struct OpenTab: Codable, Sendable, Hashable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "openTab"
    public var agentId: String
    public var threadId: String
    public var position: Int

    public init(agentId: String, threadId: String, position: Int) {
        self.agentId = agentId
        self.threadId = threadId
        self.position = position
    }
}

extension AppDatabase {
    static func fetchOpenTabs(_ db: Database, agentId: String) throws -> [String] {
        try String.fetchAll(db, sql: """
            SELECT o.threadId FROM openTab o JOIN thread t ON t.id = o.threadId
            WHERE o.agentId = ? AND t.channelId IS NULL ORDER BY o.position
            """, arguments: [agentId])
    }

    /// The agent's open side-thread tabs, in order.
    public func openTabs(agentId: String) throws -> [String] {
        try writer.read { try Self.fetchOpenTabs($0, agentId: agentId) }
    }

    public func observeOpenTabs(agentId: String) -> AsyncThrowingStream<[String], Error> {
        observeValue { try AppDatabase.fetchOpenTabs($0, agentId: agentId) }
    }

    /// Replaces the agent's open tabs with `threadIds`, in that order.
    public func setOpenTabs(agentId: String, threadIds: [String]) throws {
        try writer.write { db in
            try db.execute(sql: "DELETE FROM openTab WHERE agentId = ?", arguments: [agentId])
            var seen: Set<String> = []
            for (index, id) in threadIds.enumerated() where seen.insert(id).inserted {
                try OpenTab(agentId: agentId, threadId: id, position: index).insert(db)
            }
        }
    }

    /// Opens a thread as the last tab (no change when it is open already).
    public func addOpenTab(agentId: String, threadId: String) throws {
        try writer.write { db in
            let exists = try OpenTab.filter(Column("agentId") == agentId && Column("threadId") == threadId).fetchCount(db) > 0
            guard !exists else { return }
            let next = (try Int.fetchOne(db, sql: "SELECT MAX(position) FROM openTab WHERE agentId = ?",
                                         arguments: [agentId]) ?? -1) + 1
            try OpenTab(agentId: agentId, threadId: threadId, position: next).insert(db)
        }
    }

    /// Hides a tab. The thread stays in the ▾ list.
    public func closeOpenTab(agentId: String, threadId: String) throws {
        try writer.write { db in
            try db.execute(sql: "DELETE FROM openTab WHERE agentId = ? AND threadId = ?", arguments: [agentId, threadId])
        }
    }
}

/// Tab titles are cut to about this many characters.
public enum ThreadTabTitle {
    public static let length = 14

    public static func short(_ title: String) -> String {
        let flat = title.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
        guard flat.count > length else { return flat }
        return String(flat.prefix(length)).trimmingCharacters(in: .whitespaces) + "…"
    }
}

/// Which tabs fit in the header: the leading ones that fit, with the active tab always kept visible (it
/// replaces the last visible one when it would overflow). The rest stay reachable from ▾.
public enum ThreadTabLayout {
    public static func visible(_ widths: [Double], active: Int?, available: Double) -> [Int] {
        var used = 0.0
        var shown: [Int] = []
        for (index, width) in widths.enumerated() {
            guard used + width <= available else { break }
            used += width
            shown.append(index)
        }
        if let active, active < widths.count, !shown.contains(active) {
            while let last = shown.last, used + widths[active] > available {
                used -= widths[last]
                shown.removeLast()
            }
            shown.append(active)
        }
        return shown
    }
}
