#if DEBUG
import AppKit
import CrewbaseCore
import Foundation

/// Phase 8 debug launch arguments (listed in DebugAutomation.swift).
extension DebugAutomation {
    static let workflowKeys = ["debugDeleteWorkflows", "debugWorkflow", "debugOpenWorkflow", "debugRunWorkflow",
                               "debugWorkflowMidSnapshot", "debugApproveWorkflow", "debugWaitWebhookRun",
                               "debugWorkflowSelect", "debugWorkflowRuns", "debugWorkflowReport"]

    static func runWorkflows(_ model: AppModel, defaults: UserDefaults) async {
        guard workflowKeys.contains(where: { defaults.string(forKey: $0) != nil }), let db = model.database else { return }
        for name in (defaults.string(forKey: "debugDeleteWorkflows") ?? "").split(separator: ",") {
            for workflow in (try? db.workflows()) ?? [] where workflow.name.caseInsensitiveCompare(String(name)) == .orderedSame {
                model.deleteWorkflow(id: workflow.id)
                log.info("debug: deleted workflow \(workflow.name, privacy: .public)")
            }
        }
        if let spec = defaults.string(forKey: "debugWorkflow") {
            let parts = spec.split(separator: "|", maxSplits: 1).map(String.init)
            let name = parts[0]
            let kind = parts.count > 1 ? parts[1] : "acceptance"
            let graph = debugGraph(kind, model)
            if let existing = workflow(named: name, db) {
                try? db.saveWorkflowGraph(id: existing.id, graph: graph, calendar: model.scheduleCalendar)
                log.info("debug: rebuilt workflow \(name, privacy: .public) id=\(existing.id, privacy: .public)")
            } else if let created = try? db.createWorkflow(name: name, graph: graph, calendar: model.scheduleCalendar) {
                log.info("debug: created workflow \(name, privacy: .public) id=\(created.id, privacy: .public) url=\(model.webhookURL(for: created.id), privacy: .public)")
            }
            try? await Task.sleep(for: .milliseconds(400))
        }
        let report = defaults.string(forKey: "debugWorkflowReport")
        // Runs that exist before the report goes out don't count as the awaited webhook run.
        let knownRuns = Set(((try? db.workflows()) ?? []).flatMap { ((try? db.workflowRuns(workflowId: $0.id)) ?? []).map(\.id) })
        if let report { writeWorkflowReport(model, to: report) }
        if let open = defaults.string(forKey: "debugOpenWorkflow") {
            if open == "list" {
                model.closeWorkflow()
                model.area = .workflows
            } else if let workflow = workflow(named: open, db) {
                model.openWorkflow(workflow)
            }
            try? await Task.sleep(for: .milliseconds(800))
        }
        if let name = defaults.string(forKey: "debugRunWorkflow"), let workflow = workflow(named: name, db) {
            if model.workflowEditor?.workflowId != workflow.id { model.openWorkflow(workflow) }
            model.workflowEditor?.showRuns = true
            guard let runId = model.startWorkflowRun(workflow.id) else {
                log.error("debug: workflow run did not start")
                return
            }
            let run = await waitForWalk(runId, model, db: db)
            log.info("debug: workflow run \(runId, privacy: .public) status=\(run?.status.rawValue ?? "-", privacy: .public)")
            logRun(run)
            if let mid = defaults.string(forKey: "debugWorkflowMidSnapshot") {
                try? await Task.sleep(for: .seconds(1.5))
                writeSnapshots(to: mid)
            }
        }
        if let answer = defaults.string(forKey: "debugApproveWorkflow"), let editor = model.workflowEditor,
           let waiting = try? db.workflowRuns(workflowId: editor.workflowId).first(where: { $0.status == .waitingApproval }) {
            model.resolveApproval(runId: waiting.id, approved: answer != "reject")
            try? await Task.sleep(for: .milliseconds(300))
            let run = await waitForWalk(waiting.id, model, db: db)
            log.info("debug: approval \(answer, privacy: .public) → status=\(run?.status.rawValue ?? "-", privacy: .public)")
            logRun(run)
        }
        let wait = defaults.double(forKey: "debugWaitWebhookRun")
        if wait > 0, let editor = model.workflowEditor {
            let before = knownRuns
            log.info("debug: waiting for a webhook run at \(model.webhookURL(for: editor.workflowId), privacy: .public)")
            let deadline = Date().addingTimeInterval(wait)
            var found: WorkflowRun?
            while Date() < deadline {
                if let run = try? db.workflowRuns(workflowId: editor.workflowId).first(where: { !before.contains($0.id) }),
                   run.status != .running {
                    found = run
                    break
                }
                try? await Task.sleep(for: .milliseconds(300))
            }
            log.info("debug: webhook run \(found?.id ?? "none", privacy: .public) status=\(found?.status.rawValue ?? "-", privacy: .public)")
            logRun(found)
        }
        if let title = defaults.string(forKey: "debugWorkflowSelect"), let editor = model.workflowEditor,
           let node = editor.graph.nodes.first(where: { $0.title.caseInsensitiveCompare(title) == .orderedSame }) {
            editor.select(.node(node.id))
        }
        if defaults.bool(forKey: "debugWorkflowRuns") { model.workflowEditor?.showRuns = true }
        if let report { writeWorkflowReport(model, to: report) }
    }

    private static func workflow(named name: String, _ db: AppDatabase) -> Workflow? {
        ((try? db.workflows()) ?? []).first { $0.name.caseInsensitiveCompare(name) == .orderedSame }
    }

