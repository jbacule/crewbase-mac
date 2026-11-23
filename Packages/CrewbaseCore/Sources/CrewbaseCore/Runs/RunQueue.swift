import CrewbaseSpeech
import Foundation
import GRDB
import OSLog

let runQueueLog = Logger(subsystem: "app.crewbase.mac", category: "runs")

public enum RunEvent: Sendable, Equatable {
    case queued(threadId: String, agentId: String)
    case started(threadId: String, agentId: String, messageId: String, runId: String)
    case delta(threadId: String, messageId: String, text: String)
    case step(threadId: String, messageId: String, step: Step)
    /// The run's plan changed; `items` is the whole plan, in order.
    case plan(threadId: String, messageId: String, items: [PlanItem])
    case finished(threadId: String, agentId: String, messageId: String, status: RunStatus, error: String?)
    /// A finished reply's suggested next prompt (PRD 7.24), saved on the reply's meta too.
    case suggestion(threadId: String, messageId: String, text: String)
    /// The running CLI read a message sent with Send Now (PRD 7.25). In a chat the reply so far was closed
    /// and the person's message stored after it; `messageId` is the reply that continues the run.
    case inputDelivered(threadId: String, inputId: String, previousMessageId: String, messageId: String)

    public var threadId: String {
        switch self {
        case let .queued(t, _), let .started(t, _, _, _), let .delta(t, _, _), let .step(t, _, _),
             let .plan(t, _, _), let .suggestion(t, _, _), let .inputDelivered(t, _, _, _),
             let .finished(t, _, _, _, _): t
        }
    }
}

public enum RunQueueError: LocalizedError, Sendable {
    case alreadyRunning
    case agentNotFound
    case threadNotFound
    case stopped

    public var errorDescription: String? {
        switch self {
        case .alreadyRunning: "This chat is already running."
        case .agentNotFound: "Agent not found."
        case .threadNotFound: "Chat not found."
        case .stopped: "Stopped."
        }
    }
}

public struct RunResult: Sendable {
    public var text: String
    public var status: RunStatus
    public var runId: String?
    public var error: String?
    /// Send Now inputs the CLI read during the run (PRD 7.25); any others it never saw.
    public var readInputs: [String] = []
}

/// A message handed to a running CLI with Send Now (PRD 7.25), until the CLI reads it.
struct LiveInput: Sendable {
    var id: String
    /// What the chat shows.
    var text: String
    var attachments: [String]
    var kind: MessageKind?
    var replyTo: MessageReplyRef?
}

