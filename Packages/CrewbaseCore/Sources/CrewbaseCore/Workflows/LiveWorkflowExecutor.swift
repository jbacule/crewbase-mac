import Foundation
import GRDB

/// The reply of `claude -p … --output-format json`.
public struct OneShotClaudeResult: Sendable, Equatable {
    public var text: String
    public var isError: Bool
    public var costUsd: Double
    public var usage: TokenUsage

    /// Parses the CLI's single JSON object (the last JSON line, if anything else was printed).
    public static func parse(_ stdout: String) -> OneShotClaudeResult? {
        let candidates = stdout.split(whereSeparator: \.isNewline).reversed().map(String.init) + [stdout]
        for line in candidates {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.hasPrefix("{"), let data = trimmed.data(using: .utf8),
                  let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  object["type"] as? String == "result" || object["result"] != nil else { continue }
            let usage = object["usage"] as? [String: Any] ?? [:]
            func int(_ key: String) -> Int { (usage[key] as? NSNumber)?.intValue ?? 0 }
            let cacheWrite = int("cache_creation_input_tokens")
            return OneShotClaudeResult(
                text: (object["result"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
                isError: object["is_error"] as? Bool ?? false,
                costUsd: (object["total_cost_usd"] as? NSNumber)?.doubleValue ?? 0,
                usage: TokenUsage(input: int("input_tokens") + cacheWrite, output: int("output_tokens"),
                                  cacheRead: int("cache_read_input_tokens"), cacheWrite: cacheWrite))
        }
        return nil
    }
}

/// Runs workflow steps for real: LLM steps as one tool-less Claude call, Agent steps through the run
/// queue in a new thread (source `workflow`), so the agent brings its tools, apps, skills, memories and
/// vault along.
public struct LiveWorkflowExecutor: WorkflowStepExecutor {
    public static let llmTimeout: TimeInterval = 600

    let database: AppDatabase
    let detector: ProviderDetector
    let secrets: any SecretStore
    let queue: RunQueue
    /// Called with each Agent step's new thread before its run starts.
    let didCreateThread: @Sendable (_ threadId: String, _ agentId: String) async -> Void

    public init(database: AppDatabase, detector: ProviderDetector, secrets: any SecretStore, queue: RunQueue,
                didCreateThread: @escaping @Sendable (String, String) async -> Void = { _, _ in }) {
        self.database = database
        self.detector = detector
        self.secrets = secrets
        self.queue = queue
        self.didCreateThread = didCreateThread
    }

    /// `claude -p <prompt> --output-format json --model <model> --tools "" --setting-sources ""
    /// --strict-mcp-config --no-session-persistence`, with no MCP config.
    public static func llmArguments(prompt: String, model: String) -> [String] {
        ["-p", prompt, "--output-format", "json", "--model", model, "--tools", "", "--setting-sources", "",
         "--strict-mcp-config", "--no-session-persistence"]
    }

    public func runLLM(prompt: String, model: String, context: WorkflowStepContext) async -> WorkflowStepOutcome {
        let status = await detector.status(.claude)
        guard let path = status.path else { return .failure("Claude (claude) is not installed on this Mac.") }
        let dir = database.paths.supportDir.appendingPathComponent("tmp/workflow-llm", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        // The workflow's space default account applies, as it would for a new agent there.
        var probe = Agent(name: "Workflow LLM Step", provider: .claude, model: model, effort: nil, workspaceDir: dir.path)
        probe.spaceId = context.workflowSpaceId
        let account = try? database.resolveAccount(for: probe)
        let env = RunEnvironment.assemble(base: await detector.runEnvironment(), provider: .claude, account: account,
                                          apiKey: secrets.apiKey(for: .claude), agentId: nil)
        let spaceName = try? context.workflowSpaceId.flatMap { try database.space(id: $0)?.name }
        var record = RunRecord(agentId: "", spaceId: context.workflowSpaceId, threadId: context.runId,
                               accountId: account?.id, source: .workflow, provider: .claude, model: model,
                               agentName: "", spaceName: spaceName)
        try? await database.writer.write { [record] db in try record.insert(db) }

        let output: ProcessRunner.Output
        do {
            output = try await ProcessRunner.capture(path, Self.llmArguments(prompt: prompt, model: model), env: env,
                                                     cwd: dir, timeout: Self.llmTimeout)
        } catch {
            record.status = .error
            record.error = error.localizedDescription
            record.finishedAt = nowMillis()
            try? await database.writer.write { [record] db in try record.update(db) }
            return .failure(error.localizedDescription)
        }
        let parsed = OneShotClaudeResult.parse(output.stdout)
        let message: String? = {
            if let parsed {
                if parsed.isError { return parsed.text.isEmpty ? "The model call failed." : parsed.text }
                return parsed.text.isEmpty ? "The model returned no text." : nil
            }
            let tail = PlainTextParser.stripANSI(output.stderr).trimmingCharacters(in: .whitespacesAndNewlines)
                .split(separator: "\n").suffix(4).joined(separator: "\n")
            return tail.isEmpty ? "The LLM step failed (exit code \(output.status))." : tail
        }()
        record.status = message == nil ? .done : .error
        record.error = message
        record.finishedAt = nowMillis()
        record.costUsd = parsed?.costUsd ?? 0
        record.inputTokens = parsed?.usage.input ?? 0
        record.outputTokens = parsed?.usage.output ?? 0
        record.cacheRead = parsed?.usage.cacheRead ?? 0
        record.cacheWrite = parsed?.usage.cacheWrite ?? 0
        try? await database.writer.write { [record] db in try record.update(db) }
        if let message { return .failure(message) }
        return WorkflowStepOutcome(text: parsed?.text ?? "")
    }

    public func runAgent(agentId: String, prompt: String, context: WorkflowStepContext) async -> WorkflowStepOutcome {
        let thread: ChatThread
        do {
            thread = try database.createThread(agentId: agentId, title: "Workflow: \(context.workflowName)",
                                               source: .workflow)
        } catch {
            return .failure(error.localizedDescription, agentId: agentId)
        }
        await didCreateThread(thread.id, agentId)
        do {
            let result = try await queue.send(agentId: agentId, threadId: thread.id, text: prompt, source: .workflow)
            switch result.status {
            case .done:
                return WorkflowStepOutcome(text: result.text, threadId: thread.id, agentId: agentId)
            case .stopped:
                return .failure("The agent's run was stopped.", threadId: thread.id, agentId: agentId)
            default:
                return .failure(result.error ?? "The agent's run failed.", threadId: thread.id, agentId: agentId)
            }
        } catch RunQueueError.stopped {
            return .failure("The agent's run was stopped.", threadId: thread.id, agentId: agentId)
        } catch {
            return .failure(error.localizedDescription, threadId: thread.id, agentId: agentId)
        }
    }
}
