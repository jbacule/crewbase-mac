import GRDB
import XCTest
@testable import CrewbaseCore

/// Phase 11: agent settings — the migration, backup models, Steer, folders, new chats, Notify Me,
/// chat color, the channel name prefix and Duplicate Agent.
final class AgentSettingsTests: XCTestCase {
    var tempDir: URL!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("crewbase-agent-settings-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tempDir)
    }

    var paths: AppPaths {
        AppPaths(supportDir: tempDir.appendingPathComponent("Support"), workspaceRoot: tempDir.appendingPathComponent("Crewbase"))
    }

    private func makeDatabase() throws -> AppDatabase { try AppDatabase.inMemory(paths: paths) }

    // MARK: Migration

    func testMigrationAddsAgentSettingColumnsWithDefaults() throws {
        let queue = try DatabaseQueue()
        try AppDatabase.migrator.migrate(queue, upTo: "v8-chat-list-flags")
        try queue.write { db in
            try db.execute(sql: """
                INSERT INTO agent (id, name, model, workspaceDir, createdAt, updatedAt) VALUES ('a1', 'Ann', 'm', '/tmp/a', 1, 1);
                INSERT INTO agent (id, name, model, workspaceDir, createdAt, updatedAt, muted) VALUES ('a2', 'Bo', 'm', '/tmp/b', 1, 1, 1);
                """)
        }
        let db = try AppDatabase(writer: queue, paths: paths)
        try db.writer.read { db in
            let names = Set(try db.columns(in: "agent").map(\.name))
            XCTAssertTrue(names.isSuperset(of: ["chatColor", "backupModels", "askBeforeSwitching", "whileWorking",
                                                "extraFolders", "excludedFolders", "autoNewChat", "showPlanFirst",
                                                "notifyLevel"]))
            let ann = try XCTUnwrap(Agent.fetchOne(db, key: "a1"))
            XCTAssertNil(ann.chatColor)
            XCTAssertEqual(ann.backupModels, [])
            XCTAssertTrue(ann.askBeforeSwitching)
            XCTAssertEqual(ann.whileWorking, .default)
            XCTAssertEqual(ann.extraFolders, [])
            XCTAssertFalse(ann.autoNewChat)
            XCTAssertFalse(ann.showPlanFirst)
            XCTAssertEqual(ann.notifyLevel, .all)
            XCTAssertEqual(try Agent.fetchOne(db, key: "a2")?.notifyLevel, .nothing, "a muted agent keeps posting nothing")
        }
        // The JSON columns round-trip.
        var ann = try XCTUnwrap(db.agent(id: "a1"))
        ann.backupModels = [BackupModel(provider: .codex, model: "gpt-6-luna"),
                            BackupModel(provider: .claude, model: "claude-haiku-5-5", accountId: "acc")]
        ann.extraFolders = ["/tmp/x"]
        ann.excludedFolders = ["/tmp/secret"]
        ann.chatColor = "#60A5FA"
        ann.whileWorking = .steer
        ann.notifyLevel = .needsMe
        try db.updateAgentSettings(ann)
        let saved = try XCTUnwrap(db.agent(id: "a1"))
        XCTAssertEqual(saved.backupModels, ann.backupModels)
        XCTAssertEqual(saved.extraFolders, ["/tmp/x"])
        XCTAssertEqual(saved.excludedFolders, ["/tmp/secret"])
        XCTAssertEqual(saved.chatColor, "#60A5FA")
        XCTAssertEqual(saved.whileWorking, .steer)
        XCTAssertEqual(saved.notifyLevel, .needsMe)
        XCTAssertFalse(saved.muted)
    }

    func testMuteAndNotifyNothingStayInStep() throws {
        let db = try makeDatabase()
        var ann = try db.createAgent(name: "Ann")
        try db.setAgentMuted(true, agentId: ann.id)
        XCTAssertEqual(try db.agent(id: ann.id)?.notifyLevel, .nothing)
        try db.setAgentMuted(false, agentId: ann.id)
        XCTAssertEqual(try db.agent(id: ann.id)?.notifyLevel, .all)
        ann.notifyLevel = .nothing
        try db.updateAgentSettings(ann)
        XCTAssertEqual(try db.agent(id: ann.id)?.muted, true)
    }

    // MARK: Backup models

