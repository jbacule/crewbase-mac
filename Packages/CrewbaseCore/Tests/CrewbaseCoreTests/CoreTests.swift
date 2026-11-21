import XCTest
@testable import CrewbaseCore

final class CommandBuilderTests: XCTestCase {
    private func agent(_ provider: ProviderID, model: String? = nil, permission: Permission = .standard) -> Agent {
        Agent(name: "Assistant", provider: provider, model: model, effort: "medium", permission: permission,
              workspaceDir: "/tmp/ws")
    }

    func testClaudeArguments() {
        let args = CommandBuilder.arguments(for: RunCommandInput(
            agent: agent(.claude, model: "claude-haiku-5-5"), prompt: "hi", systemPrompt: "SYS",
            resumeId: "sess-1", workspace: "/tmp/ws"))
        XCTAssertEqual(Array(args.prefix(6)), ["-p", "hi", "--output-format", "stream-json", "--verbose", "--include-partial-messages"])
        XCTAssertTrue(args.contains("--strict-mcp-config"))
        XCTAssertEqual(args.suffix(2), ["--resume", "sess-1"])
        XCTAssertEqual(args[args.firstIndex(of: "--model")! + 1], "claude-haiku-5-5")
        XCTAssertEqual(args[args.firstIndex(of: "--effort")! + 1], "medium")
        XCTAssertEqual(args[args.firstIndex(of: "--permission-mode")! + 1], "acceptEdits")

        let full = CommandBuilder.arguments(for: RunCommandInput(
            agent: agent(.claude, permission: .full), prompt: "hi", systemPrompt: "S", resumeId: nil,
            workspace: "/tmp/ws", useMyClaudeSetup: true))
        XCTAssertFalse(full.contains("--strict-mcp-config"))
        XCTAssertFalse(full.contains("--resume"))
        XCTAssertEqual(full[full.firstIndex(of: "--permission-mode")! + 1], "bypassPermissions")
    }

    func testCodexNewAndResume() {
        let a = agent(.codex, model: "gpt-6-luna")
        let first = CommandBuilder.arguments(for: RunCommandInput(agent: a, prompt: "hi", systemPrompt: "SYS",
                                                                  resumeId: nil, workspace: "/tmp/ws"))
        XCTAssertEqual(first, ["exec", "--json", "--skip-git-repo-check", "-m", "gpt-6-luna",
                               "-c", "model_reasoning_effort=\"medium\"", "-s", "workspace-write", "-C", "/tmp/ws",
                               "<instructions>\nSYS\n</instructions>\n\nhi"])
        let resume = CommandBuilder.arguments(for: RunCommandInput(agent: a, prompt: "again", systemPrompt: "SYS",
                                                                   resumeId: "T1", workspace: "/tmp/ws"))
        XCTAssertEqual(resume, ["exec", "resume", "--json", "--skip-git-repo-check", "-m", "gpt-6-luna",
                                "-c", "model_reasoning_effort=\"medium\"", "T1", "again"])
    }

    func testPlainTextIncludesHistory() {
        var a = agent(.gemini)
        a.effort = nil
        let args = CommandBuilder.arguments(for: RunCommandInput(
            agent: a, prompt: "next", systemPrompt: "SYS", resumeId: nil, workspace: "/tmp/ws",
            history: [(.user, "hello"), (.assistant, "hi")]))
        XCTAssertEqual(args.first, "-p")
        XCTAssertTrue(args.contains("--skip-trust"))
        XCTAssertTrue(args[1].contains("User: hello\n\nYou: hi"))
        XCTAssertTrue(args[1].hasSuffix("## New message\nnext"))
    }

    func testSystemPrompt() {
        var a = agent(.claude)
        a.title = "Helper"
        a.instructions = "Be brief."
        let text = SystemPromptBuilder.build(agent: a, workspace: "/tmp/ws", memories: ["Likes tea"],
                                             timeZone: TimeZone(identifier: "America/New_York")!)
        XCTAssertTrue(text.hasPrefix("You are Assistant, Helper, an agent in Crewbase"))
        XCTAssertTrue(text.contains("Your workspace folder is /tmp/ws."))
        XCTAssertTrue(text.contains("## Instructions from the user\nBe brief."))
        XCTAssertTrue(text.contains("- Likes tea"))
        XCTAssertTrue(text.contains("(America/New_York)"))
    }
}

