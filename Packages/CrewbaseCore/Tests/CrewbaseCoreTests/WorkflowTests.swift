import Foundation
import XCTest
@testable import CrewbaseCore

/// A step executor that answers from a table and records what it was asked.
private final class FakeExecutor: WorkflowStepExecutor, @unchecked Sendable {
    private let lock = NSLock()
    private(set) var llmPrompts: [String] = []
    private(set) var agentPrompts: [(String, String)] = []
    var llmReply: (String) -> WorkflowStepOutcome = { WorkflowStepOutcome(text: "LLM(\($0))") }
    var agentReply: (String, String) -> WorkflowStepOutcome = { id, prompt in
        WorkflowStepOutcome(text: "Agent(\(prompt))", threadId: "thread-\(id)", agentId: id)
    }

    func runLLM(prompt: String, model: String, context: WorkflowStepContext) async -> WorkflowStepOutcome {
        lock.withLock { llmPrompts.append(prompt) }
        return llmReply(prompt)
    }

    func runAgent(agentId: String, prompt: String, context: WorkflowStepContext) async -> WorkflowStepOutcome {
        lock.withLock { agentPrompts.append((agentId, prompt)) }
        return agentReply(agentId, prompt)
    }
}

final class WorkflowTests: XCTestCase {
    var tempDir: URL!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("wf-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tempDir)
    }

    func makeDB() throws -> AppDatabase {
        try AppDatabase.inMemory(paths: AppPaths(supportDir: tempDir.appendingPathComponent("Support"),
                                                 workspaceRoot: tempDir.appendingPathComponent("Crewbase")))
    }

    func node(_ id: String, _ type: WorkflowNodeType, _ data: WorkflowNodeData? = nil) -> WorkflowNode {
        WorkflowNode(id: id, type: type, position: WorkflowPoint(x: 0, y: 0), data: data)
    }

    func edge(_ s: String, _ t: String, _ handle: String? = nil) -> WorkflowEdge {
        WorkflowEdge(source: s, target: t, sourceHandle: handle)
    }

    fileprivate func engine(_ db: AppDatabase, _ executor: FakeExecutor = FakeExecutor()) -> WorkflowEngine {
        WorkflowEngine(database: db, executor: executor)
    }

    // MARK: Template

    func testTemplateFillsInputAndTrigger() {
        XCTAssertEqual(WorkflowTemplate.fill("A {{input}} B {{ trigger }} C {{input}}", input: "x", trigger: "y"),
                       "A x B y C x")
        XCTAssertEqual(WorkflowTemplate.fill("no placeholders", input: "x", trigger: "y"), "no placeholders")
        XCTAssertEqual(WorkflowTemplate.fill("{{other}} {{input", input: "x", trigger: "y"), "{{other}} {{input")
        // Replacement text is literal, not a regex template.
        XCTAssertEqual(WorkflowTemplate.fill("cost {{input}}", input: "$1 \\0", trigger: ""), "cost $1 \\0")
        XCTAssertEqual(WorkflowTemplate.fill("{{input}}", input: "", trigger: "t"), "")
    }

    // MARK: Graph

    func testOneTriggerPerWorkflow() throws {
        var graph = WorkflowGraph()
        try graph.add(node("t", .trigger))
        XCTAssertThrowsError(try graph.add(node("t2", .trigger))) { XCTAssertEqual($0 as? WorkflowGraphError, .oneTrigger) }
        XCTAssertEqual(graph.nodes.count, 1)
    }

