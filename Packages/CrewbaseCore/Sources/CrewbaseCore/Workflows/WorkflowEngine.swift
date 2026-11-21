import Foundation
import GRDB

/// What a step needs to know about the run it belongs to.
public struct WorkflowStepContext: Sendable {
    public var workflowId: String
    public var workflowName: String
    public var workflowSpaceId: String?
    public var runId: String
    public var nodeId: String

    public init(workflowId: String, workflowName: String, workflowSpaceId: String?, runId: String, nodeId: String) {
        self.workflowId = workflowId
        self.workflowName = workflowName
        self.workflowSpaceId = workflowSpaceId
        self.runId = runId
        self.nodeId = nodeId
    }
}

/// The result of an LLM or Agent step.
public struct WorkflowStepOutcome: Sendable, Equatable {
    public var text: String
    public var error: String?
    public var threadId: String?
    public var agentId: String?

    public init(text: String = "", error: String? = nil, threadId: String? = nil, agentId: String? = nil) {
        self.text = text
        self.error = error
        self.threadId = threadId
        self.agentId = agentId
    }

    public static func failure(_ message: String, threadId: String? = nil, agentId: String? = nil) -> WorkflowStepOutcome {
        WorkflowStepOutcome(error: message, threadId: threadId, agentId: agentId)
    }
}

/// Runs the steps that leave the process: one tool-less model call, or an agent turn. The live
/// implementation is `LiveWorkflowExecutor`; tests use a fake.
public protocol WorkflowStepExecutor: Sendable {
    func runLLM(prompt: String, model: String, context: WorkflowStepContext) async -> WorkflowStepOutcome
    func runAgent(agentId: String, prompt: String, context: WorkflowStepContext) async -> WorkflowStepOutcome
}

public enum WorkflowEngineError: LocalizedError, Equatable, Sendable {
    case notFound
    case noTrigger
    case notWaiting

    public var errorDescription: String? {
        switch self {
        case .notFound: "Workflow not found."
        case .noTrigger: "Add a trigger first."
        case .notWaiting: "This run isn't waiting for approval."
        }
    }
}

/// Walks a workflow graph from its trigger, passing text along edges (port of
/// reference/web/server/workflows.js):
/// - a queue starts at the trigger; each step's input is the joined outputs of its finished parents;
/// - a condition follows only the edges of its Yes ("true") or No ("false") handle;
/// - an approval pauses the run, storing outputs and the queue, and resumes on Approve (Reject ends it);
/// - an error stops the run; more than 100 steps stops it as a probable loop.
///
/// One change from the prototype: when several nodes are queued, a node whose parent is still queued
/// waits for it, so a join after branches of different lengths runs once with every branch's output.
public final class WorkflowEngine: Sendable {
    public static let maxSteps = 100
    public static let maxLoggedOutput = 4000

    let database: AppDatabase
    let executor: any WorkflowStepExecutor

    public init(database: AppDatabase, executor: any WorkflowStepExecutor) {
        self.database = database
        self.executor = executor
    }

    /// Starts a run and walks it until it finishes or pauses. Returns the run.
    @discardableResult
    public func run(workflowId: String, trigger: WorkflowRunTrigger = .manual, payload: String = "") async throws
        -> WorkflowRun {
        let runId = try start(workflowId: workflowId, trigger: trigger, payload: payload)
        return try await execute(runId: runId)
    }

    /// Records a new run (status `running`) without walking it, so callers get its id at once.
    public func start(workflowId: String, trigger: WorkflowRunTrigger, payload: String) throws -> String {
        try database.writer.write { db in
            guard let workflow = try Workflow.fetchOne(db, key: workflowId) else { throw WorkflowEngineError.notFound }
            guard let start = workflow.graph.trigger else { throw WorkflowEngineError.noTrigger }
            let run = WorkflowRun(workflowId: workflowId, status: .running, trigger: trigger,
                                  state: WorkflowRunState(queue: [start.id], trigger: payload))
            try run.insert(db)
            return run.id
        }
    }