/// Runs every agent turn. One CLI process per run; runs beyond the concurrency limit wait in a queue.
public actor RunQueue {
    /// Minimum time between database writes of a streaming reply.
    public static let flushInterval: Duration = .milliseconds(400)

    private struct Job {
        var agentId: String
        var threadId: String
        var prompt: String
        var source: ThreadSource
        var continuation: CheckedContinuation<RunResult, Error>
        /// The reply is removed when the run ends (the summary turn before an automatic new chat).
        var ephemeral = false
        /// Continue on this backup model (picked on the limit card) until `backupUntil`.
        var backup: BackupModel?
        var backupUntil: Int64?
        var backupKind: RunFailureKind = .usageLimit
        /// Absolute paths of attached raster images (`codex exec -i`).
        var images: [String] = []
    }

    private final class Active {
        var process: RunningProcess?
        var stopped = false
        /// The reply being written; a message read mid-run starts a new one in chats (PRD 7.25).
        var messageId = ""
        var flusher: Flusher?
        /// Chats show a message read mid-run between two replies; channel and task threads keep one reply.
        var splitsReplies = false
        /// Claude's stdin while it takes stream-json input; closed once its last turn ends.
        var input: FileHandle?
        var inputClosed = false
        /// Sent with Send Now and not read yet.
        var pendingInputs: [LiveInput] = []
        var readInputs: [String] = []
        /// Turns finished when stdin was last kept open for an unread input.
        var turnsSeen = 0
    }

    private let database: AppDatabase
    private let detector: ProviderDetector
    private let secrets: any SecretStore
    private let toolServer: ToolServerLaunch?
    /// Transcribes attached audio and video for the prompt (PRD 7.21); nil leaves them as plain files.
    private let transcriber: (any FileTranscriber)?
    /// The speech language (a locale identifier); nil is the system language.
    private var speechLocale: String?
    private var queue: [Job] = []
    private var active: [String: Active] = [:]
    private var subscribers: [UUID: AsyncStream<RunEvent>.Continuation] = [:]
    /// Callers waiting for a thread to go idle (Steer, queued messages).
    private var idleWaiters: [String: [CheckedContinuation<Void, Never>]] = [:]
    /// Debug: the next run of these agents fails with a synthetic usage-limit error, without running a CLI.
    private var forcedLimits: Set<String> = []
    /// 0 means no limit.
    private var maxConcurrent: Int
    /// Claude CLIs still writing a finished reply's suggestion, by thread; the thread's next run stops its
    /// own so two processes never share a session.
    private var suggestionProcesses: [String: RunningProcess] = [:]
    /// How long a Send Now input may stay unread after a turn ends before stdin closes (PRD 7.25).
    private var unreadInputWait: Duration = .seconds(15)
    /// Next prompt suggestions (PRD 7.24) as Settings allow; the app turns them on, tests opt in.
    private let suggestsNextPrompts: Bool

    /// `toolServer` is how Claude runs start Crewbase's MCP tool server; nil runs without memory tools.
    public init(database: AppDatabase, detector: ProviderDetector, secrets: any SecretStore = KeychainStore(),
                maxConcurrent: Int = 0, toolServer: ToolServerLaunch? = nil,
                transcriber: (any FileTranscriber)? = nil, suggestsNextPrompts: Bool = false) {
        self.suggestsNextPrompts = suggestsNextPrompts
        self.database = database
        self.transcriber = transcriber
        self.detector = detector
        self.secrets = secrets
        self.maxConcurrent = maxConcurrent
        self.toolServer = toolServer
        // A CLI that exits while Crewbase writes to its stdin must not take the app down with it.
        signal(SIGPIPE, SIG_IGN)
    }

    /// Tests: a shorter wait for unread Send Now inputs.
    public func setUnreadInputWait(_ wait: Duration) {
        unreadInputWait = wait
    }

    public func setSpeechLocale(_ identifier: String?) {
        speechLocale = identifier
    }

    public func setMaxConcurrent(_ n: Int) {
        maxConcurrent = n
        pump()
    }

    /// Debug and tests: the agent's next run fails with a usage limit (5-hour window, resets in 2h 10m).
    public func forceUsageLimit(agentId: String) {
        forcedLimits.insert(agentId)
    }

    // MARK: Events

    public func events() -> AsyncStream<RunEvent> {
        let (stream, continuation) = AsyncStream<RunEvent>.makeStream(bufferingPolicy: .unbounded)
        let id = UUID()
        subscribers[id] = continuation
        continuation.onTermination = { [weak self] _ in
            Task { await self?.removeSubscriber(id) }
        }
        return stream
    }

    private func removeSubscriber(_ id: UUID) {
        subscribers[id] = nil
    }

    private func emit(_ event: RunEvent) {
        for c in subscribers.values { c.yield(event) }
    }

    // MARK: Queue

    public func isBusy(threadId: String) -> Bool {
        active[threadId] != nil || queue.contains { $0.threadId == threadId }
    }

    public var busyThreads: Set<String> {
        Set(active.keys).union(queue.map(\.threadId))
    }

    /// Returns once nothing runs or waits in the thread.
    public func waitUntilIdle(threadId: String) async {
        guard isBusy(threadId: threadId) else { return }
        await withCheckedContinuation { continuation in
            idleWaiters[threadId, default: []].append(continuation)
        }
    }

    private func wakeIdleWaiters(_ threadId: String) {
        guard !isBusy(threadId: threadId), let waiters = idleWaiters.removeValue(forKey: threadId) else { return }
        for waiter in waiters { waiter.resume() }
    }

    /// Adds the user's message to the thread and queues a run. Returns when the run ends.
    /// `attachments` are workspace-relative paths of files already copied into the agent's `uploads/`;
    /// the prompt lists them for the agent. `steer` prefixes the prompt (not the stored message) with
    /// the Steer line.
    /// `kind` and `replyTo` are stored on the message; a reply quotes its message in the prompt, and
    /// `promptNote` is added to the prompt only (skills picked with `$`). `promptOverride` replaces the
    /// prompt (Side Question) while `text` is what the chat shows.
    @discardableResult
    public func send(agentId: String, threadId: String, text: String, attachments: [String] = [],
                     source: ThreadSource = .chat, steer: Bool = false, kind: MessageKind? = nil,
                     replyTo: MessageReplyRef? = nil, promptNote: String? = nil,
                     promptOverride: String? = nil) async throws -> RunResult {
        if isBusy(threadId: threadId) { throw RunQueueError.alreadyRunning }
        if source == .chat { try await startNewChatIfLong(agentId: agentId, threadId: threadId) }
        if isBusy(threadId: threadId) { throw RunQueueError.alreadyRunning }
        try database.addUserMessage(threadId: threadId, text: text, attachments: attachments, kind: kind, replyTo: replyTo)
        var prompt = promptOverride ?? (replyTo.map { ReplyPrompt.build(text, replyTo: $0) } ?? text)
        if steer { prompt = SteerPrompt.build(prompt) }
        if let promptNote, !promptNote.isEmpty { prompt += "\n\n" + promptNote }
        var images: [String] = []
        if !attachments.isEmpty, let agent = try database.agent(id: agentId) {
            prompt += LibraryScanner.attachmentNote(attachments, workspace: agent.workspaceDir)
            prompt += await audioNote(attachments, workspace: agent.workspaceDir)
            images = LibraryScanner.imagePaths(attachments, workspace: agent.workspaceDir)
        }
        return try await enqueue(agentId: agentId, threadId: threadId, prompt: prompt, source: source, images: images)
    }

    /// Transcripts of attached audio and video, for the prompt only.
    private func audioNote(_ attachments: [String], workspace: String) async -> String {
        guard let transcriber, attachments.contains(where: AudioFiles.isTranscribable) else { return "" }
        return await AudioTranscripts.note(attachments, workspace: workspace, transcriber: transcriber,
                                           localeIdentifier: speechLocale)
    }

    /// Steer: stops the thread's current run, then resumes the same session at once with the new message,
    /// prefixed "(The person added this while you were working:)".
    @discardableResult
    public func steer(agentId: String, threadId: String, text: String, attachments: [String] = [],
                      kind: MessageKind? = nil, replyTo: MessageReplyRef? = nil,
                      promptNote: String? = nil) async throws -> RunResult {
        stop(threadId: threadId)
        await waitUntilIdle(threadId: threadId)
        return try await send(agentId: agentId, threadId: threadId, text: text, attachments: attachments, steer: true,
                              kind: kind, replyTo: replyTo, promptNote: promptNote)
    }

    /// Send Now (PRD 7.25): hands the message to the thread's running CLI, which reads it at its next step
    /// and keeps its progress. Returns the input's id, or nil when the run can't take it (a provider without
    /// live input, a run that hasn't started or has finished its reply); the caller then steers or queues.
    /// The chat stores the message when the CLI reads it (`inputDelivered`); one never read (the run
    /// stopped first) is the caller's to send again.
    public func deliverLive(agentId: String, threadId: String, text: String, attachments: [String] = [],
                            kind: MessageKind? = nil, replyTo: MessageReplyRef? = nil,
                            promptNote: String? = nil, prompt promptOverride: String? = nil,
                            id: String = UUID().uuidString.lowercased()) async -> String? {
        guard let agent = try? database.agent(id: agentId), agent.provider.info.liveInput,
              let entry = active[threadId], entry.input != nil, !entry.inputClosed, !entry.stopped else { return nil }
        var prompt = promptOverride ?? SteerPrompt.build(replyTo.map { ReplyPrompt.build(text, replyTo: $0) } ?? text)
        if let promptNote, !promptNote.isEmpty { prompt += "\n\n" + promptNote }
        if !attachments.isEmpty {
            prompt += LibraryScanner.attachmentNote(attachments, workspace: agent.workspaceDir)
            prompt += await audioNote(attachments, workspace: agent.workspaceDir)
        }
        // The run may have moved on while the transcripts were made.
        guard active[threadId] === entry, let input = entry.input, !entry.inputClosed, !entry.stopped else { return nil }
        do {
            try input.write(contentsOf: ClaudeStreamInput.line(prompt, uuid: id))
        } catch {
            log("Live input to thread \(threadId) failed: \(error.localizedDescription)")
            return nil
        }
        entry.pendingInputs.append(LiveInput(id: id, text: text, attachments: attachments, kind: kind, replyTo: replyTo))
        log("Live input \(id) sent to thread \(threadId)")
        return id
    }

    /// Agent Starts New Chats: when the main chat's last run carried more than 150,000 input plus cache
    /// tokens, the agent first saves a summary with `save_memory` (same session, reply removed), then the
    /// chat starts a fresh session under a divider.
    private func startNewChatIfLong(agentId: String, threadId: String) async throws {
        guard let agent = try database.agent(id: agentId), agent.autoNewChat,
              try database.mainThread(agentId: agentId)?.id == threadId,
              NewChatPolicy.shouldStartNewChat(enabled: true, lastRun: try database.lastRun(threadId: threadId))
        else { return }
        if (try database.thread(id: threadId))?.sessionId != nil {
            _ = try? await enqueue(agentId: agentId, threadId: threadId, prompt: NewChatPolicy.summaryPrompt,
                                   source: .chat, ephemeral: true)
        }
        try database.startNewChat(threadId: threadId, divider: NewChatPolicy.dividerText)
    }

    /// The limit card's choice: runs the thread's last request again on `backup`, which stays in use
    /// until `until` (Unix milliseconds).
    @discardableResult
    public func continueOnBackup(agentId: String, threadId: String, backup: BackupModel, until: Int64,
                                 kind: RunFailureKind = .usageLimit) async throws -> RunResult {
        if isBusy(threadId: threadId) { throw RunQueueError.alreadyRunning }
        guard let agent = try database.agent(id: agentId) else { throw RunQueueError.agentNotFound }
        let last = try database.messages(threadId: threadId).last { $0.role == .user }
        var prompt = last.map { message in message.meta.replyTo.map { ReplyPrompt.build(message.content, replyTo: $0) } ?? message.content } ?? ""
        var images: [String] = []
        if let files = last?.meta.attachments, !files.isEmpty {
            prompt += LibraryScanner.attachmentNote(files, workspace: agent.workspaceDir)
            prompt += await audioNote(files, workspace: agent.workspaceDir)
            images = LibraryScanner.imagePaths(files, workspace: agent.workspaceDir)
        }
        let note = BackupPolicy.continuationNote(fromModel: agent.provider.info.shortModelName(agent.model), kind: kind,
                                                 partial: false)
        return try await enqueue(agentId: agentId, threadId: threadId, prompt: note + "\n\n" + prompt, source: .chat,
                                 backup: backup, backupUntil: until, backupKind: kind, images: images)
    }

    /// Queues a run for a prompt whose user message is already stored.
    public func enqueue(agentId: String, threadId: String, prompt: String,
                        source: ThreadSource = .chat) async throws -> RunResult {
        try await enqueue(agentId: agentId, threadId: threadId, prompt: prompt, source: source, ephemeral: false)
    }

    private func enqueue(agentId: String, threadId: String, prompt: String, source: ThreadSource, ephemeral: Bool = false,
                         backup: BackupModel? = nil, backupUntil: Int64? = nil,
                         backupKind: RunFailureKind = .usageLimit, images: [String] = []) async throws -> RunResult {
        if isBusy(threadId: threadId) { throw RunQueueError.alreadyRunning }
        return try await withCheckedThrowingContinuation { continuation in
            queue.append(Job(agentId: agentId, threadId: threadId, prompt: prompt, source: source,
                             continuation: continuation, ephemeral: ephemeral, backup: backup,
                             backupUntil: backupUntil, backupKind: backupKind, images: images))
            emit(.queued(threadId: threadId, agentId: agentId))
            pump()
        }
    }

    /// Stops a queued or running turn. Running CLIs get SIGTERM.
    @discardableResult
    public func stop(threadId: String) -> Bool {
        if let index = queue.firstIndex(where: { $0.threadId == threadId }) {
            let job = queue.remove(at: index)
            emit(.finished(threadId: threadId, agentId: job.agentId, messageId: "", status: .stopped, error: nil))
            job.continuation.resume(throwing: RunQueueError.stopped)
            wakeIdleWaiters(threadId)
            return true
        }
        guard let entry = active[threadId] else { return false }
        entry.stopped = true
        entry.process?.terminate()
        return true
    }

    private func pump() {
        while !queue.isEmpty, maxConcurrent <= 0 || active.count < maxConcurrent {
            let job = queue.removeFirst()
            let entry = Active()
            active[job.threadId] = entry
            Task {
                do {
                    let result = try await self.execute(job, entry: entry)
                    job.continuation.resume(returning: result)
                } catch {
                    job.continuation.resume(throwing: error)
                }
                self.finishJob(job.threadId)
            }
        }
    }

    private func finishJob(_ threadId: String) {
        active[threadId] = nil
        pump()
        wakeIdleWaiters(threadId)
    }

    // MARK: Execution (port of runner.js `execute`)

    /// What one CLI attempt produced.
    private struct Attempt {
        var state: RunState
        var exitCode: Int32
        var stderr: String
        var resumeUsed: String?
        var account: Account?
        var skills: [Skill]
        var toolServerAvailable: Bool
        var forced = false
        /// Reads Claude's `prompt_suggestion` after the reply finished; nil when none was asked for.
        var suggestionTail: Task<String?, Never>?
    }

    private func execute(_ job: Job, entry: Active) async throws -> RunResult {
        guard let agent = try database.agent(id: job.agentId) else {
            emit(.finished(threadId: job.threadId, agentId: job.agentId, messageId: "", status: .error,
                           error: RunQueueError.agentNotFound.errorDescription))
            throw RunQueueError.agentNotFound
        }
        guard let thread = try database.thread(id: job.threadId) else { throw RunQueueError.threadNotFound }
        suggestionProcesses.removeValue(forKey: thread.id)?.terminate()

        // Backup models (PRD 7.3.4): a backup picked on the limit card, or one still in use.
        var backupState: ActiveBackup?
        if let chosen = job.backup {
            let state = ActiveBackup(backup: chosen, until: job.backupUntil ?? nowMillis() + BackupPolicy.pauseAfterProviderError,
                                     kind: job.backupKind)
            try? database.setActiveBackup(state, agentId: agent.id)
            backupState = state
        } else {
            backupState = try? database.activeBackup(agentId: agent.id)
        }
        var runAgent = backupState.map { agent.running(on: $0.backup) } ?? agent
        var switchedTo = job.backup.map { $0.provider.info.shortModelName($0.model) }

        // The agent's own sessions: no cross-provider resume. A backup keeps its own session per thread.
        let ownResume = thread.provider == agent.provider ? thread.sessionId : nil
        if backupState == nil, thread.provider != agent.provider {
            try await database.writer.write { db in
                try db.execute(sql: "UPDATE thread SET provider = ?, sessionId = NULL WHERE id = ?",
                               arguments: [agent.provider.rawValue, thread.id])
            }
        }
        let resumeId = backupState.map { $0.sessions[thread.id] } ?? ownResume

        let firstAccount = try database.resolveAccount(for: runAgent)
        // Next prompt suggestions (PRD 7.24): only for the person's own chats.
        let suggests = suggestsNextPrompts && job.source == .chat && !job.ephemeral && database.nextPromptSettings().isOn(agentId: agent.id)
        let spaceName = try agent.spaceId.flatMap { try database.space(id: $0)?.name }
        // Side Questions count as chat in Usage (older builds sharing the database don't know "side").
        let run = RunRecord(agentId: agent.id, spaceId: agent.spaceId, threadId: thread.id, accountId: firstAccount?.id,
                            source: job.source == .side ? .chat : job.source, provider: runAgent.provider, model: runAgent.model,
                            skills: ((try? database.assignedSkills(agentId: agent.id)) ?? []).map(\.name),
                            agentName: agent.name, spaceName: spaceName)
        let firstMessageId = newID()
        let streamingMeta = MessageMeta(streaming: true, steps: [], runId: run.id, model: runAgent.model,
                                        provider: runAgent.provider, switchedTo: switchedTo)
        try await database.writer.write { db in
            try run.insert(db)
            try ChatMessage(id: firstMessageId, threadId: thread.id, role: .assistant, content: "", meta: streamingMeta).insert(db)
            try db.execute(sql: "UPDATE thread SET updatedAt = ? WHERE id = ?", arguments: [nowMillis(), thread.id])
        }
        emit(.started(threadId: thread.id, agentId: agent.id, messageId: firstMessageId, runId: run.id))
        entry.messageId = firstMessageId
        entry.splitsReplies = job.source == .chat && !job.ephemeral

        var attempt = await runAttempt(agent: runAgent, account: firstAccount, thread: thread, prompt: job.prompt,
                                       resume: resumeId, messageId: firstMessageId, meta: streamingMeta, entry: entry,
                                       allowForcedLimit: backupState == nil, images: job.images, suggests: suggests)
        var errorText = Self.failure(attempt)
        var limitNotice: LimitNotice?

        // A usage limit or provider error on the agent's own model: ask, or continue on a backup.
        if !entry.stopped, backupState == nil, let error = errorText {
            let combined = error + "\n" + attempt.stderr
            let kind = attempt.forced ? .usageLimit : RunFailure.classify(combined)
            let accounts = (try? database.accounts()) ?? []
            var installed = Set<ProviderID>()
            for provider in Set(agent.backupModels.map(\.provider)) where await detector.status(provider).installed {
                installed.insert(provider)
            }
            let failing = attempt.account.flatMap { a in accounts.first { $0.id == a.id } }
            let full = RunFailure.fullWindow(attempt.state.rateLimit ?? failing?.rateLimit)
            let resetsAt = RunFailure.resetTime(in: combined) ?? full?.resetsAt
            let context = BackupContext(agent: agent, kind: kind, producedText: !Self.trimmed(attempt.state.text).isEmpty,
                                        source: job.source, accounts: accounts, installed: installed,
                                        failingAccountId: attempt.account?.id, resetsAt: resetsAt)
            switch BackupPolicy.decide(context) {
            case .none:
                break
            case .ask(let options):
                limitNotice = LimitNotice(provider: agent.provider, model: agent.model,
                                          window: RunFailure.window(in: combined) ?? full?.key, resetsAt: resetsAt,
                                          options: options.map { agent.backupModels[$0] })
            case .switchTo(let index, let until):
                let backup = agent.backupModels[index]
                let state = ActiveBackup(backup: backup, until: until, kind: kind)
                try? database.setActiveBackup(state, agentId: agent.id)
                backupState = state
                runAgent = agent.running(on: backup)
                switchedTo = backup.provider.info.shortModelName(backup.model)
                let partial = !Self.trimmed(attempt.state.text).isEmpty
                let note = BackupPolicy.continuationNote(fromModel: agent.provider.info.shortModelName(agent.model),
                                                         kind: kind, partial: partial)
                var meta = entry.flusher?.meta ?? streamingMeta
                meta.model = runAgent.model
                meta.provider = runAgent.provider
                meta.switchedTo = switchedTo
                let account = try? database.resolveAccount(for: runAgent)
                log("Run \(run.id) switched to backup \(backup.provider.rawValue):\(backup.model) until \(until) after \(kind.rawValue)")
                attempt = await runAttempt(agent: runAgent, account: account, thread: thread,
                                           prompt: note + "\n\n" + job.prompt, resume: nil, messageId: entry.messageId,
                                           meta: meta, entry: entry, allowForcedLimit: false, carry: attempt.state,
                                           images: job.images, suggests: suggests)
                errorText = Self.failure(attempt)
            }
        }

        // A stopped run isn't an error: SIGTERM's exit code says nothing about the reply.
        if entry.stopped { errorText = attempt.state.error }
        // The reply that continues after the last message read mid-run.
        let messageId = entry.messageId
        if !entry.pendingInputs.isEmpty {
            log("Run \(run.id) ended with \(entry.pendingInputs.count) live input(s) not read")
        }
        let finalStatus: RunStatus = entry.stopped ? .stopped : (errorText == nil ? .done : .error)
        let state = attempt.state
        let trimmed = Self.trimmed(state.text)
        let finalText = trimmed.isEmpty && finalStatus == .stopped ? "_Stopped._" : trimmed
        let finished = nowMillis()
        let detail = Self.errorDetail(error: errorText, stderr: attempt.stderr)
        let finalMeta = MessageMeta(steps: state.steps, runId: run.id, model: runAgent.model, provider: runAgent.provider,
                                    status: finalStatus,
                                    error: errorText.map { RunErrorSummary.summarize(provider: runAgent.provider, error: $0) },
                                    errorDetail: finalStatus == .error ? detail : nil,
                                    durationMs: finished - run.startedAt, limit: limitNotice, switchedTo: switchedTo,
                                    plan: state.plan)
        let finalResume = attempt.resumeUsed
        let onBackup = backupState
        let usedAccount = attempt.account
        let finalAgent = runAgent
        let toolServerUsed = attempt.toolServerAvailable
        let ephemeral = job.ephemeral
        let finalError = errorText
        try await database.writer.write { db in
            if let backup = onBackup {
                // The backup's session belongs to the backup; the agent's own session stays for its return.
                if let sid = state.sessionId, finalAgent.provider.info.resumable {
                    var saved = backup
                    saved.sessions[thread.id] = sid
                    let data = try JSONEncoder().encode(saved)
                    try db.execute(sql: """
                        INSERT INTO setting (key, value) VALUES (?, ?)
                        ON CONFLICT(key) DO UPDATE SET value = excluded.value
                        """, arguments: [SettingKey.activeBackup(agent.id), String(decoding: data, as: UTF8.self)])
                }
            } else if let sid = state.sessionId, sid != finalResume, finalAgent.provider.info.resumable {
                try db.execute(sql: "UPDATE thread SET sessionId = ? WHERE id = ?", arguments: [sid, thread.id])
                // The new session has the branch transcript now.
                if thread.seedTranscript != nil {
                    try db.execute(sql: "UPDATE thread SET seedTranscript = NULL WHERE id = ?", arguments: [thread.id])
                }
            } else if finalResume == nil, resumeId != nil {
                try db.execute(sql: "UPDATE thread SET sessionId = NULL WHERE id = ?", arguments: [thread.id])
            }
            if ephemeral {
                _ = try ChatMessage.deleteOne(db, key: messageId)
            } else if var message = try ChatMessage.fetchOne(db, key: messageId) {
                message.content = finalText
                message.meta = finalMeta
                try message.update(db)
            }
            var record = run
            record.provider = finalAgent.provider
            record.model = finalAgent.model
            record.accountId = usedAccount?.id ?? record.accountId
            record.status = finalStatus
            record.error = finalError
            record.finishedAt = finished
            record.costUsd = state.costUsd
            record.inputTokens = state.usage.input
            record.outputTokens = state.usage.output
            record.cacheRead = state.usage.cacheRead
            record.cacheWrite = state.usage.cacheWrite
            try record.update(db)
            try db.execute(sql: "UPDATE thread SET updatedAt = ? WHERE id = ?", arguments: [finished, thread.id])
            if let rate = state.rateLimit, let accountId = usedAccount?.id {
                try AppDatabase.recordRateLimit(db, accountId: accountId, snapshot: rate)
            }
            // The tool server writes memories from its own process; tell observers to look again.
            if toolServerUsed {
                try db.notifyChanges(in: Table("memory"))
                try db.notifyChanges(in: Table("messageAttachment"))
                try db.notifyChanges(in: Table("messageReaction"))
            }
        }
        emit(.finished(threadId: thread.id, agentId: agent.id, messageId: messageId, status: finalStatus,
                       error: errorText))
        if suggests, finalStatus == .done, limitNotice == nil, !trimmed.isEmpty {
            let tail = attempt.suggestionTail
            Task { await self.suggestNext(agent: finalAgent, owner: agent, thread: thread, messageId: messageId,
                                          reply: finalText, cli: tail) }
        } else {
            attempt.suggestionTail?.cancel()
        }
        return RunResult(text: finalText, status: finalStatus, runId: run.id, error: errorText,
                         readInputs: entry.readInputs)
    }

    /// One CLI run of `agent` (the agent itself, or the agent on a backup model) into `messageId`.
    /// `carry` keeps the text and steps of an earlier attempt that a backup continues.
    private func runAttempt(agent: Agent, account: Account?, thread: ChatThread, prompt: String, resume: String?,
                            messageId: String, meta: MessageMeta, entry: Active, allowForcedLimit: Bool,
                            carry: RunState? = nil, images: [String] = [], suggests: Bool = false) async -> Attempt {
        let provider = agent.provider
        let status = await detector.status(provider)
        var env = RunEnvironment.assemble(base: await detector.runEnvironment(), provider: provider,
                                          account: account, apiKey: secrets.apiKey(for: provider),
                                          agentId: agent.id, vault: database.vaultValues(secrets: secrets))
        // Claude Code writes its own next-prompt suggestion after `result` when asked (2.1.330: the flag and
        // the variable together; it skips a chat's first turn).
        let cliSuggests = suggests && provider == .claude
        if cliSuggests { env["CLAUDE_CODE_ENABLE_PROMPT_SUGGESTION"] = "1" }
        let workspace = agent.workspaceDir
        try? FileManager.default.createDirectory(atPath: workspace, withIntermediateDirectories: true)
        // Shared (`~/Crewbase/Shared`) is created on demand; added folders that no longer exist are skipped.
        let shared = database.paths.sharedDir
        try? FileManager.default.createDirectory(at: shared, withIntermediateDirectories: true)
        let fm = FileManager.default
        // Coding chats start in their worktree or repo (PRD 7.18); the workspace stays writable beside it
        // for uploads and files the agent shows with attach_file.
        let runDir = database.runDirectory(agent: agent, thread: thread)
        var addedDirs = FolderAccess.addedDirectories(shared: shared.path, extra: agent.extraFolders, workspace: workspace)
            .filter { fm.fileExists(atPath: $0) }
        if runDir != workspace, !addedDirs.contains(workspace) { addedDirs.insert(workspace, at: 0) }
        // The permission tool waits for the person's Allow, so its calls may take minutes.
        if agent.permission == .developer { env["MCP_TOOL_TIMEOUT"] = String(AppDatabase.commandRequestTTL) }
        // Auto Mode keeps Crewbase's rules through a PreToolUse hook (the app binary in hook mode), which
        // needs the same folders and Always Allow rules as the permission tool.
        let autoHook = provider == .claude && agent.permission == .developer && agent.autoMode
            ? toolServer?.executable : nil
        if autoHook != nil {
            let roots = ApprovalPolicy.roots(agent: agent, workDir: thread.workDir, shared: database.paths.sharedDir.path)
            env.merge(PermissionHook.environment(roots: roots, allowed: agent.allowedCommands)) { _, new in new }
        }
        // Claude Code keeps its todo tools (TaskCreate/TaskUpdate) off in `-p` runs; coding agents use them
        // for the plan checklist.
        if provider == .claude, agent.permission != .standard { env["CLAUDE_CODE_ENABLE_TODO_TOOLS"] = "1" }
        let excludedDirs = agent.excludedFolders.map(FolderAccess.normalized)

        var startError: String?
        let toolServerAvailable = provider == .claude && toolServer != nil
        let assembled = database.assemblePrompt(for: agent, toolServerAvailable: toolServerAvailable, thread: thread)
        if provider.info.nativeSkills {
            do {
                try SkillSync.sync(workspace: URL(fileURLWithPath: workspace, isDirectory: true), skills: assembled.skills)
            } catch {
                startError = "Couldn't write skills to the workspace: \(error.localizedDescription)"
            }
        }
        let settings = (try? database.providerSettings()) ?? ProviderSettings()
        let mcpConfig = toolServerAvailable
            ? toolServer?.mcpConfig(agentId: agent.id, channelId: thread.channelId, threadId: thread.id, messageId: messageId)
            : nil
        // Claude Code's own auto memory would compete with Crewbase's memory tools; keep it off unless the
        // person runs with their own Claude Code setup.
        if toolServerAvailable, !settings.useMyClaudeSetup { env["CLAUDE_CODE_DISABLE_AUTO_MEMORY"] = "1" }

        var history: [(role: MessageRole, content: String)] = []
        if provider.info.mode == .plainText {
            var all = (try? database.messages(threadId: thread.id)) ?? []
            // A New Chat divider starts the history over.
            if let divider = all.lastIndex(where: { $0.role == .system }) { all = Array(all[(divider + 1)...]) }
            history = all.filter { $0.role != .system && $0.id != messageId }.dropLast().suffix(20).map { ($0.role, $0.content) }
        }

        if !addedDirs.isEmpty || !excludedDirs.isEmpty {
            log("Run folders for agent \(agent.id): add-dir=\(addedDirs.joined(separator: ",")) excluded=\(excludedDirs.joined(separator: ","))")
        }
        // A branched thread's first session starts with the transcript it was branched from.
        let seed = thread.seedTranscript
        let liveInput = provider.info.liveInput
        func promptText(resume: String?) -> String {
            resume == nil ? ChatTranscript.seeded(prompt, seed: seed) : prompt
        }
        func arguments(resume: String?) -> [String] {
            var input = RunCommandInput(
                agent: agent, prompt: promptText(resume: resume),
                systemPrompt: assembled.system, resumeId: resume, workspace: runDir,
                history: history, useMyClaudeSetup: settings.useMyClaudeSetup, mcpConfig: mcpConfig,
                addedDirs: addedDirs, excludedDirs: excludedDirs)
            input.images = images
            input.promptSuggestions = cliSuggests
            input.streamInput = liveInput
            input.permissionHook = autoHook
            return CommandBuilder.arguments(for: input)
        }

        var result = Attempt(state: carry ?? RunState(sessionId: resume), exitCode: 0, stderr: "", resumeUsed: resume,
                             account: account, skills: assembled.skills, toolServerAvailable: toolServerAvailable)
        if carry != nil { result.state.sessionId = resume }
        if allowForcedLimit, forcedLimits.remove(agent.id) != nil {
            // Debug: a synthetic limit in Claude's own wording ("…limit reached|<reset epoch>").
            let reset = Int64(Date().timeIntervalSince1970) + 2 * 3600 + 10 * 60
            result.state.error = "5-hour limit reached|\(reset)"
            result.exitCode = 1
            result.forced = true
            log("Run forced a usage limit for agent \(agent.id)")
            return result
        }
        if !status.installed || status.path == nil {
            result.state.error = "\(provider.info.name) (\(provider.info.binary)) is not installed on this Mac."
        } else if let startError {
            result.state.error = startError
        } else if !entry.stopped, let path = status.path {
            entry.flusher = Flusher(database: database, messageId: messageId, meta: meta)
            (result.state, result.exitCode, result.stderr, result.suggestionTail) = await runProcess(
                path: path, args: arguments(resume: resume), env: env, workspace: runDir, provider: provider,
                initial: result.state, threadId: thread.id, entry: entry,
                stdinPrompt: liveInput ? promptText(resume: resume) : nil, handOffAfterResult: cliSuggests)
            // A saved Claude session can disappear (e.g. its folder moved); start the chat fresh instead.
            if resume != nil, !entry.stopped, Self.trimmed(result.state.text) == Self.trimmed(carry?.text ?? ""),
               (result.stderr + (result.state.error ?? "")).localizedCaseInsensitiveContains("no conversation found") {
                result.resumeUsed = nil
                var fresh = carry ?? RunState()
                fresh.sessionId = nil
                result.suggestionTail?.cancel()
                (result.state, result.exitCode, result.stderr, result.suggestionTail) = await runProcess(
                    path: path, args: arguments(resume: nil), env: env, workspace: runDir, provider: provider,
                    initial: fresh, threadId: thread.id, entry: entry,
                    stdinPrompt: liveInput ? promptText(resume: nil) : nil, handOffAfterResult: cliSuggests)
            }
            await entry.flusher?.cancel()
        }
        return result
    }

    /// The attempt's error, including a non-zero exit with no error of its own (the last stderr lines).
    private static func failure(_ attempt: Attempt) -> String? {
        if let error = attempt.state.error { return error }
        guard attempt.exitCode != 0 else { return nil }
        let lines = PlainTextParser.stripANSI(attempt.stderr).trimmingCharacters(in: .whitespacesAndNewlines)
            .split(separator: "\n").suffix(4).joined(separator: "\n")
        return lines.isEmpty ? "Exited with code \(attempt.exitCode)" : lines
    }

    private static func trimmed(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private nonisolated func log(_ message: String) {
        runQueueLog.info("\(message, privacy: .public)")
    }
}

extension RunQueue {
    /// Runs one CLI process to the end, streaming its output as run events. `initial` holds what an
    /// earlier attempt already wrote (a backup continuing the same reply).
    /// With `handOffAfterResult`, a successful Claude `result` ends the run at once: the CLI keeps going to
    /// write its `prompt_suggestion`, which the returned task reads (at most `NextPrompt.cliWait` seconds),
    /// so the suggestion never holds the reply up.
    /// With `stdinPrompt` (Claude's stream input), the prompt is written to stdin, which stays open for
    /// Send Now (PRD 7.25) until a turn ends with no message waiting.
    private func runProcess(path: String, args: [String], env: [String: String], workspace: String,
                            provider: ProviderID, initial: RunState, threadId: String,
                            entry: Active, stdinPrompt: String? = nil,
                            handOffAfterResult: Bool = false) async -> (RunState, Int32, String, Task<String?, Never>?) {
        var state = initial
        state.error = nil
        state.turns = 0
        state.resultSeen = false
        // Inputs a previous process of this run never read (it failed, a backup took over) stay unread: the
        // caller sends them again. Waiting for them here would keep this process's stdin open for good.
        entry.pendingInputs = []
        do {
            let (process, stdout, stderr, stdin) = try ProcessRunner.launch(path, args, env: env,
                                                                            cwd: URL(fileURLWithPath: workspace),
                                                                            openStdin: stdinPrompt != nil)
            entry.process = process
            entry.input = stdin
            entry.inputClosed = stdin == nil
            if let stdin, let stdinPrompt {
                // A CLI that already exited (a fake one in tests) leaves the write failing; its output says why.
                try? stdin.write(contentsOf: ClaudeStreamInput.line(stdinPrompt, uuid: UUID().uuidString.lowercased()))
            }
            defer { closeInput(entry) }
            if entry.stopped { process.terminate() }
            let stderrTask = Task.detached { () -> String in
                var tail = ""
                for await line in ProcessRunner.lines(stderr) {
                    tail += line + "\n"
                    if tail.count > 20_000 { tail = String(tail.suffix(20_000)) }
                }
                return tail
            }
            let parser = Parsers.parser(for: provider)
            let source = LineSource(stdout)
            while let line = await source.next() {
                let turnsBefore = state.turns
                let outputs = parser.consume(line, into: &state)
                if state.turns > turnsBefore, !entry.inputClosed {
                    // A turn ended. A message sent meanwhile starts the next turn in the same process;
                    // with none waiting, stdin closes so the CLI can exit (and later sends steer or queue).
                    if entry.pendingInputs.isEmpty {
                        closeInput(entry)
                    } else {
                        state.resultSeen = false
                        closeIfUnread(entry, turns: state.turns)
                    }
                }
                let messageId = entry.messageId
                if handOffAfterResult, state.resultSeen, state.error == nil, !entry.stopped {
                    for case .delta(let text) in outputs { emit(.delta(threadId: threadId, messageId: messageId, text: text)) }
                    await entry.flusher?.update(text: state.text, steps: state.steps, plan: state.plan)
                    suggestionProcesses[threadId] = process
                    // The stderr task keeps draining until the CLI exits; only failed runs read it.
                    return (state, 0, "", Self.suggestionTail(source: source, process: process, parser: parser, state: state))
                }
                guard !outputs.isEmpty else { continue }
                for output in outputs {
                    switch output {
                    case .delta(let text):
                        emit(.delta(threadId: threadId, messageId: messageId, text: text))
                    case .step(let step):
                        emit(.step(threadId: threadId, messageId: messageId, step: step))
                    case .plan(let items):
                        emit(.plan(threadId: threadId, messageId: messageId, items: items))
                    case .userInput(let uuid):
                        await inputRead(uuid, threadId: threadId, entry: entry, state: &state)
                    }
                }
                await entry.flusher?.update(text: state.text, steps: state.steps, plan: state.plan)
            }
            let code = await process.waitForExit()
            return (state, code, await stderrTask.value, nil)
        } catch {
            state.error = error.localizedDescription
            return (state, -1, "", nil)
        }
    }

    /// A message still unread 15 seconds after a turn ended won't be read: stdin closes so the run can end,
    /// and the message goes back to the caller's queue.
    private func closeIfUnread(_ entry: Active, turns: Int) {
        entry.turnsSeen = turns
        let wait = unreadInputWait
        Task {
            try? await Task.sleep(for: wait)
            guard entry.turnsSeen == turns, !entry.pendingInputs.isEmpty, entry.input != nil else { return }
            log("Live input not read after a turn ended; closing stdin")
            closeInput(entry)
        }
    }

    private func closeInput(_ entry: Active) {
        guard let input = entry.input else { return }
        entry.input = nil
        entry.inputClosed = true
        try? input.close()
    }

    /// The CLI read a message sent with Send Now. In a chat, the reply so far is closed, the person's
    /// message is stored after it and a new reply continues the run; elsewhere the message is stored and
    /// the one reply goes on (a channel posts it whole when the run ends).
    private func inputRead(_ uuid: String, threadId: String, entry: Active, state: inout RunState) async {
        guard let index = entry.pendingInputs.firstIndex(where: { $0.id == uuid }) else { return }
        let input = entry.pendingInputs.remove(at: index)
        entry.readInputs.append(uuid)
        let previous = entry.messageId
        let userMeta = MessageMeta(attachments: input.attachments.isEmpty ? nil : input.attachments, kind: input.kind,
                                   replyTo: input.replyTo)
        guard entry.splitsReplies, let flusher = entry.flusher else {
            try? await database.writer.write { db in
                try ChatMessage(threadId: threadId, role: .user, content: input.text, meta: userMeta).insert(db)
            }
            emit(.inputDelivered(threadId: threadId, inputId: uuid, previousMessageId: previous, messageId: previous))
            return
        }
        await flusher.cancel()
        let streaming = flusher.meta
        let next = newID()
        let closed = MessageMeta(steps: state.steps, runId: streaming.runId, model: streaming.model,
                                 provider: streaming.provider, status: .done, switchedTo: streaming.switchedTo,
                                 plan: state.plan)
        let text = Self.trimmed(state.text)
        do {
            try await database.writer.write { db in
                if var message = try ChatMessage.fetchOne(db, key: previous) {
                    message.content = text
                    message.meta = closed
                    try message.update(db)
                }
                let now = nowMillis()
                try ChatMessage(threadId: threadId, role: .user, content: input.text, meta: userMeta, createdAt: now).insert(db)
                try ChatMessage(id: next, threadId: threadId, role: .assistant, content: "", meta: streaming,
                                createdAt: now + 1).insert(db)
                try db.execute(sql: "UPDATE thread SET updatedAt = ? WHERE id = ?", arguments: [now, threadId])
            }
        } catch {
            log("Couldn't split the reply for live input \(uuid): \(error.localizedDescription)")
            // The reply goes on in the same message.
            entry.flusher = Flusher(database: database, messageId: previous, meta: streaming)
            return
        }
        state.text = ""
        state.steps = []
        entry.messageId = next
        entry.flusher = Flusher(database: database, messageId: next, meta: streaming)
        emit(.inputDelivered(threadId: threadId, inputId: uuid, previousMessageId: previous, messageId: next))
    }

    /// Reads the rest of a finished Claude run's output for its `prompt_suggestion`, then lets the CLI exit
    /// (or stops it after `NextPrompt.cliWait` seconds).
    private static func suggestionTail(source: LineSource, process: RunningProcess, parser: any OutputParser,
                                       state: RunState) -> Task<String?, Never> {
        let timer = Task {
            try await Task.sleep(for: .seconds(NextPrompt.cliWait))
            process.terminate()
        }
        return Task.detached {
            var state = state
            while let line = await source.next() {
                _ = parser.consume(line, into: &state)
                if state.promptSuggestion != nil { break }
            }
            timer.cancel()
            // Nothing else to read; the CLI exits on its own once it wrote the suggestion.
            Task.detached { while await source.next() != nil {} }
            return state.promptSuggestion
        }
    }

    /// After a finished chat reply: the CLI's own suggestion if it wrote one, else one fast-model call.
    /// Saved on the reply and emitted, unless the chat moved on meanwhile.
    private func suggestNext(agent: Agent, owner: Agent, thread: ChatThread, messageId: String, reply: String,
                             cli: Task<String?, Never>?) async {
        var text = NextPrompt.clean(await cli?.value)
        if cli != nil, !isBusy(threadId: thread.id) { suggestionProcesses[thread.id] = nil }
        let fromCLI = text != nil
        if text == nil {
            guard !isBusy(threadId: thread.id) else { return }
            let messages = (try? database.messages(threadId: thread.id)) ?? []
            let lastRequest = messages.last { $0.role == .user }?.content ?? ""
            let repo = NextPromptRepo.read(thread: thread)
            var caller = agent
            caller.id = owner.id
            caller.spaceId = owner.spaceId
            text = await NextPromptService(database: database, detector: detector, secrets: secrets)
                .suggest(agent: caller, threadId: thread.id,
                         request: NextPromptRequest(lastRequest: lastRequest, reply: reply, repo: repo))
        }
        guard let text, !isBusy(threadId: thread.id) else { return }
        do {
            let saved = try await database.writer.write { db -> Bool in
                // Only the chat's latest reply carries a suggestion.
                guard var message = try ChatMessage.fetchOne(db, key: messageId),
                      let last = try ChatMessage.filter(Column("threadId") == thread.id)
                          .order(Column("createdAt").desc).fetchOne(db),
                      last.id == messageId else { return false }
                message.meta.suggestion = text
                try message.update(db)
                return true
            }
            guard saved else { return }
        } catch {
            return
        }
        log("Suggestion for thread \(thread.id) from \(fromCLI ? "cli" : "fast model")")
        emit(.suggestion(threadId: thread.id, messageId: messageId, text: text))
    }

    /// The text behind "Show Details": the error plus the last 40 lines of stderr.
    static func errorDetail(error: String?, stderr: String) -> String? {
        let tail = PlainTextParser.stripANSI(stderr).trimmingCharacters(in: .whitespacesAndNewlines)
            .split(separator: "\n", omittingEmptySubsequences: false).suffix(40).joined(separator: "\n")
        if tail.isEmpty { return error }
        if let error, !tail.contains(error) { return error + "\n\n" + tail }
        return tail
    }
}

/// Writes a streaming reply to the database at most once per `RunQueue.flushInterval`.
actor Flusher {
    private let database: AppDatabase
    private let messageId: String
    /// The streaming reply's meta (run, model, provider), which a reply continued after Send Now keeps.
    let meta: MessageMeta
    private var pending: (String, [Step], [PlanItem]?)?
    private var timer: Task<Void, Never>?
    private var lastWrite: ContinuousClock.Instant?

    init(database: AppDatabase, messageId: String, meta: MessageMeta) {
        self.database = database
        self.messageId = messageId
        self.meta = meta
    }

    func update(text: String, steps: [Step], plan: [PlanItem]?) {
        pending = (text, steps, plan)
        guard timer == nil else { return }
        let now = ContinuousClock.now
        let wait: Duration
        if let lastWrite, now - lastWrite < RunQueue.flushInterval {
            wait = RunQueue.flushInterval - (now - lastWrite)
        } else {
            wait = .zero
        }
        timer = Task {
            if wait > .zero { try? await Task.sleep(for: wait) }
            self.write()
        }
    }

    private func write() {
        timer = nil
        guard let (text, steps, plan) = pending, !Task.isCancelled else { return }
        pending = nil
        lastWrite = ContinuousClock.now
        var meta = self.meta
        meta.steps = steps
        meta.plan = plan
        let id = messageId
        let m = meta
        try? database.writer.write { db in
            if var message = try ChatMessage.fetchOne(db, key: id) {
                message.content = text
                message.meta = m
                try message.update(db)
            }
        }
    }

    func cancel() {
        timer?.cancel()
        timer = nil
        pending = nil
    }
}
