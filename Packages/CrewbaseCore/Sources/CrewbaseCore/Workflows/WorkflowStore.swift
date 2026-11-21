import Foundation
import GRDB

/// A saved workflow (PRD 6, 7.7). `graph` is stored as JSON.
public struct Workflow: Codable, Sendable, Hashable, Identifiable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "workflow"
    public static let defaultName = "Untitled Workflow"

    public var id: String
    public var name: String
    public var graph: WorkflowGraph
    /// Optional client space, for filtering (PRD 7.13). Archived spaces pause scheduled runs.
    public var spaceId: String?
    /// The next scheduled run (schedule triggers only).
    public var nextRun: Int64?
    public var createdAt: Int64
    public var updatedAt: Int64

    public init(id: String = newID(), name: String = Workflow.defaultName, graph: WorkflowGraph = WorkflowGraph(),
                spaceId: String? = nil, nextRun: Int64? = nil, createdAt: Int64 = nowMillis(),
                updatedAt: Int64 = nowMillis()) {
        self.id = id
        self.name = name
        self.graph = graph
        self.spaceId = spaceId
        self.nextRun = nextRun
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    // The graph column is JSON text; encode it explicitly so it reads back the same everywhere.
    enum CodingKeys: String, CodingKey { case id, name, graph, spaceId, nextRun, createdAt, updatedAt }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        graph = WorkflowGraph.decode(try c.decodeIfPresent(String.self, forKey: .graph) ?? "")
        spaceId = try c.decodeIfPresent(String.self, forKey: .spaceId)
        nextRun = try c.decodeIfPresent(Int64.self, forKey: .nextRun)
        createdAt = try c.decode(Int64.self, forKey: .createdAt)
        updatedAt = try c.decode(Int64.self, forKey: .updatedAt)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encode(graph.encoded(), forKey: .graph)
        try c.encodeIfPresent(spaceId, forKey: .spaceId)
        try c.encodeIfPresent(nextRun, forKey: .nextRun)
        try c.encode(createdAt, forKey: .createdAt)
        try c.encode(updatedAt, forKey: .updatedAt)
    }
}

public enum WorkflowRunStatus: String, Codable, Sendable, CaseIterable {
    case running
    case waitingApproval = "waiting_approval"
    case done, error, rejected

    public var label: String {
        switch self {
        case .running: "Running"
        case .waitingApproval: "Waiting for Approval"
        case .done: "Done"
        case .error: "Failed"
        case .rejected: "Rejected"
        }
    }

    public var isFinished: Bool { self == .done || self == .error || self == .rejected }
}

/// How a run started.
public enum WorkflowRunTrigger: String, Codable, Sendable {
    case manual, schedule, webhook

    public var label: String {
        switch self {
        case .manual: "Manual"
        case .schedule: "Scheduled"
        case .webhook: "Webhook"
        }
    }
}

public enum WorkflowStepStatus: String, Codable, Sendable {
    case running, done, error, waiting, rejected
}

/// One step of a run's log.
public struct WorkflowLogEntry: Codable, Sendable, Hashable {
    public var nodeId: String?
    public var type: WorkflowNodeType?
    public var label: String
    public var status: WorkflowStepStatus
    /// The step's output (up to `WorkflowEngine.maxLoggedOutput` characters) or error.
    public var output: String
    public var at: Int64
    public var finishedAt: Int64?
    /// Agent steps: the chat the step ran in.
    public var threadId: String?
    public var agentId: String?

    public init(nodeId: String?, type: WorkflowNodeType? = nil, label: String, status: WorkflowStepStatus,
                output: String = "", at: Int64 = nowMillis(), finishedAt: Int64? = nil, threadId: String? = nil,
                agentId: String? = nil) {
        self.nodeId = nodeId
        self.type = type
        self.label = label
        self.status = status
        self.output = output
        self.at = at
        self.finishedAt = finishedAt
        self.threadId = threadId
        self.agentId = agentId
    }
}

/// What a paused run needs to resume: each finished node's output, the nodes still to visit and the
/// trigger payload.
public struct WorkflowRunState: Codable, Sendable, Hashable {
    public var outputs: [String: String]
    public var queue: [String]
    public var trigger: String

    public init(outputs: [String: String] = [:], queue: [String] = [], trigger: String = "") {
        self.outputs = outputs
        self.queue = queue
        self.trigger = trigger
    }
}

