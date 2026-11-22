import Foundation
import GRDB

public enum SpaceError: LocalizedError, Sendable, Equatable {
    case notEmpty(Int)
    case notFound
    case agentBusy

    public var errorDescription: String? {
        switch self {
        case .notEmpty(let n):
            n == 1 ? "This space still has 1 agent. Move it to Personal first."
                : "This space still has \(n) agents. Move them to Personal first."
        case .notFound: "Space not found."
        case .agentBusy: "This agent is working. Stop its run first."
        }
    }
}

// MARK: - Spaces

extension AppDatabase {
    static func fetchSpaces(_ db: Database) throws -> [Space] {
        try Space.order(Column("sortOrder"), Column("createdAt")).fetchAll(db)
    }

    public func spaces() throws -> [Space] {
        try writer.read { try Self.fetchSpaces($0) }
    }

    public func space(id: String) throws -> Space? {
        try writer.read { try Space.fetchOne($0, key: id) }
    }

    public func observeSpaces() -> AsyncThrowingStream<[Space], Error> {
        observeValue { try AppDatabase.fetchSpaces($0) }
    }

    /// Creates a space and its folder `~/Crewbase/<slug>/`. The slug is fixed at creation, so renaming the
    /// space later never moves folders.
    @discardableResult
    public func createSpace(name: String, color: String? = nil, icon: String = "building.2",
                            brief: String = "") throws -> Space {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let space: Space = try writer.write { db in
            let existing = try Self.fetchSpaces(db)
            let slug = WorkspacePaths.spaceSlug(for: trimmed, existing: existing.map(\.slug))
            let swatch = color ?? Space.swatches[existing.count % Space.swatches.count]
            let order = (existing.map(\.sortOrder).max() ?? -1) + 1
            let space = Space(name: trimmed.isEmpty ? "New Space" : trimmed, slug: slug, color: swatch, icon: icon,
                              brief: brief, sortOrder: order)
            try space.insert(db)
            return space
        }
        try FileManager.default.createDirectory(at: paths.spaceDir(slug: space.slug), withIntermediateDirectories: true)
        return space
    }

    /// Saves name, color, icon, brief, default accounts and archive state.
    public func updateSpace(_ space: Space) throws {
        try writer.write { db in
            guard let current = try Space.fetchOne(db, key: space.id) else { throw SpaceError.notFound }
            var next = space
            next.slug = current.slug
            next.createdAt = current.createdAt
            next.updatedAt = nowMillis()
            try next.update(db)
        }
    }

    public func setSpaceArchived(_ archived: Bool, spaceId: String) throws {
        try writer.write { db in
            try db.execute(sql: "UPDATE space SET archived = ?, updatedAt = ? WHERE id = ?",
                           arguments: [archived, nowMillis(), spaceId])
        }
    }

    /// Sets (or with nil, clears) the account new and "Default" agents in the space use for a provider.
    public func setSpaceDefaultAccount(spaceId: String, provider: ProviderID, accountId: String?) throws {
        try writer.write { db in
            guard var space = try Space.fetchOne(db, key: spaceId) else { throw SpaceError.notFound }
            space.defaultAccountByProvider[provider.rawValue] = accountId
            space.updatedAt = nowMillis()
            try space.update(db)
        }
    }

    /// Deletes an empty space. Its shared memories go with it; its folder is removed when it holds
    /// nothing but hidden files, and left alone otherwise.
    public func deleteSpace(id: String) throws {
        let space: Space = try writer.write { db in
            guard let space = try Space.fetchOne(db, key: id) else { throw SpaceError.notFound }
            let count = try Agent.filter(Column("spaceId") == id).fetchCount(db)
            guard count == 0 else { throw SpaceError.notEmpty(count) }
            _ = try space.delete(db)
            return space
        }
        let dir = paths.spaceDir(slug: space.slug)
        let fm = FileManager.default
        let visible = ((try? fm.contentsOfDirectory(atPath: dir.path)) ?? []).filter { !$0.hasPrefix(".") }
        if visible.isEmpty, fm.fileExists(atPath: dir.path) {
            try? fm.removeItem(at: dir)
        }
    }
}

