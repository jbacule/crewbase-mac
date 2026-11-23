import GRDB
import XCTest
@testable import CrewbaseCore

/// Next prompt suggestions (PRD 7.24).
final class NextPromptTests: XCTestCase {
    var tempDir: URL!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("crewbase-next-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tempDir)
    }

    private func fakeCLI(_ name: String, body: String) throws -> String {
        let url = tempDir.appendingPathComponent(name)
        try "#!/bin/sh\n[ \"$1\" = \"--version\" ] && echo \"fake 1.0\" && exit 0\n\(body)\n".write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        return url.path
    }

    private func makeDatabase() throws -> AppDatabase {
        try AppDatabase.inMemory(paths: AppPaths(supportDir: tempDir, workspaceRoot: tempDir.appendingPathComponent("Agents")))
    }

    // MARK: Parser

    func testClaudePromptSuggestionIsParsedAfterResult() throws {
        let text = try fixture("claude-2.1.330-prompt-suggestion")
        let parser = ClaudeStreamParser()
        var state = RunState()
        var seenResultBeforeSuggestion = false
        for line in text.split(separator: "\n") {
            _ = parser.consume(String(line), into: &state)
            if state.resultSeen, state.promptSuggestion == nil { seenResultBeforeSuggestion = true }
        }
        XCTAssertTrue(seenResultBeforeSuggestion, "the CLI writes the suggestion after its result")
        XCTAssertEqual(state.promptSuggestion, "now make it divide")
        XCTAssertNil(state.error)
        XCTAssertFalse(state.text.isEmpty)
    }