public struct WorkflowRun: Codable, Sendable, Hashable, Identifiable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "workflowRun"

    public var id: String
    public var workflowId: String
    public var status: WorkflowRunStatus
    public var trigger: WorkflowRunTrigger
    public var log: [WorkflowLogEntry]
    public var waitingNode: String?
    public var state: WorkflowRunState
    public var startedAt: Int64
    public var finishedAt: Int64?

    public init(id: String = newID(), workflowId: String, status: WorkflowRunStatus = .running,
                trigger: WorkflowRunTrigger = .manual, log: [WorkflowLogEntry] = [], waitingNode: String? = nil,
                state: WorkflowRunState = WorkflowRunState(), startedAt: Int64 = nowMillis(), finishedAt: Int64? = nil) {
        self.id = id
        self.workflowId = workflowId
        self.status = status
        self.trigger = trigger
        self.log = log
        self.waitingNode = waitingNode
        self.state = state
        self.startedAt = startedAt
        self.finishedAt = finishedAt
    }

    /// The latest log entry per node, for outlines and the inspector's Last Run.
    public func latestEntry(for nodeId: String) -> WorkflowLogEntry? {
        log.last { $0.nodeId == nodeId }
    }

    /// The question of the approval this run waits on.
    public var waitingMessage: String? {
        guard status == .waitingApproval, let waitingNode else { return nil }
        return latestEntry(for: waitingNode)?.output
    }
}

/// A workflow with what its list card shows.
public struct WorkflowSummary: Sendable, Hashable, Identifiable {
    public var workflow: Workflow
    public var lastRunStatus: WorkflowRunStatus?
    public var lastRunAt: Int64?
    /// True when its space is archived: schedules are paused.
    public var paused: Bool
    public var id: String { workflow.id }
}

/// A run waiting on the person, for the menu bar and notifications.
public struct WaitingApproval: Sendable, Hashable, Identifiable {
    public var runId: String
    public var workflowId: String
    public var workflowName: String
    public var message: String
    public var since: Int64
    public var id: String { runId }
}

extension AppDatabase {
    // MARK: Workflows

    @discardableResult
    public func createWorkflow(name: String = Workflow.defaultName, spaceId: String? = nil,
                               graph: WorkflowGraph = WorkflowGraph(), calendar: Calendar = .current,
                               now: Int64 = nowMillis()) throws -> Workflow {
        let workflow = Workflow(name: name, graph: graph, spaceId: spaceId,
                                nextRun: graph.schedule?.nextRun(after: now, calendar: calendar),
                                createdAt: now, updatedAt: now)
        try writer.write { db in try workflow.insert(db) }
        return workflow
    }

    public func workflow(id: String) throws -> Workflow? {
        try writer.read { try Workflow.fetchOne($0, key: id) }
    }

    public func workflows() throws -> [Workflow] {
        try writer.read { try Workflow.order(Column("updatedAt").desc).fetchAll($0) }
    }

    /// Saves an edited graph. A changed schedule (or a trigger that stopped being a schedule)
    /// recomputes the next run.
    public func saveWorkflowGraph(id: String, graph: WorkflowGraph, calendar: Calendar,
                                  now: Int64 = nowMillis()) throws {
        try writer.write { db in
            guard var workflow = try Workflow.fetchOne(db, key: id) else { return }
            guard workflow.graph != graph else { return }
            let oldSchedule = workflow.graph.schedule
            workflow.graph = graph
            workflow.updatedAt = now
            if graph.schedule != oldSchedule || (graph.schedule != nil && workflow.nextRun == nil) {
                workflow.nextRun = graph.schedule?.nextRun(after: now, calendar: calendar)
            }
            try workflow.update(db)
        }
    }

    public func renameWorkflow(id: String, name: String) throws {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        try writer.write { db in
            try db.execute(sql: "UPDATE workflow SET name = ?, updatedAt = ? WHERE id = ?",
                           arguments: [trimmed.isEmpty ? Workflow.defaultName : trimmed, nowMillis(), id])
        }
    }

    public func setWorkflowSpace(id: String, spaceId: String?) throws {
        try writer.write { db in
            try db.execute(sql: "UPDATE workflow SET spaceId = ?, updatedAt = ? WHERE id = ?",
                           arguments: [spaceId, nowMillis(), id])
        }
    }

    public func setWorkflowNextRun(id: String, nextRun: Int64?) throws {
        try writer.write { db in
            try db.execute(sql: "UPDATE workflow SET nextRun = ? WHERE id = ?", arguments: [nextRun, id])
        }
    }

    /// Deletes a workflow and its runs. Usage rows of its LLM and agent steps stay.
    public func deleteWorkflow(id: String) throws {
        _ = try writer.write { db in try Workflow.deleteOne(db, key: id) }
    }

    /// Workflows whose space is archived.
    public func pausedWorkflowIds() throws -> Set<String> {
        try writer.read { try Self.fetchPausedWorkflowIds($0) }
    }

    static func fetchPausedWorkflowIds(_ db: Database) throws -> Set<String> {
        Set(try String.fetchAll(db, sql: """
            SELECT w.id FROM workflow w JOIN space s ON s.id = w.spaceId WHERE s.archived = 1
            """))
    }

