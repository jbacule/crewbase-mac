import GRDB
import XCTest
@testable import CrewbaseCore

/// Phase 10: channels, routing through mentions and the lead, channel prompts, chat list filter and sort,
/// main chat and side threads, row flags and the thread tools.
final class ChannelTests: XCTestCase {
    var tempDir: URL!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("crewbase-channels-\(UUID().uuidString)")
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

    private func members(_ names: String...) -> [ChannelMemberInfo] {
        names.map { ChannelMemberInfo(id: $0.lowercased().replacingOccurrences(of: " ", with: "-"), name: $0) }
    }

    // MARK: Migration

    func testMigrationKeepsMemoriesAndAddsChannelTables() throws {
        let queue = try DatabaseQueue()
        try AppDatabase.migrator.migrate(queue, upTo: "v6-workflows")
        try queue.write { db in
            try db.execute(sql: """
                INSERT INTO agent (id, name, model, workspaceDir, createdAt, updatedAt) VALUES ('a1', 'Ann', 'm', '/tmp/a', 1, 1);
                INSERT INTO space (id, name, slug, createdAt, updatedAt) VALUES ('s1', 'Acme', 'acme', 1, 1);
                INSERT INTO memory (id, agentId, text, createdAt) VALUES ('m1', 'a1', 'Likes tea', 1);
                INSERT INTO memory (id, spaceId, text, savedBy, createdAt) VALUES ('m2', 's1', 'Ships Thursdays', 'Ann', 2);
                INSERT INTO thread (id, agentId, title, source, createdAt, updatedAt) VALUES ('t1', 'a1', 'Old', 'chat', 1, 1);
                """)
        }
        let db = try AppDatabase(writer: queue, paths: paths)
        try db.writer.read { db in
            for table in ["channel", "channelMember", "channelMessage"] {
                XCTAssertTrue(try db.tableExists(table), table)
            }
            XCTAssertTrue(try db.columns(in: "thread").contains { $0.name == "channelId" })
            XCTAssertTrue(try db.columns(in: "memory").contains { $0.name == "channelId" })
            for table in ["agent", "channel"] {
                let names = Set(try db.columns(in: table).map(\.name))
                XCTAssertTrue(names.isSuperset(of: ["pinned", "muted", "hidden", "markedUnread"]), table)
            }
            XCTAssertEqual(try Agent.fetchOne(db, key: "a1")?.hidden, false)
            XCTAssertEqual(try Memory.fetchCount(db), 2)
            XCTAssertEqual(try Memory.fetchOne(db, key: "m2")?.savedBy, "Ann")
            XCTAssertNil(try ChatThread.fetchOne(db, key: "t1")?.channelId)
        }
        // Exactly one owner per memory.
        XCTAssertThrowsError(try db.writer.write { db in
            try db.execute(sql: "INSERT INTO memory (id, agentId, spaceId, text, createdAt) VALUES ('x', 'a1', 's1', 't', 1)")
        })
    }

    // MARK: Persistence and cascade rules

    func testCreateChannelValidatesMembersAndKeepsLeadAndOrder() throws {
        let db = try makeDatabase()
        let a = try db.createAgent(name: "Ann")
        let b = try db.createAgent(name: "Bob")
        let c = try db.createAgent(name: "Cy")
        XCTAssertThrowsError(try db.createChannel(name: "solo", spaceId: nil, memberIds: [a.id])) {
            XCTAssertEqual($0 as? ChannelError, .memberCount)
        }
        XCTAssertThrowsError(try db.createChannel(name: "  ", spaceId: nil, memberIds: [a.id, b.id]))
        let many = try (0..<9).map { try db.createAgent(name: "M\($0)").id }
        XCTAssertThrowsError(try db.createChannel(name: "big", spaceId: nil, memberIds: many))

        let channel = try db.createChannel(name: "crew", spaceId: nil, memberIds: [c.id, a.id, b.id])
        XCTAssertEqual(channel.leadAgentId, c.id)
        XCTAssertEqual(try db.channelMembers(channelId: channel.id).map(\.name), ["Cy", "Ann", "Bob"])

        try db.addChannelMember(channelId: channel.id, agentId: many[0])
        XCTAssertEqual(try db.channelMembers(channelId: channel.id).last?.name, "M0")
        try db.removeChannelMember(channelId: channel.id, agentId: c.id)
        XCTAssertEqual(try db.channel(id: channel.id)?.leadAgentId, a.id, "the next member becomes lead")
        try db.removeChannelMember(channelId: channel.id, agentId: many[0])
        XCTAssertThrowsError(try db.removeChannelMember(channelId: channel.id, agentId: a.id)) {
            XCTAssertEqual($0 as? ChannelError, .memberCount)
        }
    }

