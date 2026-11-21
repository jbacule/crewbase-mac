import XCTest
@testable import CrewbaseCore

/// Phase 3: client spaces, workspace folders, skills, memory tools, attachments and run errors.
final class SpacesTests: XCTestCase {
    var tempDir: URL!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("crewbase-spaces-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tempDir)
    }

    var paths: AppPaths {
        AppPaths(supportDir: tempDir.appendingPathComponent("Support"), workspaceRoot: tempDir.appendingPathComponent("Crewbase"))
    }

    private func makeDatabase() throws -> AppDatabase { try AppDatabase.inMemory(paths: paths) }

    // MARK: System prompt

    func testSystemPromptIncludesClientBriefAndSharedMemoriesInOrder() {
        var agent = Agent(name: "Researcher", title: "Answers research questions", provider: .claude,
                          workspaceDir: "/ws/acme/researcher")
        agent.instructions = "Cite sources."
        let space = SpacePromptContext(name: "Acme Corp", brief: "Acme sells field-service software.\nShip on Thursdays.",
                                       memories: ["Their fiscal year starts in February."])
        let text = SystemPromptBuilder.build(agent: agent, workspace: agent.workspaceDir, memories: ["Prefers short briefs"],
                                             timeZone: TimeZone(identifier: "UTC")!, space: space,
                                             toolServerAvailable: true)
        let intro = text.range(of: "You are Researcher, Answers research questions")
        let client = text.range(of: "## Client: Acme Corp\nAcme sells field-service software.\nShip on Thursdays.")
        let instructions = text.range(of: "## Instructions from the user\nCite sources.")
        let mine = text.range(of: "## What you remember about the user\n- Prefers short briefs")
        let shared = text.range(of: "## What you know about Acme Corp\n- Their fiscal year starts in February.")
        XCTAssertNotNil(intro)
        XCTAssertNotNil(client)
        XCTAssertNotNil(instructions)
        XCTAssertNotNil(mine)
        XCTAssertNotNil(shared)
        if let intro, let client, let instructions, let mine, let shared {
            XCTAssertLessThan(intro.lowerBound, client.lowerBound)
            XCTAssertLessThan(client.lowerBound, instructions.lowerBound, "the brief comes before the instructions")
            XCTAssertLessThan(instructions.lowerBound, mine.lowerBound)
            XCTAssertLessThan(mine.lowerBound, shared.lowerBound)
        }
        XCTAssertTrue(text.contains("call the save_memory tool"))
        XCTAssertTrue(text.contains("call save_space_memory instead"))
        XCTAssertFalse(text.contains("## Skills"), "Claude gets skills as files, not prompt text")
    }

    func testSystemPromptWithoutSpaceOrToolServer() {
        let agent = Agent(name: "Helper", provider: .claude, workspaceDir: "/ws")
        let text = SystemPromptBuilder.build(agent: agent, workspace: "/ws", memories: [])
        XCTAssertFalse(text.contains("## Client:"))
        XCTAssertFalse(text.contains("save_memory"))
        XCTAssertFalse(text.contains("save_space_memory"))

        let empty = SystemPromptBuilder.build(agent: agent, workspace: "/ws", memories: [], space: nil,
                                              toolServerAvailable: true)
        XCTAssertTrue(empty.contains("save_memory"))
        XCTAssertFalse(empty.contains("save_space_memory"))

        let briefless = SystemPromptBuilder.build(agent: agent, workspace: "/ws", memories: [],
                                                  space: SpacePromptContext(name: "Northwind", brief: "  ", memories: []))
        XCTAssertTrue(briefless.contains("## Client: Northwind\nYou work for Northwind."))
        XCTAssertFalse(briefless.contains("## What you know about"))
    }

