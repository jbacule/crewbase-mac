import GRDB
import XCTest
@testable import CrewbaseCore

/// Phase 22 (PRD 7.25): Send Now delivers a message into a running Claude CLI through stream-json input.
final class SendNowTests: XCTestCase {
    private var tempDir: URL!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("crewbase-sendnow-\(UUID().uuidString)")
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

    /// Reads a stdin line and replays it as Claude does (`--replay-user-messages`), with its uuid.
    private static let replay = #"""
        uuid=$(printf '%s' "$l" | sed -n 's/.*"uuid":"\([^"]*\)".*/\1/p')
        printf '{"type":"user","uuid":"%s","parent_tool_use_id":null,"message":{"role":"user","content":[{"type":"text","text":"x"}]}}\n' "$uuid"
        """#

    private func delta(_ text: String) -> String {
        #"echo '{"type":"stream_event","parent_tool_use_id":null,"event":{"type":"content_block_delta","delta":{"type":"text_delta","text":"\#(text)"}}}'"#
    }

    // MARK: Arguments and parsing

    func testClaudeStreamInputArguments() {
        var input = RunCommandInput(agent: Agent(name: "A", workspaceDir: "/ws"), prompt: "hello", systemPrompt: "SYS",
                                    resumeId: "s1", workspace: "/ws")
        XCTAssertEqual(Array(CommandBuilder.arguments(for: input).prefix(2)), ["-p", "hello"])
        input.streamInput = true
        let args = CommandBuilder.arguments(for: input)
        XCTAssertEqual(Array(args.prefix(4)), ["-p", "--input-format", "stream-json", "--replay-user-messages"])
        XCTAssertFalse(args.contains("hello"), "the prompt goes to stdin")
        XCTAssertTrue(args.contains("--resume"))
        XCTAssertTrue(ProviderID.claude.info.liveInput)
        XCTAssertFalse(ProviderID.codex.info.liveInput)
        XCTAssertFalse(ProviderID.gemini.info.liveInput)

        let line = ClaudeStreamInput.line("say \"hi\"\nthen stop", uuid: "u-1")
        XCTAssertEqual(line.last, 0x0A)
        let object = try? JSONSerialization.jsonObject(with: line.dropLast()) as? [String: Any]
        XCTAssertEqual(object?["type"] as? String, "user")
        XCTAssertEqual(object?["uuid"] as? String, "u-1")
        let content = ((object?["message"] as? [String: Any])?["content"] as? [[String: Any]])?.first
        XCTAssertEqual(content?["text"] as? String, "say \"hi\"\nthen stop")
    }

    func testParserReportsReplayedInputAndAddsUpTurns() {
        let parser = ClaudeStreamParser()
        var state = RunState()
        let read = parser.consume(#"{"type":"user","uuid":"u-1","parent_tool_use_id":null,"message":{"role":"user","content":[{"type":"text","text":"also"}]}}"#, into: &state)
        XCTAssertEqual(read, [.userInput("u-1")])
        // Tool results and sub-agent messages are not the person's input.
        XCTAssertEqual(parser.consume(#"{"type":"user","uuid":"u-2","parent_tool_use_id":null,"message":{"role":"user","content":[{"tool_use_id":"t","type":"tool_result","content":"ok"}]}}"#, into: &state), [])
        XCTAssertEqual(parser.consume(#"{"type":"user","uuid":"u-3","parent_tool_use_id":"t","message":{"role":"user","content":[{"type":"text","text":"x"}]}}"#, into: &state), [])

        _ = parser.consume(#"{"type":"result","result":"a","total_cost_usd":0.1,"usage":{"input_tokens":2,"output_tokens":300,"cache_read_input_tokens":1000,"cache_creation_input_tokens":50}}"#, into: &state)
        _ = parser.consume(#"{"type":"result","result":"b","total_cost_usd":0.3,"usage":{"input_tokens":3,"output_tokens":10,"cache_read_input_tokens":1000,"cache_creation_input_tokens":20}}"#, into: &state)
        XCTAssertEqual(state.turns, 2)
        XCTAssertEqual(state.usage, TokenUsage(input: 75, output: 310, cacheRead: 2000, cacheWrite: 70))
        XCTAssertEqual(state.costUsd, 0.3, accuracy: 1e-9, "total_cost_usd is already a running total")
    }

    // MARK: Live delivery

    /// The message is read between steps: the reply so far stays, the person's message follows it and a
    /// new reply continues the same run.
    func testSendNowIsReadBetweenStepsAndSplitsTheReply() async throws {
        let cli = try fakeCLI("claude", body: """
            read -r first
            echo '{"type":"system","subtype":"init","session_id":"s1"}'
            \(delta("Working on it."))
            echo '{"type":"assistant","parent_tool_use_id":null,"message":{"content":[{"type":"tool_use","id":"t1","name":"Bash","input":{"command":"make"}}]}}'
            read -r l
            \(Self.replay)
            \(delta("Answer: 51. Back to the build."))
            echo '{"type":"result","result":"done","total_cost_usd":0.2,"usage":{"input_tokens":5,"output_tokens":7}}'
            cat > /dev/null
            """)
        let db = try makeDatabase()
        let agent = try db.createAgent(name: "Assistant")
        let thread = try db.createThread(agentId: agent.id)
        let queue = RunQueue(database: db, detector: ProviderDetector(overrides: [.claude: cli]), secrets: MemorySecretStore())
        let events = await queue.events()
        let run = Task { try await queue.send(agentId: agent.id, threadId: thread.id, text: "build it") }
        var delivered: RunEvent?
        var sent: String?
        for await event in events {
            if case .step = event, sent == nil {
                sent = await queue.deliverLive(agentId: agent.id, threadId: thread.id, text: "what is 17*3?")
                XCTAssertNotNil(sent)
            }
            if case .inputDelivered = event { delivered = event }
            if case .finished = event { break }
        }
        let result = try await run.value
        XCTAssertEqual(result.status, .done)
        XCTAssertEqual(result.text, "Answer: 51. Back to the build.")

        let messages = try db.messages(threadId: thread.id)
        XCTAssertEqual(messages.map(\.role), [.user, .assistant, .user, .assistant])
        XCTAssertEqual(messages[1].content, "Working on it.")
        XCTAssertEqual(messages[1].meta.status, .done)
        XCTAssertNotEqual(messages[1].meta.streaming, true)
        XCTAssertEqual(messages[1].meta.steps?.map(\.name), ["Bash"])
        XCTAssertEqual(messages[2].content, "what is 17*3?", "the chat shows the message without the Steer line")
        XCTAssertEqual(messages[3].content, "Answer: 51. Back to the build.")
        XCTAssertEqual(messages[3].meta.status, .done)
        XCTAssertEqual(messages[3].meta.runId, messages[1].meta.runId, "one run")
        XCTAssertEqual(delivered, .inputDelivered(threadId: thread.id, inputId: sent ?? "", previousMessageId: messages[1].id,
                                                  messageId: messages[3].id))
        let runs = try await db.writer.read { try RunRecord.fetchAll($0) }
        XCTAssertEqual(runs.count, 1)
        // Once the reply is done, stdin is closed: Send Now can't reach this run any more.
        let late = await queue.deliverLive(agentId: agent.id, threadId: thread.id, text: "too late")
        XCTAssertNil(late)
    }

    /// A message the CLI picks up only after its turn ended runs as a second turn in the same process; the
    /// first result doesn't close stdin while it waits.
    func testSendNowJustBeforeTheResultRunsAsASecondTurn() async throws {
        let marker = tempDir.appendingPathComponent("second.txt").path
        let cli = try fakeCLI("claude", body: """
            read -r first
            echo '{"type":"system","subtype":"init","session_id":"s1"}'
            \(delta("One."))
            read -r l
            echo '{"type":"result","result":"One.","total_cost_usd":0.1,"usage":{"input_tokens":1,"output_tokens":2}}'
            \(Self.replay)
            \(delta("Two."))
            echo '{"type":"result","result":"Two.","total_cost_usd":0.25,"usage":{"input_tokens":3,"output_tokens":4}}'
            cat > /dev/null
            echo closed > '\(marker)'
            """)
        let db = try makeDatabase()
        let agent = try db.createAgent(name: "Assistant")
        let thread = try db.createThread(agentId: agent.id)
        let queue = RunQueue(database: db, detector: ProviderDetector(overrides: [.claude: cli]), secrets: MemorySecretStore())
        let events = await queue.events()
        let run = Task { try await queue.send(agentId: agent.id, threadId: thread.id, text: "count") }
        for await event in events {
            if case .delta = event {
                let id = await queue.deliverLive(agentId: agent.id, threadId: thread.id, text: "and two")
                XCTAssertNotNil(id)
                break
            }
        }
        let result = try await run.value
        XCTAssertEqual(result.text, "Two.")
        XCTAssertEqual(try db.messages(threadId: thread.id).map(\.content), ["count", "One.", "and two", "Two."])
        let record = try await db.writer.read { try RunRecord.fetchOne($0) }
        XCTAssertEqual(record?.inputTokens, 4)
        XCTAssertEqual(record?.outputTokens, 6)
        XCTAssertEqual(record?.costUsd ?? 0, 0.25, accuracy: 1e-9)
        XCTAssertTrue(FileManager.default.fileExists(atPath: marker), "stdin was closed after the last turn")
    }

    /// Channel and task threads keep one reply (a channel posts it whole); the message is stored in the thread.
    func testSendNowInAChannelThreadKeepsOneReply() async throws {
        let cli = try fakeCLI("claude", body: """
            read -r first
            \(delta("Part one. "))
            read -r l
            \(Self.replay)
            \(delta("Part two."))
            echo '{"type":"result","result":"x","usage":{}}'
            cat > /dev/null
            """)
        let db = try makeDatabase()
        let agent = try db.createAgent(name: "Assistant")
        let thread = try db.createThread(agentId: agent.id)
        try db.addUserMessage(threadId: thread.id, text: "channel message")
        let queue = RunQueue(database: db, detector: ProviderDetector(overrides: [.claude: cli]), secrets: MemorySecretStore())
        let events = await queue.events()
        let run = Task { try await queue.enqueue(agentId: agent.id, threadId: thread.id, prompt: "p", source: .channel) }
        for await event in events {
            if case .delta = event {
                _ = await queue.deliverLive(agentId: agent.id, threadId: thread.id, text: "also this", prompt: "ALSO")
                break
            }
        }
        let result = try await run.value
        XCTAssertEqual(result.text, "Part one. Part two.")
        let messages = try db.messages(threadId: thread.id)
        XCTAssertEqual(messages.filter { $0.role == .assistant }.map(\.content), ["Part one. Part two."])
        XCTAssertTrue(messages.contains { $0.role == .user && $0.content == "also this" })
    }

    /// A message the CLI never read (the run was stopped first) stays with the caller to send again.
    func testStoppedRunLeavesUnreadInputUnsent() async throws {
        let cli = try fakeCLI("claude", body: """
            read -r first
            \(delta("Thinking"))
            exec sleep 30
            """)
        let db = try makeDatabase()
        let agent = try db.createAgent(name: "Assistant")
        let thread = try db.createThread(agentId: agent.id)
        let queue = RunQueue(database: db, detector: ProviderDetector(overrides: [.claude: cli]), secrets: MemorySecretStore())
        let events = await queue.events()
        let run = Task { try await queue.send(agentId: agent.id, threadId: thread.id, text: "go") }
        for await event in events {
            if case .delta = event { break }
        }
        let id = await queue.deliverLive(agentId: agent.id, threadId: thread.id, text: "unread")
        XCTAssertNotNil(id)
        await queue.stop(threadId: thread.id)
        let result = try await run.value
        XCTAssertEqual(result.status, .stopped)
        XCTAssertFalse(try db.messages(threadId: thread.id).contains { $0.content == "unread" })
    }

    /// An input the CLI never echoes back doesn't keep the run open: stdin closes a while after the turn
    /// ends, and the input is reported unread so the app queues it again.
    func testUnreadInputDoesNotHangTheRun() async throws {
        let cli = try fakeCLI("claude", body: """
            read -r first
            \(delta("Working."))
            read -r l
            echo '{"type":"result","result":"Working.","usage":{}}'
            cat > /dev/null
            """)
        let db = try makeDatabase()
        let agent = try db.createAgent(name: "Assistant")
        let thread = try db.createThread(agentId: agent.id)
        let queue = RunQueue(database: db, detector: ProviderDetector(overrides: [.claude: cli]), secrets: MemorySecretStore())
        await queue.setUnreadInputWait(.milliseconds(300))
        let events = await queue.events()
        let run = Task { try await queue.send(agentId: agent.id, threadId: thread.id, text: "go") }
        for await event in events {
            if case .delta = event {
                let id = await queue.deliverLive(agentId: agent.id, threadId: thread.id, text: "never echoed", id: "x-1")
                XCTAssertEqual(id, "x-1")
                break
            }
        }
        let started = Date()
        let result = try await run.value
        XCTAssertLessThan(Date().timeIntervalSince(started), 5)
        XCTAssertEqual(result.status, .done)
        XCTAssertEqual(result.readInputs, [])
        XCTAssertFalse(try db.messages(threadId: thread.id).contains { $0.content == "never echoed" })
    }

    func testReplayWithStringContentCountsAsRead() {
        var state = RunState()
        let out = ClaudeStreamParser().consume(#"{"type":"user","uuid":"u-9","parent_tool_use_id":null,"message":{"role":"user","content":"hi"}}"#, into: &state)
        XCTAssertEqual(out, [.userInput("u-9")])
    }

    /// Codex has no live input (`codex exec` 0.167 never reads `codex queue` messages): the caller steers.
    func testCodexAndIdleThreadsHaveNoLiveInput() async throws {
        let cli = try fakeCLI("codex", body: "sleep 3")
        let db = try makeDatabase()
        let agent = try db.createAgent(name: "Coder", provider: .codex, model: "gpt-6-luna")
        let thread = try db.createThread(agentId: agent.id)
        let queue = RunQueue(database: db, detector: ProviderDetector(overrides: [.codex: cli]), secrets: MemorySecretStore())
        let idle = await queue.deliverLive(agentId: agent.id, threadId: thread.id, text: "hi")
        XCTAssertNil(idle)
        let run = Task { try await queue.send(agentId: agent.id, threadId: thread.id, text: "go") }
        try await Task.sleep(for: .milliseconds(400))
        let busy = await queue.deliverLive(agentId: agent.id, threadId: thread.id, text: "hi")
        XCTAssertNil(busy)
        await queue.stop(threadId: thread.id)
        _ = try? await run.value
    }
}

/// Phase 22 part B: ⌘V of an image in a composer attaches it (PRD 7.25).
final class PasteDecisionTests: XCTestCase {
    func testImagesFilesAndText() {
        // ⌃⇧⌘4 screenshot, Preview's Copy: image data only.
        XCTAssertEqual(PasteDecision.decide(types: ["public.png"], hasFileURLs: false, string: nil), .image)
        XCTAssertEqual(PasteDecision.decide(types: ["public.tiff", "com.adobe.pdf"], hasFileURLs: false, string: nil), .image)
        XCTAssertEqual(PasteDecision.decide(types: ["public.jpeg"], hasFileURLs: false, string: " \n"), .image)
        // A browser's Copy Image: the image plus its address as text.
        XCTAssertEqual(PasteDecision.decide(types: ["public.png", "public.html", "public.utf8-plain-text"], hasFileURLs: false,
                                            string: "https://example.com/cat.png"), .image)
        // Finder's Copy: the file, whatever else comes with it (its name, its icon).
        XCTAssertEqual(PasteDecision.decide(types: ["public.file-url", "public.utf8-plain-text", "com.apple.icns"],
                                            hasFileURLs: true, string: "shot.png"), .files)
        // Text, also when a document adds a picture of the selection.
        XCTAssertEqual(PasteDecision.decide(types: ["public.utf8-plain-text"], hasFileURLs: false, string: "hello"), .text)
        XCTAssertEqual(PasteDecision.decide(types: ["public.rtf", "public.utf8-plain-text", "public.png"], hasFileURLs: false,
                                            string: "Quarterly numbers"), .text)
        XCTAssertEqual(PasteDecision.decide(types: ["public.png", "public.utf8-plain-text"], hasFileURLs: false,
                                            string: "see https://example.com"), .text)
        XCTAssertEqual(PasteDecision.decide(types: [], hasFileURLs: false, string: nil), .text)
    }
}

/// `[Image #N]` mentions in the composer, as in Claude Code's CLI (PRD 7.25).
final class ImageTokenTests: XCTestCase {
    func testInsertRemoveRenumberAndNote() {
        XCTAssertEqual(ImageTokens.insertion(1, after: nil), "[Image #1] ")
        XCTAssertEqual(ImageTokens.insertion(2, after: "e"), " [Image #2] ")
        XCTAssertEqual(ImageTokens.insertion(2, after: " "), "[Image #2] ")

        let text = "compare [Image #1] with [Image #2] and [Image #3] please"
        XCTAssertEqual(ImageTokens.numbers(in: text), [1, 2, 3])
        XCTAssertEqual(ImageTokens.removing(2, from: text), "compare [Image #1] with and [Image #2] please")
        XCTAssertEqual(ImageTokens.removing(1, from: "[Image #1] look"), "look")
        XCTAssertEqual(ImageTokens.removing(3, from: "no mention"), "no mention")

        XCTAssertEqual(ImageTokens.promptNote(for: "see [Image #2] then [Image #1]",
                                              images: ["uploads/a.png", "uploads/b.png"]),
                       "Images mentioned above: [Image #1] is uploads/a.png; [Image #2] is uploads/b.png.")
        XCTAssertNil(ImageTokens.promptNote(for: "nothing here", images: ["uploads/a.png"]))
        XCTAssertNil(ImageTokens.promptNote(for: "[Image #4]", images: ["uploads/a.png"]))
    }
}