    /// Walks a started run until it finishes or pauses.
    @discardableResult
    public func execute(runId: String) async throws -> WorkflowRun {
        guard var run = try database.workflowRun(id: runId) else { throw WorkflowEngineError.notFound }
        guard let workflow = try database.workflow(id: run.workflowId) else {
            run.status = .error
            run.log.append(WorkflowLogEntry(nodeId: nil, label: "Stopped", status: .error, output: "The workflow was deleted."))
            run.finishedAt = nowMillis()
            try? save(run)
            return run
        }
        return try await walk(&run, workflow: workflow)
    }

    /// Approves or rejects the approval a run waits on. An approved run continues from there.
    @discardableResult
    public func resume(runId: String, approved: Bool) async throws -> WorkflowRun {
        // Claim the run atomically, so a double click resumes it once.
        let claimed: WorkflowRun? = try await database.writer.write { db in
            guard var run = try WorkflowRun.fetchOne(db, key: runId), run.status == .waitingApproval else { return nil }
            run.status = approved ? .running : .rejected
            try run.update(db)
            return run
        }
        guard var run = claimed else { throw WorkflowEngineError.notWaiting }
        let nodeId = run.waitingNode
        let entryIndex = run.log.lastIndex { $0.nodeId == nodeId && $0.status == .waiting }
        let now = nowMillis()
        guard approved else {
            if let entryIndex {
                run.log[entryIndex].status = .rejected
                run.log[entryIndex].finishedAt = now
            }
            run.waitingNode = nil
            run.finishedAt = now
            try save(run)
            return run
        }
        guard let workflow = try database.workflow(id: run.workflowId) else {
            run.status = .error
            run.log.append(WorkflowLogEntry(nodeId: nil, label: "Stopped", status: .error, output: "The workflow was deleted."))
            run.finishedAt = now
            try save(run)
            return run
        }
        if let entryIndex {
            run.log[entryIndex].status = .done
            run.log[entryIndex].finishedAt = now
        }
        if let nodeId {
            run.state.outputs[nodeId] = Self.input(for: nodeId, graph: workflow.graph, outputs: run.state.outputs)
            Self.advance(from: nodeId, branch: nil, graph: workflow.graph, queue: &run.state.queue)
        }
        run.waitingNode = nil
        try save(run)
        return try await walk(&run, workflow: workflow)
    }

    // MARK: Walking

    private func walk(_ run: inout WorkflowRun, workflow: Workflow) async throws -> WorkflowRun {
        let graph = workflow.graph
        var steps = 0
        while !run.state.queue.isEmpty {
            steps += 1
            if steps > Self.maxSteps {
                run.log.append(WorkflowLogEntry(nodeId: nil, label: "Stopped", status: .error,
                                                output: "More than \(Self.maxSteps) steps; check for a loop."))
                return try finish(&run, .error)
            }
            let index = Self.nextIndex(queue: run.state.queue, graph: graph)
            let id = run.state.queue.remove(at: index)
            guard let node = graph.node(id) else { continue }
            let input = node.type == .trigger ? run.state.trigger
                                              : Self.input(for: id, graph: graph, outputs: run.state.outputs)
            run.log.append(WorkflowLogEntry(nodeId: id, type: node.type, label: node.title, status: .running))
            let entry = run.log.count - 1
            try save(run)

            let context = WorkflowStepContext(workflowId: workflow.id, workflowName: workflow.name,
                                              workflowSpaceId: workflow.spaceId, runId: run.id, nodeId: id)
            let result = await execute(node, input: input, trigger: run.state.trigger, context: context)
            run.log[entry].finishedAt = nowMillis()
            run.log[entry].threadId = result.threadId
            run.log[entry].agentId = result.agentId
            switch result.kind {
            case .error(let message):
                run.log[entry].status = .error
                run.log[entry].output = Self.clip(message)
                return try finish(&run, .error)
            case .pause(let message):
                run.log[entry].status = .waiting
                run.log[entry].output = message
                run.status = .waitingApproval
                run.waitingNode = id
                try save(run)
                return run
            case .next(let text, let branch):
                run.log[entry].status = .done
                run.log[entry].output = branch.map { "Took the \($0.label) branch" } ?? Self.clip(text)
                run.state.outputs[id] = text
                Self.advance(from: id, branch: branch, graph: graph, queue: &run.state.queue)
            }
        }
        return try finish(&run, .done)
    }