    private func account(_ id: String, _ provider: ProviderID, utilization: Double? = nil, resetsAt: Int64? = nil,
                         isDefault: Bool = false, system: Bool = false) -> Account {
        let snapshot = utilization.map {
            RateLimitSnapshot(windows: [RateLimitSnapshot.fiveHour: RateLimitWindow(utilization: $0, resetsAt: resetsAt)])
        }
        return Account(id: id, provider: provider, label: id, configDir: system ? nil : "/tmp/\(id)",
                       isDefault: isDefault, rateLimit: snapshot, createdAt: 1)
    }

    private var now: Date { Date(timeIntervalSince1970: 1_800_000_000) }

    private func agentWithBackups(ask: Bool = true) -> Agent {
        var agent = Agent(name: "Researcher", provider: .claude, model: "claude-sonnet-5-5", accountId: "personal",
                          workspaceDir: "/ws/r")
        agent.askBeforeSwitching = ask
        agent.backupModels = [
            BackupModel(provider: .claude, model: "claude-sonnet-5-5", accountId: "studio"),
            BackupModel(provider: .codex, model: "gpt-6-luna"),
        ]
        return agent
    }

    private var accounts: [Account] {
        [account("personal", .claude, utilization: 1.0, resetsAt: 1_800_007_800, system: true),
         account("studio", .claude, utilization: 0.2), account("mac-codex", .codex, isDefault: true, system: true)]
    }

    private func context(_ agent: Agent, kind: RunFailureKind = .usageLimit, text: Bool = false,
                         source: ThreadSource = .chat, accounts: [Account]? = nil,
                         installed: Set<ProviderID> = [.claude, .codex], resetsAt: Int64? = 1_800_007_800) -> BackupContext {
        BackupContext(agent: agent, kind: kind, producedText: text, source: source, accounts: accounts ?? self.accounts,
                      installed: installed, failingAccountId: "personal", resetsAt: resetsAt, now: now)
    }

    func testLimitBeforeAnyTextAsksWithEveryAvailableBackup() {
        XCTAssertEqual(BackupPolicy.decide(context(agentWithBackups())), .ask(options: [0, 1]))
    }

    func testAskOffSwitchesToFirstBackupUntilTheReset() {
        XCTAssertEqual(BackupPolicy.decide(context(agentWithBackups(ask: false))),
                       .switchTo(index: 0, until: 1_800_007_800 * 1000))
    }

    func testLimitAfterTextOrOutsideChatSwitchesEvenWhenAskIsOn() {
        let expected = BackupDecision.switchTo(index: 0, until: 1_800_007_800 * 1000)
        XCTAssertEqual(BackupPolicy.decide(context(agentWithBackups(), text: true)), expected)
        XCTAssertEqual(BackupPolicy.decide(context(agentWithBackups(), source: .task)), expected)
        XCTAssertEqual(BackupPolicy.decide(context(agentWithBackups(), source: .channel)), expected)
    }

    func testFirstBackupWhoseAccountIsUnderNinetyPercentWins() {
        var list = accounts
        list[1] = account("studio", .claude, utilization: 0.95)
        XCTAssertEqual(BackupPolicy.decide(context(agentWithBackups(ask: false), accounts: list)),
                       .switchTo(index: 1, until: 1_800_007_800 * 1000))
        // Exactly 90% counts as full, like Pool Accounts.
        list[1] = account("studio", .claude, utilization: 0.9)
        XCTAssertEqual(BackupPolicy.available(context(agentWithBackups(), accounts: list)), [1])
    }

    func testBackupsOnTheLimitedAccountOrNotInstalledAreSkipped() {
        var agent = agentWithBackups(ask: false)
        // Same account as the one that hit its limit.
        agent.backupModels.insert(BackupModel(provider: .claude, model: "claude-haiku-5-5", accountId: "personal"), at: 0)
        XCTAssertEqual(BackupPolicy.available(context(agent)), [1, 2])
        XCTAssertEqual(BackupPolicy.available(context(agent, installed: [.claude])), [1])
        XCTAssertEqual(BackupPolicy.decide(context(agent, installed: [])), .none)
        // A provider error doesn't rule out the account itself (unless it is over 90%).
        var list = accounts
        list[0] = account("personal", .claude, utilization: 0.3, system: true)
        XCTAssertEqual(BackupPolicy.available(context(agent, kind: .providerError, accounts: list)), [0, 1, 2])
        XCTAssertEqual(BackupPolicy.available(context(agent, kind: .providerError)), [1, 2])
    }

