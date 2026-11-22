import GRDB
import XCTest
@testable import CrewbaseCore

/// Phase 12: rich message parsing, reactions, pins, branches, Send to Channel, Side Question, pasted
/// images and the attach_file / react tools.
final class RichMessagesTests: XCTestCase {
    var tempDir: URL!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("crewbase-rich-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tempDir)
    }

    var paths: AppPaths {
        AppPaths(supportDir: tempDir.appendingPathComponent("Support"), workspaceRoot: tempDir.appendingPathComponent("Crewbase"))
    }

    private func makeDatabase() throws -> AppDatabase {
        let queue = try DatabaseQueue(configuration: {
            var config = Configuration()
            config.prepareDatabase { try $0.execute(sql: "PRAGMA foreign_keys = ON") }
            return config
        }())
        return try AppDatabase(writer: queue, paths: paths)
    }

    /// An agent with a main thread holding: user "Q1", assistant "A1", user "Q2", assistant "A2".
    private func chat(_ db: AppDatabase, name: String = "Writer") throws -> (Agent, ChatThread, [ChatMessage]) {
        let agent = try db.createAgent(name: name)
        let thread = try db.createThread(agentId: agent.id)
        var out: [ChatMessage] = []
        var t: Int64 = 1_000
        for (role, text) in [(MessageRole.user, "Q1"), (.assistant, "A1"), (.user, "Q2"), (.assistant, "A2")] {
            let m = ChatMessage(threadId: thread.id, role: role, content: text, createdAt: t)
            try db.writer.write { try m.insert($0) }
            out.append(m)
            t += 1_000
        }
        return (agent, thread, out)
    }

    // MARK: Migration

    func testMigrationAddsRichMessageTables() throws {
        let queue = try DatabaseQueue()
        try AppDatabase.migrator.migrate(queue, upTo: "v9-agent-settings")
        try queue.write { db in
            try db.execute(sql: """
                INSERT INTO agent (id, name, title, summary, avatar, color, provider, model, instructions, permission,
                  pinnedToDock, workspaceDir, createdAt, updatedAt) VALUES ('a', 'A', '', '', '🤖', '#fff', 'claude',
                  'm', '', 'standard', 0, '/tmp/a', 0, 0)
                """)
            try db.execute(sql: "INSERT INTO thread (id, agentId, title, source, createdAt, updatedAt) VALUES ('t', 'a', 'x', 'chat', 0, 0)")
        }
        try AppDatabase.migrator.migrate(queue)
        try queue.read { db in
            XCTAssertTrue(try db.tableExists("messageReaction"))
            XCTAssertTrue(try db.tableExists("messagePin"))
            XCTAssertTrue(try db.tableExists("messageAttachment"))
            XCTAssertTrue(try db.columns(in: "thread").contains { $0.name == "seedTranscript" })
            let thread = try ChatThread.fetchOne(db, key: "t")
            XCTAssertNil(thread?.seedTranscript)
        }
    }

    // MARK: Reactions, pins, delete

    func testReactionsTogglePersistAndSummarize() throws {
        let db = try makeDatabase()
        let (_, thread, messages) = try chat(db)
        XCTAssertTrue(try db.toggleReaction(messageId: messages[1].id, emoji: "👍", actor: .user))
        try db.addReaction(messageId: messages[1].id, emoji: "👍", actor: .agent)
        try db.addReaction(messageId: messages[1].id, emoji: "👍", actor: .agent) // no duplicate
        try db.addReaction(messageId: messages[1].id, emoji: "🎉", actor: .agent)
        var extras = try db.threadExtras(threadId: thread.id)
        let summary = extras.summary(for: messages[1].id)
        XCTAssertEqual(summary.map(\.emoji), ["👍", "🎉"])
        XCTAssertEqual(summary[0].count, 2)
        XCTAssertTrue(summary[0].mine && summary[0].byAgent)
        XCTAssertFalse(summary[1].mine)
        // Toggling again removes only the person's reaction.
        XCTAssertFalse(try db.toggleReaction(messageId: messages[1].id, emoji: "👍", actor: .user))
        extras = try db.threadExtras(threadId: thread.id)
        XCTAssertEqual(extras.summary(for: messages[1].id).first?.count, 1)
        XCTAssertEqual(Reactions.palette.count, 14)
    }