    /// Waits (up to 5 minutes) until the run is no longer `running` and its walk has ended.
    private static func waitForWalk(_ runId: String, _ model: AppModel, db: AppDatabase) async -> WorkflowRun? {
        let deadline = Date().addingTimeInterval(300)
        while Date() < deadline {
            if let run = try? db.workflowRun(id: runId), run.status != .running, !model.activeWorkflowRuns.contains(runId) {
                return run
            }
            try? await Task.sleep(for: .milliseconds(250))
        }
        return try? db.workflowRun(id: runId)
    }

    private static func logRun(_ run: WorkflowRun?) {
        for entry in run?.log ?? [] {
            log.info("debug: step \(entry.label, privacy: .public) \(entry.status.rawValue, privacy: .public): \(entry.output.prefix(160), privacy: .public)")
        }
    }

    private static func debugGraph(_ kind: String, _ model: AppModel) -> WorkflowGraph {
        func at(_ x: Double, _ y: Double) -> WorkflowPoint { WorkflowPoint(x: x, y: y) }
        var graph = WorkflowGraph()
        func add(_ id: String, _ type: WorkflowNodeType, _ p: WorkflowPoint, _ change: (inout WorkflowNodeData) -> Void = { _ in }) {
            var data = WorkflowNodeData.defaults(for: type)
            change(&data)
            try? graph.add(WorkflowNode(id: id, type: type, position: p, data: data))
        }
        func link(_ s: String, _ t: String, _ handle: String? = nil) { _ = try? graph.connect(source: s, handle: handle, target: t) }
        if kind == "acceptance" {
            add("start", .trigger, at(0, 140)) { $0.label = "Start" }
            add("prompt", .prompt, at(300, 140)) {
                $0.label = "Otter Prompt"
                $0.text = "In one short sentence, share a cheerful fact about sea otters. Use the word otter."
            }
            add("llm", .llm, at(600, 140)) {
                $0.label = "Write Fact"
                $0.model = "claude-haiku-5-5"
                $0.prompt = "{{input}}"
            }
            add("check", .condition, at(900, 127)) {
                $0.label = "Mentions Otters?"
                $0.mode = .contains
                $0.value = "otter"
            }
            add("approve", .approval, at(1200, 40)) {
                $0.label = "Approve Post"
                $0.message = "Post this otter fact?"
            }
            add("published", .output, at(1500, 40)) { $0.label = "Published" }
            add("skipped", .output, at(1200, 250)) { $0.label = "Skipped" }
            link("start", "prompt")
            link("prompt", "llm")
            link("llm", "check")
            link("check", "approve", WorkflowBranch.yes.rawValue)
            link("check", "skipped", WorkflowBranch.no.rawValue)
            link("approve", "published")
        } else if kind == "webhook" {
            add("hook", .trigger, at(0, 80)) {
                $0.label = "Webhook"
                $0.kind = .webhook
            }
            add("prompt", .prompt, at(300, 80)) {
                $0.label = "Format"
                $0.text = "A webhook sent: {{trigger}}"
            }
            add("out", .output, at(600, 80)) { $0.label = "Result" }
            link("hook", "prompt")
            link("prompt", "out")
        } else if kind.hasPrefix("schedule") {
            let time = kind.split(separator: ":", maxSplits: 1).dropFirst().first.map(String.init) ?? "09:00"
            add("clock", .trigger, at(0, 80)) {
                $0.label = "Every Day"
                $0.kind = .schedule
                $0.freq = .daily
                $0.time = time
            }
            add("prompt", .prompt, at(300, 80)) {
                $0.label = "Greeting"
                $0.text = "Scheduled hello"
            }
            add("out", .output, at(600, 80)) { $0.label = "Result" }
            link("clock", "prompt")
            link("prompt", "out")
        } else if kind.hasPrefix("agent") {
            let name = kind.split(separator: ":", maxSplits: 1).dropFirst().first.map(String.init)
            let agent = name.flatMap { n in model.agents.first { $0.agent.name.caseInsensitiveCompare(n) == .orderedSame }?.agent }
            add("start", .trigger, at(0, 80)) { $0.label = "Start" }
            add("agent", .agent, at(300, 80)) {
                $0.label = "Ask Agent"
                $0.agentId = agent?.id
                $0.prompt = "Reply in one short sentence: what is a workflow?"
            }
            add("out", .output, at(600, 80)) { $0.label = "Answer" }
            link("start", "agent")
            link("agent", "out")
        }
        return graph
    }

    private static func writeWorkflowReport(_ model: AppModel, to path: String) {
        guard let db = model.database else { return }
        let items = ((try? db.workflows()) ?? []).map { workflow -> [String: Any] in
            let runs = ((try? db.workflowRuns(workflowId: workflow.id, limit: 5)) ?? []).map { run -> [String: Any] in
                let steps: [[String: Any]] = run.log.map { entry in
                    var step: [String: Any] = ["label": entry.label, "status": entry.status.rawValue,
                                               "output": String(entry.output.prefix(400))]
                    step["node"] = entry.nodeId
                    step["threadId"] = entry.threadId
                    return step
                }
                var item: [String: Any] = ["id": run.id, "status": run.status.rawValue, "trigger": run.trigger.rawValue,
                                           "steps": steps]
                item["waitingNode"] = run.waitingNode
                return item
            }
            var item: [String: Any] = ["id": workflow.id, "name": workflow.name, "nodes": workflow.graph.nodes.count,
                                       "edges": workflow.graph.edges.count, "webhook": model.webhookURL(for: workflow.id),
                                       "runs": runs]
            item["spaceId"] = workflow.spaceId
            item["nextRun"] = workflow.nextRun
            return item
        }
        let object: [String: Any] = ["workflows": items, "webhookState": String(describing: model.webhookState),
                                     "waitingApprovals": model.waitingApprovals.count]
        if let data = try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: URL(fileURLWithPath: path))
        }
    }
}
#endif
