import AppKit
import CrewbaseCore
import Foundation

/// Phase 8: workflows, their runs and approvals, scheduled triggers and the webhook listener.
extension AppModel {
    // MARK: Startup

    /// Fails runs a quit interrupted, watches workflows and approvals, and starts the webhook listener.
    func startWorkflows(_ db: AppDatabase) {
        guard let queue else { return }
        try? db.failInterruptedWorkflowRuns()
        let executor = LiveWorkflowExecutor(database: db, detector: detector, secrets: secrets, queue: queue,
                                            didCreateThread: { [weak self] threadId, agentId in
                                                await self?.workflowThreadCreated(threadId, agentId: agentId)
                                            })
        workflowEngine = WorkflowEngine(database: db, executor: executor)
        Task { [weak self] in
            do {
                for try await summaries in db.observeWorkflowSummaries() { self?.workflows = summaries }
            } catch {
                log.error("Workflow observation failed: \(error.localizedDescription, privacy: .public)")
            }
        }
        Task { [weak self] in
            do {
                for try await waiting in db.observeWaitingApprovals() { self?.waitingApprovals = waiting }
            } catch {
                log.error("Approval observation failed: \(error.localizedDescription, privacy: .public)")
            }
        }
        startWebhookServer()
    }

    private func workflowThreadCreated(_ threadId: String, agentId: String) {
        workflowThreads.insert(threadId)
        busyThreads[threadId] = agentId
    }

    // MARK: Webhook listener

    static let webhookPortKey = "webhookPort"

    /// The port the listener uses: Settings › General › Webhooks (saved as the `webhookPort`
    /// default; a `-webhookPort 4318` launch argument overrides it for one launch). Always 127.0.0.1.
    var webhookPort: UInt16 {
        let value = UserDefaults.standard.integer(forKey: Self.webhookPortKey)
        return (1024...65535).contains(value) ? UInt16(value) : WebhookServer.defaultPort
    }

    /// Saves a new port and restarts the listener on it. Returns an error message for a bad port.
    @discardableResult
    func setWebhookPort(_ port: Int) -> String? {
        guard (1024...65535).contains(port) else {
            return String(localized: "Use a port from 1024 to 65535.")
        }
        if port == Int(WebhookServer.defaultPort) {
            UserDefaults.standard.removeObject(forKey: Self.webhookPortKey)
        } else {
            UserDefaults.standard.set(port, forKey: Self.webhookPortKey)
        }
        restartWebhookServer()
        return nil
    }

    func restartWebhookServer() {
        stopWebhookServer()
        startWebhookServer()
    }

    /// `http://127.0.0.1:<port>/hooks/workflows/`: the base every workflow's webhook URL starts with.
    var webhookBaseURL: String {
        WebhookServer.url(workflowId: "", port: webhookServer?.port ?? webhookPort)
    }

    func startWebhookServer() {
        guard webhookServer == nil else { return }
        let port = webhookPort
        let server = WebhookServer(port: port, onState: { [weak self] state in
            Task { @MainActor in
                self?.webhookState = state
                log.info("Webhook listener \(String(describing: state), privacy: .public)")
            }
        }, handler: { [weak self] id, payload in
            await self?.handleWebhook(workflowId: id, payload: payload)
                ?? .error(503, "Crewbase is quitting.")
        })
        webhookServer = server
        server.start()
    }

    func stopWebhookServer() {
        webhookServer?.stop()
        webhookServer = nil
    }

    /// `POST /hooks/workflows/<id>`: 404 for unknown workflows, 400 without a webhook trigger, else 202
    /// with the new run's id.
    func handleWebhook(workflowId: String, payload: String) -> WebhookHTTPResponse {
        guard let db = database, let workflow = try? db.workflow(id: workflowId) else {
            log.info("Webhook for unknown workflow \(workflowId, privacy: .public)")
            return .error(404, "No workflow with that id.")
        }
        guard workflow.graph.hasWebhookTrigger else {
            return .error(400, "This workflow doesn't have a webhook trigger.")
        }
        if (try? db.pausedWorkflowIds().contains(workflowId)) == true {
            return .error(400, "This workflow's space is archived.")
        }
        guard let runId = startWorkflowRun(workflowId, trigger: .webhook, payload: payload) else {
            return .error(400, "The workflow couldn't start.")
        }
        log.info("Webhook started workflow \(workflow.name, privacy: .public) run=\(runId, privacy: .public)")
        return WebhookHTTPResponse(status: 202, json: ["runId": runId, "status": "running"])
    }

    func webhookURL(for workflowId: String) -> String {
        WebhookServer.url(workflowId: workflowId, port: webhookServer?.port ?? webhookPort)
    }

    // MARK: Scheduler (runs inside the routine scheduler's 20-second tick)

    func workflowSchedulerTick(now: Int64 = nowMillis()) {
        guard let db = database, let all = try? db.workflows() else { return }
        let paused = (try? db.pausedWorkflowIds()) ?? []
        for action in WorkflowSchedulePlan.actions(for: all, paused: paused, now: now, calendar: scheduleCalendar) {
            switch action {
            case let .reschedule(id, next):
                try? db.setWorkflowNextRun(id: id, nextRun: next)
                log.info("Workflow \(id, privacy: .public) rescheduled next=\(next ?? 0)")
            case let .run(id, next):
                // Store the next slot first, so this slot never runs twice.
                try? db.setWorkflowNextRun(id: id, nextRun: next)
                log.info("Workflow \(id, privacy: .public) due; next=\(next ?? 0)")
                startWorkflowRun(id, trigger: .schedule, payload: "")
            }
        }
    }