    func testReactionNoteQuotesFirstLine() {
        XCTAssertEqual(Reactions.note(emoji: "👍", quoting: "\n## Planets\nMore text"), "Reacted 👍 to: Planets")
        let long = String(repeating: "a", count: 300)
        XCTAssertEqual(Reactions.excerpt(long).count, 120)
        XCTAssertEqual(Reactions.excerpt("```swift\ncode\n```\nAfter"), "code")
    }

    func testPinsPersistNewestFirst() throws {
        let db = try makeDatabase()
        let (_, thread, messages) = try chat(db)
        XCTAssertTrue(try db.togglePin(messageId: messages[1].id))
        Thread.sleep(forTimeInterval: 0.005)
        XCTAssertTrue(try db.togglePin(messageId: messages[3].id))
        XCTAssertEqual(try db.pins(threadId: thread.id).map(\.messageId), [messages[3].id, messages[1].id])
        XCTAssertFalse(try db.togglePin(messageId: messages[1].id))
        XCTAssertEqual(try db.pins(threadId: thread.id).map(\.messageId), [messages[3].id])
        XCTAssertTrue(try db.threadExtras(threadId: thread.id).isPinned(messages[3].id))
    }

    func testDeleteAndUndoRestoresReactionsPinAndFiles() throws {
        let db = try makeDatabase()
        let (_, thread, messages) = try chat(db)
        let target = messages[3]
        try db.addReaction(messageId: target.id, emoji: "🔥", actor: .user)
        try db.togglePin(messageId: target.id)
        try db.addAttachment(MessageAttachment(messageId: target.id, path: "/tmp/x.png"))
        let deleted = try XCTUnwrap(try db.deleteMessage(id: target.id))
        XCTAssertEqual(try db.messages(threadId: thread.id).count, 3)
        XCTAssertTrue(try db.threadExtras(threadId: thread.id).pins.isEmpty)
        try db.restoreMessage(deleted)
        let extras = try db.threadExtras(threadId: thread.id)
        XCTAssertEqual(try db.messages(threadId: thread.id).map(\.content), ["Q1", "A1", "Q2", "A2"])
        XCTAssertEqual(extras.summary(for: target.id).first?.emoji, "🔥")
        XCTAssertTrue(extras.isPinned(target.id))
        XCTAssertEqual(extras.attachments[target.id]?.first?.kind, .image)
    }

    // MARK: Branch from Here and transcripts

    func testTranscriptBuilderSkipsDividersAndNamesSpeakers() {
        let messages = [
            ChatMessage(threadId: "t", role: .user, content: "Hi", meta: MessageMeta(attachments: ["uploads/a.png"])),
            ChatMessage(threadId: "t", role: .system, content: "New Chat"),
            ChatMessage(threadId: "t", role: .assistant, content: "Hello"),
            ChatMessage(threadId: "t", role: .assistant, content: "  "),
        ]
        XCTAssertEqual(ChatTranscript.lines(messages, agentName: "Writer"),
                       "Person: Hi\n(Attached: a.png)\n\nWriter: Hello")
        let seed = ChatTranscript.branchSeed(messages: messages, agentName: "Writer")
        XCTAssertTrue(seed?.contains("<transcript>\nPerson: Hi") == true)
        XCTAssertNil(ChatTranscript.branchSeed(messages: [], agentName: "Writer"))
        XCTAssertEqual(ChatTranscript.seeded("Next?", seed: "SEED"), "SEED\n\nNew message:\nNext?")
        XCTAssertEqual(ChatTranscript.seeded("Next?", seed: nil), "Next?")
    }