    private func finish(_ run: inout WorkflowRun, _ status: WorkflowRunStatus) throws -> WorkflowRun {
        run.status = status
        run.waitingNode = nil
        run.finishedAt = nowMillis()
        try save(run)
        return run
    }

    private func save(_ run: WorkflowRun) throws {
        try database.writer.write { db in try run.update(db) }
    }

    private struct StepResult {
        enum Kind {
            case next(String, WorkflowBranch?)
            case pause(String)
            case error(String)
        }
        var kind: Kind
        var threadId: String?
        var agentId: String?
    }

    private func execute(_ node: WorkflowNode, input: String, trigger: String,
                         context: WorkflowStepContext) async -> StepResult {
        let d = node.data
        func fill(_ template: String?) -> String {
            WorkflowTemplate.fill(template ?? "{{input}}", input: input, trigger: trigger)
        }
        switch node.type {
        case .trigger:
            return StepResult(kind: .next(trigger, nil))
        case .prompt:
            return StepResult(kind: .next(fill(d.text ?? ""), nil))
        case .llm:
            let prompt = fill(d.prompt)
            if prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return StepResult(kind: .error("The prompt is empty."))
            }
            let outcome = await executor.runLLM(prompt: prompt, model: d.model ?? WorkflowNodeData.defaultLLMModel,
                                                context: context)
            return StepResult(kind: outcome.error.map { .error($0) } ?? .next(outcome.text, nil))
        case .agent:
            guard let agentId = d.agentId, !agentId.isEmpty, (try? database.agent(id: agentId)) != nil else {
                return StepResult(kind: .error("Pick an agent for this step."))
            }
            let prompt = fill(d.prompt)
            if prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return StepResult(kind: .error("The message is empty."))
            }
            let outcome = await executor.runAgent(agentId: agentId, prompt: prompt, context: context)
            return StepResult(kind: outcome.error.map { .error($0) } ?? .next(outcome.text, nil),
                              threadId: outcome.threadId, agentId: outcome.agentId ?? agentId)
        case .condition:
            let pass = Self.check(d.mode ?? .contains, value: d.value ?? "", text: input)
            return StepResult(kind: .next(input, pass ? .yes : .no))
        case .approval:
            let message = d.message?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return StepResult(kind: .pause(message.isEmpty ? WorkflowNodeData.defaultApproval : message))
        case .output:
            return StepResult(kind: .next(input, nil))
        }
    }

    // MARK: Graph helpers (static for tests)

    /// Case-insensitive condition check.
    public static func check(_ mode: WorkflowConditionMode, value: String, text: String) -> Bool {
        let hay = text.lowercased()
        let needle = value.lowercased()
        switch mode {
        case .contains: return hay.contains(needle)
        case .notContains: return !hay.contains(needle)
        case .empty: return hay.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    /// The joined outputs of a node's finished parents, in edge order.
    static func input(for id: String, graph: WorkflowGraph, outputs: [String: String]) -> String {
        var seen = Set<String>()
        return graph.edges.filter { $0.target == id }.compactMap { edge -> String? in
            guard !seen.contains(edge.source), let output = outputs[edge.source] else { return nil }
            seen.insert(edge.source)
            return output
        }.joined(separator: "\n\n")
    }

    /// Queues the targets of a node's outgoing edges; a condition follows only its branch's handle.
    static func advance(from id: String, branch: WorkflowBranch?, graph: WorkflowGraph, queue: inout [String]) {
        for edge in graph.edges where edge.source == id {
            if let branch, let handle = edge.sourceHandle, handle != branch.rawValue { continue }
            if !queue.contains(edge.target) { queue.append(edge.target) }
        }
    }

    /// The first queued node none of whose parents is still queued; the head when every node waits.
    static func nextIndex(queue: [String], graph: WorkflowGraph) -> Int {
        let queued = Set(queue)
        return queue.firstIndex { id in
            !graph.parents(of: id).contains { $0 != id && queued.contains($0) }
        } ?? 0
    }

    static func clip(_ text: String) -> String {
        text.count > maxLoggedOutput ? String(text.prefix(maxLoggedOutput)) + "…" : text
    }
}