    func testOtherErrorsAndNoBackupsDoNothing() {
        XCTAssertEqual(BackupPolicy.decide(context(agentWithBackups(), kind: .other)), .none)
        var agent = agentWithBackups()
        agent.backupModels = []
        XCTAssertEqual(BackupPolicy.decide(context(agent)), .none)
    }

    func testReturnTimeIsTheResetOrTenMinutesAfterAProviderError() {
        let nowMs: Int64 = 1_800_000_000_000
        XCTAssertEqual(BackupPolicy.returnTime(kind: .usageLimit, resetsAt: 1_800_007_800, now: now), 1_800_007_800_000)
        XCTAssertEqual(BackupPolicy.returnTime(kind: .providerError, resetsAt: 1_800_007_800, now: now), nowMs + 600_000)
        XCTAssertEqual(BackupPolicy.returnTime(kind: .usageLimit, resetsAt: nil, now: now), nowMs + 600_000)
        XCTAssertEqual(BackupPolicy.returnTime(kind: .usageLimit, resetsAt: 1_700_000_000, now: now), nowMs + 600_000,
                       "a reset in the past")
        XCTAssertEqual(BackupPolicy.decide(context(agentWithBackups(ask: false), kind: .providerError)),
                       .switchTo(index: 0, until: nowMs + 600_000))
    }

    func testFailureClassificationAndLimitDetails() {
        XCTAssertEqual(RunFailure.classify("Claude AI usage limit reached|1800007800"), .usageLimit)
        XCTAssertEqual(RunFailure.classify("5-hour limit reached ∙ resets 3pm"), .usageLimit)
        XCTAssertEqual(RunFailure.classify("stream error: unexpected status 429 Too Many Requests"), .usageLimit)
        XCTAssertEqual(RunFailure.classify("API Error: 529 {\"type\":\"overloaded_error\"}"), .providerError)
        XCTAssertEqual(RunFailure.classify("Not logged in · Please run /login"), .other)
        XCTAssertEqual(RunFailure.resetTime(in: "Claude AI usage limit reached|1800007800"), 1_800_007_800)
        XCTAssertNil(RunFailure.resetTime(in: "usage limit reached"))
        XCTAssertEqual(RunFailure.window(in: "5-hour limit reached|1"), RateLimitSnapshot.fiveHour)
        XCTAssertEqual(RunFailure.window(in: "Weekly limit reached"), RateLimitSnapshot.sevenDay)
        let full = RunFailure.fullWindow(accounts[0].rateLimit, now: now)
        XCTAssertEqual(full?.key, RateLimitSnapshot.fiveHour)
        XCTAssertEqual(full?.resetsAt, 1_800_007_800)
        XCTAssertEqual(LimitNotice(provider: .claude, model: "m", window: "five_hour", resetsAt: nil, options: []).windowLabel,
                       "5-hour limit")
        XCTAssertEqual(RunErrorSummary.summarize(provider: .claude, error: "5-hour limit reached|1800007800"),
                       "Claude hit a usage limit. Try again later or switch accounts.")
    }

    func testRunningOnABackupKeepsTheSetupAndSwapsTheModel() {
        var agent = agentWithBackups()
        agent.effort = "xhigh"
        agent.instructions = "Be brief."
        let backup = agent.running(on: agent.backupModels[1])
        XCTAssertEqual(backup.provider, .codex)
        XCTAssertEqual(backup.model, "gpt-6-luna")
        XCTAssertNil(backup.accountId)
        XCTAssertEqual(backup.effort, "medium", "efforts are kept valid for the backup's provider")
        XCTAssertEqual(backup.instructions, "Be brief.")
        XCTAssertEqual(backup.id, agent.id)
        XCTAssertTrue(BackupPolicy.continuationNote(fromModel: "Sonnet 5.5", kind: .usageLimit, partial: false)
            .contains("Sonnet 5.5 hit its usage limit before answering"))
    }

    func testActiveBackupIsSavedAndClearedWhenItEnds() throws {
        let db = try makeDatabase()
        let backup = ActiveBackup(backup: BackupModel(provider: .codex, model: "gpt-6-luna"), until: 2_000,
                                  kind: .usageLimit, sessions: ["t1": "s1"])
        try db.setActiveBackup(backup, agentId: "a1")
        XCTAssertEqual(try db.activeBackup(agentId: "a1", now: 1_000), backup)
        XCTAssertNil(try db.activeBackup(agentId: "a1", now: 2_000), "the agent goes back to its own model")
        XCTAssertNil(try db.setting(SettingKey.activeBackup("a1"), as: ActiveBackup.self))
    }

