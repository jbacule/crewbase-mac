import Foundation
import GRDB

/// Sends a person's message to a channel and runs the members who answer (PRD 7.3.3). Each member runs as
/// itself, through the run queue (so within the agents-at-once limit), in its own thread for the channel.
public struct ChannelService: Sendable {
    public let database: AppDatabase
    public let queue: RunQueue
    /// Called with each coding handoff once its chat exists; the caller runs it (`runHandoff`).
    public var onHandoff: @Sendable (CodingHandoff.Started) -> Void = { _ in }

    public init(database: AppDatabase, queue: RunQueue) {
        self.database = database
        self.queue = queue
    }

    public struct SendResult: Sendable {
        public var userMessageId: String
        public var route: ChannelRoute
        /// Agent rows posted for this message, in the order they finished.
        public var replies: [ChannelMessage]
    }

    /// `onThread` is called with each member's channel thread before its run starts.
    /// Send Now's stop-and-resume (PRD 7.25) passes `routeTo` (the members that were replying), `steer` (the
    /// Steer line before the message) and `existing`, the person's message already posted.
    @discardableResult
    public func send(channelId: String, text raw: String, replyTo: ChannelReplyRef? = nil,
                     routeTo: [String]? = nil, steer: Bool = false, existing: ChannelMessage? = nil,
                     onThread: @escaping @Sendable (_ threadId: String, _ agentId: String) async -> Void = { _, _ in })
        async throws -> SendResult {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let channel = try database.channel(id: channelId) else { throw ChannelError.notFound }
        let agents = try database.channelMembers(channelId: channelId)
        guard agents.count >= Channel.memberRange.lowerBound else { throw ChannelError.memberCount }
        let members = agents.map(ChannelMemberInfo.init)
        let user = try existing ?? database.addChannelMessage(ChannelMessage(channelId: channelId, role: .user, content: text,
                                                                             meta: ChannelMessageMeta(replyTo: replyTo)))
        try database.markChannelRead(id: channelId)
        // A lead stopped by Send Now answers again as the lead (it may still assign).
        let resumesLead = steer && routeTo == [channel.leadAgentId].compactMap { $0 } && existing?.meta.reason == .lead
        if let routeTo, !resumesLead {
            let ids = routeTo.filter { id in agents.contains { $0.id == id } }
            try database.markChannelMessageDelivered(id: user.id, to: ids)
            let replies = await runAll(ids, channel: channel, agents: agents, user: user, steer: steer, onThread: onThread)
            return SendResult(userMessageId: user.id, route: ChannelRoute(agentIds: ids, reason: user.meta.reason ?? .mention),
                              replies: replies)
        }
        let route = ChannelRouting.decide(text: text, replyToAgentId: replyTo?.agentId, members: members,
                                          leadId: channel.leadAgentId)
        try database.markChannelMessageDelivered(id: user.id, to: route.agentIds, reason: route.reason)

        guard route.reason == .lead, let leadId = route.agentIds.first else {
            let replies = await runAll(route.agentIds, channel: channel, agents: agents, user: user, onThread: onThread)
            return SendResult(userMessageId: user.id, route: route, replies: replies)
        }

        // The lead answers, or hands the message on with a first line `ASSIGN: …`.
        let turn = await runMember(leadId, asLead: true, channel: channel, agents: agents, user: user, steer: steer,
                                   onThread: onThread)
        if turn.status == .done, case .assign(let ids) = ChannelRouting.parseLeadReply(turn.text, members: members) {
            try database.addChannelMessage(ChannelMessage(
                channelId: channelId, role: .system, content: "",
                meta: ChannelMessageMeta(kind: .assigned, assigned: ids, reason: .assigned)))
            try database.markChannelMessageDelivered(id: user.id, to: ids, reason: .assigned)
            // Coding members get a coding chat of their own and report back; the lead reviews (PRD 7.18).
            let coders = ids.filter { id in agents.first { $0.id == id }.map(CodingHandoff.canCode) ?? false }
            let tasks = CodingHandoff.tasks(fromLeadReply: turn.text, members: agents)
            for coder in coders {
                if let started = try? startHandoff(coder, leadId: leadId, channel: channel, agents: agents, user: user,
                                                   task: tasks[coder]) {
                    onHandoff(started)
                }
            }
            let others = ids.filter { !coders.contains($0) }
            let replies = await runAll(others, channel: channel, agents: agents, user: user, onThread: onThread)
            return SendResult(userMessageId: user.id, route: ChannelRoute(agentIds: ids, reason: .assigned),
                              replies: replies)
        }
        var answer = turn
        if turn.status == .done, case .answer(let shown) = ChannelRouting.parseLeadReply(turn.text, members: members) {
            answer.text = shown
        }
        let posted = try post(answer, channelId: channelId, agent: agents.first { $0.id == leadId })
        return SendResult(userMessageId: user.id, route: route, replies: [posted])
    }

    // MARK: Members

    struct Turn: Sendable {
        var agentId: String
        var text: String
        var status: RunStatus
        var meta: MessageMeta
    }

