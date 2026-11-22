import AppKit
import CrewbaseCore
import CrewbaseMobileKit
import Foundation

/// Commands a Developer agent waits to run (PRD 7.18). The tool server queues each one in the database
/// and posts a distributed notification; this service mirrors the waiting ones into the model, where the
/// chat shows an Allow card and Needs You, the island and the dock count them.
@MainActor
final class CommandApprovalService {
    private unowned let model: AppModel
    private let database: AppDatabase
    private var observer: NSObjectProtocol?
    private var timer: Timer?

    init(model: AppModel, database: AppDatabase) {
        self.model = model
        self.database = database
    }

    func start() {
        try? database.pruneCommandRequests()
        observer = DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name(AppDatabase.commandRequestNotification), object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        // A backstop for missed notifications, only while a Developer agent is running.
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let busy = Set(self.model.busyThreads.values)
                if !self.model.commandPrompts.isEmpty
                    || self.model.agents.contains(where: { $0.agent.permission == .developer && busy.contains($0.id) }) {
                    self.refresh()
                    // Dev tool requests share Computer Use's queue; its own backstop only runs for Computer Use agents.
                    self.model.computerUse?.process()
                }
            }
        }
        timer.tolerance = 0.5
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func refresh() {
        let pending = (try? database.pendingCommandRequests()) ?? []
        if pending != model.commandPrompts {
            let new = pending.filter { request in !model.commandPrompts.contains { $0.id == request.id } }
            model.commandPrompts = pending
            for request in new {
                log.info("Command waiting for Allow: \(request.summary.prefix(120), privacy: .public)")
                model.notifyCommandPrompt(request)
            }
        }
    }

    func answer(_ id: String, allow: Bool, always: Bool = false) {
        do {
            try database.answerCommandRequest(id: id, allow: allow, alwaysAllow: always)
        } catch {
            model.sendError = error.localizedDescription
        }
        refresh()
    }
}

struct CodingStartError: Error {
    let message: String
    init(_ message: String) { self.message = message }
}

extension AppModel {
    /// A coding chat's thread, when `threadId` is one.
    func codingThread(_ threadId: String?) -> ChatThread? {
        guard let threadId, let thread = try? database?.thread(id: threadId), thread.isCoding else { return nil }
        return thread
    }

    /// Commands waiting in a chat, oldest first.
    func commandPrompts(threadId: String?) -> [CommandRequest] {
        guard let threadId else { return [] }
        return commandPrompts.filter { $0.threadId == threadId }
    }

    /// Posts a "Needs you" notification when the chat isn't on screen.
    func notifyCommandPrompt(_ request: CommandRequest) {
        guard let agent = agent(id: request.agentId) else { return }
        mobileBridge?.push(title: String(localized: "\(agent.name) needs your OK"), body: String(localized: "Tap to allow or deny."), kind: .needsYou)
        if let threadId = request.threadId, isShowing(threadId: threadId, agentId: agent.id) { return }
        notifier?.post(title: String(localized: "\(agent.name) needs your OK"), body: request.summary,
                      target: .init(kind: .reply, agentId: agent.id, threadId: request.threadId))
    }

    /// New Coding Chat: makes the worktree (or uses the checkout), opens the chat as a tab and sends the
    /// task. Returns the chat, or the error message.
    func startCodingChat(_ request: CodingChatRequest, task: String) async -> Result<String, CodingStartError> {
        guard let db = database else { return .failure(CodingStartError(String(localized: "Crewbase isn't ready yet."))) }
        let thread: ChatThread
        do {
            thread = try await Task.detached { try db.createCodingThread(request) }.value
        } catch {
            return .failure(CodingStartError(error.localizedDescription))
        }
        log.info("Coding chat \(thread.id, privacy: .public) in \(thread.workDir ?? "-", privacy: .public) branch=\(thread.branch ?? "-", privacy: .public)")
        openThread(thread.id, agentId: request.agentId)
        let text = task.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.isEmpty {
            send(text, agentId: request.agentId, threadId: thread.id) { [weak self] in self?.sendError = $0 }
        }
        return .success(thread.id)
    }

    /// Remove Worktree on a coding chat (the branch stays unless `deleteBranch`).
    func removeWorktree(threadId: String, deleteBranch: Bool) {
        devServerManager?.stop(key: threadId)
        do {
            try database?.removeWorktree(threadId: threadId, deleteBranch: deleteBranch)
        } catch {
            sendError = error.localizedDescription
        }
    }

    /// Picks a git repo with the open panel; nil when cancelled or not a repo (an error is set).
    func chooseProjectFolder(startingAt path: String? = nil) -> String? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = String(localized: "Choose")
        panel.message = String(localized: "Choose the git repository this agent codes in.")
        if let path { panel.directoryURL = URL(fileURLWithPath: path) }
        NSApp.activate()
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        guard let root = Worktree.repoRoot(url.path) else {
            sendError = String(localized: "\(url.lastPathComponent) isn't a git repository.")
            return nil
        }
        return root
    }

    /// Sets the agent's project (and Developer access the first time, unless it has Full Access).
    func setProject(_ path: String?, agentId: String) {
        do {
            try database?.setAgentProject(path, agentId: agentId)
        } catch {
            sendError = error.localizedDescription
        }
    }
}
