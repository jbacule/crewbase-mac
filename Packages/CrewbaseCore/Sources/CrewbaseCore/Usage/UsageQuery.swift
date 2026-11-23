import Foundation
import GRDB

// MARK: - Filters and results (PRD 7.8, 7.13)

/// What the Usage screen measures: dollars reported by the CLI, or input plus output tokens.
public enum UsageMetric: String, Sendable, CaseIterable, Hashable {
    case cost, tokens
}

/// The breakdown table's tabs.
public enum UsageDimension: String, Sendable, CaseIterable, Hashable {
    case model, agent, day, skill, source, space
}

/// Which runs count by the space recorded on the run (not the agent's current space).
public enum UsageSpaceScope: Sendable, Hashable {
    case all
    case personal
    case space(String)
}

/// The account a usage ring opened Usage for.
public struct UsageAccountFilter: Sendable, Hashable {
    public var accountId: String
    /// Set for an account that is the person's own CLI login: runs of this provider recorded before
    /// accounts existed (no `accountId`) also ran on it.
    public var unattributedProvider: ProviderID?

    public init(accountId: String, unattributedProvider: ProviderID? = nil) {
        self.accountId = accountId
        self.unattributedProvider = unattributedProvider
    }

    public init(account: Account) {
        self.init(accountId: account.id, unattributedProvider: account.isSystem ? account.provider : nil)
    }
}

public struct UsageFilter: Sendable, Hashable {
    /// Today plus the `days - 1` local days before it.
    public var days: Int
    public var agentId: String?
    public var space: UsageSpaceScope
    public var account: UsageAccountFilter?
    public var provider: ProviderID?
    public var now: Date
    public var calendar: Calendar

    public init(days: Int = 30, agentId: String? = nil, space: UsageSpaceScope = .all,
                account: UsageAccountFilter? = nil, provider: ProviderID? = nil,
                now: Date = Date(), calendar: Calendar = .current) {
        self.days = max(1, days)
        self.agentId = agentId
        self.space = space
        self.account = account
        self.provider = provider
        self.now = now
        self.calendar = calendar
    }

    /// Local midnight of each day in range, oldest first, plus the midnight that ends the range.
    public var dayBoundaries: [Date] {
        let today = calendar.startOfDay(for: now)
        return (0...days).compactMap { offset in
            calendar.date(byAdding: .day, value: offset - (days - 1), to: today)
        }
    }
}

public struct UsageTotals: Sendable, Equatable {
    public var runs = 0
    public var costUsd = 0.0
    public var inputTokens = 0
    public var outputTokens = 0
    public var cacheRead = 0
    public var cacheWrite = 0

    public init(runs: Int = 0, costUsd: Double = 0, inputTokens: Int = 0, outputTokens: Int = 0,
                cacheRead: Int = 0, cacheWrite: Int = 0) {
        self.runs = runs
        self.costUsd = costUsd
        self.inputTokens = inputTokens
        self.outputTokens = outputTokens
        self.cacheRead = cacheRead
        self.cacheWrite = cacheWrite
    }

    /// Input plus output, the figure the Tokens metric uses.
    public var tokens: Int { inputTokens + outputTokens }

    public func value(_ metric: UsageMetric) -> Double {
        metric == .cost ? costUsd : Double(tokens)
    }
}

/// One row of a breakdown, or one provider in the header.
public struct UsageGroup: Sendable, Equatable, Identifiable {
    /// Stable key: a model id, agent id, `yyyy-MM-dd`, skill name, source, space id; empty for the
    /// "No Skill" and "Personal" buckets.
    public var key: String
    public var label: String
    public var runs: Int
    public var costUsd: Double
    public var tokens: Int
    /// The agent or space this row stands for no longer exists; `label` is the name it had then.
    public var isDeleted: Bool

    public var id: String { key }

    public init(key: String, label: String, runs: Int, costUsd: Double, tokens: Int, isDeleted: Bool = false) {
        self.key = key
        self.label = label
        self.runs = runs
        self.costUsd = costUsd
        self.tokens = tokens
        self.isDeleted = isDeleted
    }

    public func value(_ metric: UsageMetric) -> Double {
        metric == .cost ? costUsd : Double(tokens)
    }

