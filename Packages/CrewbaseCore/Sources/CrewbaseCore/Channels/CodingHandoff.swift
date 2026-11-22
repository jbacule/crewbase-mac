import Foundation

/// A channel lead handing coding work to a member (PRD 7.18): the member works in a coding chat of its
/// own, reports back in the channel, and the lead reviews it, up to `maxRounds` times.
public enum CodingHandoff {
    public static let maxRounds = 3
    public static let revise = "REVISE:"
    public static let reportMarker = "REPORT:"

    /// The report part of a member's reply: after the last `REPORT:` line, else the whole reply.
    public static func report(from text: String) -> String {
        guard let range = text.range(of: reportMarker, options: .backwards) else {
            return text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let rest = text[range.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
        return rest.isEmpty ? text.trimmingCharacters(in: .whitespacesAndNewlines) : rest
    }

    public struct Started: Sendable, Hashable {
        public var threadId: String
        public var agentId: String
        public var leadId: String
        public var channelId: String
        public var task: String
    }

    /// A member that can take coding work: a project and Developer or Full Access.
    public static func canCode(_ agent: Agent) -> Bool {
        agent.projectPath != nil && agent.permission != .standard
    }

    public static func taskPrompt(lead: String, channel: String, task: String) -> String {
        """
        \(lead), the lead of #\(channel), handed you this from the channel. The user wrote:
        \(task)

        Do it here in your coding chat. When you're done, end with your report for the channel: a line \
        `\(reportMarker)` and then what changed, what you checked (tests, a screenshot of UI changes; screenshots \
        stay in this chat) and the branch or PR. Only the text after `\(reportMarker)` is posted in the channel.
        """
    }

    public static func revisionPrompt(lead: String, round: Int, feedback: String) -> String {
        "\(lead) reviewed your work and asks for changes (round \(round) of \(maxRounds)):\n\(feedback)\n\nMake them, check again, and end with a `\(reportMarker)` line and your report for the channel."
    }

    public static func reviewPrompt(coder: String, round: Int, task: String, report: String, changes: String) -> String {
        """
        You handed this to \(coder): \(task)

        \(coder) reports (round \(round) of \(maxRounds)):
        \(report)

        Their changes:
        \(changes)

        Review the work against what the user asked. If it's done, reply to the user in one to three sentences: \
        it's ready, and anything left for them (like allowing a push or PR). If something must change, make your \
        reply's FIRST line exactly `\(revise) \(coder)` and then write short, concrete fix instructions for \(coder). \
        \(round >= maxRounds ? "This was the last round: don't ask for more changes; tell the user what's still open." : "")
        """
    }

    /// The lead's review: changes to send back, or the answer for the user.
    public static func parseReview(_ text: String) -> (revise: Bool, body: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let first = trimmed.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false).first,
              first.trimmingCharacters(in: .whitespaces).uppercased().hasPrefix(revise) else { return (false, trimmed) }
        let body = trimmed.dropFirst(first.count).trimmingCharacters(in: .whitespacesAndNewlines)
        return (true, body)
    }

    /// The branch's commits, files and diff for the lead, cut to `limit` characters.
    public static func changes(of thread: ChatThread, limit: Int = 7000) -> String {
        guard let dir = thread.workDir, FileManager.default.fileExists(atPath: dir) else { return "(no folder)" }
        let base = thread.baseBranch ?? "HEAD"
        let log = (try? Worktree.git(["log", "--oneline", "\(base)..HEAD"], cwd: dir)) ?? ""
        let stat = (try? Worktree.git(["diff", "--stat", base], cwd: dir)) ?? ""
        let diff = (try? Worktree.git(["diff", base], cwd: dir)) ?? ""
        var text = "Branch: \(thread.branch ?? "-")\nCommits:\n\(log.isEmpty ? "(none)" : log)\nFiles:\n\(stat.isEmpty ? "(none)" : stat)\nDiff:\n\(diff)"
        if text.count > limit { text = String(text.prefix(limit)) + "\n… (cut)" }
        return text
    }
}

extension ChannelService {
    /// Makes the member's coding chat and posts "on it" in the channel.
    func startHandoff(_ agentId: String, leadId: String, channel: Channel, agents: [Agent],
                      user: ChannelMessage) throws -> CodingHandoff.Started {
        guard let agent = agents.first(where: { $0.id == agentId }), let project = agent.projectPath,
              let repo = Worktree.repoRoot(project) else { throw ChannelError.notFound }
        let base = Worktree.currentBranch(repo) ?? "main"
        let branch = Worktree.branchName(for: user.content, existing: Set(Worktree.branches(repo)))
        let thread = try database.createCodingThread(CodingChatRequest(
            agentId: agentId, projectPath: repo, useWorktree: agent.worktreeByDefault, branch: branch, baseBranch: base,
            title: user.content, copyFiles: agent.worktreeCopyFiles, handoffChannelId: channel.id))
        var meta = ChannelMessageMeta(agentName: agent.name, agentAvatar: agent.avatar, agentColor: agent.color)
        meta.codingThreadId = thread.id
        meta.handoffRound = 1
        try database.addChannelMessage(ChannelMessage(
            channelId: channel.id, role: .agent, agentId: agentId,
            content: "On it in a coding chat on `\(thread.branch ?? branch)`.", meta: meta))
        return CodingHandoff.Started(threadId: thread.id, agentId: agentId, leadId: leadId, channelId: channel.id,
                                     task: user.content)
    }

