import Foundation
import GRDB

/// How a new coding chat starts (PRD 7.18).
public struct CodingChatRequest: Sendable, Hashable {
    public var agentId: String
    public var projectPath: String
    public var useWorktree: Bool
    public var branch: String
    public var baseBranch: String
    public var title: String
    public var copyFiles: [String]
    /// Set when a channel lead handed the work over.
    public var handoffChannelId: String?

    public init(agentId: String, projectPath: String, useWorktree: Bool, branch: String, baseBranch: String,
                title: String, copyFiles: [String] = [], handoffChannelId: String? = nil) {
        self.agentId = agentId
        self.projectPath = projectPath
        self.useWorktree = useWorktree
        self.branch = branch
        self.baseBranch = baseBranch
        self.title = title
        self.copyFiles = copyFiles
        self.handoffChannelId = handoffChannelId
    }
}

extension AppDatabase {
    /// Makes the worktree (when asked) and the chat. In the checkout the chat works on the repo's current
    /// branch, or switches to `branch` when it differs and the checkout is clean.
    public func createCodingThread(_ request: CodingChatRequest) throws -> ChatThread {
        guard let repo = Worktree.repoRoot(request.projectPath) else {
            throw Worktree.GitError("\(request.projectPath) isn't a git repository.")
        }
        var workDir = repo
        var worktreePath: String?
        var branch = Worktree.currentBranch(repo)
        if request.useWorktree {
            let made = try Worktree.create(repo: repo, branch: request.branch, base: request.baseBranch,
                                           copyFiles: request.copyFiles)
            workDir = made.path
            worktreePath = made.path
            branch = request.branch
        }
        let title = request.title.trimmingCharacters(in: .whitespacesAndNewlines)
        return try writer.write { db in
            let agent = try Agent.fetchOne(db, key: request.agentId)
            let thread = ChatThread(agentId: request.agentId,
                                    // A worktree chat is named for its branch; a checkout chat for its task.
                                    title: request.useWorktree ? request.branch
                                        : (title.isEmpty ? ChatThread.defaultTitle : String(title.prefix(ChatThread.titleLength))),
                                    provider: agent?.provider, source: .chat, workDir: workDir, projectPath: repo,
                                    branch: branch, baseBranch: request.useWorktree ? request.baseBranch : nil,
                                    worktreePath: worktreePath, handoffChannelId: request.handoffChannelId)
            try thread.insert(db)
            return thread
        }
    }

    /// Sets an agent's project in one write; the first project also gives a Standard agent Developer access.
    public func setAgentProject(_ path: String?, agentId: String) throws {
        try writer.write { db in
            guard var agent = try Agent.fetchOne(db, key: agentId) else { return }
            agent.projectPath = path
            if path != nil, agent.permission == .standard { agent.permission = .developer }
            agent.updatedAt = nowMillis()
            try agent.update(db)
        }
    }

    public func setThreadPR(_ url: String?, threadId: String) throws {
        try writer.write { db in
            try db.execute(sql: "UPDATE thread SET prURL = ?, updatedAt = ? WHERE id = ?", arguments: [url, nowMillis(), threadId])
        }
    }

    /// Remove Worktree: the folder (and its branch when `deleteBranch`) goes; the chat stays, in the repo.
    public func removeWorktree(threadId: String, deleteBranch: Bool) throws {
        guard let thread = try thread(id: threadId), let path = thread.worktreePath, let repo = thread.projectPath else { return }
        try Worktree.remove(repo: repo, path: path, deleteBranch: deleteBranch ? thread.branch : nil)
        try writer.write { db in
            try db.execute(sql: "UPDATE thread SET worktreePath = NULL, workDir = ?, branch = ?, updatedAt = ? WHERE id = ?",
                           arguments: [repo, Worktree.currentBranch(repo), nowMillis(), threadId])
        }
    }

    public func setHandoffRound(_ round: Int, threadId: String) throws {
        try writer.write { db in
            try db.execute(sql: "UPDATE thread SET handoffRound = ? WHERE id = ?", arguments: [round, threadId])
        }
    }

    /// Coding chats of an agent, newest first.
    public func codingThreads(agentId: String) throws -> [ChatThread] {
        try writer.read { db in
            try ChatThread.filter(Column("agentId") == agentId && Column("projectPath") != nil)
                .order(Column("updatedAt").desc).fetchAll(db)
        }
    }
}