    public func observeWorkflowSummaries() -> AsyncThrowingStream<[WorkflowSummary], Error> {
        observeValue { db in
            let paused = try Self.fetchPausedWorkflowIds(db)
            let rows = try Row.fetchAll(db, sql: """
                SELECT r.workflowId AS id, r.status AS status, r.startedAt AS at FROM workflowRun r
                WHERE r.startedAt = (SELECT MAX(r2.startedAt) FROM workflowRun r2 WHERE r2.workflowId = r.workflowId)
                """)
            var last: [String: (String, Int64)] = [:]
            for row in rows { last[row["id"]] = (row["status"], row["at"]) }
            return try Workflow.order(Column("updatedAt").desc).fetchAll(db).map { workflow in
                let entry = last[workflow.id]
                return WorkflowSummary(workflow: workflow, lastRunStatus: entry.flatMap { WorkflowRunStatus(rawValue: $0.0) },
                                       lastRunAt: entry?.1, paused: paused.contains(workflow.id))
            }
        }
    }

    // MARK: Runs

    public func workflowRun(id: String) throws -> WorkflowRun? {
        try writer.read { try WorkflowRun.fetchOne($0, key: id) }
    }

    /// A workflow's newest runs first.
    public func workflowRuns(workflowId: String, limit: Int = 20) throws -> [WorkflowRun] {
        try writer.read { db in
            try WorkflowRun.filter(Column("workflowId") == workflowId).order(Column("startedAt").desc, Column("rowid").desc)
                .limit(limit).fetchAll(db)
        }
    }

    public func observeWorkflowRuns(workflowId: String, limit: Int = 20) -> AsyncThrowingStream<[WorkflowRun], Error> {
        observeValue { db in
            try WorkflowRun.filter(Column("workflowId") == workflowId).order(Column("startedAt").desc, Column("rowid").desc)
                .limit(limit).fetchAll(db)
        }
    }

    public func observeWaitingApprovals() -> AsyncThrowingStream<[WaitingApproval], Error> {
        observeValue { try Self.fetchWaitingApprovals($0) }
    }

    public func waitingApprovals() throws -> [WaitingApproval] {
        try writer.read { try Self.fetchWaitingApprovals($0) }
    }

    static func fetchWaitingApprovals(_ db: Database) throws -> [WaitingApproval] {
        let runs = try WorkflowRun.filter(Column("status") == WorkflowRunStatus.waitingApproval.rawValue)
            .order(Column("startedAt").desc).fetchAll(db)
        let names = Dictionary(try Row.fetchAll(db, sql: "SELECT id, name FROM workflow").map {
            (($0["id"] as String), ($0["name"] as String))
        }, uniquingKeysWith: { a, _ in a })
        return runs.map { run in
            let since = run.waitingNode.flatMap { run.latestEntry(for: $0)?.at } ?? run.startedAt
            return WaitingApproval(runId: run.id, workflowId: run.workflowId,
                                   workflowName: names[run.workflowId] ?? Workflow.defaultName,
                                   message: run.waitingMessage ?? WorkflowNodeData.defaultApproval, since: since)
        }
    }

    /// Marks runs a quit or crash left `running` as failed. Runs waiting for approval keep waiting.
    public func failInterruptedWorkflowRuns(now: Int64 = nowMillis()) throws {
        try writer.write { db in
            let runs = try WorkflowRun.filter(Column("status") == WorkflowRunStatus.running.rawValue).fetchAll(db)
            for var run in runs {
                for index in run.log.indices where run.log[index].status == .running {
                    run.log[index].status = .error
                    run.log[index].output = "Crewbase quit during this step."
                    run.log[index].finishedAt = now
                }
                run.status = .error
                run.finishedAt = now
                try run.update(db)
            }
        }
    }
}

// MARK: - Scheduled workflows

/// What one scheduler tick does for schedule triggers: the same rules as routines (PRD 7.6) — give a
/// new schedule its next run, skip slots more than an hour stale, store the next slot before running,
/// and pause workflows whose space is archived.
public enum WorkflowSchedulePlan {
    public enum Action: Sendable, Equatable {
        case reschedule(workflowId: String, nextRun: Int64?)
        case run(workflowId: String, nextRun: Int64?)
    }

    public static func actions(for workflows: [Workflow], paused: Set<String> = [], now: Int64,
                               calendar: Calendar) -> [Action] {
        var out: [Action] = []
        for workflow in workflows {
            guard let schedule = workflow.graph.schedule else {
                if workflow.nextRun != nil { out.append(.reschedule(workflowId: workflow.id, nextRun: nil)) }
                continue
            }
            let next = schedule.nextRun(after: now, calendar: calendar)
            guard let slot = workflow.nextRun else {
                out.append(.reschedule(workflowId: workflow.id, nextRun: next))
                continue
            }
            guard slot <= now else { continue }
            if now - slot > SchedulerPlan.staleAfterMs || paused.contains(workflow.id) {
                out.append(.reschedule(workflowId: workflow.id, nextRun: next))
            } else {
                out.append(.run(workflowId: workflow.id, nextRun: next))
            }
        }
        return out
    }
}
