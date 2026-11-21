import Foundation

public struct ConnectionTestResult: Sendable, Equatable {
    public var ok: Bool
    public var reply: String
    public var error: String?
    public var model: String
    public var accountId: String?
    public var durationMs: Int64
}

/// Test Connection (PRD 7.1): one throwaway run with "Reply with exactly: OK". Nothing is stored:
/// no agent, thread, message or run row.
public struct ConnectionTester: Sendable {
    public static let prompt = "Reply with exactly: OK"

    let database: AppDatabase
    let detector: ProviderDetector
    let secrets: any SecretStore

    public init(database: AppDatabase, detector: ProviderDetector, secrets: any SecretStore = KeychainStore()) {
        self.database = database
        self.detector = detector
        self.secrets = secrets
    }

    /// - Parameters:
    ///   - account: the account to test; nil uses the provider's default account.
    ///   - model: nil uses the provider's cheap test model.
    public func test(provider: ProviderID, account: Account? = nil, model: String? = nil,
                     timeout: TimeInterval = 120) async -> ConnectionTestResult {
        let started = nowMillis()
        let model = model ?? provider.info.testModel
        func fail(_ message: String, accountId: String? = nil) -> ConnectionTestResult {
            ConnectionTestResult(ok: false, reply: "", error: message, model: model, accountId: accountId,
                                 durationMs: nowMillis() - started)
        }
        let status = await detector.status(provider)
        guard let path = status.path else {
            return fail("\(provider.info.name) (\(provider.info.binary)) is not installed on this Mac.")
        }
        let dir = database.paths.testRunDir
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        var agent = Agent(name: "Connection Test", provider: provider, model: model,
                          effort: provider.info.efforts.contains("low") ? "low" : nil,
                          accountId: account?.id, workspaceDir: dir.path)
        agent.id = "connection-test"
        let chosen: Account?
        if let account {
            chosen = account
        } else {
            chosen = try? database.resolveAccount(for: agent)
        }
        let settings = (try? database.providerSettings()) ?? ProviderSettings()
        let args = CommandBuilder.arguments(for: RunCommandInput(
            agent: agent, prompt: Self.prompt,
            systemPrompt: "You are checking a connection. Follow the user's instruction exactly.",
            resumeId: nil, workspace: dir.path, useMyClaudeSetup: settings.useMyClaudeSetup))
        let env = RunEnvironment.assemble(base: await detector.runEnvironment(), provider: provider,
                                          account: chosen, apiKey: secrets.apiKey(for: provider), agentId: nil)

        var state = RunState()
        var stderrTail = ""
        let exitCode: Int32
        do {
            let (process, stdout, stderr) = try ProcessRunner.launch(path, args, env: env, cwd: dir)
            let timer = Task {
                try await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                process.terminate()
            }
            let stderrTask = Task.detached { () -> String in
                var tail = ""
                for await line in ProcessRunner.lines(stderr) {
                    tail += line + "\n"
                    if tail.count > 8_000 { tail = String(tail.suffix(8_000)) }
                }
                return tail
            }
            let parser = Parsers.parser(for: provider)
            for await line in ProcessRunner.lines(stdout) {
                _ = parser.consume(line, into: &state)
            }
            exitCode = await process.waitForExit()
            timer.cancel()
            stderrTail = await stderrTask.value
        } catch {
            return fail(error.localizedDescription, accountId: chosen?.id)
        }

        if let rate = state.rateLimit, let id = chosen?.id {
            try? database.recordRateLimit(accountId: id, snapshot: rate)
        }
        let reply = state.text.trimmingCharacters(in: .whitespacesAndNewlines)
        var error = state.error
        if error == nil, exitCode != 0 {
            let lines = PlainTextParser.stripANSI(stderrTail).trimmingCharacters(in: .whitespacesAndNewlines)
                .split(separator: "\n").suffix(4).joined(separator: "\n")
            error = lines.isEmpty ? "Exited with code \(exitCode)" : lines
        }
        if error == nil, reply.isEmpty { error = "The CLI finished without a reply." }
        return ConnectionTestResult(ok: error == nil, reply: reply, error: error, model: model,
                                    accountId: chosen?.id, durationMs: nowMillis() - started)
    }
}