    // MARK: While Working

    func testSteerPromptAndWhileWorkingDefault() {
        XCTAssertEqual(SteerPrompt.build("  Also cover pricing. \n"),
                       "(The person added this while you were working:)\nAlso cover pricing.")
        XCTAssertEqual(WhileWorking.default.resolved(appDefault: nil), .queue)
        XCTAssertEqual(WhileWorking.default.resolved(appDefault: .steer), .steer)
        XCTAssertEqual(WhileWorking.queue.resolved(appDefault: .steer), .queue)
        XCTAssertEqual(WhileWorking.steer.resolved(appDefault: .queue), .steer)
    }

    // MARK: Folders

    private func folderAgent(_ provider: ProviderID, permission: Permission = .standard) -> Agent {
        var agent = Agent(name: "Ann", provider: provider, permission: permission, workspaceDir: "/ws/ann")
        agent.extraFolders = ["/data/clients/", "/ws/ann"]
        agent.excludedFolders = ["/data/clients/private"]
        return agent
    }

    private func input(_ agent: Agent, resume: String? = nil) -> RunCommandInput {
        let added = FolderAccess.addedDirectories(shared: "/home/Crewbase/Shared", extra: agent.extraFolders,
                                                  workspace: agent.workspaceDir)
        return RunCommandInput(agent: agent, prompt: "hi", systemPrompt: "sys", resumeId: resume, workspace: agent.workspaceDir,
                               addedDirs: added, excludedDirs: agent.excludedFolders)
    }

    private func values(after flag: String, in args: [String]) -> [String] {
        args.indices.filter { args[$0] == flag }.map { args[$0 + 1] }
    }

    func testClaudeGetsAddDirsAndDenyRulesForExcludedFolders() {
        let args = CommandBuilder.arguments(for: input(folderAgent(.claude)))
        XCTAssertEqual(values(after: "--add-dir", in: args), ["/home/Crewbase/Shared", "/data/clients"],
                       "Shared first, trailing slash dropped, the workspace itself not repeated")
        let deny = args.firstIndex(of: "--disallowedTools").map { Array(args[($0 + 1)...].prefix(3)) }
        XCTAssertEqual(deny, ["Read(//data/clients/private/**)", "Edit(//data/clients/private/**)",
                              "Write(//data/clients/private/**)"])
        // Full access keeps the deny rules.
        let full = CommandBuilder.arguments(for: input(folderAgent(.claude, permission: .full)))
        XCTAssertTrue(full.contains("--disallowedTools"))
        XCTAssertTrue(full.contains("Read(//data/clients/private/**)"))
        // No folders, no flags.
        let plain = CommandBuilder.arguments(for: RunCommandInput(agent: Agent(name: "B", workspaceDir: "/ws/b"), prompt: "p",
                                                                  systemPrompt: "s", resumeId: nil, workspace: "/ws/b"))
        XCTAssertFalse(plain.contains("--add-dir"))
        XCTAssertFalse(plain.contains("--disallowedTools"))
    }

    func testCodexGetsAddDirsOnTheFirstTurnAndWritableRootsOnResume() {
        let first = CommandBuilder.arguments(for: input(folderAgent(.codex)))
        XCTAssertEqual(values(after: "--add-dir", in: first), ["/home/Crewbase/Shared", "/data/clients"])
        XCTAssertLessThan(first.firstIndex(of: "--add-dir") ?? 99, first.count - 1, "flags come before the prompt")
        XCTAssertFalse(first.contains("--disallowedTools"))
        let resumed = CommandBuilder.arguments(for: input(folderAgent(.codex), resume: "sess-1"))
        XCTAssertFalse(resumed.contains("--add-dir"), "`codex exec resume` has no --add-dir")
        XCTAssertTrue(resumed.contains("sandbox_workspace_write.writable_roots=[\"/home/Crewbase/Shared\",\"/data/clients\"]"))
        XCTAssertEqual(Array(resumed.suffix(2)), ["sess-1", "hi"])
        let fullResume = CommandBuilder.arguments(for: input(folderAgent(.codex, permission: .full), resume: "sess-1"))
        XCTAssertFalse(fullResume.contains { $0.contains("writable_roots") })
    }