final class DatabaseTests: XCTestCase {
    var tempDir: URL!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("crewbase-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tempDir)
    }

    var paths: AppPaths {
        AppPaths(supportDir: tempDir.appendingPathComponent("Support"), workspaceRoot: tempDir.appendingPathComponent("Agents"))
    }

    func testOpenStandardSeedsAssistantWithPrivateFile() throws {
        let db = try AppDatabase.openStandard(paths: paths)
        let agents = try db.agents()
        XCTAssertEqual(agents.count, 1)
        let a = try XCTUnwrap(agents.first)
        XCTAssertEqual(a.name, "Assistant")
        XCTAssertEqual(a.provider, .claude)
        XCTAssertEqual(a.model, "claude-sonnet-5-5")
        XCTAssertEqual(a.effort, "medium")
        XCTAssertEqual(a.workspaceDir, paths.personalDir.appendingPathComponent("assistant").path)
        XCTAssertTrue(FileManager.default.fileExists(atPath: a.workspaceDir))
        let attrs = try FileManager.default.attributesOfItem(atPath: paths.databaseURL.path)
        XCTAssertEqual((attrs[.posixPermissions] as? NSNumber)?.intValue, 0o600)

        // Second launch does not seed again.
        let again = try AppDatabase.openStandard(paths: paths)
        XCTAssertEqual(try again.agents().count, 1)
    }

    func testWorkspaceSlugsAreUnique() throws {
        let db = try AppDatabase.inMemory(paths: paths)
        let a = try db.createAgent(name: "Research Bot")
        let b = try db.createAgent(name: "Research Bot")
        XCTAssertTrue(a.workspaceDir.hasSuffix("/research-bot"))
        XCTAssertTrue(b.workspaceDir.hasSuffix("/research-bot-2"))
        XCTAssertEqual(AppDatabase.slug("Ünïcode & Friends!"), "unicode-friends")
    }

    func testProviderChangeClearsSessions() throws {
        let db = try AppDatabase.inMemory(paths: paths)
        let agent = try db.createAgent(name: "A")
        var thread = try db.createThread(agentId: agent.id)
        thread.sessionId = "claude-session"
        try db.writer.write { try thread.update($0) }

        try db.updateAgentModel(agentId: agent.id, provider: .claude, model: "claude-haiku-5-5", effort: "max")
        XCTAssertEqual(try db.thread(id: thread.id)?.sessionId, "claude-session")
        XCTAssertEqual(try db.agent(id: agent.id)?.effort, "max")

        try db.updateAgentModel(agentId: agent.id, provider: .codex, model: "gpt-6-luna", effort: "max")
        let updated = try XCTUnwrap(db.agent(id: agent.id))
        XCTAssertEqual(updated.provider, .codex)
        XCTAssertEqual(updated.model, "gpt-6-luna")
        XCTAssertEqual(updated.effort, "medium", "unsupported effort falls back")
        XCTAssertNil(try db.thread(id: thread.id)?.sessionId)
    }

    func testThreadTitleAndSearch() throws {
        let db = try AppDatabase.inMemory(paths: paths)
        let agent = try db.createAgent(name: "A")
        let thread = try db.createThread(agentId: agent.id)
        try db.addUserMessage(threadId: thread.id, text: "Plan a trip to Kyoto in spring")
        try db.addUserMessage(threadId: thread.id, text: "Add a day for Nara")
        XCTAssertEqual(try db.thread(id: thread.id)?.title, "Plan a trip to Kyoto in spring")

        XCTAssertEqual(try db.search("kyoto").map(\.thread.id), [thread.id])
        let hit = try XCTUnwrap(db.search("nara").first)
        XCTAssertEqual(hit.snippet, "Add a day for Nara")
        XCTAssertTrue(try db.search("100%").isEmpty)
        XCTAssertTrue(try db.search("  ").isEmpty)
    }
}

final class RunQueueTests: XCTestCase {
    var tempDir: URL!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("crewbase-runs-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tempDir)
    }

    /// Writes an executable script that stands in for a provider CLI.
    private func fakeCLI(_ name: String, body: String) throws -> String {
        let url = tempDir.appendingPathComponent(name)
        try "#!/bin/sh\n[ \"$1\" = \"--version\" ] && echo \"fake 1.0\" && exit 0\n\(body)\n".write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        return url.path
    }