// MARK: - Agents

extension AppDatabase {
    /// Saves the agent's profile and rules (name, title, summary, avatar, color, instructions,
    /// permission, Pin to Dock). Provider, model, account, space and folder have their own methods.
    public func updateAgentProfile(_ agent: Agent) throws {
        try writer.write { db in
            guard var current = try Agent.fetchOne(db, key: agent.id) else { return }
            current.name = agent.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? current.name : agent.name
            current.title = agent.title
            current.summary = agent.summary
            current.avatar = agent.avatar.isEmpty ? current.avatar : agent.avatar
            current.color = agent.color
            current.instructions = agent.instructions
            current.permission = agent.permission
            current.pinnedToDock = agent.pinnedToDock
            current.updatedAt = nowMillis()
            try current.update(db)
        }
    }

    /// Moves an agent to a space (nil = Personal) and moves its workspace folder with it. Chats and the
    /// agent's own memories stay with the agent; shared memories stay with their space. Claude sessions
    /// are copied to the new folder so chats keep resuming; any that can't be found are cleared.
    @discardableResult
    public func moveAgent(id: String, toSpace spaceId: String?, claudeConfigDirs: [URL] = []) throws -> Agent {
        guard var agent = try self.agent(id: id) else { throw RunQueueError.agentNotFound }
        if agent.spaceId == spaceId { return agent }
        let target = try spaceId.flatMap { try space(id: $0) }
        if spaceId != nil, target == nil { throw SpaceError.notFound }
        let parent = paths.spaceDir(slug: target?.slug)
        let old = URL(fileURLWithPath: agent.workspaceDir)
        let taken = Set(try writer.read { db in try String.fetchAll(db, sql: "SELECT workspaceDir FROM agent") })
        let destination = WorkspacePaths.uniqueFolder(base: old.lastPathComponent, in: parent, taken: taken)
        try WorkspacePaths.moveFolder(from: old, to: destination)
        WorkspacePaths.copyClaudeSessions(from: old.path, to: destination.path, configDirs: claudeConfigDirs)
        agent.spaceId = target?.id
        agent.workspaceDir = destination.path
        agent.updatedAt = nowMillis()
        let moved = agent
        try writer.write { db in
            try moved.update(db)
            let threads = try ChatThread.filter(Column("agentId") == id && Column("provider") == ProviderID.claude.rawValue
                                                && Column("sessionId") != nil).fetchAll(db)
            for thread in threads {
                guard let sid = thread.sessionId else { continue }
                if !WorkspacePaths.claudeSessionExists(sid, path: destination.path, configDirs: claudeConfigDirs) {
                    try db.execute(sql: "UPDATE thread SET sessionId = NULL WHERE id = ?", arguments: [thread.id])
                }
            }
        }
        return moved
    }

    /// Deletes an agent with its chats, memories, routines and runs, and moves its workspace folder to
    /// the Trash.
    public func deleteAgent(id: String) throws {
        let removed: Agent? = try writer.write { db in
            guard let agent = try Agent.fetchOne(db, key: id) else { return nil }
            _ = try agent.delete(db)
            try db.execute(sql: "DELETE FROM dockItem WHERE kind = 'agent' AND itemId = ?", arguments: [id])
            return agent
        }
        guard let dir = removed?.workspaceDir, dir.hasPrefix(paths.workspaceRoot.path + "/") else { return }
        let url = URL(fileURLWithPath: dir)
        let fm = FileManager.default
        guard fm.fileExists(atPath: dir) else { return }
        if (try? fm.trashItem(at: url, resultingItemURL: nil)) == nil { try? fm.removeItem(at: url) }
    }