    private func runAll(_ ids: [String], channel: Channel, agents: [Agent], user: ChannelMessage, steer: Bool = false,
                        onThread: @escaping @Sendable (String, String) async -> Void) async -> [ChannelMessage] {
        await withTaskGroup(of: ChannelMessage?.self) { group in
            for id in ids {
                group.addTask {
                    let turn = await runMember(id, asLead: false, channel: channel, agents: agents, user: user,
                                               steer: steer, onThread: onThread)
                    return try? post(turn, channelId: channel.id, agent: agents.first { $0.id == id })
                }
            }
            var replies: [ChannelMessage] = []
            for await reply in group { if let reply { replies.append(reply) } }
            return replies
        }
    }

    /// One member's turn in its channel thread, with the channel preamble and what it hasn't seen yet.
    func runMember(_ agentId: String, asLead: Bool, channel: Channel, agents: [Agent], user: ChannelMessage,
                   steer: Bool = false, onThread: @escaping @Sendable (String, String) async -> Void) async -> Turn {
        do {
            let thread = try database.channelThread(channelId: channel.id, agentId: agentId)
            await onThread(thread.id, agentId)
            let members = agents.map(ChannelMemberInfo.init)
            let history = try database.channelMessages(channelId: channel.id)
            let unseen = ChannelPrompt.lines(ChannelPrompt.unseen(history, agentId: agentId, before: user.id),
                                             members: members)
            let memories = try database.channelMemories(channelId: channel.id).map(\.text)
            let context = ChannelPromptContext(channelName: channel.name, title: channel.title,
                                               instructions: channel.instructions, members: members, selfId: agentId,
                                               asLead: asLead, memories: memories, keepMemories: channel.keepMemories,
                                               coders: agents.filter(CodingHandoff.canCode).map {
                                                   "\($0.name) (\(URL(fileURLWithPath: $0.projectPath ?? "").lastPathComponent))"
                                                       + ($0.id == agentId ? ", that's you: assign coding work to yourself to do it" : "")
                                               })
            let message = steer ? SteerPrompt.build(user.content) : user.content
            let prompt = ChannelPrompt.build(context, unseen: unseen, message: message, replyTo: user.meta.replyTo)
            try database.addUserMessage(threadId: thread.id, text: user.content)
            let result: RunResult
            do {
                result = try await queue.enqueue(agentId: agentId, threadId: thread.id, prompt: prompt, source: .channel)
            } catch RunQueueError.stopped {
                return Turn(agentId: agentId, text: "_Stopped._", status: .stopped, meta: MessageMeta(status: .stopped))
            }
            let reply = try database.messages(threadId: thread.id).last { $0.role == .assistant }
            return Turn(agentId: agentId, text: result.text, status: result.status, meta: reply?.meta ?? MessageMeta())
        } catch {
            return Turn(agentId: agentId, text: "", status: .error,
                        meta: MessageMeta(status: .error, error: error.localizedDescription))
        }
    }

    @discardableResult
    func post(_ turn: Turn, channelId: String, agent: Agent?) throws -> ChannelMessage {
        let meta = ChannelMessageMeta(runId: turn.meta.runId, model: turn.meta.model, provider: turn.meta.provider,
                                      status: turn.status, error: turn.meta.error, errorDetail: turn.meta.errorDetail,
                                      durationMs: turn.meta.durationMs, steps: turn.meta.steps,
                                      agentName: agent?.name, agentAvatar: agent?.avatar, agentColor: agent?.color)
        // A reply never starts with the agent's own name (PRD 7.3.5).
        let text = agent.map { ChannelReplyText.stripNamePrefix(turn.text, name: $0.name) } ?? turn.text
        return try database.addChannelMessage(ChannelMessage(channelId: channelId, role: .agent, agentId: turn.agentId,
                                                             content: text, meta: meta))
    }

    /// Send Now in a channel (PRD 7.25): posts the person's message and hands it to the members replying now
    /// (`agentIds`). A member whose CLI takes input mid-run reads it at its next step and its one reply
    /// covers both; the rest come back in `missed` for the caller to stop and resume with
    /// `send(routeTo:steer:existing:)`.
    public func deliverNow(channelId: String, text raw: String, to agentIds: [String],
                           replyTo: ChannelReplyRef? = nil) async throws -> (user: ChannelMessage, missed: [String]) {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard try database.channel(id: channelId) != nil else { throw ChannelError.notFound }
        let user = try database.addChannelMessage(ChannelMessage(channelId: channelId, role: .user, content: text,
                                                                 meta: ChannelMessageMeta(replyTo: replyTo)))
        try database.markChannelRead(id: channelId)
        var delivered: [String] = []
        var missed: [String] = []
        let prompt = SteerPrompt.build(replyTo.map { "(Replying to \($0.agentName): \"\($0.excerpt)\")\n\(text)" } ?? text)
        for agentId in agentIds {
            let thread = try database.channelThread(channelId: channelId, agentId: agentId)
            if await queue.deliverLive(agentId: agentId, threadId: thread.id, text: text, prompt: prompt) != nil {
                delivered.append(agentId)
            } else {
                missed.append(agentId)
            }
        }
        try database.markChannelMessageDelivered(id: user.id, to: delivered)
        return (user, missed)
    }

    /// Stops every run in the channel.
    public func stopAll(channelId: String) async {
        for id in (try? database.channelThreadIds(channelId: channelId)) ?? [] {
            await queue.stop(threadId: id)
        }
    }
}