    func testDeletingAnAgentRemovesItFromChannelsAndKeepsHistory() throws {
        let db = try makeDatabase()
        let a = try db.createAgent(name: "Ann")
        let b = try db.createAgent(name: "Bob")
        let channel = try db.createChannel(name: "crew", spaceId: nil, memberIds: [a.id, b.id])
        try db.addChannelMessage(ChannelMessage(channelId: channel.id, role: .user, content: "hi"))
        try db.addChannelMessage(ChannelMessage(channelId: channel.id, role: .agent, agentId: a.id, content: "hello",
                                                meta: ChannelMessageMeta(agentName: "Ann")))
        let thread = try db.channelThread(channelId: channel.id, agentId: a.id)
        XCTAssertEqual(thread.source, .channel)
        XCTAssertEqual(try db.channelThread(channelId: channel.id, agentId: a.id).id, thread.id, "reused")
        XCTAssertTrue(try db.threads(agentId: a.id).isEmpty, "channel threads stay out of the agent's own list")

        try db.deleteAgent(id: a.id)
        let summary = try XCTUnwrap(db.channelSummaries().first)
        XCTAssertEqual(summary.members.map(\.name), ["Bob"])
        XCTAssertEqual(summary.leadId, b.id)
        XCTAssertEqual(try db.channelMessages(channelId: channel.id).map(\.content), ["hi", "hello"])
        XCTAssertEqual(summary.lastMessage, "Ann: hello")
        XCTAssertNil(try db.thread(id: thread.id))
    }

    func testDeleteChannelRemovesMessagesThreadsAndMemoriesOnly() throws {
        let db = try makeDatabase()
        let a = try db.createAgent(name: "Ann")
        let b = try db.createAgent(name: "Bob")
        let channel = try db.createChannel(name: "crew", spaceId: nil, memberIds: [a.id, b.id])
        try db.addChannelMessage(ChannelMessage(channelId: channel.id, role: .user, content: "hi"))
        let thread = try db.channelThread(channelId: channel.id, agentId: b.id)
        try db.addUserMessage(threadId: thread.id, text: "hi")
        _ = try db.addMemory(channelId: channel.id, text: "Launch is Friday")
        try db.deleteChannel(id: channel.id)
        XCTAssertNil(try db.thread(id: thread.id))
        try db.writer.read { db in
            XCTAssertEqual(try ChannelMessage.fetchCount(db), 0)
            XCTAssertEqual(try Memory.fetchCount(db), 0)
            XCTAssertEqual(try Agent.fetchCount(db), 2)
        }
    }

    func testNewConversationAndDeleteHistoryResetMembers() throws {
        let db = try makeDatabase()
        let a = try db.createAgent(name: "Ann")
        let b = try db.createAgent(name: "Bob")
        let channel = try db.createChannel(name: "crew", spaceId: nil, memberIds: [a.id, b.id])
        let thread = try db.channelThread(channelId: channel.id, agentId: a.id)
        try db.addUserMessage(threadId: thread.id, text: "hi")
        try db.writer.write { try $0.execute(sql: "UPDATE thread SET sessionId = 'S' WHERE id = ?", arguments: [thread.id]) }
        try db.addChannelMessage(ChannelMessage(channelId: channel.id, role: .user, content: "hi"))

        try db.startNewChannelConversation(channelId: channel.id)
        XCTAssertNil(try db.thread(id: thread.id)?.sessionId)
        XCTAssertTrue(try db.messages(threadId: thread.id).isEmpty)
        let messages = try db.channelMessages(channelId: channel.id)
        XCTAssertEqual(messages.count, 2, "earlier messages stay visible")
        XCTAssertEqual(messages.last?.meta.kind, .newConversation)

        try db.deleteChannelHistory(channelId: channel.id)
        XCTAssertTrue(try db.channelMessages(channelId: channel.id).isEmpty)
        XCTAssertEqual(try db.channelMembers(channelId: channel.id).count, 2)

        let message = try db.addChannelMessage(ChannelMessage(channelId: channel.id, role: .agent, agentId: a.id, content: "x"))
        try db.deleteChannelMessage(id: message.id)
        XCTAssertTrue(try db.channelMessages(channelId: channel.id).isEmpty)
    }