    func testTranscriptCutsOldestLinesFirst() {
        let big = String(repeating: "x", count: 3_900)
        let messages = (0..<20).map { ChatMessage(threadId: "t", role: .user, content: "\($0) \(big)") }
        let text = ChatTranscript.lines(messages, agentName: "A")
        XCTAssertLessThanOrEqual(text.count, ChatTranscript.maxLength + 10)
        XCTAssertTrue(text.hasPrefix("[…]"))
        XCTAssertTrue(text.contains("Person: 19 "))
    }

    func testBranchCopiesChatUpToMessageWithDividerAndSeed() throws {
        let db = try makeDatabase()
        let (agent, source, messages) = try chat(db)
        try db.addAttachment(MessageAttachment(messageId: messages[1].id, path: "/tmp/plot.svg"))
        let branch = try db.branchThread(fromMessageId: messages[1].id)
        XCTAssertEqual(branch.agentId, agent.id)
        XCTAssertEqual(branch.source, .chat)
        XCTAssertNotEqual(branch.id, source.id)
        let copied = try db.messages(threadId: branch.id)
        XCTAssertEqual(copied.map(\.content), ["Q1", "A1", "Branched from Writer"])
        XCTAssertEqual(copied.last?.role, .system)
        XCTAssertTrue(Set(copied.map(\.id)).isDisjoint(with: messages.map(\.id)))
        let stored = try XCTUnwrap(try db.thread(id: branch.id))
        XCTAssertTrue(stored.seedTranscript?.contains("Person: Q1\n\nWriter: A1") == true)
        XCTAssertFalse(stored.seedTranscript?.contains("Q2") == true)
        XCTAssertEqual(try db.threadExtras(threadId: branch.id).attachments[copied[1].id]?.first?.path, "/tmp/plot.svg")
        // The original chat is untouched.
        XCTAssertEqual(try db.messages(threadId: source.id).count, 4)
        try db.clearSeedTranscript(threadId: branch.id)
        XCTAssertNil(try db.thread(id: branch.id)?.seedTranscript)
    }

    func testSideThreadsStayOutOfListsAndAreCleanedUp() throws {
        let db = try makeDatabase()
        let (agent, thread, messages) = try chat(db)
        let side = try db.createSideThread(agentId: agent.id)
        XCTAssertEqual(try db.threads(agentId: agent.id).map(\.id), [thread.id])
        XCTAssertEqual(try db.mainThread(agentId: agent.id)?.id, thread.id)
        XCTAssertEqual(try db.allThreads(agentId: agent.id).count, 2)
        let first = ChatTranscript.sideQuestion("What did I ask?", chat: messages, agentName: "Writer",
                                                threadId: thread.id, first: true)
        XCTAssertTrue(first.contains("Person: Q2"))
        XCTAssertTrue(first.contains("nothing you write here goes back"))
        XCTAssertTrue(first.hasSuffix("Side question:\nWhat did I ask?"))
        XCTAssertEqual(ChatTranscript.sideQuestion("Again?", chat: [], agentName: "W", threadId: "t", first: false), "Again?")
        XCTAssertEqual(try db.deleteSideThreads(), 1)
        XCTAssertNil(try db.thread(id: side.id))
    }

    // MARK: Send to Channel and Reply

    func testSendToChannelFormatting() {
        let text = ChannelShare.format(agentName: "Researcher", content: "Line one\n\nLine two\n")
        XCTAssertEqual(text, "Shared from Researcher:\n\n> Line one\n>\n> Line two")
        XCTAssertFalse(ChannelShare.routes(note: "  "))
        let withNote = ChannelShare.format(agentName: "R", content: "Fact", note: " @Ana thoughts? ")
        XCTAssertEqual(withNote, "Shared from R:\n\n> Fact\n\n@Ana thoughts?")
        XCTAssertTrue(ChannelShare.routes(note: "@Ana thoughts?"))
    }