    func testEmptySuggestionIsIgnored() {
        var state = RunState()
        _ = ClaudeStreamParser().consume(#"{"type":"prompt_suggestion","suggestion":"  "}"#, into: &state)
        XCTAssertNil(state.promptSuggestion)
    }

    // MARK: Cleanup

    func testCleanKeepsOneShortLine() {
        XCTAssertEqual(NextPrompt.clean("Run the tests again"), "Run the tests again")
        XCTAssertEqual(NextPrompt.clean("\"Open a PR and merge it\"\n\nThis is likely next."), "Open a PR and merge it")
        XCTAssertEqual(NextPrompt.clean("Next prompt: “Add a dark mode toggle”"), "Add a dark mode toggle")
        XCTAssertEqual(NextPrompt.clean("- commit the changes"), "commit the changes")
        XCTAssertEqual(NextPrompt.clean("Ajoute des tests unitaires"), "Ajoute des tests unitaires")
        XCTAssertEqual(NextPrompt.clean("Thanks, now add a docstring and type hints."), "Now add a docstring and type hints.")
        XCTAssertEqual(NextPrompt.clean("Thanks, that works. Can you explain each part?"), "Can you explain each part?")
        XCTAssertEqual(NextPrompt.clean("Great job. Now open a PR!"), "Now open a PR!")
    }

    func testCleanDropsEmptyNoneAndLongAnswers() {
        XCTAssertNil(NextPrompt.clean(nil))
        XCTAssertNil(NextPrompt.clean("   "))
        XCTAssertNil(NextPrompt.clean("NONE"))
        XCTAssertNil(NextPrompt.clean("None."))
        XCTAssertNil(NextPrompt.clean("The agent asked a question only you can answer, so NONE."))
        XCTAssertNil(NextPrompt.clean(Array(repeating: "word", count: 20).joined(separator: " ")))
    }

    // MARK: Prompt and arguments

    func testPromptHasRequestReplyAndRepo() {
        let request = NextPromptRequest(lastRequest: "Fix the login bug", reply: "Fixed it and added a test.",
                                        repo: NextPromptRepo(branch: "fix/login", uncommittedChanges: true, prURL: nil))
        let prompt = NextPrompt.prompt(for: request)
        XCTAssertTrue(prompt.contains("<last_request>\nFix the login bug\n</last_request>"))
        XCTAssertTrue(prompt.contains("<reply>\nFixed it and added a test.\n</reply>"))
        XCTAssertTrue(prompt.contains("Branch: fix/login"))
        XCTAssertTrue(prompt.contains("Uncommitted changes: yes"))
        XCTAssertTrue(prompt.contains("Open pull request: none"))

        let plain = NextPrompt.prompt(for: NextPromptRequest(lastRequest: "Hi", reply: "Hello"))
        XCTAssertFalse(plain.contains("<repo>"))
    }

    func testLongReplyKeepsItsEnd() {
        let reply = String(repeating: "a", count: 10_000) + "THE END"
        let prompt = NextPrompt.prompt(for: NextPromptRequest(lastRequest: "x", reply: reply))
        XCTAssertTrue(prompt.contains("THE END"))
        XCTAssertLessThan(prompt.count, 5_000)
    }

    func testArgumentsUseFastModelsWithoutTools() {
        XCTAssertEqual(NextPrompt.fallbackModel(for: .claude), "claude-haiku-5-5")
        XCTAssertEqual(NextPrompt.fallbackModel(for: .codex), "gpt-6-luna")
        XCTAssertNil(NextPrompt.fallbackModel(for: .gemini))
        XCTAssertNil(NextPrompt.fallbackModel(for: .opencode))
        XCTAssertEqual(NextPrompt.timeout(for: .claude), 8)

        let claude = NextPrompt.claudeArguments(prompt: "P", model: "claude-haiku-5-5")
        XCTAssertEqual(claude.first, "--safe-mode")
        XCTAssertTrue(claude.contains("--no-session-persistence"))
        XCTAssertEqual(claude[claude.firstIndex(of: "--tools")! + 1], "")
        XCTAssertEqual(claude[claude.firstIndex(of: "--system-prompt")! + 1], NextPrompt.instructions)

        let codex = NextPrompt.codexArguments(prompt: "P", model: "gpt-6-luna", instructionsFile: "/tmp/a \"b\".md")
        XCTAssertEqual(Array(codex.prefix(3)), ["exec", "--json", "--ephemeral"])
        XCTAssertTrue(codex.contains("--ignore-user-config"))
        XCTAssertTrue(codex.contains(#"model_instructions_file="/tmp/a \"b\".md""#))
        XCTAssertEqual(codex.last, "P")
    }

    func testClaudeRunAsksForPromptSuggestionsOnlyWhenSet() {
        let agent = Agent(name: "A", provider: .claude, model: "claude-sonnet-5-5", effort: nil, workspaceDir: "/tmp")
        var input = RunCommandInput(agent: agent, prompt: "hi", systemPrompt: "", resumeId: nil, workspace: "/tmp")
        XCTAssertFalse(CommandBuilder.arguments(for: input).contains("--prompt-suggestions"))
        input.promptSuggestions = true
        XCTAssertTrue(CommandBuilder.arguments(for: input).contains("--prompt-suggestions"))
    }

    // MARK: Settings

    func testSettingsResolvePerAgent() throws {
        var settings = NextPromptSettings()
        XCTAssertTrue(settings.isOn(agentId: "a"))
        settings.setMode(.off, agentId: "a")
        XCTAssertFalse(settings.isOn(agentId: "a"))
        settings.enabled = false
        settings.setMode(.on, agentId: "b")
        XCTAssertTrue(settings.isOn(agentId: "b"))
        XCTAssertFalse(settings.isOn(agentId: "c"))
        settings.setMode(.default, agentId: "b")
        XCTAssertNil(settings.agents["b"])

        let db = try makeDatabase()
        XCTAssertTrue(db.nextPromptSettings().enabled, "on by default")
        try db.saveNextPromptSettings(settings)
        XCTAssertEqual(db.nextPromptSettings(), settings)
        let decoded = try JSONDecoder().decode(NextPromptSettings.self, from: Data("{}".utf8))
        XCTAssertTrue(decoded.enabled)
    }

    func testUsageLabelAndLastRunIgnoreSuggestions() throws {
        XCTAssertEqual(UsageLabel.source("suggestion"), "Suggestions")
        let db = try makeDatabase()
        let agent = try db.createAgent(name: "A")
        let thread = try db.createThread(agentId: agent.id)
        var chat = RunRecord(agentId: agent.id, threadId: thread.id, source: .chat, provider: .claude, model: "m",
                             status: .done, agentName: "A")
        chat.startedAt = 1
        chat.finishedAt = 2
        var suggestion = RunRecord(agentId: agent.id, threadId: thread.id, source: .suggestion, provider: .claude,
                                   model: "claude-haiku-5-5", status: .done, agentName: "A")
        suggestion.startedAt = 3
        suggestion.finishedAt = 4
        try db.writer.write { [chat, suggestion] db in
            try chat.insert(db)
            try suggestion.insert(db)
        }
        XCTAssertEqual(try db.lastRun(threadId: thread.id)?.id, chat.id)
    }

    // MARK: Run queue

    /// The run ends at Claude's `result`; the CLI's suggestion that follows a second later is saved and
    /// emitted without holding the reply up.
    func testRunQueueUsesClaudeSuggestionWithoutWaitingForIt() async throws {
        let cli = try fakeCLI("claude", body: """
            case "$*" in *--prompt-suggestions*) ;; *) echo '{"type":"result","result":"no flag","usage":{}}'; exit 0 ;; esac
            [ "$CLAUDE_CODE_ENABLE_PROMPT_SUGGESTION" = "1" ] || { echo '{"type":"result","result":"no env","usage":{}}'; exit 0; }
            echo '{"type":"system","subtype":"init","session_id":"s1"}'
            echo '{"type":"result","result":"Done: tests added.","usage":{"input_tokens":3,"output_tokens":4}}'
            sleep 2
            echo '{"type":"prompt_suggestion","suggestion":"run the tests"}'
            """)
        let db = try makeDatabase()
        let agent = try db.createAgent(name: "Assistant")
        let thread = try db.createThread(agentId: agent.id)
        let queue = RunQueue(database: db, detector: ProviderDetector(overrides: [.claude: cli]),
                             secrets: MemorySecretStore(), suggestsNextPrompts: true)
        let events = await queue.events()
        let collector = Task { () -> (String, String)? in
            for await e in events {
                if case let .suggestion(t, m, text) = e, t == thread.id { return (m, text) }
            }
            return nil
        }

        let started = Date()
        let result = try await queue.send(agentId: agent.id, threadId: thread.id, text: "add tests")
        XCTAssertEqual(result.text, "Done: tests added.")
        XCTAssertLessThan(Date().timeIntervalSince(started), 1.5, "the reply doesn't wait for the suggestion")
        let busy = await queue.isBusy(threadId: thread.id)
        XCTAssertFalse(busy)

        let got = await collector.value
        XCTAssertEqual(got?.1, "run the tests")
        let reply = try XCTUnwrap(db.messages(threadId: thread.id).last)
        XCTAssertEqual(got?.0, reply.id)
        XCTAssertEqual(reply.meta.suggestion, "run the tests")
        // The CLI's own suggestion costs no extra call.
        let sources = try await db.writer.read { try String.fetchAll($0, sql: "SELECT source FROM run") }
        XCTAssertEqual(sources, ["chat"])
    }

    /// Without the CLI's suggestion (a chat's first turn), one Haiku call runs and shows on Usage.
    func testRunQueueFallsBackToFastModelCall() async throws {
        let cli = try fakeCLI("claude", body: """
            if [ "$1" = "--safe-mode" ]; then
              echo '{"type":"result","result":"\\"Open a PR\\"","is_error":false,"total_cost_usd":0.0001,"usage":{"input_tokens":50,"output_tokens":4}}'
              exit 0
            fi
            echo '{"type":"result","result":"Committed on the branch.","usage":{}}'
            """)
        let db = try makeDatabase()
        let agent = try db.createAgent(name: "Assistant")
        let thread = try db.createThread(agentId: agent.id)
        let queue = RunQueue(database: db, detector: ProviderDetector(overrides: [.claude: cli]),
                             secrets: MemorySecretStore(), suggestsNextPrompts: true)
        let events = await queue.events()
        let collector = Task { () -> String? in
            for await e in events { if case let .suggestion(_, _, text) = e { return text } }
            return nil
        }
        _ = try await queue.send(agentId: agent.id, threadId: thread.id, text: "commit it")
        let text = await collector.value
        XCTAssertEqual(text, "Open a PR")
        let rows = try await db.writer.read { try RunRecord.order(Column("startedAt")).fetchAll($0) }
        XCTAssertEqual(rows.map(\.source), [.chat, .suggestion])
        XCTAssertEqual(rows.last?.model, "claude-haiku-5-5")
        XCTAssertEqual(rows.last?.inputTokens, 50)
        XCTAssertEqual(rows.last?.status, .done)
    }

    func testSuggestionsOffMakesNoCall() async throws {
        let cli = try fakeCLI("claude", body: """
            case "$*" in *--prompt-suggestions*) echo '{"type":"result","result":"flag!","usage":{}}'; exit 0 ;; esac
            [ "$1" = "--safe-mode" ] && { echo '{"type":"result","result":"called","usage":{"input_tokens":1}}'; exit 0; }
            echo '{"type":"result","result":"ok","usage":{}}'
            """)
        let db = try makeDatabase()
        let agent = try db.createAgent(name: "Assistant")
        var settings = NextPromptSettings()
        settings.setMode(.off, agentId: agent.id)
        try db.saveNextPromptSettings(settings)
        let thread = try db.createThread(agentId: agent.id)
        let queue = RunQueue(database: db, detector: ProviderDetector(overrides: [.claude: cli]),
                             secrets: MemorySecretStore(), suggestsNextPrompts: true)
        let result = try await queue.send(agentId: agent.id, threadId: thread.id, text: "hi")
        XCTAssertEqual(result.text, "ok")
        try await Task.sleep(for: .milliseconds(600))
        let count = try await db.writer.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM run") }
        XCTAssertEqual(count, 1)
        XCTAssertNil(try db.messages(threadId: thread.id).last?.meta.suggestion)
    }

    func testCodexSuggestionCallIsRecorded() async throws {
        let cli = try fakeCLI("codex", body: #"""
            case "$*" in *--ephemeral*) ;; *) exit 1 ;; esac
            printf '{"type":"thread.started","thread_id":"x"}\n{"type":"item.completed","item":{"type":"agent_message","text":"Add unit tests for it"}}\n{"type":"turn.completed","usage":{"input_tokens":120,"cached_input_tokens":100,"output_tokens":6}}\n'
            """#)
        let db = try makeDatabase()
        var agent = try db.createAgent(name: "Coder")
        agent.provider = .codex
        let thread = try db.createThread(agentId: agent.id)
        let service = NextPromptService(database: db, detector: ProviderDetector(overrides: [.codex: cli]),
                                        secrets: MemorySecretStore())
        let text = await service.suggest(agent: agent, threadId: thread.id,
                                         request: NextPromptRequest(lastRequest: "write add()", reply: "def add(a, b): ..."))
        XCTAssertEqual(text, "Add unit tests for it")
        let run = try await db.writer.read { try RunRecord.fetchOne($0) }
        XCTAssertEqual(run?.source, .suggestion)
        XCTAssertEqual(run?.provider, .codex)
        XCTAssertEqual(run?.model, "gpt-6-luna")
        XCTAssertEqual(run?.agentId, agent.id)
        let instructions = tempDir.appendingPathComponent("tmp/next-prompt/instructions.md")
        XCTAssertEqual(try String(contentsOf: instructions, encoding: .utf8), NextPrompt.instructions)
    }

    func testFailedOrSlowCallReturnsNil() async throws {
        let cli = try fakeCLI("claude", body: "exec sleep 30")
        let db = try makeDatabase()
        let agent = try db.createAgent(name: "A")
        let service = NextPromptService(database: db, detector: ProviderDetector(overrides: [.claude: cli]),
                                        secrets: MemorySecretStore())
        let started = Date()
        let text = await service.suggest(agent: agent, threadId: "t", request: NextPromptRequest(lastRequest: "a", reply: "b"))
        XCTAssertNil(text)
        XCTAssertLessThan(Date().timeIntervalSince(started), 10)
        let count = try await db.writer.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM run") }
        XCTAssertEqual(count, 0, "a call that never reached the model leaves no Usage row")
    }
}