    /// Share of the filtered total, 0–1, measured in the chosen metric. In the Skill breakdown a run
    /// counts toward each of its skills, so shares there can add up to more than 1.
    public func share(_ metric: UsageMetric, of totals: UsageTotals) -> Double {
        let total = totals.value(metric)
        guard total > 0 else { return 0 }
        return min(1, max(0, value(metric) / total))
    }
}

/// One local day of the daily chart.
public struct UsageDay: Sendable, Equatable, Identifiable {
    /// `yyyy-MM-dd` in the filter's calendar.
    public var key: String
    /// Local midnight that starts the day.
    public var start: Date
    public var runs: Int
    public var costUsd: Double
    public var tokens: Int

    public var id: String { key }

    public func value(_ metric: UsageMetric) -> Double {
        metric == .cost ? costUsd : Double(tokens)
    }
}

public struct UsageReport: Sendable, Equatable {
    public var filter: UsageFilter
    public var totals: UsageTotals
    /// Per provider, most expensive first.
    public var providers: [UsageGroup]
    /// Every day in range, oldest first, zero-filled.
    public var daily: [UsageDay]
    public var breakdowns: [UsageDimension: [UsageGroup]]

    public func breakdown(_ dimension: UsageDimension, sortedBy metric: UsageMetric) -> [UsageGroup] {
        let rows = breakdowns[dimension] ?? []
        if dimension == .day { return rows }
        return rows.sorted { a, b in
            let (va, vb) = (a.value(metric), b.value(metric))
            if va != vb { return va > vb }
            let (oa, ob) = (a.value(metric == .cost ? .tokens : .cost), b.value(metric == .cost ? .tokens : .cost))
            if oa != ob { return oa > ob }
            if a.runs != b.runs { return a.runs > b.runs }
            return a.label.localizedStandardCompare(b.label) == .orderedAscending
        }
    }
}

/// Labels for buckets that have no name of their own.
public enum UsageLabel {
    public static let deletedAgent = "Deleted Agent"
    public static let noSkill = "No Skill"
    public static let personal = "Personal"
    public static let deletedSpace = "Deleted Space"
    /// Usage of workflow LLM steps, which have no agent.
    public static let workflowSteps = "Workflow LLM Steps"

    /// "Writer (Deleted)", or the generic label when no name was recorded.
    public static func deleted(_ name: String?, fallback: String) -> String {
        guard let name, !name.isEmpty else { return fallback }
        return "\(name) (Deleted)"
    }
    public static let defaultModel = "Default"

    public static func source(_ raw: String) -> String {
        switch raw {
        case "chat": "Chat"
        case "task": "Task"
        case "routine": "Routine"
        case "workflow": "Workflow"
        case "channel": "Channel"
        case "suggestion": "Suggestions"
        default: raw.capitalized
        }
    }

    /// The catalog name for a model id ("claude-haiku-5-5" → its display name), or the id itself.
    public static func model(_ id: String) -> String {
        if id.isEmpty || id == "default" { return defaultModel }
        for provider in ProviderID.allCases {
            if let option = provider.info.models.first(where: { $0.id == id }) { return option.name }
        }
        return id
    }
}

// MARK: - Queries

extension AppDatabase {
    /// Usage for the filter, computed with SQL aggregates (rows are never loaded one by one). `test` runs
    /// (Test Connection) never count.
    public func usageReport(_ filter: UsageFilter) throws -> UsageReport {
        try writer.read { try Self.usageReport($0, filter: filter) }
    }

    /// Changes whenever a run starts or finishes, so the Usage screen can refresh itself.
    public func observeRunActivity() -> AsyncThrowingStream<RunActivity, Error> {
        observeValue { db in
            let row = try Row.fetchOne(db, sql: """
                SELECT COUNT(*) AS n, COUNT(finishedAt) AS finished, COALESCE(MAX(finishedAt), 0) AS last FROM run
                """)
            return RunActivity(runs: row?["n"] ?? 0, finished: row?["finished"] ?? 0, lastFinishedAt: row?["last"] ?? 0)
        }
    }