    func testUnreadFollowsAgentRepliesAfterLastRead() throws {
        let db = try makeDatabase()
        let a = try db.createAgent(name: "Ann")
        let b = try db.createAgent(name: "Bob")
        let channel = try db.createChannel(name: "crew", spaceId: nil, memberIds: [a.id, b.id])
        let base = nowMillis() + 10_000
        try db.markChannelRead(id: channel.id, at: base + 1_000)
        try db.addChannelMessage(ChannelMessage(channelId: channel.id, role: .user, content: "hi", createdAt: base + 2_000))
        XCTAssertFalse(try XCTUnwrap(db.channelSummaries().first).isUnread)
        try db.addChannelMessage(ChannelMessage(channelId: channel.id, role: .agent, agentId: a.id, content: "yo", createdAt: base + 3_000))
        XCTAssertTrue(try XCTUnwrap(db.channelSummaries().first).isUnread)
        try db.markChannelRead(id: channel.id, at: base + 3_000)
        XCTAssertFalse(try XCTUnwrap(db.channelSummaries().first).isUnread)
    }

    // MARK: Mentions and routing

    func testMentionParser() {
        let list = members("Code Reviewer", "Code", "Release Writer", "Researcher")
        XCTAssertEqual(ChannelRouting.mentions(in: "@Code Reviewer look", members: list).ids, ["code-reviewer"])
        XCTAssertEqual(ChannelRouting.mentions(in: "@code, then @researcher!", members: list).ids, ["code", "researcher"])
        XCTAssertEqual(ChannelRouting.mentions(in: "@ReleaseWriter draft it", members: list).ids, ["release-writer"])
        XCTAssertEqual(ChannelRouting.mentions(in: "@Researchers are people", members: list).ids, [])
        XCTAssertEqual(ChannelRouting.mentions(in: "mail me at jo@researcher.dev", members: list).ids, [])
        XCTAssertTrue(ChannelRouting.mentions(in: "@Everyone say hi", members: list).everyone)
        XCTAssertTrue(ChannelRouting.mentions(in: "hey @all", members: list).everyone)
        XCTAssertFalse(ChannelRouting.mentions(in: "@allison hi", members: list).everyone)
    }

    func testRouteDecision() {
        let list = members("Ann", "Bob", "Cy")
        XCTAssertEqual(ChannelRouting.decide(text: "@Bob hi", replyToAgentId: nil, members: list, leadId: "ann"),
                       ChannelRoute(agentIds: ["bob"], reason: .mention))
        XCTAssertEqual(ChannelRouting.decide(text: "@Everyone hi", replyToAgentId: nil, members: list, leadId: "ann"),
                       ChannelRoute(agentIds: ["ann", "bob", "cy"], reason: .everyone))
        XCTAssertEqual(ChannelRouting.decide(text: "@Bob what about 2+2", replyToAgentId: "cy", members: list, leadId: "ann"),
                       ChannelRoute(agentIds: ["cy"], reason: .reply), "a reply goes to that agent")
        XCTAssertEqual(ChannelRouting.decide(text: "what is a CRM?", replyToAgentId: nil, members: list, leadId: "bob"),
                       ChannelRoute(agentIds: ["bob"], reason: .lead))
        XCTAssertEqual(ChannelRouting.decide(text: "hi", replyToAgentId: nil, members: list, leadId: "gone"),
                       ChannelRoute(agentIds: ["ann"], reason: .lead), "a lead who left passes to the first member")
    }

    func testLeadDirectiveParser() {
        let list = members("Ann", "Bob", "Code Reviewer")
        XCTAssertEqual(ChannelRouting.parseLeadReply("ASSIGN: Bob", members: list), .assign(["bob"]))
        XCTAssertEqual(ChannelRouting.parseLeadReply("  assign :  bob ,  ann\n", members: list), .assign(["ann", "bob"]))
        XCTAssertEqual(ChannelRouting.parseLeadReply("Assign: Code Reviewer and @Ann", members: list),
                       .assign(["ann", "code-reviewer"]))
        XCTAssertEqual(ChannelRouting.parseLeadReply("**ASSIGN: CodeReviewer**", members: list), .assign(["code-reviewer"]))
        XCTAssertEqual(ChannelRouting.parseLeadReply("ASSIGN: everyone", members: list), .assign(["ann", "bob", "code-reviewer"]))
        XCTAssertEqual(ChannelRouting.parseLeadReply("ASSIGN: Zed, Bob", members: list), .assign(["bob"]), "unknown names ignored")
        XCTAssertEqual(ChannelRouting.parseLeadReply("ASSIGN: Zed\nA CRM tracks customers.", members: list),
                       .answer("A CRM tracks customers."), "no known names: the lead's reply shows")
        XCTAssertEqual(ChannelRouting.parseLeadReply("ASSIGN: Zed", members: list), .answer("ASSIGN: Zed"))
        XCTAssertEqual(ChannelRouting.parseLeadReply("Sure.\nASSIGN: Bob", members: list), .answer("Sure.\nASSIGN: Bob"),
                       "a directive not on the first line is an answer")
        XCTAssertEqual(ChannelRouting.parseLeadReply("A CRM tracks customers.", members: list), .answer("A CRM tracks customers."))
    }

