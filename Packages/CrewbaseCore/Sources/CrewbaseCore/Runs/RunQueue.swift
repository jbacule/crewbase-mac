import Foundation
import GRDB

public enum RunEvent: Sendable, Equatable {
    case queued(threadId: String, agentId: String)
    case started(threadId: String, agentId: String, messageId: String, runId: String)
    case delta(threadId: String, messageId: String, text: String)
    case step(threadId: String, messageId: String, step: Step)
    case finished(threadId: String, agentId: String, messageId: String, status: RunStatus, error: String?)

    public var threadId: String {
        switch self {
        case let .queued(t, _), let .started(t, _, _, _), let .delta(t, _, _), let .step(t, _, _),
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
    }

    private final class Active {
        var process: RunningProcess?
        var stopped = false
    }

    private let database: AppDatabase
    private let detector: ProviderDetector
    private let secrets: any SecretStore
    private let toolServer: ToolServerLaunch?
    private var queue: [Job] = []
    private var active: [String: Active] = [:]
    private var subscribers: [UUID: AsyncStream<RunEvent>.Continuation] = [:]
    /// 0 means no limit.
    private var maxConcurrent: Int

    /// `toolServer` is how Claude runs start Crewbase's MCP tool server; nil runs without memory tools.
    public init(database: AppDatabase, detector: ProviderDetector, secrets: any SecretStore = KeychainStore(),
                maxConcurrent: Int = 0, toolServer: ToolServerLaunch? = nil) {
        self.database = database
        self.detector = detector
        self.secrets = secrets
        self.maxConcurrent = maxConcurrent
        self.toolServer = toolServer
    }

    public func setMaxConcurrent(_ n: Int) {
        maxConcurrent = n
        pump()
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

    /// Adds the user's message to the thread and queues a run. Returns when the run ends.
    /// `attachments` are workspace-relative paths of files already copied into the agent's `uploads/`;
    /// the prompt lists them for the agent.
    @discardableResult
    public func send(agentId: String, threadId: String, text: String, attachments: [String] = [],
                     source: ThreadSource = .chat) async throws -> RunResult {
        if isBusy(threadId: threadId) { throw RunQueueError.alreadyRunning }
        try database.addUserMessage(threadId: threadId, text: text, attachments: attachments)
        var prompt = text
        if !attachments.isEmpty, let agent = try database.agent(id: agentId) {
            prompt += LibraryScanner.attachmentNote(attachments, workspace: agent.workspaceDir)
        }
        return try await enqueue(agentId: agentId, threadId: threadId, prompt: prompt, source: source)
    }

    /// Queues a run for a prompt whose user message is already stored.
    public func enqueue(agentId: String, threadId: String, prompt: String,
                        source: ThreadSource = .chat) async throws -> RunResult {
        if isBusy(threadId: threadId) { throw RunQueueError.alreadyRunning }
        return try await withCheckedThrowingContinuation { continuation in
            queue.append(Job(agentId: agentId, threadId: threadId, prompt: prompt, source: source,
                             continuation: continuation))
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
    }

    // MARK: Execution (port of runner.js `execute`)

    private func execute(_ job: Job, entry: Active) async throws -> RunResult {
        guard let agent = try database.agent(id: job.agentId) else {
            emit(.finished(threadId: job.threadId, agentId: job.agentId, messageId: "", status: .error,
                           error: RunQueueError.agentNotFound.errorDescription))
            throw RunQueueError.agentNotFound
        }
        guard let thread = try database.thread(id: job.threadId) else { throw RunQueueError.threadNotFound }
        let provider = agent.provider
        let status = await detector.status(provider)
        let account = try database.resolveAccount(for: agent)
        var env = RunEnvironment.assemble(base: await detector.runEnvironment(), provider: provider,
                                          account: account, apiKey: secrets.apiKey(for: provider),
                                          agentId: agent.id, vault: database.vaultValues(secrets: secrets))
        let workspace = agent.workspaceDir
        try? FileManager.default.createDirectory(atPath: workspace, withIntermediateDirectories: true)

        // No cross-provider resume.
        let resumeId = thread.provider == provider ? thread.sessionId : nil
        if thread.provider != provider {
            try await database.writer.write { db in
                try db.execute(sql: "UPDATE thread SET provider = ?, sessionId = NULL WHERE id = ?",
                               arguments: [provider.rawValue, thread.id])
            }
        }

        var state0Error: String?
        let toolServerAvailable = provider == .claude && toolServer != nil
        let assembled = database.assemblePrompt(for: agent, toolServerAvailable: toolServerAvailable)
        let system = assembled.system
        let skills = assembled.skills
        if provider.info.nativeSkills {
            do {
                try SkillSync.sync(workspace: URL(fileURLWithPath: workspace, isDirectory: true), skills: skills)
            } catch {
                state0Error = "Couldn't write skills to the workspace: \(error.localizedDescription)"
            }
        }
        let settings = (try? database.providerSettings()) ?? ProviderSettings()
        let mcpConfig = toolServerAvailable ? toolServer?.mcpConfig(agentId: agent.id, channelId: thread.channelId) : nil
        // Claude Code's own auto memory would compete with Crewbase's memory tools; keep it off unless the
        // person runs with their own Claude Code setup.
        if toolServerAvailable, !settings.useMyClaudeSetup { env["CLAUDE_CODE_DISABLE_AUTO_MEMORY"] = "1" }

        var history: [(role: MessageRole, content: String)] = []
        if provider.info.mode == .plainText {
            let all = (try? database.messages(threadId: thread.id)) ?? []
            history = all.dropLast().suffix(20).map { ($0.role, $0.content) }
        }

        func arguments(resume: String?) -> [String] {
            CommandBuilder.arguments(for: RunCommandInput(
                agent: agent, prompt: job.prompt, systemPrompt: system, resumeId: resume, workspace: workspace,
                history: history, useMyClaudeSetup: settings.useMyClaudeSetup, mcpConfig: mcpConfig))
        }

        let spaceName = try agent.spaceId.flatMap { try database.space(id: $0)?.name }
        let run = RunRecord(agentId: agent.id, spaceId: agent.spaceId, threadId: thread.id, accountId: account?.id,
                            source: job.source, provider: provider, model: agent.model, skills: skills.map(\.name),
                            agentName: agent.name, spaceName: spaceName)
        let messageId = newID()
        let streamingMeta = MessageMeta(streaming: true, steps: [], runId: run.id, model: agent.model, provider: provider)
        try await database.writer.write { db in
            try run.insert(db)
            try ChatMessage(id: messageId, threadId: thread.id, role: .assistant, content: "", meta: streamingMeta).insert(db)
            try db.execute(sql: "UPDATE thread SET updatedAt = ? WHERE id = ?", arguments: [nowMillis(), thread.id])
        }
        emit(.started(threadId: thread.id, agentId: agent.id, messageId: messageId, runId: run.id))

        var resumeUsed = resumeId
        var state = RunState(sessionId: resumeId)
        var exitCode: Int32 = 0
        var stderrTail = ""

        if !status.installed || status.path == nil {
            state.error = "\(provider.info.name) (\(provider.info.binary)) is not installed on this Mac."
        } else if let message = state0Error {
            state.error = message
        } else if !entry.stopped, let path = status.path {
            let flusher = Flusher(database: database, messageId: messageId, meta: streamingMeta)
            (state, exitCode, stderrTail) = await runProcess(path: path, args: arguments(resume: resumeUsed), env: env,
                                                            workspace: workspace, provider: provider,
                                                            resumeId: resumeUsed, threadId: thread.id,
                                                            messageId: messageId, entry: entry, flusher: flusher)
            // A saved Claude session can disappear (e.g. its folder moved); start the chat fresh instead.
            if resumeUsed != nil, !entry.stopped, state.text.isEmpty,
               (stderrTail + (state.error ?? "")).localizedCaseInsensitiveContains("no conversation found") {
                resumeUsed = nil
                (state, exitCode, stderrTail) = await runProcess(path: path, args: arguments(resume: nil), env: env,
                                                                workspace: workspace, provider: provider,
                                                                resumeId: nil, threadId: thread.id,
                                                                messageId: messageId, entry: entry, flusher: flusher)
            }
            await flusher.cancel()
        }

        let finalStatus: RunStatus
        if entry.stopped {
            finalStatus = .stopped
        } else {
            if exitCode != 0, state.error == nil {
                let lines = PlainTextParser.stripANSI(stderrTail).trimmingCharacters(in: .whitespacesAndNewlines)
                    .split(separator: "\n").suffix(4).joined(separator: "\n")
                state.error = lines.isEmpty ? "Exited with code \(exitCode)" : lines
            }
            finalStatus = state.error == nil ? .done : .error
        }

        let trimmed = state.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalText = trimmed.isEmpty && finalStatus == .stopped ? "_Stopped._" : trimmed
        let finished = nowMillis()
        let detail = Self.errorDetail(error: state.error, stderr: stderrTail)
        let finalMeta = MessageMeta(steps: state.steps, runId: run.id, model: agent.model, provider: provider,
                                    status: finalStatus,
                                    error: state.error.map { RunErrorSummary.summarize(provider: provider, error: $0) },
                                    errorDetail: finalStatus == .error ? detail : nil,
                                    durationMs: finished - run.startedAt)
        let finalState = state
        let finalResume = resumeUsed
        try await database.writer.write { db in
            if let sid = finalState.sessionId, sid != finalResume, provider.info.resumable {
                try db.execute(sql: "UPDATE thread SET sessionId = ? WHERE id = ?", arguments: [sid, thread.id])
            } else if finalResume == nil, resumeId != nil {
                try db.execute(sql: "UPDATE thread SET sessionId = NULL WHERE id = ?", arguments: [thread.id])
            }
            if var message = try ChatMessage.fetchOne(db, key: messageId) {
                message.content = finalText
                message.meta = finalMeta
                try message.update(db)
            }
            var record = run
            record.status = finalStatus
            record.error = finalState.error
            record.finishedAt = finished
            record.costUsd = finalState.costUsd
            record.inputTokens = finalState.usage.input
            record.outputTokens = finalState.usage.output
            record.cacheRead = finalState.usage.cacheRead
            record.cacheWrite = finalState.usage.cacheWrite
            try record.update(db)
            try db.execute(sql: "UPDATE thread SET updatedAt = ? WHERE id = ?", arguments: [finished, thread.id])
            if let rate = finalState.rateLimit, let accountId = account?.id {
                try AppDatabase.recordRateLimit(db, accountId: accountId, snapshot: rate)
            }
            // The tool server writes memories from its own process; tell observers to look again.
            if toolServerAvailable { try db.notifyChanges(in: Table("memory")) }
        }
        emit(.finished(threadId: thread.id, agentId: agent.id, messageId: messageId, status: finalStatus,
                       error: state.error))
        return RunResult(text: finalText, status: finalStatus, runId: run.id, error: state.error)
    }
}

extension RunQueue {
    /// Runs one CLI process to the end, streaming its output as run events.
    private func runProcess(path: String, args: [String], env: [String: String], workspace: String,
                            provider: ProviderID, resumeId: String?, threadId: String, messageId: String,
                            entry: Active, flusher: Flusher) async -> (RunState, Int32, String) {
        var state = RunState(sessionId: resumeId)
        do {
            let (process, stdout, stderr) = try ProcessRunner.launch(path, args, env: env,
                                                                     cwd: URL(fileURLWithPath: workspace))
            entry.process = process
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
            for await line in ProcessRunner.lines(stdout) {
                let outputs = parser.consume(line, into: &state)
                guard !outputs.isEmpty else { continue }
                for output in outputs {
                    switch output {
                    case .delta(let text):
                        emit(.delta(threadId: threadId, messageId: messageId, text: text))
                    case .step(let step):
                        emit(.step(threadId: threadId, messageId: messageId, step: step))
                    }
                }
                await flusher.update(text: state.text, steps: state.steps)
            }
            let code = await process.waitForExit()
            return (state, code, await stderrTask.value)
        } catch {
            state.error = error.localizedDescription
            return (state, -1, "")
        }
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
    private let meta: MessageMeta
    private var pending: (String, [Step])?
    private var timer: Task<Void, Never>?
    private var lastWrite: ContinuousClock.Instant?

    init(database: AppDatabase, messageId: String, meta: MessageMeta) {
        self.database = database
        self.messageId = messageId
        self.meta = meta
    }

    func update(text: String, steps: [Step]) {
        pending = (text, steps)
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
        guard let (text, steps) = pending, !Task.isCancelled else { return }
        pending = nil
        lastWrite = ContinuousClock.now
        var meta = self.meta
        meta.steps = steps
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