    static func usageReport(_ db: Database, filter: UsageFilter) throws -> UsageReport {
        let bounds = filter.dayBoundaries
        let start = bounds.first.map(millis) ?? 0
        let end = bounds.last.map(millis) ?? Int64.max
        var conditions = ["r.source != 'test'", "r.startedAt >= ?", "r.startedAt < ?"]
        var arguments: [DatabaseValue] = [start.databaseValue, end.databaseValue]
        if let agentId = filter.agentId {
            conditions.append("r.agentId = ?")
            arguments.append(agentId.databaseValue)
        }
        switch filter.space {
        case .all: break
        case .personal: conditions.append("r.spaceId IS NULL")
        case .space(let id):
            conditions.append("r.spaceId = ?")
            arguments.append(id.databaseValue)
        }
        if let account = filter.account {
            if let provider = account.unattributedProvider {
                conditions.append("(r.accountId = ? OR (r.accountId IS NULL AND r.provider = ?))")
                arguments.append(contentsOf: [account.accountId.databaseValue, provider.rawValue.databaseValue])
            } else {
                conditions.append("r.accountId = ?")
                arguments.append(account.accountId.databaseValue)
            }
        }
        if let provider = filter.provider {
            conditions.append("r.provider = ?")
            arguments.append(provider.rawValue.databaseValue)
        }
        let whereSQL = conditions.joined(separator: " AND ")
        let args = StatementArguments(arguments)

        // Totals
        let totalsRow = try Row.fetchOne(db, sql: """
            SELECT COUNT(*) AS runs, TOTAL(r.costUsd) AS cost, TOTAL(r.inputTokens) AS input,
                   TOTAL(r.outputTokens) AS output, TOTAL(r.cacheRead) AS cacheRead, TOTAL(r.cacheWrite) AS cacheWrite
            FROM run r WHERE \(whereSQL)
            """, arguments: args)
        let totals = UsageTotals(runs: totalsRow?["runs"] ?? 0, costUsd: totalsRow?["cost"] ?? 0,
                                 inputTokens: Int(totalsRow?["input"] ?? 0.0), outputTokens: Int(totalsRow?["output"] ?? 0.0),
                                 cacheRead: Int(totalsRow?["cacheRead"] ?? 0.0),
                                 cacheWrite: Int(totalsRow?["cacheWrite"] ?? 0.0))

        // Groups: `keySQL` and `labelSQL` are expressions over `r` and any joined tables; `recordedSQL` is
        // the name stored on the group's latest run, for agents and spaces deleted since.
        func groups(key keySQL: String, label labelSQL: String, recorded recordedSQL: String = "NULL",
                    joins: String = "") throws -> [(String, String?, Int, Double, Int, String?)] {
            try Row.fetchAll(db, sql: """
                SELECT \(keySQL) AS k, MAX(\(labelSQL)) AS label, COUNT(*) AS runs, TOTAL(r.costUsd) AS cost,
                       TOTAL(r.inputTokens + r.outputTokens) AS tokens, \(recordedSQL) AS recorded
                FROM run r \(joins) WHERE \(whereSQL) GROUP BY k
                """, arguments: args).map { row in
                (row["k"] ?? "", row["label"], row["runs"] ?? 0, row["cost"] ?? 0, Int(row["tokens"] ?? 0.0), row["recorded"])
            }
        }

        let providers = try groups(key: "r.provider", label: "r.provider").map { key, _, runs, cost, tokens, _ in
            UsageGroup(key: key, label: ProviderID(rawValue: key)?.info.name ?? key, runs: runs, costUsd: cost, tokens: tokens)
        }.sorted { ($0.costUsd, $0.tokens) > ($1.costUsd, $1.tokens) }

        let model = try groups(key: "COALESCE(NULLIF(r.model, ''), 'default')", label: "r.model").map { key, _, runs, cost, tokens, _ in
            UsageGroup(key: key, label: UsageLabel.model(key), runs: runs, costUsd: cost, tokens: tokens)
        }
        let agent = try groups(key: "r.agentId", label: "a.name",
                               recorded: """
                                   (SELECT r2.agentName FROM run r2 WHERE r2.agentId = r.agentId AND r2.agentName != ''
                                    ORDER BY r2.startedAt DESC LIMIT 1)
                                   """,
                               joins: "LEFT JOIN agent a ON a.id = r.agentId")
            .map { key, name, runs, cost, tokens, recorded in
                // Workflow LLM steps run without an agent.
                key.isEmpty
                    ? UsageGroup(key: key, label: UsageLabel.workflowSteps, runs: runs, costUsd: cost, tokens: tokens)
                    : UsageGroup(key: key, label: name ?? UsageLabel.deleted(recorded, fallback: UsageLabel.deletedAgent),
                                 runs: runs, costUsd: cost, tokens: tokens, isDeleted: name == nil)
            }
        // A run counts toward every skill assigned when it ran; runs without skills go to "No Skill".
        let skill = try groups(key: "COALESCE(j.value, '')", label: "j.value",
                               joins: "LEFT JOIN json_each(CASE WHEN json_valid(r.skills) THEN r.skills ELSE '[]' END) j")
            .map { key, _, runs, cost, tokens, _ in
                UsageGroup(key: key, label: key.isEmpty ? UsageLabel.noSkill : key, runs: runs, costUsd: cost, tokens: tokens)
            }
        let source = try groups(key: "r.source", label: "r.source").map { key, _, runs, cost, tokens, _ in
            UsageGroup(key: key, label: UsageLabel.source(key), runs: runs, costUsd: cost, tokens: tokens)
        }
        let space = try groups(key: "COALESCE(r.spaceId, '')", label: "s.name",
                               recorded: """
                                   (SELECT r2.spaceName FROM run r2 WHERE r2.spaceId = r.spaceId AND r2.spaceName IS NOT NULL
                                    ORDER BY r2.startedAt DESC LIMIT 1)
                                   """,
                               joins: "LEFT JOIN space s ON s.id = r.spaceId")
            .map { key, name, runs, cost, tokens, recorded in
                key.isEmpty
                    ? UsageGroup(key: key, label: UsageLabel.personal, runs: runs, costUsd: cost, tokens: tokens)
                    : UsageGroup(key: key, label: name ?? UsageLabel.deleted(recorded, fallback: UsageLabel.deletedSpace),
                                 runs: runs, costUsd: cost, tokens: tokens, isDeleted: name == nil)
            }

        // Daily: one row per local day in range from a VALUES list of day boundaries, so DST and the
        // configured time zone are respected and empty days come back as zeros.
        var daily: [UsageDay] = []
        if bounds.count > 1 {
            let formatter = DateFormatter()
            formatter.calendar = filter.calendar
            formatter.timeZone = filter.calendar.timeZone
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = "yyyy-MM-dd"
            let values = (0..<(bounds.count - 1)).map { _ in "(?, ?, ?)" }.joined(separator: ", ")
            var dayArgs: [DatabaseValue] = []
            for index in 0..<(bounds.count - 1) {
                dayArgs.append(contentsOf: [index.databaseValue, millis(bounds[index]).databaseValue,
                                            millis(bounds[index + 1]).databaseValue])
            }
            let rows = try Row.fetchAll(db, sql: """
                WITH d(idx, dayStart, dayEnd) AS (VALUES \(values))
                SELECT d.idx AS idx, COUNT(r.id) AS runs, TOTAL(r.costUsd) AS cost,
                       TOTAL(r.inputTokens + r.outputTokens) AS tokens
                FROM d LEFT JOIN run r ON r.startedAt >= d.dayStart AND r.startedAt < d.dayEnd AND \(whereSQL)
                GROUP BY d.idx ORDER BY d.idx
                """, arguments: StatementArguments(dayArgs + arguments))
            daily = rows.map { row in
                let index: Int = row["idx"] ?? 0
                let start = bounds[index]
                return UsageDay(key: formatter.string(from: start), start: start, runs: row["runs"] ?? 0,
                                costUsd: row["cost"] ?? 0, tokens: Int(row["tokens"] ?? 0.0))
            }
        }
        let dayRows = daily.filter { $0.runs > 0 }.reversed().map { day in
            UsageGroup(key: day.key, label: day.key, runs: day.runs, costUsd: day.costUsd, tokens: day.tokens)
        }

        return UsageReport(filter: filter, totals: totals, providers: providers, daily: daily,
                           breakdowns: [.model: model, .agent: agent, .day: Array(dayRows), .skill: skill,
                                        .source: source, .space: space])
    }

    private static func millis(_ date: Date) -> Int64 { Int64((date.timeIntervalSince1970 * 1000).rounded()) }
}

/// A cheap fingerprint of the `run` table for live updates.
public struct RunActivity: Sendable, Equatable {
    public var runs: Int
    public var finished: Int
    public var lastFinishedAt: Int64
}