    func testConnectionRules() throws {
        var graph = WorkflowGraph(nodes: [node("t", .trigger), node("p", .prompt), node("c", .condition), node("o", .output)])
        try graph.connect(source: "t", target: "p")
        XCTAssertThrowsError(try graph.connect(source: "t", target: "p")) { XCTAssertEqual($0 as? WorkflowGraphError, .duplicateEdge) }
        XCTAssertThrowsError(try graph.connect(source: "p", target: "p")) { XCTAssertEqual($0 as? WorkflowGraphError, .selfLoop) }
        XCTAssertThrowsError(try graph.connect(source: "p", target: "t")) { XCTAssertEqual($0 as? WorkflowGraphError, .noInput) }
        XCTAssertThrowsError(try graph.connect(source: "o", target: "p")) { XCTAssertEqual($0 as? WorkflowGraphError, .noOutput) }
        try graph.connect(source: "p", target: "c")
        let yes = try graph.connect(source: "c", handle: "true", target: "o")
        let no = try graph.connect(source: "c", handle: "false", target: "o")
        XCTAssertEqual(yes.sourceHandle, "true")
        XCTAssertEqual(no.sourceHandle, "false")
        // Non-condition edges carry no handle.
        XCTAssertNil(graph.edges.first { $0.source == "t" }?.sourceHandle)
        graph.removeNode("c")
        XCTAssertEqual(graph.edges.count, 1)
    }

    func testConnectableTargetsAndKeyboardMove() throws {
        var graph = WorkflowGraph(nodes: [node("t", .trigger), node("p", .prompt), node("c", .condition), node("o", .output)])
        try graph.connect(source: "t", target: "p")
        // Already connected, self and the trigger (no input) are left out.
        XCTAssertEqual(graph.connectableTargets(from: "t").map(\.id), ["c", "o"])
        XCTAssertEqual(graph.connectableTargets(from: "o").map(\.id), [])
        try graph.connect(source: "c", handle: "true", target: "o")
        XCTAssertEqual(graph.connectableTargets(from: "c", handle: "true").map(\.id), ["p"])
        XCTAssertEqual(graph.connectableTargets(from: "c", handle: "false").map(\.id), ["p", "o"])
        let start = try XCTUnwrap(graph.node("p")).position
        graph.move("p", dx: 10, dy: -50)
        XCTAssertEqual(graph.node("p")?.position, WorkflowPoint(x: start.x + 10, y: start.y - 50))
        graph.move("missing", dx: 10, dy: 10)
        XCTAssertEqual(graph.nodes.count, 4)
    }