    func testReplyPromptQuotesTheMessage() {
        let agentRef = MessageReplyRef(messageId: "m", author: "Writer", excerpt: "Use plan B")
        XCTAssertEqual(ReplyPrompt.build("Why?", replyTo: agentRef), "(Replying to your message: “Use plan B”)\n\nWhy?")
        let own = MessageReplyRef(messageId: "m", author: ReplyPrompt.youAuthor, excerpt: "Draft 1")
        XCTAssertTrue(ReplyPrompt.build("Again", replyTo: own).hasPrefix("(Replying to my earlier message"))
    }

    // MARK: Tools

    func testAttachFileIsScopedToWorkspaceAndShared() throws {
        let db = try makeDatabase()
        let (agent, thread, _) = try chat(db)
        let other = try db.createAgent(name: "Other")
        let reply = ChatMessage(threadId: thread.id, role: .assistant, content: "",
                                meta: MessageMeta(streaming: true), createdAt: 9_000)
        try db.writer.write { try reply.insert($0) }
        let file = URL(fileURLWithPath: agent.workspaceDir).appendingPathComponent("chart.svg")
        try "<svg/>".write(to: file, atomically: true, encoding: .utf8)
        let outside = tempDir.appendingPathComponent("secret.txt")
        try "x".write(to: outside, atomically: true, encoding: .utf8)
        try FileManager.default.createDirectory(at: paths.sharedDir, withIntermediateDirectories: true)
        let shared = paths.sharedDir.appendingPathComponent("team.pdf")
        try "pdf".write(to: shared, atomically: true, encoding: .utf8)

        let tools = MessageTools(database: db, agentId: agent.id, threadId: thread.id, messageId: reply.id)
        XCTAssertFalse(tools.call("attach_file", arguments: ["path": "chart.svg"]).isError)
        XCTAssertTrue(tools.call("attach_file", arguments: ["path": outside.path]).isError)
        XCTAssertTrue(tools.call("attach_file", arguments: ["path": "../../secret.txt"]).isError)
        XCTAssertTrue(tools.call("attach_file", arguments: ["path": "missing.png"]).isError)
        XCTAssertFalse(tools.call("attach_file", arguments: ["path": shared.path]).isError)
        let files = try db.attachments(messageId: reply.id)
        XCTAssertEqual(files.map(\.name), ["chart.svg", "team.pdf"])
        XCTAssertEqual(files.first?.kind, .image)
        XCTAssertEqual(files.first?.addedBy, .agent)
        // Another agent can't attach to this reply: its own workspace has no such file, and the message
        // isn't its own, so nothing is attached.
        let foreign = MessageTools(database: db, agentId: other.id, threadId: thread.id, messageId: reply.id)
        XCTAssertTrue(foreign.call("attach_file", arguments: ["path": file.path]).isError)
        XCTAssertEqual(try db.attachments(messageId: reply.id).count, 2)
        // Without a message id, the agent's streaming reply is used.
        let fallback = MessageTools(database: db, agentId: agent.id)
        XCTAssertEqual(try fallback.currentReply()?.id, reply.id)
    }

    func testReactToolOnlyTouchesTheAgentsOwnMessages() throws {
        let db = try makeDatabase()
        let (agent, thread, messages) = try chat(db)
        let (_, otherThread, otherMessages) = try chat(db, name: "Other")
        let tools = MessageTools(database: db, agentId: agent.id, threadId: thread.id)
        XCTAssertFalse(tools.call("react", arguments: ["emoji": "🎉"]).isError)
        XCTAssertEqual(try db.reactions(messageId: messages[2].id).map(\.emoji), ["🎉"]) // the latest user message
        XCTAssertEqual(try db.reactions(messageId: messages[2].id).first?.actor, .agent)
        XCTAssertFalse(tools.call("react", arguments: ["emoji": "👍", "message_id": messages[0].id]).isError)
        XCTAssertTrue(tools.call("react", arguments: ["emoji": "👍", "message_id": otherMessages[0].id]).isError)
        XCTAssertTrue(try db.reactions(messageId: otherMessages[0].id).isEmpty)
        XCTAssertTrue(tools.call("react", arguments: ["emoji": "🦄"]).isError)
        // A thread id from another agent's run isn't used.
        let wrongThread = MessageTools(database: db, agentId: agent.id, threadId: otherThread.id)
        XCTAssertTrue(wrongThread.call("react", arguments: ["emoji": "👍"]).isError)
    }