    private func makeDatabase() throws -> AppDatabase {
        try AppDatabase.inMemory(paths: AppPaths(supportDir: tempDir, workspaceRoot: tempDir.appendingPathComponent("Agents")))
    }

    func testClaudeRunStoresReplyRunAndSession() async throws {
        guard let fx = Bundle.module.url(forResource: "claude-2.1.330-tool", withExtension: "jsonl", subdirectory: "Fixtures") else {
            throw XCTSkip("fixture missing")
        }
        let cli = try fakeCLI("claude", body: "cat '\(fx.path)'")
        let db = try makeDatabase()
        let agent = try db.createAgent(name: "Assistant")
        let thread = try db.createThread(agentId: agent.id)
        let queue = RunQueue(database: db, detector: ProviderDetector(overrides: [.claude: cli]), secrets: MemorySecretStore())
        let events = await queue.events()
        let collector = Task { () -> [RunEvent] in
            var all: [RunEvent] = []
            for await e in events {
                all.append(e)
                if case .finished = e { break }
            }
            return all
        }

        let result = try await queue.send(agentId: agent.id, threadId: thread.id, text: "read note")
        XCTAssertEqual(result.status, .done)
        XCTAssertEqual(result.text, "hello")

        let messages = try db.messages(threadId: thread.id)
        XCTAssertEqual(messages.map(\.role), [.user, .assistant])
        let reply = messages[1]
        XCTAssertEqual(reply.content, "hello")
        XCTAssertNotEqual(reply.meta.streaming, true)
        XCTAssertEqual(reply.meta.steps?.count, 2)
        XCTAssertEqual(reply.meta.status, .done)

        let fetched = try await db.writer.read { try RunRecord.fetchOne($0) }
        let run = try XCTUnwrap(fetched)
        XCTAssertEqual(run.status, .done)
        XCTAssertEqual(run.costUsd, 0.00330738, accuracy: 1e-9)
        XCTAssertGreaterThan(run.inputTokens, 0)
        XCTAssertGreaterThan(run.outputTokens, 0)
        XCTAssertNotNil(run.finishedAt)

        XCTAssertEqual(try db.thread(id: thread.id)?.sessionId, "cac70b6f-6796-4f26-8503-d438f1ab14d8")
        let system = try XCTUnwrap(db.accounts(provider: .claude).first)
        XCTAssertEqual(run.accountId, system.id)
        XCTAssertEqual(system.rateLimit?.fiveHourWindow?.resetsAt, 1_795_285_200)

        let seen = await collector.value
        XCTAssertTrue(seen.contains { if case .started = $0 { true } else { false } })
        XCTAssertTrue(seen.contains { if case .step = $0 { true } else { false } })
        let streamed = seen.compactMap { event -> String? in
            if case let .delta(t, m, text) = event, t == thread.id, m == reply.id { return text }
            return nil
        }.joined()
        XCTAssertEqual(streamed, "hello")
    }