    // MARK: Running

    /// Starts a run and walks it in the background. Returns the run id.
    @discardableResult
    func startWorkflowRun(_ workflowId: String, trigger: WorkflowRunTrigger = .manual, payload: String = "") -> String? {
        guard let engine = workflowEngine else { return nil }
        do {
            let runId = try engine.start(workflowId: workflowId, trigger: trigger, payload: payload)
            activeWorkflowRuns.insert(runId)
            log.info("Workflow run \(runId, privacy: .public) started trigger=\(trigger.rawValue, privacy: .public)")
            Task { [weak self] in
                do {
                    let run = try await engine.execute(runId: runId)
                    self?.workflowRunPaused(run)
                } catch {
                    log.error("Workflow run failed: \(error.localizedDescription, privacy: .public)")
                }
                self?.activeWorkflowRuns.remove(runId)
            }
            return runId
        } catch {
            workflowEditor?.error = error.localizedDescription
            return nil
        }
    }

    /// Approve or Reject on a waiting run.
    func resolveApproval(runId: String, approved: Bool) {
        guard let engine = workflowEngine, !activeWorkflowRuns.contains(runId) else { return }
        activeWorkflowRuns.insert(runId)
        log.info("Workflow run \(runId, privacy: .public) \(approved ? "approved" : "rejected", privacy: .public)")
        Task { [weak self] in
            do {
                let run = try await engine.resume(runId: runId, approved: approved)
                self?.workflowRunPaused(run)
            } catch {
                log.error("Workflow resume failed: \(error.localizedDescription, privacy: .public)")
            }
            self?.activeWorkflowRuns.remove(runId)
        }
    }

    /// Logs the end of a walk and posts the approval notification when the run now waits on the person.
    private func workflowRunPaused(_ run: WorkflowRun) {
        let name = workflows.first { $0.id == run.workflowId }?.workflow.name
            ?? (try? database?.workflow(id: run.workflowId))??.name ?? Workflow.defaultName
        log.info("Workflow run \(run.id, privacy: .public) of \(name, privacy: .public) now \(run.status.rawValue, privacy: .public) steps=\(run.log.count)")
        guard run.status == .waitingApproval else { return }
        // No banner when the person is already looking at this workflow's runs.
        let looking = NSApp.isActive && area == .workflows && workflowEditor?.workflowId == run.workflowId
            && workflowEditor?.showRuns == true
        guard !looking else { return }
        notifier?.post(title: String(localized: "“\(name)” needs your approval"),
                       body: run.waitingMessage ?? WorkflowNodeData.defaultApproval,
                       target: .init(kind: .workflowApproval, workflowId: run.workflowId, runId: run.id))
    }

    // MARK: Editing

    /// Workflows list's space filter: the agents list's choice until changed on that screen.
    var workflowsSpaceFilter: SpaceFilter {
        get { workflowsSpaceOverride ?? spaceFilter }
        set { workflowsSpaceOverride = newValue }
    }

    var filteredWorkflows: [WorkflowSummary] {
        workflows.filter { summary in
            switch workflowsSpaceFilter {
            case .all: true
            case .personal: summary.workflow.spaceId == nil
            case .space(let id): summary.workflow.spaceId == id
            }
        }
    }

    /// Creates a workflow in the list's space and opens it.
    @discardableResult
    func createWorkflow(name: String = String(localized: "Untitled Workflow")) -> Workflow? {
        guard let db = database else { return nil }
        do {
            let workflow = try db.createWorkflow(name: name, spaceId: workflowsSpaceFilter.spaceId,
                                                 calendar: scheduleCalendar)
            openWorkflow(workflow)
            return workflow
        } catch {
            sendError = error.localizedDescription
            return nil
        }
    }

    func openWorkflow(id: String, showRuns: Bool = false) {
        guard let workflow = try? database?.workflow(id: id) else { return }
        openWorkflow(workflow, showRuns: showRuns)
    }

    func openWorkflow(_ workflow: Workflow, showRuns: Bool = false) {
        if let editor = workflowEditor, editor.workflowId == workflow.id {
            if showRuns { editor.showRuns = true }
        } else {
            workflowEditor?.close()
            let editor = WorkflowEditor(workflow: workflow, model: self)
            editor.showRuns = showRuns
            workflowEditor = editor
        }
        area = .workflows
    }

    func closeWorkflow() {
        workflowEditor?.close()
        workflowEditor = nil
    }

    func saveWorkflowGraph(id: String, graph: WorkflowGraph) {
        do {
            try database?.saveWorkflowGraph(id: id, graph: graph, calendar: scheduleCalendar)
        } catch {
            log.error("Workflow save failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    func renameWorkflow(id: String, name: String) {
        try? database?.renameWorkflow(id: id, name: name)
    }

    func setWorkflowSpace(id: String, spaceId: String?) {
        try? database?.setWorkflowSpace(id: id, spaceId: spaceId)
    }

    func deleteWorkflow(id: String) {
        if workflowEditor?.workflowId == id { closeWorkflow() }
        try? database?.deleteWorkflow(id: id)
    }

    /// Opens an Agent step's chat.
    func openWorkflowChat(agentId: String, threadId: String) {
        guard agent(id: agentId) != nil else { return }
        openThread(threadId, agentId: agentId)
    }
}