    func testMcpConfigCarriesThreadAndMessage() throws {
        let json = ToolServerLaunch(executable: "/x").mcpConfig(agentId: "a", threadId: "t", messageId: "m")
        XCTAssertTrue(json.contains("\"CREWBASE_THREAD_ID\":\"t\""))
        XCTAssertTrue(json.contains("\"CREWBASE_MESSAGE_ID\":\"m\""))
    }

    // MARK: Pasted images and uploads

    func testPastedImageNameAndUploadsPath() throws {
        var components = DateComponents()
        components.year = 2026; components.month = 11; components.day = 22
        components.hour = 10; components.minute = 15; components.second = 0
        let utc = TimeZone(identifier: "UTC")!
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = utc
        let date = try XCTUnwrap(calendar.date(from: components))
        XCTAssertEqual(PastedImage.fileName(at: date, timeZone: utc), "pasted-20261122-101500.png")
        let workspace = tempDir.appendingPathComponent("agent")
        let first = PastedImage.destination(workspace: workspace, at: date, timeZone: utc)
        XCTAssertEqual(first.path, workspace.appendingPathComponent("uploads/pasted-20261122-101500.png").path)
        try FileManager.default.createDirectory(at: first.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data([1]).write(to: first)
        XCTAssertEqual(PastedImage.destination(workspace: workspace, at: date, timeZone: utc).lastPathComponent,
                       "pasted-20261122-101500-2.png")
        // A pasted file is sent where it is; other files are copied in.
        let saved = try PastedImage.save(Data([2]), workspace: workspace)
        let external = tempDir.appendingPathComponent("notes.txt")
        try "n".write(to: external, atomically: true, encoding: .utf8)
        let relative = try LibraryScanner.prepareUploads([saved, external], workspace: workspace)
        XCTAssertEqual(relative, ["uploads/\(saved.lastPathComponent)", "uploads/notes.txt"])
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: workspace.appendingPathComponent("uploads").path).count, 3)
        XCTAssertEqual(LibraryScanner.imagePaths(relative + ["uploads/d.svg"], workspace: "/w"), ["/w/\(relative[0])"])
    }

    func testCodexGetsImagesBeforeItsFlags() {
        let agent = Agent(name: "C", title: "", summary: "", avatar: "🤖", color: "#fff", provider: .codex,
                          model: "gpt-6-luna", effort: nil, instructions: "", workspaceDir: "/w")
        var input = RunCommandInput(agent: agent, prompt: "Describe", systemPrompt: "S", resumeId: nil, workspace: "/w")
        input.images = ["/w/uploads/a.png"]
        let args = CommandBuilder.arguments(for: input)
        XCTAssertEqual(Array(args.prefix(4)), ["exec", "-i", "/w/uploads/a.png", "--json"])
        input.resumeId = "s"
        XCTAssertEqual(Array(CommandBuilder.arguments(for: input).prefix(5)), ["exec", "resume", "-i", "/w/uploads/a.png", "--json"])
    }

    func testImagePolicy() {
        let ws = tempDir.appendingPathComponent("ws").path
        let shared = tempDir.appendingPathComponent("Shared").path
        XCTAssertEqual(ImagePolicy.resolve("https://example.com/a.png", workspace: ws, shared: shared),
                       .remote(URL(string: "https://example.com/a.png")!))
        XCTAssertEqual(ImagePolicy.resolve("http://example.com/a.png", workspace: ws, shared: shared), .blocked)
        XCTAssertEqual(ImagePolicy.resolve("data:image/png;base64,AAA", workspace: ws, shared: shared), .blocked)
        if case .local(let url) = ImagePolicy.resolve("uploads/a.png", workspace: ws, shared: shared) {
            XCTAssertTrue(url.path.hasSuffix("/ws/uploads/a.png"))
        } else { XCTFail("relative path should resolve in the workspace") }
        XCTAssertNotEqual(ImagePolicy.resolve(shared + "/b.png", workspace: ws, shared: shared), .blocked)
        XCTAssertEqual(ImagePolicy.resolve("../outside.png", workspace: ws, shared: shared), .blocked)
        XCTAssertEqual(ImagePolicy.resolve("/etc/passwd", workspace: ws, shared: shared), .blocked)
    }

    // MARK: Markdown parsing

    func testTableToMarkdownAndCSV() throws {
        let table = try XCTUnwrap(MarkdownTable.parse("""
            | Planet | Moons | Note |
            |:--|--:|:-:|
            | Mars | 2 | **red**, small |
            | Jupiter | 95 | says "big" |
            | Pipe \\| cell | 1 |
            """))
        XCTAssertEqual(table.header, ["Planet", "Moons", "Note"])
        XCTAssertEqual(table.alignments, [.leading, .trailing, .center])
        XCTAssertEqual(table.rows[2], ["Pipe | cell", "1", ""])
        XCTAssertEqual(table.csv(), "Planet,Moons,Note\r\nMars,2,\"red, small\"\r\nJupiter,95,\"says \"\"big\"\"\"\r\nPipe | cell,1,")
        let md = table.markdown()
        XCTAssertTrue(md.hasPrefix("| Planet       | Moons | Note"))
        XCTAssertTrue(md.contains("| ------------ | ----: | :------------: |"))
        XCTAssertTrue(md.contains("Pipe \\| cell"))
        XCTAssertEqual(MarkdownTable.parse(md)?.rows, table.rows)
        XCTAssertFalse(MarkdownTable.isDelimiterRow("---"))
        XCTAssertTrue(MarkdownTable.isDelimiterRow("| --- | :-: |"))
    }

    func testFenceDetectionForMermaidAndMath() {
        XCTAssertEqual(FenceKind.detect("mermaid"), .mermaid)
        XCTAssertEqual(FenceKind.detect("Mermaid title"), .mermaid)
        XCTAssertEqual(FenceKind.detect("latex"), .math)
        XCTAssertEqual(FenceKind.detect("math"), .math)
        XCTAssertEqual(FenceKind.detect("swift"), .code("swift"))
        XCTAssertEqual(FenceKind.detect(""), .code(""))
        let segments = RichMarkdown.segments("""
            Intro with $x$ inline.

            ```mermaid
            pie title A
              "a" : 1
            ```

            $$
            \\frac{1}{2}
            $$

            $$E = mc^2$$

            ```swift
            let a = 1
            ```

            | A | B |
            |---|---|
            | 1 | 2 |

            ![Mars](https://example.com/m.png)

            [Docs](https://example.com/docs)

            Outro
            """)
        XCTAssertEqual(segments.count, 9)
        XCTAssertEqual(segments[1], .mermaid("pie title A\n  \"a\" : 1"))
        XCTAssertEqual(segments[2], .math("\\frac{1}{2}"))
        XCTAssertEqual(segments[3], .math("E = mc^2"))
        XCTAssertEqual(segments[4], .code(language: "swift", code: "let a = 1"))
        if case .table(let t) = segments[5] { XCTAssertEqual(t.rows, [["1", "2"]]) } else { XCTFail("table") }
        XCTAssertEqual(segments[6], .image(source: "https://example.com/m.png", alt: "Mars"))
        XCTAssertEqual(segments[7], .link(url: URL(string: "https://example.com/docs")!, title: "Docs"))
        XCTAssertEqual(segments[8], .markdown("Outro"))
        // An unclosed fence (a reply still streaming) is still a code block.
        XCTAssertEqual(RichMarkdown.segments("```mermaid\ngraph TD"), [.mermaid("graph TD")])
    }

    func testInlineMathAndLinkIcons() throws {
        let out = InlineRewrite.rewrite("Area $\\pi r^2$ costs $5 and $10, `$code$` and [Docs](https://ex.com/a).")
        XCTAssertTrue(out.contains("![math](cbmath://m/"))
        XCTAssertTrue(out.contains("costs $5 and $10"))
        XCTAssertTrue(out.contains("`$code$`"))
        XCTAssertTrue(out.contains("![](cbfavicon://ex.com) [Docs](https://ex.com/a)"))
        let encoded = try XCTUnwrap(out.components(separatedBy: "(").first { $0.hasPrefix("cbmath://") })
        let url = try XCTUnwrap(URL(string: String(encoded.dropLast(encoded.hasSuffix(")") ? 1 : 0)).components(separatedBy: ")").first ?? ""))
        XCTAssertEqual(InlineRewrite.latex(from: url), "\\pi r^2")
        XCTAssertEqual(InlineRewrite.rewrite("\\(a+b\\) ok").hasPrefix("![math](cbmath://m/"), true)
        XCTAssertEqual(InlineRewrite.rewrite("No math $ here"), "No math $ here")
    }

    func testSyntaxHighlighter() {
        let lines = SyntaxHighlighter.highlight("struct Planet {\n  let n = \"Mars\" // red\n}\nx.describe(0.5, 0x1F)", language: "swift")
        XCTAssertEqual(lines.count, 4)
        XCTAssertEqual(lines[0].first, SyntaxRun("struct", .keyword))
        XCTAssertTrue(lines[0].contains(SyntaxRun("Planet", .type)))
        XCTAssertTrue(lines[1].contains(SyntaxRun("\"Mars\"", .string)))
        XCTAssertEqual(lines[1].last, SyntaxRun("// red", .comment))
        XCTAssertTrue(lines[3].contains(SyntaxRun("0.5", .number)))
        XCTAssertTrue(lines[3].contains(SyntaxRun("0x1F", .number)))
        XCTAssertTrue(lines[3].contains { $0.kind == .plain && $0.text.contains("describe") })
        let py = SyntaxHighlighter.highlight("def f():\n    \"\"\"doc\nmore\"\"\"\n# note", language: "python")
        XCTAssertEqual(py[0].first, SyntaxRun("def", .keyword))
        XCTAssertEqual(py[2].first?.kind, .string)
        XCTAssertEqual(py[3], [SyntaxRun("# note", .comment)])
        XCTAssertEqual(SyntaxHighlighter.displayName("ts"), "TypeScript")
    }

    func testSkillMentions() {
        let skills = [Skill(slug: "code-review", name: "Code Review", summary: "", body: "Review it."),
                      Skill(slug: "research-brief", name: "Research Brief", summary: "", body: "Cite.")]
        XCTAssertEqual(SkillMentions.currentQuery("Use $co"), "co")
        XCTAssertEqual(SkillMentions.currentQuery("costs 5$"), nil)
        XCTAssertNil(SkillMentions.currentQuery("$co de"))
        XCTAssertEqual(SkillMentions.matches("res", skills: skills).map(\.slug), ["research-brief"])
        XCTAssertEqual(SkillMentions.insert("code-review", into: "Please $co"), "Please $code-review ")
        XCTAssertEqual(SkillMentions.mentioned(in: "$code-review then $research-brief and $code-review", skills: skills).count, 2)
        XCTAssertNil(SkillMentions.promptNote(for: "pay $5", skills: skills))
        XCTAssertTrue(SkillMentions.promptNote(for: "$code-review this", skills: skills)?.contains("Review it.") == true)
    }
}