    /// Phases 1–2 kept agent folders in `~/Crewbase/Agents/<slug>/`; they move to
    /// `~/Crewbase/Personal/<slug>/`. A folder that can't be moved stays where it is and keeps working.
    public func migrateLegacyWorkspaces(claudeConfigDirs: [URL] = AppDatabase.defaultClaudeConfigDirs()) throws {
        let legacy = paths.legacyAgentsDir.standardizedFileURL.path + "/"
        let agents = try agents().filter { $0.workspaceDir.hasPrefix(legacy) && $0.spaceId == nil }
        guard !agents.isEmpty else { return }
        let configs = claudeConfigDirs + ((try? self.accounts(provider: .claude)) ?? [])
            .compactMap { $0.configDir.map { URL(fileURLWithPath: $0) } }
        for var agent in agents {
            let old = URL(fileURLWithPath: agent.workspaceDir)
            let taken = Set(try writer.read { db in try String.fetchAll(db, sql: "SELECT workspaceDir FROM agent") })
            let destination = WorkspacePaths.uniqueFolder(base: old.lastPathComponent, in: paths.personalDir, taken: taken)
            do {
                try WorkspacePaths.moveFolder(from: old, to: destination)
            } catch {
                continue
            }
            WorkspacePaths.copyClaudeSessions(from: old.path, to: destination.path, configDirs: configs)
            agent.workspaceDir = destination.path
            let moved = agent
            try writer.write { db in try moved.update(db) }
        }
        // Leave the old folder only if something else still lives there.
        let fm = FileManager.default
        if let rest = try? fm.contentsOfDirectory(atPath: paths.legacyAgentsDir.path),
           rest.allSatisfy({ $0 == ".DS_Store" }) {
            try? fm.removeItem(at: paths.legacyAgentsDir)
        }
    }

    /// `~/.claude` (or `$CLAUDE_CONFIG_DIR`), where "This Mac's Sign-In" keeps Claude sessions.
    public static func defaultClaudeConfigDirs() -> [URL] {
        if let dir = ProcessInfo.processInfo.environment["CLAUDE_CONFIG_DIR"], !dir.isEmpty {
            return [URL(fileURLWithPath: dir)]
        }
        return [FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude", isDirectory: true)]
    }

    /// Claude config folders of every account: the system one plus each added account.
    public func claudeConfigDirs() -> [URL] {
        Self.defaultClaudeConfigDirs() + ((try? accounts(provider: .claude)) ?? [])
            .compactMap { $0.configDir.map { URL(fileURLWithPath: $0) } }
    }
}

// MARK: - Memories

public enum MemoryLimit {
    public static let settingKey = "memoriesPerAgent"
    public static let defaultValue = 256
    public static let range = 32...512
}

public enum MemoryAddResult: Sendable, Equatable {
    case saved(Memory)
    case full(Int)
    case empty
}

extension AppDatabase {
    public func memoryLimit() -> Int {
        let value = (try? setting(MemoryLimit.settingKey, as: Int.self)) ?? MemoryLimit.defaultValue
        return min(max(value, MemoryLimit.range.lowerBound), MemoryLimit.range.upperBound)
    }

    public func memories(agentId: String) throws -> [Memory] {
        try writer.read { try Memory.filter(Column("agentId") == agentId).order(Column("createdAt")).fetchAll($0) }
    }

    public func spaceMemories(spaceId: String) throws -> [Memory] {
        try writer.read { try Memory.filter(Column("spaceId") == spaceId).order(Column("createdAt")).fetchAll($0) }
    }

    public func observeMemories(agentId: String) -> AsyncThrowingStream<[Memory], Error> {
        observeValue { try Memory.filter(Column("agentId") == agentId).order(Column("createdAt")).fetchAll($0) }
    }

    public func observeSpaceMemories(spaceId: String) -> AsyncThrowingStream<[Memory], Error> {
        observeValue { try Memory.filter(Column("spaceId") == spaceId).order(Column("createdAt")).fetchAll($0) }
    }