    func testSystemPromptListsFoldersExclusionsAndThePlanRule() {
        var agent = folderAgent(.claude)
        agent.showPlanFirst = true
        let prompt = SystemPromptBuilder.build(agent: agent, workspace: agent.workspaceDir, memories: [],
                                               sharedFolder: "/home/Crewbase/Shared")
        XCTAssertTrue(prompt.contains("shared folder /home/Crewbase/Shared"))
        XCTAssertTrue(prompt.contains("You may also use these folders: /data/clients."))
        XCTAssertTrue(prompt.contains("Off-limits: never read, list, search or change anything in these folders, even if asked: /data/clients/private."))
        XCTAssertTrue(prompt.contains("post a short numbered plan and wait for the user's go-ahead"))
        agent.showPlanFirst = false
        agent.excludedFolders = []
        let plain = SystemPromptBuilder.build(agent: agent, workspace: agent.workspaceDir, memories: [])
        XCTAssertFalse(plain.contains("Off-limits"))
        XCTAssertFalse(plain.contains("numbered plan"))
    }

    func testSharedIsReservedAsASpaceFolder() {
        XCTAssertEqual(WorkspacePaths.spaceSlug(for: "Shared", existing: []), "shared-2")
        XCTAssertEqual(paths.sharedDir.lastPathComponent, "Shared")
    }

    // MARK: Agent Starts New Chats

    func testNewChatStartsAboveOneHundredFiftyThousandInputPlusCacheTokens() {
        var run = RunRecord(agentId: "a", threadId: "t", source: .chat, provider: .claude, model: "m")
        run.inputTokens = 100_000
        run.cacheRead = 50_000
        XCTAssertEqual(NewChatPolicy.contextTokens(run), 150_000)
        XCTAssertFalse(NewChatPolicy.shouldStartNewChat(enabled: true, lastRun: run), "exactly the threshold stays")
        run.cacheRead = 50_001
        XCTAssertTrue(NewChatPolicy.shouldStartNewChat(enabled: true, lastRun: run))
        XCTAssertFalse(NewChatPolicy.shouldStartNewChat(enabled: false, lastRun: run))
        XCTAssertFalse(NewChatPolicy.shouldStartNewChat(enabled: true, lastRun: nil))
    }

    func testNewChatKeepsMessagesUnderADividerAndDeleteHistoryForgets() throws {
        let db = try makeDatabase()
        let ann = try db.createAgent(name: "Ann")
        let thread = try db.createThread(agentId: ann.id)
        try db.addUserMessage(threadId: thread.id, text: "hello")
        try db.writer.write { db in
            try db.execute(sql: "UPDATE thread SET sessionId = 's1' WHERE id = ?", arguments: [thread.id])
            var run = RunRecord(agentId: ann.id, threadId: thread.id, source: .chat, provider: .claude, model: "m",
                                inputTokens: 160_000, startedAt: 5)
            run.finishedAt = 6
            try run.insert(db)
        }
        XCTAssertEqual(try db.lastRun(threadId: thread.id)?.inputTokens, 160_000)
        try db.startNewChat(threadId: thread.id, divider: NewChatPolicy.dividerText)
        XCTAssertNil(try db.thread(id: thread.id)?.sessionId)
        let messages = try db.messages(threadId: thread.id)
        XCTAssertEqual(messages.map(\.role), [.user, .system])
        XCTAssertEqual(messages.last?.content, "Started a new chat to keep things fast")
        // The divider doesn't become the row preview.
        let summary = try XCTUnwrap(db.writer.read { try AppDatabase.fetchAgentSummaries($0) }.first { $0.id == ann.id })
        XCTAssertEqual(summary.lastMessage, "hello")

        try db.deleteChatHistory(threadId: thread.id)
        XCTAssertTrue(try db.messages(threadId: thread.id).isEmpty)
        XCTAssertNil(try db.thread(id: thread.id)?.sessionId)
    }

    // MARK: Notify Me

    func testNotifyLevelsDecideWhichEventsPost() {
        let events: [NotifyEvent] = [.reply("Done."), .reply("Want me to send it?"), .taskNeedsYou, .taskFailed,
                                     .routineFailed, .approval]
        XCTAssertEqual(events.map { NotifyPolicy.shouldNotify(.all, $0) }, [true, true, true, true, true, true])
        XCTAssertEqual(events.map { NotifyPolicy.shouldNotify(.needsMe, $0) }, [false, true, true, false, false, true])
        XCTAssertEqual(events.map { NotifyPolicy.shouldNotify(.nothing, $0) }, [false, false, false, false, false, false])
    }