    func testSystemPromptSkillsForNonClaudeProviders() {
        let agent = Agent(name: "Coder", provider: .codex, workspaceDir: "/ws")
        let text = SystemPromptBuilder.build(agent: agent, workspace: "/ws", memories: [], toolServerAvailable: true,
                                             skills: [("Code Review", "# Code Review\nRead the whole change.")])
        XCTAssertTrue(text.contains("## Skills\nUse the matching skill when a request fits it.\n### Code Review\n# Code Review"))
        XCTAssertFalse(text.contains("save_memory"), "only Claude runs get the tool server")
    }

    func testRunAssemblesSpaceSkillsAndToolServer() async throws {
        // The fake Claude reports the prompt pieces, its MCP config and the skill files it can see.
        let cli = tempDir.appendingPathComponent("claude")
        try #"""
            #!/bin/sh
            [ "$1" = "--version" ] && echo "fake 1.0" && exit 0
            sys=""; mcp=""
            while [ $# -gt 0 ]; do
              case "$1" in
                --append-system-prompt) sys="$2"; shift ;;
                --mcp-config) mcp="$2"; shift ;;
              esac
              shift
            done
            printf '%s' "$sys" > sys.txt
            printf '%s' "$mcp" > mcp.json
            skills=$(ls .claude/skills | tr '\n' ',')
            printf '{"type":"result","result":"skills=%s","usage":{}}\n' "$skills"
            """#.write(to: cli, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: cli.path)

        let db = try makeDatabase()
        let space = try db.createSpace(name: "Acme Corp", brief: "Acme sells field-service software.")
        _ = try db.addMemory(spaceId: space.id, text: "Ship on Thursdays.")
        let agent = try db.createAgent(name: "Researcher", spaceId: space.id)
        _ = try db.addMemory(agentId: agent.id, text: "Likes tables.")
        let review = try XCTUnwrap(db.installCatalogSkill(slug: "code-review"))
        let brief = try XCTUnwrap(db.installCatalogSkill(slug: "research-brief"))
        try db.setSkillAssigned(true, agentId: agent.id, skillId: review.id)
        try db.setSkillAssigned(true, agentId: agent.id, skillId: brief.id)
        let thread = try db.createThread(agentId: agent.id)
        let queue = RunQueue(database: db, detector: ProviderDetector(overrides: [.claude: cli.path]),
                             secrets: MemorySecretStore(),
                             toolServer: ToolServerLaunch(executable: "/Applications/Crewbase.app/Contents/MacOS/Crewbase"))
        let result = try await queue.send(agentId: agent.id, threadId: thread.id, text: "hi")
        XCTAssertEqual(result.status, .done)
        XCTAssertEqual(result.text, "skills=code-review,research-brief,")

        let ws = URL(fileURLWithPath: agent.workspaceDir)
        let system = try String(contentsOf: ws.appendingPathComponent("sys.txt"), encoding: .utf8)
        XCTAssertTrue(system.contains("## Client: Acme Corp\nAcme sells field-service software."))
        XCTAssertTrue(system.contains("## What you know about Acme Corp\n- Ship on Thursdays."))
        XCTAssertTrue(system.contains("- Likes tables."))
        XCTAssertTrue(system.contains("save_space_memory"))

        let mcp = try JSONSerialization.jsonObject(with: Data(contentsOf: ws.appendingPathComponent("mcp.json"))) as? [String: Any]
        let server = (mcp?["mcpServers"] as? [String: Any])?["crewbase"] as? [String: Any]
        XCTAssertEqual(server?["command"] as? String, "/Applications/Crewbase.app/Contents/MacOS/Crewbase")
        XCTAssertEqual(server?["args"] as? [String], ["--mcp-server"])
        XCTAssertEqual((server?["env"] as? [String: String])?["CREWBASE_AGENT_ID"], agent.id)

        let run = try await db.writer.read { try RunRecord.fetchOne($0) }
        XCTAssertEqual(run?.spaceId, space.id)
        XCTAssertEqual(run?.skills, ["Code Review", "Research Brief"])
    }

    // MARK: Workspace path rules and spaces

    func testWorkspacePathRules() throws {
        let db = try makeDatabase()
        let personal = try db.createAgent(name: "Daily Briefer")
        XCTAssertEqual(personal.workspaceDir, paths.workspaceRoot.appendingPathComponent("Personal/daily-briefer").path)
        XCTAssertNil(personal.spaceId)

        let acme = try db.createSpace(name: "Acme Corp")
        XCTAssertEqual(acme.slug, "acme-corp")
        XCTAssertTrue(FileManager.default.fileExists(atPath: paths.workspaceRoot.appendingPathComponent("acme-corp").path))
        let inSpace = try db.createAgent(name: "Daily Briefer", spaceId: acme.id)
        XCTAssertEqual(inSpace.workspaceDir, paths.workspaceRoot.appendingPathComponent("acme-corp/daily-briefer").path,
                       "the same agent name is fine in another folder")
        XCTAssertEqual(inSpace.spaceId, acme.id)

        // Reserved and duplicate slugs.
        XCTAssertEqual(try db.createSpace(name: "Personal").slug, "personal-2")
        XCTAssertEqual(try db.createSpace(name: "agents").slug, "agents-2")
        XCTAssertEqual(try db.createSpace(name: "ACME corp").slug, "acme-corp-2")
        XCTAssertEqual(try db.createSpace(name: "!!!").slug, "space")

        // A folder already on disk is never reused.
        let parent = paths.personalDir
        try FileManager.default.createDirectory(at: parent.appendingPathComponent("editor"), withIntermediateDirectories: true)
        XCTAssertEqual(try db.createAgent(name: "Editor").workspaceDir, parent.appendingPathComponent("editor-2").path)
        XCTAssertEqual(WorkspacePaths.claudeProjectFolder(for: "/Users/jo/Crewbase/acme-corp/editor"),
                       "-Users-jo-Crewbase-acme-corp-editor")
    }

    func testMoveAgentMovesFolderAndKeepsChatsAndMemories() throws {
        let db = try makeDatabase()
        let acme = try db.createSpace(name: "Acme")
        let northwind = try db.createSpace(name: "Northwind")
        let agent = try db.createAgent(name: "Planner", spaceId: acme.id)
        let oldDir = URL(fileURLWithPath: agent.workspaceDir)
        try "plan".write(to: oldDir.appendingPathComponent("plan.md"), atomically: true, encoding: .utf8)
        _ = try db.addMemory(agentId: agent.id, text: "Private fact")
        _ = try db.addMemory(spaceId: acme.id, text: "Acme fact")

        // One Claude session saved under the old folder, one missing.
        let config = tempDir.appendingPathComponent("claude-config")
        let oldProject = config.appendingPathComponent("projects/" + WorkspacePaths.claudeProjectFolder(for: oldDir.path))
        try FileManager.default.createDirectory(at: oldProject, withIntermediateDirectories: true)
        try "{}".write(to: oldProject.appendingPathComponent("kept.jsonl"), atomically: true, encoding: .utf8)
        var kept = try db.createThread(agentId: agent.id)
        kept.sessionId = "kept"
        var lost = try db.createThread(agentId: agent.id)
        lost.sessionId = "lost"
        try db.writer.write { [kept, lost] db in
            try kept.update(db)
            try lost.update(db)
        }
        try db.addUserMessage(threadId: kept.id, text: "hello")

        let moved = try db.moveAgent(id: agent.id, toSpace: northwind.id, claudeConfigDirs: [config])
        let newDir = paths.workspaceRoot.appendingPathComponent("northwind/planner")
        XCTAssertEqual(moved.workspaceDir, newDir.path)
        XCTAssertEqual(moved.spaceId, northwind.id)
        XCTAssertFalse(FileManager.default.fileExists(atPath: oldDir.path))
        XCTAssertEqual(try String(contentsOf: newDir.appendingPathComponent("plan.md"), encoding: .utf8), "plan")
        XCTAssertEqual(try db.agent(id: agent.id)?.workspaceDir, newDir.path)
        XCTAssertEqual(try db.messages(threadId: kept.id).count, 1, "chats stay")
        XCTAssertEqual(try db.memories(agentId: agent.id).map(\.text), ["Private fact"], "agent memories stay private")
        XCTAssertEqual(try db.spaceMemories(spaceId: acme.id).map(\.text), ["Acme fact"], "space memories stay with the space")
        XCTAssertEqual(try db.thread(id: kept.id)?.sessionId, "kept", "a copied session still resumes")
        XCTAssertNil(try db.thread(id: lost.id)?.sessionId, "a session that can't be found starts fresh")
        let newProject = config.appendingPathComponent("projects/" + WorkspacePaths.claudeProjectFolder(for: newDir.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: newProject.appendingPathComponent("kept.jsonl").path))

        // Back to Personal; a name clash there gets a suffix.
        try FileManager.default.createDirectory(at: paths.personalDir.appendingPathComponent("planner"),
                                                withIntermediateDirectories: true)
        let personal = try db.moveAgent(id: agent.id, toSpace: nil)
        XCTAssertNil(personal.spaceId)
        XCTAssertEqual(personal.workspaceDir, paths.personalDir.appendingPathComponent("planner-2").path)
        XCTAssertTrue(FileManager.default.fileExists(atPath: paths.personalDir.appendingPathComponent("planner-2/plan.md").path))
    }

    func testLegacyWorkspacesMoveToPersonal() throws {
        let db = try makeDatabase()
        let legacy = paths.legacyAgentsDir.appendingPathComponent("assistant")
        try FileManager.default.createDirectory(at: legacy, withIntermediateDirectories: true)
        try "notes".write(to: legacy.appendingPathComponent("notes.md"), atomically: true, encoding: .utf8)
        let agent = Agent(name: "Assistant", workspaceDir: legacy.path)
        try db.writer.write { try agent.insert($0) }

        try db.migrateLegacyWorkspaces(claudeConfigDirs: [])
        let moved = try XCTUnwrap(db.agent(id: agent.id))
        XCTAssertEqual(moved.workspaceDir, paths.personalDir.appendingPathComponent("assistant").path)
        XCTAssertTrue(FileManager.default.fileExists(atPath: paths.personalDir.appendingPathComponent("assistant/notes.md").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: paths.legacyAgentsDir.path), "the empty old folder goes away")

        // Running again changes nothing.
        try db.migrateLegacyWorkspaces(claudeConfigDirs: [])
        XCTAssertEqual(try db.agent(id: agent.id)?.workspaceDir, moved.workspaceDir)
    }

    func testDeleteSpaceOnlyWhenEmpty() throws {
        let db = try makeDatabase()
        let space = try db.createSpace(name: "Acme")
        let agent = try db.createAgent(name: "Helper", spaceId: space.id)
        XCTAssertThrowsError(try db.deleteSpace(id: space.id)) { error in
            XCTAssertEqual(error as? SpaceError, .notEmpty(1))
        }
        try db.moveAgent(id: agent.id, toSpace: nil)
        _ = try db.addMemory(spaceId: space.id, text: "Shared")
        try db.deleteSpace(id: space.id)
        XCTAssertNil(try db.space(id: space.id))
        XCTAssertTrue(try db.spaceMemories(spaceId: space.id).isEmpty)
    }

    func testSpaceDefaultAccountFallback() throws {
        let agent = Agent(name: "A", provider: .claude, workspaceDir: "/ws")
        let accounts = [Account(id: "sys", provider: .claude, label: "", isDefault: true),
                        Account(id: "client", provider: .claude, label: "Client", configDir: "/c")]
        XCTAssertEqual(AccountPool.select(agent: agent, accounts: accounts, poolingEnabled: false)?.id, "sys")
        XCTAssertEqual(AccountPool.select(agent: agent, accounts: accounts, poolingEnabled: false,
                                          spaceDefaultAccountId: "client")?.id, "client")
        var own = agent
        own.accountId = "sys"
        XCTAssertEqual(AccountPool.select(agent: own, accounts: accounts, poolingEnabled: false,
                                          spaceDefaultAccountId: "client")?.id, "sys", "the agent's own choice wins")

        let db = try makeDatabase()
        let space = try db.createSpace(name: "Acme")
        let id = newID()
        let dir = try db.makeAccountFolder(id: id)
        _ = try db.insertAccount(id: id, provider: .claude, configDir: dir.path, email: "client@example.com")
        try db.setSpaceDefaultAccount(spaceId: space.id, provider: .claude, accountId: id)
        let member = try db.createAgent(name: "Member", spaceId: space.id)
        XCTAssertEqual(try db.resolveAccount(for: member)?.id, id)
        let outsider = try db.createAgent(name: "Outsider")
        XCTAssertTrue(try XCTUnwrap(db.resolveAccount(for: outsider)).isSystem)
    }

    // MARK: Skills

    func testSkillFileSync() throws {
        let ws = tempDir.appendingPathComponent("ws")
        let review = Skill(slug: "code-review", name: "Code Review", summary: "Review code: bugs first.", body: "# Code Review\nRead it all.")
        let edit = Skill(slug: "plain-edit", name: "Plain Edit", summary: "Edit drafts", body: "---\nname: plain-edit\ndescription: x\n---\nBody")
        // A skill the person added by hand.
        let manual = SkillSync.skillsDir(workspace: ws).appendingPathComponent("my-own")
        try FileManager.default.createDirectory(at: manual, withIntermediateDirectories: true)
        try "mine".write(to: manual.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)

        try SkillSync.sync(workspace: ws, skills: [review, edit])
        let reviewFile = SkillSync.skillsDir(workspace: ws).appendingPathComponent("code-review/SKILL.md")
        XCTAssertEqual(try String(contentsOf: reviewFile, encoding: .utf8),
                       "---\nname: code-review\ndescription: \"Review code: bugs first.\"\n---\n\n# Code Review\nRead it all.\n")
        let editFile = SkillSync.skillsDir(workspace: ws).appendingPathComponent("plain-edit/SKILL.md")
        XCTAssertEqual(try String(contentsOf: editFile, encoding: .utf8), "---\nname: plain-edit\ndescription: x\n---\nBody\n")

        try SkillSync.sync(workspace: ws, skills: [edit])
        XCTAssertFalse(FileManager.default.fileExists(atPath: reviewFile.deletingLastPathComponent().path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: editFile.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: manual.appendingPathComponent("SKILL.md").path),
                      "hand-made skills are never removed")
        try SkillSync.sync(workspace: ws, skills: [])
        XCTAssertFalse(FileManager.default.fileExists(atPath: editFile.path))
    }

    func testCatalogInstallAndAssignment() throws {
        XCTAssertEqual(SkillCatalog.all.count, 10)
        XCTAssertEqual(Set(SkillCatalog.all.map(\.slug)).count, 10)
        let db = try makeDatabase()
        let agent = try db.createAgent(name: "Reviewer")
        let skill = try XCTUnwrap(db.installCatalogSkill(slug: "code-review"))
        XCTAssertEqual(try db.installCatalogSkill(slug: "code-review")?.id, skill.id, "installing twice keeps one copy")
        XCTAssertNil(try db.installCatalogSkill(slug: "nope"))
        XCTAssertEqual(skill.source, .marketplace)
        try db.setSkillAssigned(true, agentId: agent.id, skillId: skill.id)
        try db.setSkillAssigned(true, agentId: agent.id, skillId: skill.id)
        XCTAssertEqual(try db.assignedSkills(agentId: agent.id).map(\.slug), ["code-review"])
        XCTAssertEqual(try db.skillAgentCounts()[skill.id], 1)
        try db.setSkillAssigned(false, agentId: agent.id, skillId: skill.id)
        XCTAssertTrue(try db.assignedSkills(agentId: agent.id).isEmpty)
    }

    // MARK: Memory tools

    func testMemoryToolHandlers() throws {
        let db = try makeDatabase()
        let agent = try db.createAgent(name: "Helper")
        let other = try db.createAgent(name: "Other")
        let tools = MemoryTools(database: db, agentId: agent.id)
        XCTAssertEqual(tools.tools().map(\.name), ["save_memory", "list_memories", "forget_memory"])

        XCTAssertEqual(tools.call("list_memories", arguments: [:]).text, "No memories.")
        XCTAssertEqual(tools.call("save_memory", arguments: ["text": "  Prefers briefs under 200 words. "]), ToolReply("Saved."))
        XCTAssertTrue(tools.call("save_memory", arguments: ["text": " "]).isError)
        let saved = try XCTUnwrap(db.memories(agentId: agent.id).first)
        XCTAssertEqual(saved.text, "Prefers briefs under 200 words.")
        XCTAssertEqual(saved.savedBy, "Helper")
        XCTAssertEqual(tools.call("list_memories", arguments: [:]).text, "\(saved.id): Prefers briefs under 200 words.")

        // Not in a space: no shared memory.
        XCTAssertTrue(tools.call("save_space_memory", arguments: ["text": "x"]).isError)
        XCTAssertTrue(tools.call("nope", arguments: [:]).isError)

        // Another agent's memory can't be forgotten.
        _ = try db.addMemory(agentId: other.id, text: "Theirs")
        let theirs = try XCTUnwrap(db.memories(agentId: other.id).first)
        XCTAssertTrue(tools.call("forget_memory", arguments: ["id": theirs.id]).isError)
        XCTAssertEqual(try db.memories(agentId: other.id).count, 1)
        XCTAssertEqual(tools.call("forget_memory", arguments: ["id": saved.id]), ToolReply("Forgotten."))
        XCTAssertTrue(try db.memories(agentId: agent.id).isEmpty)

        // The per-agent limit.
        try db.setSetting(MemoryLimit.settingKey, 32)
        for i in 0..<32 { _ = try db.addMemory(agentId: agent.id, text: "Fact \(i)") }
        XCTAssertEqual(tools.call("save_memory", arguments: ["text": "One more"]).text,
                       "Memory is full (32). Ask the user which memory to forget.")
    }

    func testSpaceMemoryTool() throws {
        let db = try makeDatabase()
        let space = try db.createSpace(name: "Acme")
        let agent = try db.createAgent(name: "Writer", spaceId: space.id)
        let tools = MemoryTools(database: db, agentId: agent.id)
        XCTAssertEqual(tools.tools().map(\.name).last, "save_space_memory")
        XCTAssertEqual(tools.call("save_space_memory", arguments: ["text": "Fiscal year starts in February."]).text,
                       "Saved for everyone working for Acme.")
        let shared = try XCTUnwrap(db.spaceMemories(spaceId: space.id).first)
        XCTAssertNil(shared.agentId)
        XCTAssertEqual(shared.savedBy, "Writer")
        XCTAssertTrue(try db.memories(agentId: agent.id).isEmpty)
        let list = tools.call("list_memories", arguments: [:]).text
        XCTAssertTrue(list.contains("Shared about Acme"))
        XCTAssertTrue(list.contains("- Fiscal year starts in February."))
        XCTAssertTrue(tools.call("forget_memory", arguments: ["id": shared.id]).isError, "shared memories are edited in Space Settings")

        let mcp = ToolServer.mcpTool(MemoryTools.saveSpaceMemory)
        XCTAssertEqual(mcp.name, "save_space_memory")
        XCTAssertEqual(mcp.inputSchema.objectValue?["required"], .array([.string("text")]))
    }

    // MARK: Library and attachments

    func testLibraryScanAndUploads() throws {
        let db = try makeDatabase()
        let agent = try db.createAgent(name: "Writer")
        let ws = URL(fileURLWithPath: agent.workspaceDir)
        try "a".write(to: ws.appendingPathComponent("brief.md"), atomically: true, encoding: .utf8)
        try FileManager.default.createDirectory(at: ws.appendingPathComponent(".claude/skills/x"), withIntermediateDirectories: true)
        try "hidden".write(to: ws.appendingPathComponent(".claude/skills/x/SKILL.md"), atomically: true, encoding: .utf8)
        try "h".write(to: ws.appendingPathComponent(".secret"), atomically: true, encoding: .utf8)

        let source = tempDir.appendingPathComponent("report.pdf")
        try "pdf".write(to: source, atomically: true, encoding: .utf8)
        XCTAssertEqual(try LibraryScanner.copyIntoUploads([source], workspace: ws), ["uploads/report.pdf"])
        XCTAssertEqual(try LibraryScanner.copyIntoUploads([source], workspace: ws), ["uploads/report 2.pdf"])

        let files = LibraryScanner.scan(agents: [agent])
        XCTAssertEqual(Set(files.map(\.relativePath)), ["brief.md", "uploads/report.pdf", "uploads/report 2.pdf"])
        XCTAssertEqual(files.filter(\.isUpload).count, 2)
        XCTAssertEqual(files.first { $0.name == "report.pdf" }?.folder, "uploads")
        XCTAssertTrue(files.allSatisfy { $0.agentId == agent.id })

        let note = LibraryScanner.attachmentNote(["uploads/report.pdf"], workspace: "/ws")
        XCTAssertEqual(note, "\n\nAttached files (copied into your workspace):\n- /ws/uploads/report.pdf")
    }

    // MARK: Run errors

    func testFriendlyRunErrors() {
        let gemini = """
            An unexpected critical error occurred:IneligibleTierError: This client is no longer supported for Gemini Code Assist for individuals. To continue using Gemini, please migrate.
                at throwIneligibleOrProjectIdError (file:///opt/homebrew/lib/chunk.js:307474:11)
                at process.processTicksAndRejections (node:internal/process/task_queues:105:5)
            """
        XCTAssertEqual(RunErrorSummary.summarize(provider: .gemini, error: gemini),
                       "Gemini stopped with an error: This client is no longer supported for Gemini Code Assist for individuals.")
        XCTAssertEqual(RunErrorSummary.summarize(provider: .claude, error: "Invalid API key · Please run /login"),
                       "Claude isn't signed in. Check the account in Settings › Providers.")
        XCTAssertEqual(RunErrorSummary.summarize(provider: .codex, error: "line one\nfatal: broken"),
                       "ChatGPT stopped with an error: broken")
        XCTAssertEqual(RunErrorSummary.summarize(provider: .opencode, error: "something odd"),
                       "OpenCode stopped with an error: something odd")
        XCTAssertLessThanOrEqual(RunErrorSummary.summarize(provider: .claude, error: String(repeating: "x", count: 400)).count,
                                 RunErrorSummary.maxLength)
    }

    func testFailedRunStoresShortErrorAndDetails() async throws {
        let cli = tempDir.appendingPathComponent("gemini")
        try """
            #!/bin/sh
            [ "$1" = "--version" ] && echo "fake 1.0" && exit 0
            echo 'Error: quota exceeded for this project' >&2
            echo '    at run (file:///x.js:1:1)' >&2
            exit 1
            """.write(to: cli, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: cli.path)
        let db = try makeDatabase()
        let agent = try db.createAgent(name: "G", provider: .gemini)
        let thread = try db.createThread(agentId: agent.id)
        let queue = RunQueue(database: db, detector: ProviderDetector(overrides: [.gemini: cli.path]), secrets: MemorySecretStore())
        let result = try await queue.send(agentId: agent.id, threadId: thread.id, text: "hi")
        XCTAssertEqual(result.status, .error)
        let reply = try XCTUnwrap(db.messages(threadId: thread.id).last)
        XCTAssertEqual(reply.meta.error, "Gemini hit a usage limit. Try again later or switch accounts.")
        XCTAssertTrue(reply.meta.errorDetail?.contains("at run (file:///x.js:1:1)") == true)
    }
}