    /// Adds a memory to an agent, a space or a channel, refusing when that owner already has `memoryLimit()`.
    public func addMemory(agentId: String? = nil, spaceId: String? = nil, channelId: String? = nil, text: String,
                          savedBy: String? = nil) throws -> MemoryAddResult {
        precondition([agentId, spaceId, channelId].compactMap { $0 }.count == 1,
                     "a memory belongs to an agent, a space or a channel")
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .empty }
        let limit = memoryLimit()
        return try writer.write { db in
            let count: Int
            if let agentId {
                count = try Memory.filter(Column("agentId") == agentId).fetchCount(db)
            } else if let spaceId {
                count = try Memory.filter(Column("spaceId") == spaceId).fetchCount(db)
            } else {
                count = try Memory.filter(Column("channelId") == channelId).fetchCount(db)
            }
            guard count < limit else { return .full(limit) }
            let memory = Memory(agentId: agentId, spaceId: spaceId, channelId: channelId, text: trimmed, savedBy: savedBy)
            try memory.insert(db)
            return .saved(memory)
        }
    }

    @discardableResult
    public func deleteMemory(id: String) throws -> Bool {
        try writer.write { db in try Memory.deleteOne(db, key: id) }
    }
}

// MARK: - Skills

extension AppDatabase {
    public func skills() throws -> [Skill] {
        try writer.read { try Skill.order(Column("name")).fetchAll($0) }
    }

    public func observeSkills() -> AsyncThrowingStream<[Skill], Error> {
        observeValue { try Skill.order(Column("name")).fetchAll($0) }
    }

    public func assignedSkills(agentId: String) throws -> [Skill] {
        try writer.read { db in try Self.fetchAssignedSkills(db, agentId: agentId) }
    }

    static func fetchAssignedSkills(_ db: Database, agentId: String) throws -> [Skill] {
        try Skill.fetchAll(db, sql: """
            SELECT s.* FROM skill s JOIN agentSkill a ON a.skillId = s.id WHERE a.agentId = ? ORDER BY s.name
            """, arguments: [agentId])
    }

    public func observeAssignedSkillIds(agentId: String) -> AsyncThrowingStream<Set<String>, Error> {
        observeValue { db in
            Set(try String.fetchAll(db, sql: "SELECT skillId FROM agentSkill WHERE agentId = ?", arguments: [agentId]))
        }
    }

    /// Installs a catalog skill into "Your Skills" (or returns the installed copy).
    @discardableResult
    public func installCatalogSkill(slug: String) throws -> Skill? {
        guard let entry = SkillCatalog.entry(slug: slug) else { return nil }
        return try writer.write { db in
            if let existing = try Skill.filter(Column("slug") == slug).fetchOne(db) { return existing }
            let skill = Skill(slug: entry.slug, name: entry.name, summary: entry.summary, body: entry.body,
                              category: entry.category, source: .marketplace)
            try skill.insert(db)
            return skill
        }
    }

    public func setSkillAssigned(_ assigned: Bool, agentId: String, skillId: String) throws {
        try writer.write { db in
            if assigned {
                try db.execute(sql: "INSERT OR IGNORE INTO agentSkill (agentId, skillId) VALUES (?, ?)",
                               arguments: [agentId, skillId])
            } else {
                try db.execute(sql: "DELETE FROM agentSkill WHERE agentId = ? AND skillId = ?",
                               arguments: [agentId, skillId])
            }
        }
    }

    /// Agents per installed skill, for "Your Skills".
    public func skillAgentCounts() throws -> [String: Int] {
        try writer.read { db in
            var out: [String: Int] = [:]
            for row in try Row.fetchAll(db, sql: "SELECT skillId, COUNT(*) AS n FROM agentSkill GROUP BY skillId") {
                out[row["skillId"]] = row["n"]
            }
            return out
        }
    }

    public func activeRoutineCount(agentId: String) throws -> Int {
        try writer.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM routine WHERE agentId = ? AND active = 1",
                             arguments: [agentId]) ?? 0
        }
    }
}