    func testGraphJSONRoundTripsAndReadsPrototypeShape() throws {
        let json = #"""
        {"nodes":[{"id":"trigger-1","type":"trigger","position":{"x":10,"y":20},"data":{"kind":"schedule","freq":"weekly","time":"08:30","weekday":1}},
        {"id":"c","type":"condition","position":{"x":300,"y":20},"data":{"mode":"not_contains","value":"x","label":"Check"}}],
        "edges":[{"id":"e1","source":"trigger-1","target":"c"},{"id":"e2","source":"c","target":"trigger-1","sourceHandle":"false"}]}
        """#
        let graph = WorkflowGraph.decode(json)
        XCTAssertEqual(graph.nodes.count, 2)
        XCTAssertEqual(graph.schedule, RoutineSchedule(freq: .weekly, time: "08:30", weekday: 1, monthday: 1))
        XCTAssertEqual(graph.nodes[1].data.mode, .notContains)
        XCTAssertEqual(graph.nodes[1].title, "Check")
        XCTAssertEqual(graph.edges[1].sourceHandle, "false")
        XCTAssertEqual(WorkflowGraph.decode(graph.encoded()), graph)
        XCTAssertEqual(WorkflowGraph.decode("not json"), WorkflowGraph())
    }

    func testSummaries() {
        let none: (String) -> String? = { _ in nil }
        XCTAssertEqual(node("t", .trigger).summary(agentName: none), "Run manually")
        XCTAssertEqual(node("t", .trigger, WorkflowNodeData(kind: .schedule, freq: .daily, time: "9:05")).summary(agentName: none),
                       "Daily at 09:05")
        XCTAssertEqual(node("t", .trigger, WorkflowNodeData(kind: .webhook)).summary(agentName: none), "On webhook call")
        XCTAssertEqual(node("a", .agent, WorkflowNodeData(agentId: "x")).summary(agentName: { $0 == "x" ? "Writer" : nil }), "Writer")
        XCTAssertEqual(node("a", .agent, WorkflowNodeData(agentId: "gone")).summary(agentName: none), "Pick an agent")
        XCTAssertEqual(node("c", .condition, WorkflowNodeData(mode: .empty)).summary(agentName: none), "If empty")
    }

    // MARK: Engine

    func testLinearRunPassesTextAlong() async throws {
        let db = try makeDB()
        let graph = WorkflowGraph(nodes: [
            node("t", .trigger), node("p", .prompt, WorkflowNodeData(text: "Hello {{trigger}}")),
            node("l", .llm, WorkflowNodeData(model: "claude-haiku-5-5", prompt: "Shout: {{input}}")), node("o", .output),
        ], edges: [edge("t", "p"), edge("p", "l"), edge("l", "o")])
        let wf = try db.createWorkflow(name: "Linear", graph: graph)
        let fake = FakeExecutor()
        let run = try await engine(db, fake).run(workflowId: wf.id, payload: "world")
        XCTAssertEqual(run.status, .done)
        XCTAssertNotNil(run.finishedAt)
        XCTAssertEqual(run.log.map(\.nodeId), ["t", "p", "l", "o"])
        XCTAssertEqual(run.log.map(\.status), [.done, .done, .done, .done])
        XCTAssertEqual(fake.llmPrompts, ["Shout: Hello world"])
        XCTAssertEqual(run.log.last?.output, "LLM(Shout: Hello world)")
        // Stored, not just returned.
        XCTAssertEqual(try db.workflowRun(id: run.id)?.status, .done)
    }

    func testNoTriggerIsRefused() async throws {
        let db = try makeDB()
        let wf = try db.createWorkflow(graph: WorkflowGraph(nodes: [node("p", .prompt)]))
        do {
            _ = try await engine(db).run(workflowId: wf.id)
            XCTFail("expected an error")
        } catch {
            XCTAssertEqual(error as? WorkflowEngineError, .noTrigger)
        }
    }

    func testConditionFollowsOnlyItsBranch() async throws {
        let db = try makeDB()
        func graph(_ mode: WorkflowConditionMode, _ value: String) -> WorkflowGraph {
            WorkflowGraph(nodes: [
                node("t", .trigger), node("c", .condition, WorkflowNodeData(mode: mode, value: value)),
                node("yes", .output, WorkflowNodeData(label: "Yes Out")), node("no", .output, WorkflowNodeData(label: "No Out")),
            ], edges: [edge("t", "c"), edge("c", "yes", "true"), edge("c", "no", "false")])
        }
        let e = engine(db)
        let a = try await e.run(workflowId: try db.createWorkflow(graph: graph(.contains, "APPLE")).id, payload: "an apple pie")
        XCTAssertEqual(a.log.map(\.nodeId), ["t", "c", "yes"])
        XCTAssertEqual(a.log[1].output, "Took the Yes branch")
        XCTAssertEqual(a.log[2].output, "an apple pie")
        let b = try await e.run(workflowId: try db.createWorkflow(graph: graph(.notContains, "apple")).id, payload: "an apple pie")
        XCTAssertEqual(b.log.map(\.nodeId), ["t", "c", "no"])
        let c = try await e.run(workflowId: try db.createWorkflow(graph: graph(.empty, "")).id, payload: "  \n")
        XCTAssertEqual(c.log.map(\.nodeId), ["t", "c", "yes"])
        XCTAssertTrue(WorkflowEngine.check(.empty, value: "ignored", text: ""))
        XCTAssertFalse(WorkflowEngine.check(.empty, value: "", text: "x"))
    }

    func testJoinWaitsForEveryBranch() async throws {
        let db = try makeDB()
        // t → a → j ; t → b → b2 → j : the join runs once, after the longer branch, with both inputs.
        let graph = WorkflowGraph(nodes: [
            node("t", .trigger), node("a", .prompt, WorkflowNodeData(text: "A")), node("b", .prompt, WorkflowNodeData(text: "B")),
            node("b2", .prompt, WorkflowNodeData(text: "{{input}}2")), node("j", .output),
        ], edges: [edge("t", "a"), edge("t", "b"), edge("b", "b2"), edge("a", "j"), edge("b2", "j")])
        let run = try await engine(db).run(workflowId: try db.createWorkflow(graph: graph).id)
        XCTAssertEqual(run.status, .done)
        XCTAssertEqual(run.log.filter { $0.nodeId == "j" }.count, 1)
        XCTAssertEqual(run.log.last?.nodeId, "j")
        XCTAssertEqual(run.log.last?.output, "A\n\nB2")
    }

    func testApprovalPausesAndResumes() async throws {
        let db = try makeDB()
        let graph = WorkflowGraph(nodes: [
            node("t", .trigger), node("p", .prompt, WorkflowNodeData(text: "draft")),
            node("ap", .approval, WorkflowNodeData(message: "Send it?")), node("o", .output),
        ], edges: [edge("t", "p"), edge("p", "ap"), edge("ap", "o")])
        let wf = try db.createWorkflow(name: "Gate", graph: graph)
        let e = engine(db)
        let paused = try await e.run(workflowId: wf.id)
        XCTAssertEqual(paused.status, .waitingApproval)
        XCTAssertEqual(paused.waitingNode, "ap")
        XCTAssertNil(paused.finishedAt)
        XCTAssertEqual(paused.log.last?.status, .waiting)
        XCTAssertEqual(paused.waitingMessage, "Send it?")
        XCTAssertEqual(try db.waitingApprovals().map(\.workflowName), ["Gate"])

        let done = try await e.resume(runId: paused.id, approved: true)
        XCTAssertEqual(done.status, .done)
        XCTAssertEqual(done.log.map(\.nodeId), ["t", "p", "ap", "o"])
        XCTAssertEqual(done.log[2].status, .done)
        XCTAssertEqual(done.log.last?.output, "draft")
        XCTAssertEqual(try db.waitingApprovals(), [])
        // A second click does nothing.
        do {
            _ = try await e.resume(runId: paused.id, approved: true)
            XCTFail("expected notWaiting")
        } catch {
            XCTAssertEqual(error as? WorkflowEngineError, .notWaiting)
        }
    }

    func testRejectEndsTheRun() async throws {
        let db = try makeDB()
        let graph = WorkflowGraph(nodes: [node("t", .trigger), node("ap", .approval), node("o", .output)],
                                  edges: [edge("t", "ap"), edge("ap", "o")])
        let e = engine(db)
        let paused = try await e.run(workflowId: try db.createWorkflow(graph: graph).id)
        let rejected = try await e.resume(runId: paused.id, approved: false)
        XCTAssertEqual(rejected.status, .rejected)
        XCTAssertNotNil(rejected.finishedAt)
        XCTAssertEqual(rejected.log.map(\.status), [.done, .rejected])
        XCTAssertNil(rejected.waitingNode)
    }

    func testLoopGuardStopsAfter100Steps() async throws {
        let db = try makeDB()
        let graph = WorkflowGraph(nodes: [node("t", .trigger), node("a", .prompt, WorkflowNodeData(text: "x")),
                                          node("b", .prompt, WorkflowNodeData(text: "y"))],
                                  edges: [edge("t", "a"), edge("a", "b"), edge("b", "a")])
        let run = try await engine(db).run(workflowId: try db.createWorkflow(graph: graph).id)
        XCTAssertEqual(run.status, .error)
        XCTAssertEqual(run.log.count, WorkflowEngine.maxSteps + 1)
        XCTAssertEqual(run.log.last?.output, "More than 100 steps; check for a loop.")
    }

    func testErrorStopsTheRunAndKeepsTheMessage() async throws {
        let db = try makeDB()
        let fake = FakeExecutor()
        fake.llmReply = { _ in .failure("rate limited") }
        let graph = WorkflowGraph(nodes: [node("t", .trigger), node("l", .llm), node("o", .output)],
                                  edges: [edge("t", "l"), edge("l", "o")])
        let run = try await engine(db, fake).run(workflowId: try db.createWorkflow(graph: graph).id, payload: "text")
        XCTAssertEqual(run.status, .error)
        XCTAssertEqual(run.log.map(\.nodeId), ["t", "l"])
        XCTAssertEqual(run.log.last?.status, .error)
        XCTAssertEqual(run.log.last?.output, "rate limited")
    }

    func testAgentStepNeedsAnExistingAgentAndRecordsItsThread() async throws {
        let db = try makeDB()
        let agent = try db.createAgent(name: "Writer")
        let fake = FakeExecutor()
        let graph = WorkflowGraph(nodes: [node("t", .trigger),
                                          node("a", .agent, WorkflowNodeData(prompt: "Write: {{input}}", agentId: agent.id)),
                                          node("o", .output)],
                                  edges: [edge("t", "a"), edge("a", "o")])
        let run = try await engine(db, fake).run(workflowId: try db.createWorkflow(graph: graph).id, payload: "a haiku")
        XCTAssertEqual(run.status, .done)
        XCTAssertEqual(fake.agentPrompts.first?.1, "Write: a haiku")
        XCTAssertEqual(run.log[1].threadId, "thread-\(agent.id)")
        XCTAssertEqual(run.log[1].agentId, agent.id)

        let missing = WorkflowGraph(nodes: [node("t", .trigger), node("a", .agent, WorkflowNodeData(agentId: "gone"))],
                                    edges: [edge("t", "a")])
        let failed = try await engine(db, fake).run(workflowId: try db.createWorkflow(graph: missing).id)
        XCTAssertEqual(failed.status, .error)
        XCTAssertEqual(failed.log.last?.output, "Pick an agent for this step.")
    }

    func testInterruptedRunsFailOnLaunchButApprovalsKeepWaiting() async throws {
        let db = try makeDB()
        let wf = try db.createWorkflow(graph: WorkflowGraph(nodes: [node("t", .trigger), node("ap", .approval)],
                                                            edges: [edge("t", "ap")]))
        let e = engine(db)
        let waiting = try await e.run(workflowId: wf.id)
        let started = try e.start(workflowId: wf.id, trigger: .manual, payload: "")
        try db.failInterruptedWorkflowRuns()
        XCTAssertEqual(try db.workflowRun(id: started)?.status, .error)
        XCTAssertEqual(try db.workflowRun(id: waiting.id)?.status, .waitingApproval)
    }

    // MARK: Persistence

    func testSpaceDeletionKeepsWorkflowAndArchivedSpacePausesIt() throws {
        let db = try makeDB()
        let space = try db.createSpace(name: "Acme")
        let wf = try db.createWorkflow(name: "Client", spaceId: space.id)
        XCTAssertEqual(try db.pausedWorkflowIds(), [])
        try db.setSpaceArchived(true, spaceId: space.id)
        XCTAssertEqual(try db.pausedWorkflowIds(), [wf.id])
        try db.setSpaceArchived(false, spaceId: space.id)
        try db.deleteSpace(id: space.id)
        XCTAssertNil(try db.workflow(id: wf.id)?.spaceId)
    }

    func testDeletingAWorkflowDeletesRunsButKeepsUsage() async throws {
        let db = try makeDB()
        let wf = try db.createWorkflow(graph: WorkflowGraph(nodes: [node("t", .trigger)]))
        let run = try await engine(db).run(workflowId: wf.id)
        try await db.writer.write { db in
            try RunRecord(agentId: "", threadId: run.id, source: .workflow, provider: .claude, model: "claude-haiku-5-5",
                          status: .done, costUsd: 0.01).insert(db)
        }
        try db.deleteWorkflow(id: wf.id)
        XCTAssertNil(try db.workflowRun(id: run.id))
        let report = try db.usageReport(UsageFilter(days: 1))
        XCTAssertEqual(report.totals.runs, 1)
        XCTAssertEqual(report.breakdowns[.agent]?.first?.label, UsageLabel.workflowSteps)
        XCTAssertEqual(report.breakdowns[.source]?.first?.label, "Workflow")
    }

    func testSavingAScheduleSetsNextRun() throws {
        let db = try makeDB()
        let cal = Calendar.scheduling(TimeZone(identifier: "Asia/Manila")!)
        let now = Int64(cal.date(from: DateComponents(year: 2026, month: 11, day: 22, hour: 8))!.timeIntervalSince1970 * 1000)
        let wf = try db.createWorkflow(graph: WorkflowGraph(nodes: [node("t", .trigger)]), calendar: cal, now: now)
        XCTAssertNil(wf.nextRun)
        var graph = wf.graph
        graph.update("t") { $0.data.kind = .schedule; $0.data.freq = .daily; $0.data.time = "09:00" }
        try db.saveWorkflowGraph(id: wf.id, graph: graph, calendar: cal, now: now)
        XCTAssertEqual(try db.workflow(id: wf.id)?.nextRun, now + 3_600_000)
        graph.update("t") { $0.data.kind = .manual }
        try db.saveWorkflowGraph(id: wf.id, graph: graph, calendar: cal, now: now)
        XCTAssertNil(try db.workflow(id: wf.id)?.nextRun)
    }

    // MARK: Scheduler

    func testSchedulePlanRunsDueSkipsStaleAndPausesArchived() {
        let cal = Calendar.scheduling(TimeZone(identifier: "Asia/Manila")!)
        let now = Int64(cal.date(from: DateComponents(year: 2026, month: 11, day: 22, hour: 9, minute: 0, second: 10))!
            .timeIntervalSince1970 * 1000)
        func wf(_ id: String, kind: WorkflowTriggerKind = .schedule, next: Int64?) -> Workflow {
            Workflow(id: id, graph: WorkflowGraph(nodes: [node("t", .trigger, WorkflowNodeData(kind: kind, freq: .daily, time: "09:00"))]),
                     nextRun: next)
        }
        let tomorrow = now - 10_000 + 86_400_000
        let actions = WorkflowSchedulePlan.actions(for: [
            wf("due", next: now - 10_000),
            wf("stale", next: now - 2 * 3_600_000),
            wf("new", next: nil),
            wf("future", next: now + 60_000),
            wf("paused", next: now - 10_000),
            wf("manual", kind: .manual, next: now - 10_000),
            wf("manualClean", kind: .manual, next: nil),
        ], paused: ["paused"], now: now, calendar: cal)
        XCTAssertEqual(actions, [
            .run(workflowId: "due", nextRun: tomorrow),
            .reschedule(workflowId: "stale", nextRun: tomorrow),
            .reschedule(workflowId: "new", nextRun: tomorrow),
            .reschedule(workflowId: "paused", nextRun: tomorrow),
            .reschedule(workflowId: "manual", nextRun: nil),
        ])
    }

    // MARK: Webhook

    func request(_ text: String) -> WebhookHTTPRequest.ParseResult {
        WebhookHTTPRequest.parse(Data(text.utf8))
    }

    func testWebhookParsesRequestsAndWaitsForTheBody() {
        let body = #"{"text":"hi"}"#
        let full = "POST /hooks/workflows/abc-123 HTTP/1.1\r\nHost: 127.0.0.1:4317\r\nContent-Type: application/x-www-form-urlencoded\r\nContent-Length: \(body.utf8.count)\r\n\r\n\(body)"
        guard case .request(let parsed) = request(full) else { return XCTFail("expected a request") }
        XCTAssertEqual(parsed.method, "POST")
        XCTAssertEqual(parsed.path, "/hooks/workflows/abc-123")
        XCTAssertEqual(parsed.headers["content-length"], "\(body.utf8.count)")
        XCTAssertEqual(String(decoding: parsed.body, as: UTF8.self), body)
        XCTAssertEqual(request(String(full.dropLast(3))), .incomplete)
        XCTAssertEqual(request("POST /hooks/workflows/x HTTP/1.1\r\nHost: a"), .incomplete)
        XCTAssertEqual(request("garbage\r\n\r\n"), .invalid)
        XCTAssertEqual(request("POST / HTTP/1.1\r\nContent-Length: 99999999\r\n\r\n"), .tooLarge)
        XCTAssertEqual(request("POST / HTTP/1.1\r\nTransfer-Encoding: chunked\r\n\r\n"), .invalid)
    }

    func testWebhookRouting() {
        func route(_ method: String, _ path: String, _ body: String = "") -> WebhookRoute {
            WebhookRoute.route(WebhookHTTPRequest(method: method, path: path, headers: [:], body: Data(body.utf8)))
        }
        XCTAssertEqual(route("POST", "/hooks/workflows/abc", #"{"text":"hi"}"#), .workflow(id: "abc", payload: #"{"text":"hi"}"#))
        XCTAssertEqual(route("POST", "/hooks/workflows/abc/?x=1"), .workflow(id: "abc", payload: "{}"))
        XCTAssertEqual(route("POST", "/hooks/workflows/abc", "[1,2]"), .workflow(id: "abc", payload: "[1,2]"))
        XCTAssertEqual(route("POST", "/hooks/workflows/abc", "text=hi"), .response(.error(400, "The body must be JSON.")))
        XCTAssertEqual(route("GET", "/hooks/workflows/abc"), .response(.error(405, "Use POST.")))
        XCTAssertEqual(route("POST", "/other"), .response(.error(404, "Not found.")))
        XCTAssertEqual(route("POST", "/hooks/workflows/"), .response(.error(404, "Not found.")))
        XCTAssertEqual(route("POST", "/hooks/workflows/a/b"), .response(.error(404, "Not found.")))
        XCTAssertEqual(WebhookServer.url(workflowId: "abc"), "http://127.0.0.1:4317/hooks/workflows/abc")
        let response = String(decoding: WebhookHTTPResponse(status: 202, json: ["runId": "r"]).serialized(), as: UTF8.self)
        XCTAssertTrue(response.hasPrefix("HTTP/1.1 202 Accepted\r\n"))
        XCTAssertTrue(response.hasSuffix(#"{"runId":"r"}"#))
    }

    func testWebhookServerAnswersOnLoopback() async throws {
        let port = UInt16.random(in: 40_000..<50_000)
        let server = WebhookServer(port: port) { id, payload in
            id == "known" ? WebhookHTTPResponse(status: 202, json: ["payload": payload])
                          : .error(404, "No workflow with that id.")
        }
        server.start()
        defer { server.stop() }
        for _ in 0..<50 where server.state != .ready(port: port) { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(server.state, .ready(port: port))
        var request = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/hooks/workflows/known")!)
        request.httpMethod = "POST"
        request.httpBody = Data(#"{"text":"hi"}"#.utf8)
        let (data, response) = try await URLSession.shared.data(for: request)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 202)
        XCTAssertEqual(try JSONSerialization.jsonObject(with: data) as? [String: String], ["payload": #"{"text":"hi"}"#])
        request.url = URL(string: "http://127.0.0.1:\(port)/hooks/workflows/unknown")
        let (_, missing) = try await URLSession.shared.data(for: request)
        XCTAssertEqual((missing as? HTTPURLResponse)?.statusCode, 404)
    }

    func testWebhookServerReportsPortInUse() async throws {
        let port = UInt16.random(in: 50_000..<60_000)
        let first = WebhookServer(port: port) { _, _ in .error(404, "") }
        first.start()
        defer { first.stop() }
        for _ in 0..<50 where first.state != .ready(port: port) { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(first.state, .ready(port: port))
        let second = WebhookServer(port: port) { _, _ in .error(404, "") }
        second.start()
        defer { second.stop() }
        for _ in 0..<100 where second.state != .addressInUse(port: port) { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(second.state, .addressInUse(port: port))
    }

    // MARK: LLM step

    func testOneShotClaudeParsing() {
        let json = #"{"type":"result","subtype":"success","is_error":false,"result":" OK \n","total_cost_usd":0.0012,"usage":{"input_tokens":2,"cache_creation_input_tokens":100,"cache_read_input_tokens":50,"output_tokens":4}}"#
        let parsed = OneShotClaudeResult.parse("warning: something\n" + json + "\n")
        XCTAssertEqual(parsed?.text, "OK")
        XCTAssertEqual(parsed?.isError, false)
        XCTAssertEqual(parsed?.costUsd, 0.0012)
        XCTAssertEqual(parsed?.usage, TokenUsage(input: 102, output: 4, cacheRead: 50, cacheWrite: 100))
        XCTAssertEqual(OneShotClaudeResult.parse(#"{"type":"result","is_error":true,"result":"Not logged in"}"#)?.isError, true)
        XCTAssertNil(OneShotClaudeResult.parse("Error: boom"))
        XCTAssertEqual(LiveWorkflowExecutor.llmArguments(prompt: "hi", model: "claude-haiku-5-5"),
                       ["-p", "hi", "--output-format", "json", "--model", "claude-haiku-5-5", "--tools", "",
                        "--setting-sources", "", "--strict-mcp-config", "--no-session-persistence"])
    }
}