    /// Runs the handoff to the end: the member's rounds, its reports and the lead's reviews.
    public func runHandoff(_ started: CodingHandoff.Started) async {
        guard let channel = try? database.channel(id: started.channelId),
              let agents = try? database.channelMembers(channelId: started.channelId),
              let coder = agents.first(where: { $0.id == started.agentId }),
              let lead = agents.first(where: { $0.id == started.leadId }) else { return }
        var round = 1
        var prompt = CodingHandoff.taskPrompt(lead: lead.name, channel: channel.name, task: started.task)
        while true {
            try? database.setHandoffRound(round, threadId: started.threadId)
            _ = try? database.addUserMessage(threadId: started.threadId, text: prompt)
            let result: RunResult
            do {
                result = try await queue.enqueue(agentId: coder.id, threadId: started.threadId, prompt: prompt, source: .chat)
            } catch {
                _ = try? post(Turn(agentId: coder.id, text: "_Stopped._", status: .stopped, meta: MessageMeta(status: .stopped)),
                              channelId: channel.id, agent: coder, codingThreadId: started.threadId, round: round)
                return
            }
            let reply = (try? database.messages(threadId: started.threadId))?.last { $0.role == .assistant }
            let report = CodingHandoff.report(from: result.text)
            _ = try? post(Turn(agentId: coder.id, text: report, status: result.status, meta: reply?.meta ?? MessageMeta()),
                          channelId: channel.id, agent: coder, codingThreadId: started.threadId, round: round)
            guard result.status == .done else { return }

            // The lead reviews in its own channel thread.
            guard let thread = try? database.thread(id: started.threadId),
                  let leadThread = try? database.channelThread(channelId: channel.id, agentId: lead.id) else { return }
            let review = CodingHandoff.reviewPrompt(coder: coder.name, round: round, task: started.task, report: report,
                                                    changes: CodingHandoff.changes(of: thread))
            _ = try? database.addUserMessage(threadId: leadThread.id, text: "Review \(coder.name)'s work (round \(round)).")
            guard let verdict = try? await queue.enqueue(agentId: lead.id, threadId: leadThread.id, prompt: review,
                                                         source: .channel), verdict.status == .done else { return }
            let parsed = CodingHandoff.parseReview(verdict.text)
            let leadReply = (try? database.messages(threadId: leadThread.id))?.last { $0.role == .assistant }
            _ = try? post(Turn(agentId: lead.id, text: parsed.body, status: .done, meta: leadReply?.meta ?? MessageMeta()),
                          channelId: channel.id, agent: lead, codingThreadId: nil, round: round)
            guard parsed.revise, round < CodingHandoff.maxRounds else { return }
            round += 1
            prompt = CodingHandoff.revisionPrompt(lead: lead.name, round: round, feedback: parsed.body)
        }
    }

    @discardableResult
    func post(_ turn: Turn, channelId: String, agent: Agent, codingThreadId: String?, round: Int) throws -> ChannelMessage {
        var meta = ChannelMessageMeta(runId: turn.meta.runId, model: turn.meta.model, provider: turn.meta.provider,
                                      status: turn.status, error: turn.meta.error, durationMs: turn.meta.durationMs,
                                      steps: turn.meta.steps, agentName: agent.name, agentAvatar: agent.avatar,
                                      agentColor: agent.color)
        meta.codingThreadId = codingThreadId
        meta.handoffRound = round
        let text = ChannelReplyText.stripNamePrefix(turn.text, name: agent.name)
        return try database.addChannelMessage(ChannelMessage(channelId: channelId, role: .agent, agentId: turn.agentId,
                                                             content: text, meta: meta))
    }
}