    func testRunUsesAgentAccountFolderAndAPIKey() async throws {
        // The fake CLI replies with the environment it was given.
        let cli = try fakeCLI("claude", body: #"""
            printf '{"type":"result","result":"dir=%s key=%s agent=%s","usage":{}}\n' "$CLAUDE_CONFIG_DIR" "$ANTHROPIC_API_KEY" "$CREWBASE_AGENT_ID"
            """#)
        let db = try makeDatabase()
        let agent = try db.createAgent(name: "Second")
        let accountId = newID()
        let dir = try db.makeAccountFolder(id: accountId)
        _ = try db.insertAccount(id: accountId, provider: .claude, configDir: dir.path, email: nil)
        try db.setAgentAccount(agentId: agent.id, accountId: accountId)
        let thread = try db.createThread(agentId: agent.id)
        let secrets = MemorySecretStore()
        try secrets.setAPIKey("sk-test", for: .claude)
        let queue = RunQueue(database: db, detector: ProviderDetector(overrides: [.claude: cli]), secrets: secrets)
        let result = try await queue.send(agentId: agent.id, threadId: thread.id, text: "env?")
        XCTAssertEqual(result.text, "dir=\(dir.path) key=sk-test agent=\(agent.id)")
        let run = try await db.writer.read { try RunRecord.fetchOne($0) }
        XCTAssertEqual(run?.accountId, accountId)

        // Back on the default account: no folder override.
        try db.setAgentAccount(agentId: agent.id, accountId: nil)
        try secrets.setAPIKey(nil, for: .claude)
        let second = try await queue.send(agentId: agent.id, threadId: thread.id, text: "again")
        XCTAssertFalse(second.text.contains(dir.path))
        XCTAssertTrue(second.text.contains("key= "))
    }

    func testStopTerminatesProcess() async throws {
        let cli = try fakeCLI("claude", body: """
            echo '{"type":"system","subtype":"init","session_id":"s1"}'
            echo '{"type":"stream_event","parent_tool_use_id":null,"event":{"type":"content_block_delta","delta":{"type":"text_delta","text":"partial"}}}'
            exec sleep 30
            """)
        let db = try makeDatabase()
        let agent = try db.createAgent(name: "Assistant")
        let thread = try db.createThread(agentId: agent.id)
        let queue = RunQueue(database: db, detector: ProviderDetector(overrides: [.claude: cli]), secrets: MemorySecretStore())
        let events = await queue.events()

        let run = Task { try await queue.send(agentId: agent.id, threadId: thread.id, text: "go") }
        for await e in events {
            if case .delta = e { break }
        }
        let isBusy = await queue.isBusy(threadId: thread.id)
        XCTAssertTrue(isBusy)
        let stopped = await queue.stop(threadId: thread.id)
        XCTAssertTrue(stopped)
        let result = try await run.value
        XCTAssertEqual(result.status, .stopped)
        XCTAssertEqual(result.text, "partial")
        let isBusyAfter = await queue.isBusy(threadId: thread.id)
        XCTAssertFalse(isBusyAfter)
        let fetched = try await db.writer.read { try RunRecord.fetchOne($0) }
        let record = try XCTUnwrap(fetched)
        XCTAssertEqual(record.status, .stopped)
    }

    func testFailingCLIReportsStderr() async throws {
        let cli = try fakeCLI("codex", body: "echo 'line one' >&2\necho 'fatal: broken' >&2\nexit 3")
        let db = try makeDatabase()
        let agent = try db.createAgent(name: "Coder", provider: .codex, model: "gpt-6-luna")
        let thread = try db.createThread(agentId: agent.id)
        let queue = RunQueue(database: db, detector: ProviderDetector(overrides: [.codex: cli]), secrets: MemorySecretStore())
        let result = try await queue.send(agentId: agent.id, threadId: thread.id, text: "hi")
        XCTAssertEqual(result.status, .error)
        XCTAssertEqual(result.error, "line one\nfatal: broken")
    }

    func testCrossProviderSessionIsNotResumed() async throws {
        // The fake codex prints its arguments as an agent message so the test can inspect them.
        let cli = try fakeCLI("codex", body: #"printf '{"type":"thread.started","thread_id":"codex-thread"}\n{"type":"item.completed","item":{"type":"agent_message","text":"%s"}}\n' "$2""#)
        let db = try makeDatabase()
        let agent = try db.createAgent(name: "Assistant")
        var thread = try db.createThread(agentId: agent.id)
        thread.sessionId = "claude-session"
        try await db.writer.write { [thread] in try thread.update($0) }
        // Simulate a provider switch that bypassed updateAgentModel.
        try await db.writer.write { db in
            try db.execute(sql: "UPDATE agent SET provider = 'codex', model = 'gpt-6-luna' WHERE id = ?", arguments: [agent.id])
        }
        let queue = RunQueue(database: db, detector: ProviderDetector(overrides: [.codex: cli]), secrets: MemorySecretStore())
        let first = try await queue.send(agentId: agent.id, threadId: thread.id, text: "hi")
        XCTAssertEqual(first.text, "--json", "a new codex session, not `exec resume`")
        XCTAssertEqual(try db.thread(id: thread.id)?.sessionId, "codex-thread")
        XCTAssertEqual(try db.thread(id: thread.id)?.provider, .codex)

        let second = try await queue.send(agentId: agent.id, threadId: thread.id, text: "again")
        XCTAssertEqual(second.text, "resume", "the next turn resumes the codex session")
    }
}