    // MARK: Channel prompt

    private func message(_ role: ChannelRole, _ text: String, agent: String? = nil, delivered: [String]? = nil,
                         at time: Int64, kind: ChannelSystemKind? = nil) -> ChannelMessage {
        ChannelMessage(id: "m\(time)", channelId: "c", role: role, agentId: agent, content: text,
                       meta: ChannelMessageMeta(kind: kind, delivered: delivered), createdAt: time)
    }

    func testUnseenMessagesSinceLastDelivery() {
        let history = [
            message(.user, "first", delivered: ["ann", "bob"], at: 1),
            message(.agent, "ann says", agent: "ann", at: 2),
            message(.agent, "bob says", agent: "bob", at: 3),
            message(.user, "@Bob only", delivered: ["bob"], at: 4),
            message(.agent, "bob again", agent: "bob", at: 5),
            message(.system, "", at: 6, kind: .assigned),
            message(.user, "now", at: 7),
        ]
        XCTAssertEqual(ChannelPrompt.unseen(history, agentId: "ann", before: "m7").map(\.content),
                       ["bob says", "@Bob only", "bob again"])
        XCTAssertEqual(ChannelPrompt.unseen(history, agentId: "bob", before: "m7").map(\.content), [])
        XCTAssertEqual(ChannelPrompt.unseen(history, agentId: "cy", before: "m7").map(\.content),
                       ["first", "ann says", "bob says", "@Bob only", "bob again"], "a new member sees the history")

        let divided = history + [message(.system, "", at: 8, kind: .newConversation), message(.user, "fresh", at: 9),
                                 message(.user, "current", at: 10)]
        XCTAssertEqual(ChannelPrompt.unseen(divided, agentId: "cy", before: "m10").map(\.content), ["fresh"],
                       "nothing before New Conversation")
    }

    func testUnseenIsCappedAtThirty() {
        let history = (1...45).map { message(.agent, "line \($0)", agent: "bob", at: Int64($0)) }
            + [message(.user, "now", at: 100)]
        let unseen = ChannelPrompt.unseen(history, agentId: "ann", before: "m100")
        XCTAssertEqual(unseen.count, ChannelPrompt.maxUnseen)
        XCTAssertEqual(unseen.first?.content, "line 16")
        XCTAssertEqual(unseen.last?.content, "line 45")
    }

    func testPreambleAndLeadPreamble() {
        let list = [ChannelMemberInfo(id: "ann", name: "Ann", title: "Researcher"),
                    ChannelMemberInfo(id: "bob", name: "Bob", summary: "Writes release notes")]
        let lines = ChannelPrompt.lines([message(.agent, "bob says", agent: "bob", at: 1), message(.user, "hey", at: 2)],
                                        members: list)
        XCTAssertEqual(lines, [ChannelLine(speaker: "Bob", text: "bob says"), ChannelLine(speaker: "User", text: "hey")])
        let member = ChannelPrompt.build(ChannelPromptContext(channelName: "acme-crew", instructions: "Be terse.",
                                                              members: list, selfId: "bob", memories: ["Ship Friday"]),
                                         unseen: lines, message: "status?")
        XCTAssertTrue(member.hasPrefix("You are in the Crewbase channel #acme-crew"))
        XCTAssertTrue(member.contains("Ann — Researcher; Bob — Writes release notes"))
        XCTAssertTrue(member.contains("You are Bob. Reply only for yourself, briefly; don't speak for other members."))
        XCTAssertTrue(member.contains("Channel instructions:\nBe terse."))
        XCTAssertTrue(member.contains("- Ship Friday"))
        XCTAssertTrue(member.contains("New in the channel since your last turn:\nBob: bob says\nUser: hey"))
        XCTAssertTrue(member.hasSuffix("The user's message:\nstatus?"))
        XCTAssertFalse(member.contains("ASSIGN"))

        let lead = ChannelPrompt.build(ChannelPromptContext(channelName: "acme-crew", members: list, selfId: "ann",
                                                            asLead: true),
                                       unseen: [], message: "hi",
                                       replyTo: nil)
        XCTAssertTrue(lead.contains("You lead this channel. Members: Ann — Researcher; Bob — Writes release notes."))
        XCTAssertTrue(lead.contains("make your reply's FIRST line exactly `ASSIGN: Name, Name`"))
        XCTAssertFalse(lead.contains("New in the channel"))

        let reply = ChannelPrompt.build(ChannelPromptContext(channelName: "c", members: list, selfId: "bob"), unseen: [],
                                        message: "and 2+2?",
                                        replyTo: ChannelReplyRef(messageId: "x", agentId: "bob", agentName: "Bob", excerpt: "Three words here"))
        XCTAssertTrue(reply.hasSuffix("(Replying to Bob: “Three words here”)\nand 2+2?"))
    }