    func testRepliesEndingInAQuestion() {
        XCTAssertTrue(NotifyPolicy.endsWithQuestion("Here's the draft.\n\nShould I send it?"))
        XCTAssertTrue(NotifyPolicy.endsWithQuestion("Which one do you prefer? 🙂\n"))
        XCTAssertTrue(NotifyPolicy.endsWithQuestion("**Ready to go?**"))
        XCTAssertTrue(NotifyPolicy.endsWithQuestion("Shall I continue?\")"))
        XCTAssertFalse(NotifyPolicy.endsWithQuestion("Is it done? Yes, it's done."))
        XCTAssertFalse(NotifyPolicy.endsWithQuestion("Done."))
        XCTAssertFalse(NotifyPolicy.endsWithQuestion(""))
    }

    // MARK: Chat Color

    func testChatColorTextKeepsContrast() {
        for swatch in ChatColor.swatches {
            let text = ChatColor.textColor(on: swatch.hex)
            XCTAssertGreaterThanOrEqual(ChatColor.contrast(swatch.hex, text), 4.5, swatch.name)
        }
        XCTAssertEqual(ChatColor.textColor(on: "#FBBF24"), ChatColor.darkText)
        XCTAssertEqual(ChatColor.textColor(on: "#1F3B37"), ChatColor.lightText)
        XCTAssertEqual(ChatColor.swatches.count, 12)
        XCTAssertEqual(ChatColor.name("#60a5fa"), "Blue")
        XCTAssertEqual(ChatColor.name(nil), "None")
        XCTAssertEqual(ChatColor.normalizedHex("abc"), "#AABBCC")
        XCTAssertEqual(ChatColor.normalizedHex(" #12ab9f "), "#12AB9F")
        XCTAssertNil(ChatColor.normalizedHex("#12ab9"))
        XCTAssertNil(ChatColor.normalizedHex("zzzzzz"))
    }

    // MARK: Channel replies (7.3.5)

    func testChannelRepliesDropTheAgentsOwnNamePrefix() {
        XCTAssertEqual(ChannelReplyText.stripNamePrefix("Juno: Here's my take.", name: "Juno"), "Here's my take.")
        XCTAssertEqual(ChannelReplyText.stripNamePrefix("**Juno:** Here's my take.", name: "Juno"), "Here's my take.")
        XCTAssertEqual(ChannelReplyText.stripNamePrefix("**Juno**: Here's my take.", name: "Juno"), "Here's my take.")
        XCTAssertEqual(ChannelReplyText.stripNamePrefix("juno:\nLine one\nLine two", name: "Juno"), "Line one\nLine two")
        XCTAssertEqual(ChannelReplyText.stripNamePrefix("Pip Writer: Done.", name: "Pip Writer"), "Done.")
        XCTAssertEqual(ChannelReplyText.stripNamePrefix("Pip: Juno is right.", name: "Juno"), "Pip: Juno is right.")
        XCTAssertEqual(ChannelReplyText.stripNamePrefix("Note: Juno: x", name: "Juno"), "Note: Juno: x")
        XCTAssertEqual(ChannelReplyText.stripNamePrefix("Juno:", name: "Juno"), "Juno:", "nothing left keeps the text")
    }

    // MARK: Duplicate Agent

    func testDuplicateCopiesTheAgentSettings() throws {
        let db = try makeDatabase()
        var ann = try db.createAgent(name: "Ann")
        ann.chatColor = "#F472B6"
        ann.backupModels = [BackupModel(provider: .codex, model: "gpt-6-luna")]
        ann.askBeforeSwitching = false
        ann.whileWorking = .steer
        ann.extraFolders = ["/data/a"]
        ann.excludedFolders = ["/data/a/private"]
        ann.autoNewChat = true
        ann.showPlanFirst = true
        ann.notifyLevel = .needsMe
        try db.updateAgentSettings(ann)
        let copy = try XCTUnwrap(db.duplicateAgent(id: ann.id))
        let saved = try XCTUnwrap(db.agent(id: copy.id))
        XCTAssertEqual(saved.chatColor, "#F472B6")
        XCTAssertEqual(saved.backupModels, ann.backupModels)
        XCTAssertFalse(saved.askBeforeSwitching)
        XCTAssertEqual(saved.whileWorking, .steer)
        XCTAssertEqual(saved.extraFolders, ["/data/a"])
        XCTAssertEqual(saved.excludedFolders, ["/data/a/private"])
        XCTAssertTrue(saved.autoNewChat)
        XCTAssertTrue(saved.showPlanFirst)
        XCTAssertEqual(saved.notifyLevel, .needsMe)
    }
}