    // MARK: Channel runs (fake CLI)

    private func fakeClaude() throws -> String {
        let cli = tempDir.appendingPathComponent("claude")
        try #"""
            #!/bin/sh
            [ "$1" = "--version" ] && echo "fake 1.0" && exit 0
            # Claude runs take the prompt as a stream-json line on stdin (PRD 7.25).
            read -r p
            me=$(printf '%s' "$p" | sed -n 's/.*You are \([A-Za-z]*\)\. Reply only.*/\1/p')
            case "$p" in
              *"You lead this channel"*"user's message:"*capital*) out="ASSIGN: Bob" ;;
              *"You lead this channel"*"user's message:"*"all hands"*) out="ASSIGN: everyone" ;;
              *) out="hi from $me" ;;
            esac
            printf '{"type":"result","result":"%s","usage":{}}\n' "$out"
            """#.write(to: cli, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: cli.path)
        return cli.path
    }

    func testChannelSendRoutesThroughMentionsAndLead() async throws {
        let db = try makeDatabase()
        let ann = try db.createAgent(name: "Ann", provider: .claude, model: "claude-haiku-5-5")
        let bob = try db.createAgent(name: "Bob", provider: .claude, model: "claude-haiku-5-5")
        let channel = try db.createChannel(name: "crew", spaceId: nil, memberIds: [ann.id, bob.id])
        let queue = RunQueue(database: db, detector: ProviderDetector(overrides: [.claude: try fakeClaude()]),
                             secrets: MemorySecretStore())
        let service = ChannelService(database: db, queue: queue)

        let mention = try await service.send(channelId: channel.id, text: "@Bob say hi")
        XCTAssertEqual(mention.route, ChannelRoute(agentIds: [bob.id], reason: .mention))
        XCTAssertEqual(mention.replies.map(\.content), ["hi from Bob"])

        let lead = try await service.send(channelId: channel.id, text: "what is a CRM?")
        XCTAssertEqual(lead.route.reason, .lead)
        XCTAssertEqual(lead.replies.map(\.agentId), [ann.id])
        XCTAssertEqual(lead.replies.first?.content, "hi from Ann")

        let assigned = try await service.send(channelId: channel.id, text: "Bob should answer: capital of France?")
        XCTAssertEqual(assigned.route, ChannelRoute(agentIds: [bob.id], reason: .assigned))
        XCTAssertEqual(assigned.replies.map(\.content), ["hi from Bob"])

        let everyone = try await service.send(channelId: channel.id, text: "@Everyone hello")
        XCTAssertEqual(everyone.route.reason, .everyone)
        XCTAssertEqual(Set(everyone.replies.compactMap(\.agentId)), [ann.id, bob.id])

        let handed = try await service.send(channelId: channel.id, text: "all hands: status?")
        XCTAssertEqual(handed.route, ChannelRoute(agentIds: [ann.id, bob.id], reason: .assigned),
                       "ASSIGN: everyone, the lead included")

        let all = try db.channelMessages(channelId: channel.id)
        let system = all.filter { $0.role == .system }
        XCTAssertEqual(system.count, 2, "only the lead's assignments add an Assigned line")
        XCTAssertEqual(system.first?.meta.assigned, [bob.id])
        XCTAssertFalse(all.contains { $0.content.hasPrefix("ASSIGN") }, "the directive is hidden")
        let runs = try await db.writer.read { try RunRecord.fetchAll($0) }
        XCTAssertTrue(runs.allSatisfy { $0.source == .channel })
        XCTAssertEqual(runs.count, 9)
        // Bob's thread resumed: one channel thread per member.
        XCTAssertEqual(try db.channelThreadIds(channelId: channel.id).count, 2)

        let reply = try XCTUnwrap(all.last { $0.agentId == bob.id })
        let replied = try await service.send(channelId: channel.id, text: "@Ann 2 plus 2?",
                                             replyTo: ChannelReplyRef(messageId: reply.id, agentId: bob.id,
                                                                      agentName: "Bob", excerpt: reply.content))
        XCTAssertEqual(replied.route, ChannelRoute(agentIds: [bob.id], reason: .reply))
    }

    func testChannelMemoriesStayInTheChannel() throws {
        let db = try makeDatabase()
        let ann = try db.createAgent(name: "Ann")
        let bob = try db.createAgent(name: "Bob")
        var channel = try db.createChannel(name: "crew", spaceId: nil, memberIds: [ann.id, bob.id])
        let inChannel = MemoryTools(database: db, agentId: ann.id, channelId: channel.id)
        XCTAssertEqual(inChannel.call("save_memory", arguments: ["text": "Own fact"]).text, "Saved.")
        channel.keepMemories = true
        try db.updateChannel(channel)
        XCTAssertTrue(inChannel.call("save_memory", arguments: ["text": "Launch is Friday"]).text.hasPrefix("Saved in #crew"))
        XCTAssertEqual(try db.memories(agentId: ann.id).map(\.text), ["Own fact"])
        XCTAssertEqual(try db.channelMemories(channelId: channel.id).map(\.text), ["Launch is Friday"])
        XCTAssertTrue(inChannel.call("list_memories", arguments: [:]).text.contains("Kept in #crew"))
        XCTAssertFalse(MemoryTools(database: db, agentId: ann.id).call("list_memories", arguments: [:]).text.contains("Friday"))
        let assembled = db.assemblePrompt(for: ann, toolServerAvailable: true)
        XCTAssertFalse(assembled.system.contains("Launch is Friday"), "other chats don't see channel memories")
        XCTAssertTrue(assembled.system.contains("search_threads"))
    }

    // MARK: Chat list

    private var listEntries: [ChatListEntry] {
        [
            ChatListEntry(id: "1", kind: .agent, name: "beta", lastActivity: 50, createdAt: 3, listOrder: 2),
            ChatListEntry(id: "2", kind: .agent, name: "Alpha", lastActivity: nil, createdAt: 60, unread: true, listOrder: 0),
            ChatListEntry(id: "3", kind: .channel, name: "crew", lastActivity: 70, createdAt: 1, working: true),
            ChatListEntry(id: "4", kind: .agent, name: "Gamma 10", lastActivity: 10, createdAt: 2, unread: true, working: true),
            ChatListEntry(id: "5", kind: .agent, name: "Gamma 9", spaceId: "acme", lastActivity: 10, createdAt: 2),
            ChatListEntry(id: "6", kind: .agent, name: "Pinned", lastActivity: 99, createdAt: 1, unread: true, pinned: true),
            ChatListEntry(id: "7", kind: .channel, name: "Hidden", lastActivity: 98, createdAt: 1, hidden: true),
        ]
    }

    func testChatListFilterGroupsCombineInCounts() {
        let none = ChatList.counts(listEntries, filter: .none)
        XCTAssertEqual(none.kind, [.all: 7, .agents: 5, .channels: 2])
        XCTAssertEqual(none.state, [.unread: 3, .working: 2])
        let unreadAgents = ChatListFilter(kind: .agents, state: .unread)
        let combined = ChatList.counts(listEntries, filter: unreadAgents)
        XCTAssertEqual(combined.kind, [.all: 3, .agents: 3, .channels: 0])
        XCTAssertEqual(combined.state, [.unread: 3, .working: 1])
        XCTAssertTrue(unreadAgents.isActive)
        XCTAssertFalse(ChatListFilter.none.isActive)
        XCTAssertEqual(unreadAgents.toggling(.unread), ChatListFilter(kind: .agents), "clicking the selected state turns it off")
        XCTAssertEqual(unreadAgents.toggling(.working).state, .working)
        let channelsWorking = ChatList.layout(listEntries, filter: ChatListFilter(kind: .channels, state: .working), sort: .recent)
        XCTAssertEqual(channelsWorking.section(nil).map(\.id), ["3"])
    }

    func testChatListSortsAndLayout() {
        let grouped = ChatList.layout(listEntries, filter: .none, sort: .unreadGroup)
        XCTAssertEqual(grouped.pinned.map(\.id), ["6"], "pinned tiles stay on top")
        XCTAssertEqual(grouped.unread.map(\.id), ["2", "4"])
        XCTAssertEqual(grouped.section(nil).map(\.id), ["3", "1"])
        XCTAssertEqual(grouped.section("acme").map(\.id), ["5"])
        XCTAssertEqual(grouped.hidden.map(\.id), ["7"])

        let recent = ChatList.layout(listEntries, filter: .none, sort: .recent)
        XCTAssertTrue(recent.unread.isEmpty)
        XCTAssertEqual(recent.section(nil).map(\.id), ["3", "2", "1", "4"])
        XCTAssertEqual(ChatList.layout(listEntries, filter: .none, sort: .unreadFirst).section(nil).map(\.id), ["2", "4", "3", "1"])
        XCTAssertEqual(ChatList.layout(listEntries, filter: .none, sort: .manual).section(nil).map(\.id), ["2", "1", "3", "4"],
                       "ordered rows first, then the rest by recent activity")
        XCTAssertEqual(ChatList.reorder(["a", "b", "c"], moving: "c", before: "a"), ["c", "a", "b"])
        XCTAssertEqual(ChatList.reorder(["a", "b", "c"], moving: "a", before: nil), ["b", "c", "a"])
        XCTAssertEqual(ChatListSort.default, .unreadGroup)
    }

    func testManualOrderPersists() throws {
        let db = try makeDatabase()
        let ann = try db.createAgent(name: "Ann")
        let bob = try db.createAgent(name: "Bob")
        let channel = try db.createChannel(name: "crew", spaceId: nil, memberIds: [ann.id, bob.id])
        try db.setListOrder([channel.id, bob.id, ann.id])
        XCTAssertEqual(try db.channel(id: channel.id)?.listOrder, 0)
        XCTAssertEqual(try db.agent(id: bob.id)?.listOrder, 1)
        XCTAssertEqual(try db.agent(id: ann.id)?.listOrder, 2)
    }

    // MARK: Open tabs

    func testOpenTabsPersistInOrder() throws {
        let db = try makeDatabase()
        let ann = try db.createAgent(name: "Ann")
        let bob = try db.createAgent(name: "Bob")
        let t1 = try db.createThread(agentId: ann.id)
        let t2 = try db.createThread(agentId: ann.id)
        let t3 = try db.createThread(agentId: ann.id)
        try db.addOpenTab(agentId: ann.id, threadId: t1.id)
        try db.addOpenTab(agentId: ann.id, threadId: t2.id)
        try db.addOpenTab(agentId: ann.id, threadId: t1.id)
        try db.addOpenTab(agentId: ann.id, threadId: t3.id)
        XCTAssertEqual(try db.openTabs(agentId: ann.id), [t1.id, t2.id, t3.id])
        try db.closeOpenTab(agentId: ann.id, threadId: t2.id)
        XCTAssertEqual(try db.openTabs(agentId: ann.id), [t1.id, t3.id])
        XCTAssertNotNil(try db.thread(id: t2.id), "closing a tab keeps the thread")
        try db.setOpenTabs(agentId: ann.id, threadIds: [t3.id, t2.id, t1.id])
        XCTAssertEqual(try db.openTabs(agentId: ann.id), [t3.id, t2.id, t1.id])
        XCTAssertTrue(try db.openTabs(agentId: bob.id).isEmpty)
        try db.writer.write { _ = try ChatThread.deleteOne($0, key: t2.id) }
        XCTAssertEqual(try db.openTabs(agentId: ann.id), [t3.id, t1.id])
        try db.deleteAgent(id: ann.id)
        try db.writer.read { XCTAssertEqual(try OpenTab.fetchCount($0), 0) }
    }

    func testTabTitlesAndOverflow() {
        XCTAssertEqual(ThreadTabTitle.short("Name three planets please"), "Name three pla…")
        XCTAssertEqual(ThreadTabTitle.short("hi"), "hi")
        XCTAssertEqual(ThreadTabLayout.visible([50, 50, 50, 50], active: 1, available: 120), [0, 1])
        XCTAssertEqual(ThreadTabLayout.visible([50, 50, 50, 50], active: 3, available: 120), [0, 3],
                       "the active tab is always visible")
        XCTAssertEqual(ThreadTabLayout.visible([50, 50], active: nil, available: 500), [0, 1])
    }

    // MARK: Main chat, side threads and row flags

    func testMainChatDrivesTheRowAndSideThreadsDoNot() throws {
        let db = try makeDatabase()
        let ann = try db.createAgent(name: "Ann")
        let main = try db.createThread(agentId: ann.id)
        try db.addUserMessage(threadId: main.id, text: "main hello")
        let side = try db.createThread(agentId: ann.id)
        try db.addUserMessage(threadId: side.id, text: "A side question that is much longer than forty characters")
        let task = try db.createThread(agentId: ann.id, title: "Task", source: .task)
        try db.addUserMessage(threadId: task.id, text: "task text")
        XCTAssertEqual(try db.mainThread(agentId: ann.id)?.id, main.id)
        XCTAssertEqual(try db.thread(id: side.id)?.title, "A side question that is much longer than")
        let summary = try XCTUnwrap(db.writer.read { try AppDatabase.fetchAgentSummaries($0) }.first)
        XCTAssertEqual(summary.lastMessage, "main hello")
    }

    func testRowFlagsMigrateAndDuplicateCopiesSetupNotChats() throws {
        let db = try makeDatabase()
        let skill = try XCTUnwrap(db.installCatalogSkill(slug: "code-review"))
        var ann = try db.createAgent(name: "Ann", provider: .codex, model: "gpt-6-luna", instructions: "Be brief.")
        ann.pinned = true
        ann.muted = true
        ann.hidden = true
        ann.markedUnread = true
        try db.writer.write { [ann] in try ann.update($0) }
        XCTAssertEqual(try db.agent(id: ann.id)?.pinned, true)
        XCTAssertEqual(try db.agent(id: ann.id)?.markedUnread, true)
        try db.setSkillAssigned(true, agentId: ann.id, skillId: skill.id)
        _ = try db.addMemory(agentId: ann.id, text: "Likes tea")
        let thread = try db.createThread(agentId: ann.id)
        try db.addUserMessage(threadId: thread.id, text: "hi")
        let notes = URL(fileURLWithPath: ann.workspaceDir).appendingPathComponent("notes/plan.md")
        try FileManager.default.createDirectory(at: notes.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "plan".write(to: notes, atomically: true, encoding: .utf8)

        let copy = try XCTUnwrap(db.duplicateAgent(id: ann.id))
        XCTAssertEqual(try String(contentsOf: URL(fileURLWithPath: copy.workspaceDir).appendingPathComponent("notes/plan.md"),
                                  encoding: .utf8), "plan", "workspace files come along")
        XCTAssertEqual(copy.name, "Ann Copy")
        XCTAssertEqual(copy.model, "gpt-6-luna")
        XCTAssertEqual(copy.instructions, "Be brief.")
        XCTAssertNotEqual(copy.workspaceDir, ann.workspaceDir)
        XCTAssertFalse(copy.pinned || copy.hidden)
        XCTAssertEqual(try db.memories(agentId: copy.id).map(\.text), ["Likes tea"])
        XCTAssertEqual(try db.assignedSkills(agentId: copy.id).map(\.slug), ["code-review"])
        XCTAssertTrue(try db.threads(agentId: copy.id).isEmpty)

        let bob = try db.createAgent(name: "Bob")
        var channel = try db.createChannel(name: "crew", spaceId: nil, memberIds: [ann.id, bob.id])
        channel.markedUnread = true
        try db.updateChannel(channel)
        XCTAssertTrue(try XCTUnwrap(db.channelSummaries().first).isUnread)
        try db.markChannelRead(id: channel.id)
        XCTAssertFalse(try XCTUnwrap(db.channelSummaries().first).isUnread, "opening clears Mark Unread")
    }

    // MARK: Thread tools

    func testThreadToolsAreScopedToTheAgent() throws {
        let db = try makeDatabase()
        let ann = try db.createAgent(name: "Ann")
        let bob = try db.createAgent(name: "Bob")
        let mine = try db.createThread(agentId: ann.id, title: "CRM comparison")
        try db.addUserMessage(threadId: mine.id, text: "Compare Folk and HubSpot")
        try db.writer.write { db in
            try ChatMessage(threadId: mine.id, role: .assistant, content: "Folk fits outreach-heavy weeks.").insert(db)
        }
        let theirs = try db.createThread(agentId: bob.id, title: "Secret")
        try db.addUserMessage(threadId: theirs.id, text: "Folk is Bob's word")
        let channel = try db.createChannel(name: "crew", spaceId: nil, memberIds: [ann.id, bob.id])
        let channelThread = try db.channelThread(channelId: channel.id, agentId: ann.id)
        try db.addUserMessage(threadId: channelThread.id, text: "Folk in the channel")

        let tools = ThreadTools(database: db, agentId: ann.id)
        let list = tools.call("list_threads", arguments: [:]).text
        XCTAssertTrue(list.contains("CRM comparison · chat"))
        XCTAssertTrue(list.contains("#crew · channel"))
        XCTAssertFalse(list.contains("Secret"))

        let search = tools.call("search_threads", arguments: ["query": "folk"]).text
        XCTAssertTrue(search.contains("thread \(mine.id)"))
        XCTAssertTrue(search.contains("thread \(channelThread.id)"))
        XCTAssertFalse(search.contains(theirs.id))
        XCTAssertTrue(tools.call("search_threads", arguments: ["query": ""]).isError)

        let read = tools.call("read_thread", arguments: ["thread_id": mine.id, "limit": "1"]).text
        XCTAssertTrue(read.contains("showing the latest 1"))
        XCTAssertTrue(read.hasSuffix("assistant: Folk fits outreach-heavy weeks."))
        XCTAssertTrue(tools.call("read_thread", arguments: ["thread_id": theirs.id]).isError)
        XCTAssertEqual(Set(ThreadTools.all.map(\.name)), ["list_threads", "search_threads", "read_thread"])
    }
}
