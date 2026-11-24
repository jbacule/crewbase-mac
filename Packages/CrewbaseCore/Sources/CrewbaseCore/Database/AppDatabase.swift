import Foundation
import GRDB

/// Where Crewbase keeps its data on disk.
public struct AppPaths: Sendable {
    public var supportDir: URL
    /// `~/Crewbase`: one folder per space (`<space-slug>/`) plus `Personal/`, each holding agent folders.
    public var workspaceRoot: URL

    public init(supportDir: URL, workspaceRoot: URL) {
        self.supportDir = supportDir
        self.workspaceRoot = workspaceRoot
    }

    /// The current instance's paths: `Crewbase` for stable, `Crewbase Dev` for Debug builds, and
    /// `Crewbase Dev Instances/<name>` for a Dev build made in a worktree (`AppInstance`).
    public static var standard: AppPaths { standard(for: AppInstance.current) }

    public static func standard(for environment: AppEnvironment) -> AppPaths {
        standard(for: AppInstance(environment: environment, name: nil))
    }

    public static func standard(for instance: AppInstance) -> AppPaths {
        let fm = FileManager.default
        let support = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        return AppPaths(
            supportDir: support.appendingPathComponent(instance.relativeFolder, isDirectory: true),
            workspaceRoot: fm.homeDirectoryForCurrentUser.appendingPathComponent(instance.relativeFolder, isDirectory: true)
        )
    }

    public var databaseURL: URL { supportDir.appendingPathComponent("crewbase.sqlite") }
    /// One CLI config folder per added account.
    public var accountsDir: URL { supportDir.appendingPathComponent("accounts", isDirectory: true) }
    /// Scratch working folder for Test Connection runs.
    public var testRunDir: URL { supportDir.appendingPathComponent("tmp/test-connection", isDirectory: true) }
    /// Agents in no space.
    public var personalDir: URL { workspaceRoot.appendingPathComponent(WorkspacePaths.personalFolder, isDirectory: true) }
    /// `~/Crewbase/Shared`, created on demand; every agent may read and write it.
    public var sharedDir: URL { workspaceRoot.appendingPathComponent(WorkspacePaths.sharedFolder, isDirectory: true) }
    /// Phases 1–2 kept every agent in `~/Crewbase/Agents/<slug>/`.
    public var legacyAgentsDir: URL { workspaceRoot.appendingPathComponent("Agents", isDirectory: true) }

    /// The folder that holds a space's agents, or Personal's for nil.
    public func spaceDir(slug: String?) -> URL {
        guard let slug else { return personalDir }
        return workspaceRoot.appendingPathComponent(slug, isDirectory: true)
    }
}

public final class AppDatabase: Sendable {
    public let writer: any DatabaseWriter
    public let paths: AppPaths

    public init(writer: any DatabaseWriter, paths: AppPaths) throws {
        self.writer = writer
        self.paths = paths
        try Self.migrator.migrate(writer)
    }

    /// Opens (or creates) the on-disk database in WAL mode with owner-only file permissions.
    public static func openStandard(paths: AppPaths = .standard) throws -> AppDatabase {
        let fm = FileManager.default
        try fm.createDirectory(at: paths.supportDir, withIntermediateDirectories: true,
                               attributes: [.posixPermissions: 0o700])
        try fm.createDirectory(at: paths.workspaceRoot, withIntermediateDirectories: true)
        var config = Configuration()
        config.busyMode = .timeout(5)
        config.prepareDatabase { db in
            try db.execute(sql: "PRAGMA foreign_keys = ON")
        }
        let pool = try DatabasePool(path: paths.databaseURL.path, configuration: config)
        let db = try AppDatabase(writer: pool, paths: paths)
        for suffix in ["", "-wal", "-shm"] {
            let path = paths.databaseURL.path + suffix
            if fm.fileExists(atPath: path) {
                try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path)
            }
        }
        try db.migrateLegacyWorkspaces()
        try db.seedIfNeeded()
        return db
    }

    /// An in-memory database for tests.
    public static func inMemory(paths: AppPaths) throws -> AppDatabase {
        try AppDatabase(writer: DatabaseQueue(), paths: paths)
    }

    // MARK: - Migrations (PRD section 6)

    static var migrator: DatabaseMigrator {
        var m = DatabaseMigrator()
        m.registerMigration("v1") { db in
            try db.create(table: "setting") { t in
                t.primaryKey("key", .text)
                t.column("value", .text).notNull()
            }
            try db.create(table: "account") { t in
                t.primaryKey("id", .text)
                t.column("provider", .text).notNull()
                t.column("label", .text).notNull().defaults(to: "")
                t.column("email", .text)
                t.column("configDir", .text)
                t.column("isDefault", .boolean).notNull().defaults(to: false)
                t.column("createdAt", .integer).notNull()
            }
            try db.create(table: "agent") { t in
                t.primaryKey("id", .text)
                t.column("name", .text).notNull()
                t.column("title", .text).notNull().defaults(to: "")
                t.column("summary", .text).notNull().defaults(to: "")
                t.column("avatar", .text).notNull().defaults(to: "🤖")
                t.column("color", .text).notNull().defaults(to: "#2DD4BF")
                t.column("provider", .text).notNull().defaults(to: "claude")
                t.column("model", .text).notNull()
                t.column("effort", .text)
                t.column("accountId", .text).references("account", onDelete: .setNull)
                t.column("instructions", .text).notNull().defaults(to: "")
                t.column("permission", .text).notNull().defaults(to: "standard")
                t.column("pinnedToDock", .boolean).notNull().defaults(to: false)
                t.column("workspaceDir", .text).notNull()
                t.column("createdAt", .integer).notNull()
                t.column("updatedAt", .integer).notNull()
            }
            try db.create(table: "thread") { t in
                t.primaryKey("id", .text)
                t.column("agentId", .text).notNull().indexed().references("agent", onDelete: .cascade)
                t.column("title", .text).notNull()
                t.column("provider", .text)
                t.column("sessionId", .text)
                t.column("source", .text).notNull().defaults(to: "chat")
                t.column("createdAt", .integer).notNull()
                t.column("updatedAt", .integer).notNull()
            }
            try db.create(table: "message") { t in
                t.primaryKey("id", .text)
                t.column("threadId", .text).notNull().indexed().references("thread", onDelete: .cascade)
                t.column("role", .text).notNull()
                t.column("content", .text).notNull().defaults(to: "")
                t.column("meta", .text).notNull().defaults(to: "{}")
                t.column("createdAt", .integer).notNull()
            }
            try db.create(table: "run") { t in
                t.primaryKey("id", .text)
                t.column("agentId", .text).notNull().indexed().references("agent", onDelete: .cascade)
                t.column("threadId", .text).notNull().references("thread", onDelete: .cascade)
                t.column("accountId", .text)
                t.column("source", .text).notNull()
                t.column("provider", .text).notNull()
                t.column("model", .text).notNull()
                t.column("status", .text).notNull()
                t.column("error", .text)
                t.column("costUsd", .double).notNull().defaults(to: 0)
                t.column("inputTokens", .integer).notNull().defaults(to: 0)
                t.column("outputTokens", .integer).notNull().defaults(to: 0)
                t.column("cacheRead", .integer).notNull().defaults(to: 0)
                t.column("cacheWrite", .integer).notNull().defaults(to: 0)
                t.column("skills", .text).notNull().defaults(to: "[]")
                t.column("startedAt", .integer).notNull().indexed()
                t.column("finishedAt", .integer)
            }
            try db.create(table: "task") { t in
                t.primaryKey("id", .text)
                t.column("agentId", .text).notNull().references("agent", onDelete: .cascade)
                t.column("threadId", .text).references("thread", onDelete: .cascade)
                t.column("prompt", .text).notNull()
                t.column("status", .text).notNull()
                t.column("summary", .text).notNull().defaults(to: "")
                t.column("createdAt", .integer).notNull()
                t.column("updatedAt", .integer).notNull()
            }
            try db.create(table: "routine") { t in
                t.primaryKey("id", .text)
                t.column("agentId", .text).notNull().references("agent", onDelete: .cascade)
                t.column("name", .text).notNull()
                t.column("instruction", .text).notNull()
                t.column("freq", .text).notNull().defaults(to: "daily")
                t.column("weekday", .integer)
                t.column("monthday", .integer)
                t.column("time", .text).notNull().defaults(to: "09:00")
                t.column("active", .boolean).notNull().defaults(to: true)
                t.column("silentToken", .boolean).notNull().defaults(to: true)
                t.column("nextRun", .integer)
                t.column("lastRun", .integer)
                t.column("createdAt", .integer).notNull()
            }
            try db.create(table: "routineRun") { t in
                t.primaryKey("id", .text)
                t.column("routineId", .text).notNull().references("routine", onDelete: .cascade)
                t.column("threadId", .text)
                t.column("status", .text).notNull()
                t.column("note", .text)
                t.column("at", .integer).notNull()
            }
            try db.create(table: "memory") { t in
                t.primaryKey("id", .text)
                t.column("agentId", .text).notNull().indexed().references("agent", onDelete: .cascade)
                t.column("text", .text).notNull()
                t.column("createdAt", .integer).notNull()
            }
            try db.create(table: "skill") { t in
                t.primaryKey("id", .text)
                t.column("slug", .text).notNull().unique()
                t.column("name", .text).notNull()
                t.column("summary", .text).notNull().defaults(to: "")
                t.column("body", .text).notNull().defaults(to: "")
                t.column("category", .text).notNull().defaults(to: "Custom")
                t.column("source", .text).notNull().defaults(to: "custom")
                t.column("createdAt", .integer).notNull()
            }
            try db.create(table: "agentSkill") { t in
                t.column("agentId", .text).notNull().references("agent", onDelete: .cascade)
                t.column("skillId", .text).notNull().references("skill", onDelete: .cascade)
                t.primaryKey(["agentId", "skillId"])
            }
            try db.create(table: "appConnection") { t in
                t.primaryKey("id", .text)
                t.column("account", .text)
                t.column("connectedAt", .integer).notNull()
            }
            try db.create(table: "vaultItem") { t in
                t.primaryKey("id", .text)
                t.column("name", .text).notNull().unique()
                t.column("kind", .text).notNull()
                t.column("createdAt", .integer).notNull()
            }
            try db.create(table: "workflow") { t in
                t.primaryKey("id", .text)
                t.column("name", .text).notNull()
                t.column("graph", .text).notNull().defaults(to: #"{"nodes":[],"edges":[]}"#)
                t.column("nextRun", .integer)
                t.column("createdAt", .integer).notNull()
                t.column("updatedAt", .integer).notNull()
            }
            try db.create(table: "workflowRun") { t in
                t.primaryKey("id", .text)
                t.column("workflowId", .text).notNull().references("workflow", onDelete: .cascade)
                t.column("status", .text).notNull()
                t.column("trigger", .text)
                t.column("log", .text).notNull().defaults(to: "[]")
                t.column("waitingNode", .text)
                t.column("state", .text).notNull().defaults(to: "{}")
                t.column("startedAt", .integer).notNull()
                t.column("finishedAt", .integer)
            }
        }
        m.registerMigration("v2-accounts") { db in
            try db.alter(table: "account") { t in
                t.add(column: "rateLimit", .text)
            }
            // "This Mac's Sign-In" for every provider that supports accounts.
            for provider in ProviderID.allCases where provider.info.accountEnv != nil {
                let hasDefault = try Bool.fetchOne(db, sql: """
                    SELECT EXISTS(SELECT 1 FROM account WHERE provider = ? AND configDir IS NULL)
                    """, arguments: [provider.rawValue]) ?? false
                guard !hasDefault else { continue }
                let anyDefault = try Bool.fetchOne(db, sql: """
                    SELECT EXISTS(SELECT 1 FROM account WHERE provider = ? AND isDefault = 1)
                    """, arguments: [provider.rawValue]) ?? false
                try Account(provider: provider, label: Account.systemLabel, isDefault: !anyDefault).insert(db)
            }
            // Phase 1 kept one Claude snapshot in a setting; move it onto the system account.
            if let raw = try String.fetchOne(db, sql: "SELECT value FROM setting WHERE key = 'rateLimit.claude.default'") {
                try db.execute(sql: """
                    UPDATE account SET rateLimit = ? WHERE provider = 'claude' AND configDir IS NULL
                    """, arguments: [raw])
                try db.execute(sql: "DELETE FROM setting WHERE key = 'rateLimit.claude.default'")
            }
            try db.create(index: "run_on_accountId", on: "run", columns: ["accountId"], ifNotExists: true)
        }
        m.registerMigration("v3-spaces") { db in
            try db.create(table: "space") { t in
                t.primaryKey("id", .text)
                t.column("name", .text).notNull()
                t.column("slug", .text).notNull().unique(onConflict: .abort).collate(.nocase)
                t.column("color", .text).notNull().defaults(to: "#2DD4BF")
                t.column("icon", .text).notNull().defaults(to: "building.2")
                t.column("brief", .text).notNull().defaults(to: "")
                t.column("defaultAccountByProvider", .text).notNull().defaults(to: "{}")
                t.column("globalFallbackOff", .text).notNull().defaults(to: "[]")
                t.column("sortOrder", .integer).notNull().defaults(to: 0)
                t.column("archived", .boolean).notNull().defaults(to: false)
                t.column("createdAt", .integer).notNull()
                t.column("updatedAt", .integer).notNull()
            }
            try db.alter(table: "agent") { t in
                t.add(column: "spaceId", .text).references("space", onDelete: .setNull)
            }
            try db.create(index: "agent_on_spaceId", on: "agent", columns: ["spaceId"])
            try db.alter(table: "run") { t in
                t.add(column: "spaceId", .text)
            }
            try db.create(index: "run_on_spaceId", on: "run", columns: ["spaceId"])
            // memory.agentId becomes nullable and gains spaceId; SQLite needs a table rebuild for that.
            try db.create(table: "memory_new") { t in
                t.primaryKey("id", .text)
                t.column("agentId", .text).indexed().references("agent", onDelete: .cascade)
                t.column("spaceId", .text).indexed().references("space", onDelete: .cascade)
                t.column("text", .text).notNull()
                t.column("savedBy", .text)
                t.column("createdAt", .integer).notNull()
                t.check(sql: "(agentId IS NULL) <> (spaceId IS NULL)")
            }
            try db.execute(sql: """
                INSERT INTO memory_new (id, agentId, text, createdAt) SELECT id, agentId, text, createdAt FROM memory
                """)
            try db.drop(table: "memory")
            try db.rename(table: "memory_new", to: "memory")
            try db.create(index: "agentSkill_on_skillId", on: "agentSkill", columns: ["skillId"])
        }
        // Usage history outlives agents, threads, spaces and accounts: `run` drops its cascading foreign
        // keys (the ids stay as plain values) and keeps the agent's and space's names from run time.
        // SQLite can't drop a foreign key in place, so this is GRDB's table-rebuild pattern; the migrator
        // turns foreign keys off for the migration and checks them before committing.
        m.registerMigration("v4-keep-run-history") { db in
            try db.create(table: "run_new") { t in
                t.primaryKey("id", .text)
                t.column("agentId", .text).notNull()
                t.column("threadId", .text).notNull()
                t.column("accountId", .text)
                t.column("source", .text).notNull()
                t.column("provider", .text).notNull()
                t.column("model", .text).notNull()
                t.column("status", .text).notNull()
                t.column("error", .text)
                t.column("costUsd", .double).notNull().defaults(to: 0)
                t.column("inputTokens", .integer).notNull().defaults(to: 0)
                t.column("outputTokens", .integer).notNull().defaults(to: 0)
                t.column("cacheRead", .integer).notNull().defaults(to: 0)
                t.column("cacheWrite", .integer).notNull().defaults(to: 0)
                t.column("skills", .text).notNull().defaults(to: "[]")
                t.column("startedAt", .integer).notNull()
                t.column("finishedAt", .integer)
                t.column("spaceId", .text)
                t.column("agentName", .text).notNull().defaults(to: "")
                t.column("spaceName", .text)
            }
            let columns = """
                id, agentId, threadId, accountId, source, provider, model, status, error, costUsd, inputTokens,
                outputTokens, cacheRead, cacheWrite, skills, startedAt, finishedAt, spaceId
                """
            try db.execute(sql: """
                INSERT INTO run_new (\(columns), agentName, spaceName)
                SELECT \(columns),
                       COALESCE((SELECT a.name FROM agent a WHERE a.id = run.agentId), ''),
                       (SELECT s.name FROM space s WHERE s.id = run.spaceId)
                FROM run
                """)
            try db.drop(table: "run")
            try db.rename(table: "run_new", to: "run")
            try db.create(index: "run_on_agentId", on: "run", columns: ["agentId"])
            try db.create(index: "run_on_startedAt", on: "run", columns: ["startedAt"])
            try db.create(index: "run_on_accountId", on: "run", columns: ["accountId"])
            try db.create(index: "run_on_spaceId", on: "run", columns: ["spaceId"])
        }
        // App connections become per app and per space (nil = Global). The v1 table was never written.
        m.registerMigration("v5-app-connections") { db in
            try db.drop(table: "appConnection")
            try db.create(table: "appConnection") { t in
                t.primaryKey("id", .text)
                t.column("app", .text).notNull()
                t.column("spaceId", .text).indexed().references("space", onDelete: .cascade)
                t.column("account", .text)
                t.column("connectedAt", .integer).notNull()
            }
            // One connection per app per space, and one Global (NULL spaceId) per app.
            try db.execute(sql: "CREATE UNIQUE INDEX appConnection_on_app_space ON appConnection(app, IFNULL(spaceId, ''))")
        }
        // Workflows may belong to a space for filtering (PRD 7.13); deleting the space keeps the workflow.
        // Workflow runs still cascade with their workflow; `run` (usage) rows keep no foreign keys.
        m.registerMigration("v6-workflows") { db in
            try db.alter(table: "workflow") { t in
                t.add(column: "spaceId", .text).references("space", onDelete: .setNull)
            }
            try db.create(index: "workflow_on_spaceId", on: "workflow", columns: ["spaceId"])
            try db.create(index: "workflowRun_on_workflowId", on: "workflowRun", columns: ["workflowId", "startedAt"])
            try db.create(index: "workflowRun_on_status", on: "workflowRun", columns: ["status"])
        }
        // Phase 10 (PRD 6, 7.3.2, 7.3.3): channels, their members and messages, an agent's thread per
        // channel, open thread tabs, and channel-scoped memories.
        m.registerMigration("v7-channels") { db in
            try db.create(table: "channel") { t in
                t.primaryKey("id", .text)
                t.column("spaceId", .text).indexed().references("space", onDelete: .setNull)
                t.column("name", .text).notNull()
                t.column("title", .text).notNull().defaults(to: "")
                t.column("instructions", .text).notNull().defaults(to: "")
                t.column("leadAgentId", .text).references("agent", onDelete: .setNull)
                t.column("keepMemories", .boolean).notNull().defaults(to: false)
                t.column("createdAt", .integer).notNull()
                t.column("updatedAt", .integer).notNull()
                t.column("lastReadAt", .integer).notNull().defaults(to: 0)
            }
            try db.create(table: "channelMember") { t in
                t.column("channelId", .text).notNull().references("channel", onDelete: .cascade)
                t.column("agentId", .text).notNull().indexed().references("agent", onDelete: .cascade)
                t.column("addedAt", .integer).notNull()
                t.primaryKey(["channelId", "agentId"])
            }
            // agentId is a plain value: a deleted agent's replies stay in the channel's history.
            try db.create(table: "channelMessage") { t in
                t.primaryKey("id", .text)
                t.column("channelId", .text).notNull().references("channel", onDelete: .cascade)
                t.column("role", .text).notNull()
                t.column("agentId", .text)
                t.column("content", .text).notNull().defaults(to: "")
                t.column("meta", .text).notNull().defaults(to: "{}")
                t.column("createdAt", .integer).notNull()
            }
            try db.create(index: "channelMessage_on_channelId_createdAt", on: "channelMessage",
                          columns: ["channelId", "createdAt"])
            try db.alter(table: "thread") { t in
                t.add(column: "channelId", .text).references("channel", onDelete: .cascade)
            }
            try db.create(index: "thread_on_channelId", on: "thread", columns: ["channelId"])
            try db.create(table: "openTab") { t in
                t.column("agentId", .text).notNull().references("agent", onDelete: .cascade)
                t.column("threadId", .text).notNull().indexed().references("thread", onDelete: .cascade)
                t.column("position", .integer).notNull()
                t.primaryKey(["agentId", "threadId"])
            }
            // memory gains channelId, and its check becomes "exactly one owner": a table rebuild. The old
            // table's indexes still carry v3's "memory_new_on_…" names, so they are dropped with it first.
            try db.create(table: "memory_v7") { t in
                t.primaryKey("id", .text)
                t.column("agentId", .text).references("agent", onDelete: .cascade)
                t.column("spaceId", .text).references("space", onDelete: .cascade)
                t.column("channelId", .text).references("channel", onDelete: .cascade)
                t.column("text", .text).notNull()
                t.column("savedBy", .text)
                t.column("createdAt", .integer).notNull()
                t.check(sql: "(agentId IS NOT NULL) + (spaceId IS NOT NULL) + (channelId IS NOT NULL) = 1")
            }
            try db.execute(sql: """
                INSERT INTO memory_v7 (id, agentId, spaceId, text, savedBy, createdAt)
                SELECT id, agentId, spaceId, text, savedBy, createdAt FROM memory
                """)
            try db.drop(table: "memory")
            try db.rename(table: "memory_v7", to: "memory")
            try db.create(index: "memory_on_agentId", on: "memory", columns: ["agentId"])
            try db.create(index: "memory_on_spaceId", on: "memory", columns: ["spaceId"])
            try db.create(index: "memory_on_channelId", on: "memory", columns: ["channelId"])
        }
        // Phase 10 (PRD 7.3.1): the chat list's row menu (pin, mark unread, mute, hide) and Manual order.
        m.registerMigration("v8-chat-list-flags") { db in
            for table in ["agent", "channel"] {
                try db.alter(table: table) { t in
                    t.add(column: "pinned", .boolean).notNull().defaults(to: false)
                    t.add(column: "muted", .boolean).notNull().defaults(to: false)
                    t.add(column: "hidden", .boolean).notNull().defaults(to: false)
                    t.add(column: "markedUnread", .boolean).notNull().defaults(to: false)
                    t.add(column: "listOrder", .integer)
                }
            }
        }
        // Phase 11 (PRD 6, 7.3.4): agent settings — chat color, backup models, while-working mode,
        // folders, new-chat and plan rules, and the Notify Me level.
        m.registerMigration("v9-agent-settings") { db in
            try db.alter(table: "agent") { t in
                t.add(column: "chatColor", .text)
                t.add(column: "backupModels", .text).notNull().defaults(to: "[]")
                t.add(column: "askBeforeSwitching", .boolean).notNull().defaults(to: true)
                t.add(column: "whileWorking", .text).notNull().defaults(to: WhileWorking.default.rawValue)
                t.add(column: "extraFolders", .text).notNull().defaults(to: "[]")
                t.add(column: "excludedFolders", .text).notNull().defaults(to: "[]")
                t.add(column: "autoNewChat", .boolean).notNull().defaults(to: false)
                t.add(column: "showPlanFirst", .boolean).notNull().defaults(to: false)
                t.add(column: "notifyLevel", .text).notNull().defaults(to: NotifyLevel.all.rawValue)
            }
            // A muted agent already posts nothing.
            try db.execute(sql: "UPDATE agent SET notifyLevel = ? WHERE muted = 1", arguments: [NotifyLevel.nothing.rawValue])
        }
        // Phase 12 (PRD 6, 7.3.6): reactions, pinned messages, files an agent attached to a reply, and the
        // transcript a branched thread's first run starts with.
        m.registerMigration("v10-rich-messages") { db in
            try db.create(table: "messageReaction") { t in
                t.column("messageId", .text).notNull().references("message", onDelete: .cascade)
                t.column("emoji", .text).notNull()
                t.column("actor", .text).notNull()
                t.column("createdAt", .integer).notNull()
                t.primaryKey(["messageId", "emoji", "actor"])
            }
            try db.create(table: "messagePin") { t in
                t.primaryKey("messageId", .text).references("message", onDelete: .cascade)
                t.column("threadId", .text).notNull().indexed().references("thread", onDelete: .cascade)
                t.column("pinnedAt", .integer).notNull()
            }
            try db.create(table: "messageAttachment") { t in
                t.primaryKey("id", .text)
                t.column("messageId", .text).notNull().indexed().references("message", onDelete: .cascade)
                t.column("path", .text).notNull()
                t.column("name", .text).notNull()
                t.column("size", .integer).notNull().defaults(to: 0)
                t.column("kind", .text).notNull()
                t.column("addedBy", .text).notNull()
                t.column("createdAt", .integer).notNull()
            }
            try db.alter(table: "thread") { t in
                t.add(column: "seedTranscript", .text)
            }
        }
        // Phase 13 (PRD 7.16): Computer Use per agent, the tool server's request queue, and the Agents on
        // the Dock list (agents and channels), seeded from Pin to Dock in the dock's saved order.
        m.registerMigration("v11-this-computer") { db in
            try db.alter(table: "agent") { t in
                t.add(column: "computerUse", .boolean).notNull().defaults(to: false)
            }
            try db.create(table: "dockItem") { t in
                t.column("kind", .text).notNull()
                t.column("itemId", .text).notNull()
                t.column("position", .integer).notNull()
                t.primaryKey(["kind", "itemId"])
            }
            try db.create(table: "computerRequest") { t in
                t.primaryKey("id", .text)
                t.column("agentId", .text).notNull()
                t.column("threadId", .text)
                t.column("messageId", .text)
                t.column("tool", .text).notNull()
                t.column("arguments", .text).notNull().defaults(to: "{}")
                t.column("status", .text).notNull().indexed()
                t.column("result", .text)
                t.column("imagePath", .text)
                t.column("createdAt", .integer).notNull()
                t.column("updatedAt", .integer).notNull()
            }
            let pinned = try String.fetchAll(db, sql: "SELECT id FROM agent WHERE pinnedToDock = 1 ORDER BY createdAt, rowid")
            let raw = try String.fetchOne(db, sql: "SELECT value FROM setting WHERE key = ?", arguments: [DockSettings.key])
            let order = raw.flatMap { try? JSONDecoder().decode(DockSettings.self, from: Data($0.utf8)) }?.order ?? []
            for (index, id) in DockOrder.ordered(pinned: pinned, order: order).enumerated() {
                try db.execute(sql: "INSERT INTO dockItem (kind, itemId, position) VALUES ('agent', ?, ?)",
                               arguments: [id, index])
            }
        }
        // Phase 15 (PRD 7.18): coding agents. An agent's project and rules, coding chats' folders and
        // branches, and the tool server's queue of commands waiting for the person's Allow.
        m.registerMigration("v12-coding") { db in
            try db.alter(table: "agent") { t in
                t.add(column: "projectPath", .text)
                t.add(column: "worktreeByDefault", .boolean).notNull().defaults(to: true)
                t.add(column: "worktreeCopyFiles", .text).notNull().defaults(to: "[]")
                t.add(column: "allowedCommands", .text).notNull().defaults(to: "[]")
            }
            try db.alter(table: "thread") { t in
                t.add(column: "workDir", .text)
                t.add(column: "projectPath", .text)
                t.add(column: "branch", .text)
                t.add(column: "baseBranch", .text)
                t.add(column: "worktreePath", .text)
                t.add(column: "prURL", .text)
                t.add(column: "handoffChannelId", .text)
                t.add(column: "handoffRound", .integer).notNull().defaults(to: 0)
            }
            try db.create(table: "commandRequest") { t in
                t.primaryKey("id", .text)
                t.column("agentId", .text).notNull()
                t.column("threadId", .text)
                t.column("messageId", .text)
                t.column("toolName", .text).notNull()
                t.column("input", .text).notNull().defaults(to: "{}")
                t.column("summary", .text).notNull().defaults(to: "")
                t.column("reason", .text)
                t.column("rule", .text)
                t.column("status", .text).notNull().indexed()
                t.column("createdAt", .integer).notNull()
                t.column("updatedAt", .integer).notNull()
            }
        }
        // Several accounts per scope for Gmail and Google Chat (`AppID.severalAccounts`): one row per
        // (app, scope, lowercased account) for those, one per (app, scope) for every other app.
        m.registerMigration("v13-several-accounts") { db in
            try db.execute(sql: """
                DROP INDEX IF EXISTS appConnection_on_app_space;
                CREATE UNIQUE INDEX appConnection_on_app_space ON appConnection(app, IFNULL(spaceId, ''))
                    WHERE app NOT IN ('gmail', 'gchat');
                CREATE UNIQUE INDEX appConnection_on_app_space_account
                    ON appConnection(app, IFNULL(spaceId, ''), LOWER(IFNULL(account, '')))
                    WHERE app IN ('gmail', 'gchat');
                """)
        }
        // Google Calendar joins the apps with several accounts per scope.
        m.registerMigration("v14-calendar-accounts") { db in
            try db.execute(sql: """
                DROP INDEX IF EXISTS appConnection_on_app_space;
                DROP INDEX IF EXISTS appConnection_on_app_space_account;
                CREATE UNIQUE INDEX appConnection_on_app_space ON appConnection(app, IFNULL(spaceId, ''))
                    WHERE app NOT IN ('gmail', 'gcal', 'gchat');
                CREATE UNIQUE INDEX appConnection_on_app_space_account
                    ON appConnection(app, IFNULL(spaceId, ''), LOWER(IFNULL(account, '')))
                    WHERE app IN ('gmail', 'gcal', 'gchat');
                """)
        }
        // Auto Mode for Developer agents: Claude Code's classifier decides which actions need asking.
        m.registerMigration("v15-auto-mode") { db in
            try db.alter(table: "agent") { t in
                t.add(column: "autoMode", .boolean).notNull().defaults(to: false)
            }
        }
        return m
    }
}

// MARK: - Settings

extension AppDatabase {
    public func setting<T: Decodable>(_ key: String, as type: T.Type) throws -> T? {
        try writer.read { db in
            guard let raw = try String.fetchOne(db, sql: "SELECT value FROM setting WHERE key = ?", arguments: [key]),
                  let data = raw.data(using: .utf8) else { return nil }
            return try? JSONDecoder().decode(T.self, from: data)
        }
    }

    public func setSetting<T: Encodable>(_ key: String, _ value: T) throws {
        let data = try JSONEncoder().encode(value)
        let raw = String(decoding: data, as: UTF8.self)
        try writer.write { db in
            try db.execute(sql: """
                INSERT INTO setting (key, value) VALUES (?, ?)
                ON CONFLICT(key) DO UPDATE SET value = excluded.value
                """, arguments: [key, raw])
        }
    }
}

// MARK: - Agents

extension AppDatabase {
    public static let seedAgentName = "Assistant"

    /// Seeds the "Assistant" agent the first time the app launches.
    @discardableResult
    public func seedIfNeeded() throws -> Agent? {
        if try setting("didSeed", as: Bool.self) == true { return nil }
        let existing = try writer.read { try Agent.fetchCount($0) }
        var seeded: Agent?
        if existing == 0 {
            seeded = try createAgent(name: Self.seedAgentName, provider: .claude, model: "claude-sonnet-5-5",
                                     effort: "medium", avatar: "✨",
                                     summary: "A helpful generalist for everyday questions and tasks.")
        }
        try setSetting("didSeed", true)
        return seeded
    }

    /// Creates an agent and its workspace folder at ~/Crewbase/<space-slug or Personal>/<slug>/.
    @discardableResult
    public func createAgent(name: String, provider: ProviderID = .claude, model: String? = nil,
                            effort: String? = "medium", avatar: String = "🤖", color: String = "#2DD4BF",
                            title: String = "", summary: String = "", instructions: String = "",
                            spaceId: String? = nil) throws -> Agent {
        let space = try spaceId.flatMap { id in try writer.read { try Space.fetchOne($0, key: id) } }
        let workspace = try makeWorkspace(for: name, in: paths.spaceDir(slug: space?.slug))
        let agent = Agent(spaceId: space?.id, name: name, title: title, summary: summary, avatar: avatar, color: color,
                          provider: provider, model: model, effort: provider.info.normalizedEffort(effort),
                          instructions: instructions, workspaceDir: workspace.path)
        try writer.write { db in try agent.insert(db) }
        return agent
    }

    /// Creates a new agent folder inside `parent`, named after the agent and unique among folders on disk
    /// and workspaces in the database.
    func makeWorkspace(for name: String, in parent: URL) throws -> URL {
        let taken = Set(try writer.read { db in try String.fetchAll(db, sql: "SELECT workspaceDir FROM agent") })
        let dir = WorkspacePaths.uniqueFolder(base: Self.slug(name), in: parent, taken: taken)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    public static func slug(_ name: String, fallback: String = "agent") -> String {
        let lowered = name.lowercased().folding(options: .diacriticInsensitive, locale: nil)
        var out = ""
        var lastDash = false
        for ch in lowered.unicodeScalars {
            if CharacterSet.alphanumerics.contains(ch), ch.isASCII {
                out.unicodeScalars.append(ch)
                lastDash = false
            } else if !lastDash, !out.isEmpty {
                out.append("-")
                lastDash = true
            }
        }
        while out.hasSuffix("-") { out.removeLast() }
        return out.isEmpty ? fallback : out
    }

    public func agent(id: String) throws -> Agent? {
        try writer.read { try Agent.fetchOne($0, key: id) }
    }

    public func agents() throws -> [Agent] {
        try writer.read { try Agent.order(Column("createdAt")).fetchAll($0) }
    }

    /// Changes an agent's provider, model and effort. A provider change clears every thread's CLI session,
    /// because sessions cannot be resumed across providers.
    public func updateAgentModel(agentId: String, provider: ProviderID, model: String, effort: String?) throws {
        try writer.write { db in
            guard var agent = try Agent.fetchOne(db, key: agentId) else { return }
            let changed = agent.provider != provider
            agent.provider = provider
            agent.model = provider.info.models.contains { $0.id == model } || !changed ? model : provider.info.defaultModel
            // Accounts belong to one provider.
            if changed { agent.accountId = nil }
            agent.effort = provider.info.normalizedEffort(effort)
            agent.updatedAt = nowMillis()
            try agent.update(db)
            if changed {
                try db.execute(sql: "UPDATE thread SET sessionId = NULL, provider = ? WHERE agentId = ?",
                               arguments: [provider.rawValue, agentId])
            }
        }
    }

}

// MARK: - Threads and messages

extension AppDatabase {
    @discardableResult
    public func createThread(agentId: String, title: String = ChatThread.defaultTitle,
                             source: ThreadSource = .chat) throws -> ChatThread {
        try writer.write { db in
            let agent = try Agent.fetchOne(db, key: agentId)
            let thread = ChatThread(agentId: agentId, title: title, provider: agent?.provider, source: source)
            try thread.insert(db)
            return thread
        }
    }

    public func thread(id: String) throws -> ChatThread? {
        try writer.read { try ChatThread.fetchOne($0, key: id) }
    }

    /// The agent's own threads, newest first. Channel threads stay out of its tabs and picker.
    public func threads(agentId: String) throws -> [ChatThread] {
        try writer.read { db in
            try ChatThread.filter(Column("agentId") == agentId && Column("channelId") == nil
                                  && Column("source") != ThreadSource.side.rawValue)
                .order(Column("updatedAt").desc).fetchAll(db)
        }
    }

    public func messages(threadId: String) throws -> [ChatMessage] {
        try writer.read { db in
            try ChatMessage.filter(Column("threadId") == threadId).order(Column("createdAt"), Column("rowid")).fetchAll(db)
        }
    }

    /// Inserts the user's message and names a new thread after it.
    @discardableResult
    public func addUserMessage(threadId: String, text: String, attachments: [String] = [],
                               kind: MessageKind? = nil, replyTo: MessageReplyRef? = nil) throws -> ChatMessage {
        try writer.write { db in
            let message = ChatMessage(threadId: threadId, role: .user, content: text,
                                      meta: MessageMeta(attachments: attachments.isEmpty ? nil : attachments,
                                                        kind: kind, replyTo: replyTo))
            let count = try ChatMessage.filter(Column("threadId") == threadId).fetchCount(db)
            try message.insert(db)
            if count == 0 {
                let title = String(text.trimmingCharacters(in: .whitespacesAndNewlines)
                    .replacingOccurrences(of: "\n", with: " ").prefix(ChatThread.titleLength))
                try db.execute(sql: "UPDATE thread SET title = ? WHERE id = ? AND title = ?",
                               arguments: [title.isEmpty ? ChatThread.defaultTitle : title, threadId, ChatThread.defaultTitle])
            }
            try db.execute(sql: "UPDATE thread SET updatedAt = ? WHERE id = ?", arguments: [nowMillis(), threadId])
            return message
        }
    }

    /// Searches thread titles and message text.
    public func search(_ query: String, limit: Int = 40) throws -> [SearchHit] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return [] }
        let escaped = q.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "%", with: "\\%").replacingOccurrences(of: "_", with: "\\_")
        let pattern = "%\(escaped)%"
        return try writer.read { db in
            let rows = try Row.fetchAll(db, sql: """
                SELECT t.*, a.name AS agentName, a.avatar AS agentAvatar, a.color AS agentColor,
                  (SELECT m.content FROM message m WHERE m.threadId = t.id AND m.content LIKE :p ESCAPE '\\'
                   ORDER BY m.createdAt DESC LIMIT 1) AS snippet
                FROM thread t JOIN agent a ON a.id = t.agentId
                WHERE t.channelId IS NULL AND t.source != 'side' AND (t.title LIKE :p ESCAPE '\\'
                   OR EXISTS (SELECT 1 FROM message m WHERE m.threadId = t.id AND m.content LIKE :p ESCAPE '\\'))
                ORDER BY t.updatedAt DESC LIMIT :limit
                """, arguments: ["p": pattern, "limit": limit])
            return try rows.map { row in
                SearchHit(thread: try ChatThread(row: row), agentName: row["agentName"],
                          agentAvatar: row["agentAvatar"], agentColor: row["agentColor"],
                          snippet: Self.snippet(row["snippet"], around: q))
            }
        }
    }

    static func snippet(_ text: String?, around query: String) -> String? {
        guard let text else { return nil }
        let flat = text.replacingOccurrences(of: "\n", with: " ")
        guard let range = flat.range(of: query, options: .caseInsensitive) else { return String(flat.prefix(90)) }
        let start = flat.index(range.lowerBound, offsetBy: -30, limitedBy: flat.startIndex) ?? flat.startIndex
        let prefix = start == flat.startIndex ? "" : "…"
        return prefix + String(flat[start...].prefix(90))
    }

    /// The agent's main chat: its first chat thread. Every other thread is a side thread (PRD 7.3.2).
    /// Renames a thread (the phone's Rename, PRD 7.20).
    public func renameThread(id: String, title: String) throws {
        let clean = String(title.trimmingCharacters(in: .whitespacesAndNewlines).prefix(80))
        guard !clean.isEmpty else { return }
        try writer.write { db in
            try db.execute(sql: "UPDATE thread SET title = ?, updatedAt = ? WHERE id = ?", arguments: [clean, nowMillis(), id])
        }
    }

    public func mainThread(agentId: String) throws -> ChatThread? {
        try writer.read { try Self.fetchMainThread($0, agentId: agentId) }
    }

    static func fetchMainThread(_ db: Database, agentId: String) throws -> ChatThread? {
        // Coding chats are always side threads (PRD 7.18).
        try ChatThread.filter(Column("agentId") == agentId && Column("channelId") == nil
                              && Column("source") == ThreadSource.chat.rawValue && Column("projectPath") == nil)
            .order(Column("createdAt"), Column("rowid")).fetchOne(db)
    }

    /// Agents with the latest message of their main chat (side threads don't change the row).
    static func fetchAgentSummaries(_ db: Database) throws -> [AgentSummary] {
        let agents = try Agent.order(Column("createdAt")).fetchAll(db)
        let rows = try Row.fetchAll(db, sql: """
            WITH main AS (
              SELECT t.agentId AS agentId, t.id AS threadId FROM thread t
              WHERE t.source = 'chat' AND t.channelId IS NULL
                AND t.rowid = (SELECT t2.rowid FROM thread t2 WHERE t2.agentId = t.agentId AND t2.source = 'chat'
                               AND t2.channelId IS NULL ORDER BY t2.createdAt, t2.rowid LIMIT 1)
            )
            SELECT main.agentId AS agentId, m.content AS content, m.createdAt AS createdAt
            FROM main JOIN message m ON m.threadId = main.threadId
            WHERE m.rowid = (SELECT m2.rowid FROM message m2 WHERE m2.threadId = main.threadId AND m2.role != 'system'
                             ORDER BY m2.createdAt DESC, m2.rowid DESC LIMIT 1)
            """)
        var last: [String: (String, Int64)] = [:]
        for row in rows {
            last[row["agentId"]] = (row["content"], row["createdAt"])
        }
        return agents.map { agent in
            let entry = last[agent.id]
            // Plain text: no Markdown in the chat list row (PRD 7.17).
            let preview = entry.map { PlainPreview.of($0.0, limit: 120) }
            return AgentSummary(agent: agent, lastMessage: preview, lastAt: entry?.1)
        }
    }
}

// MARK: - Observation (async streams so the app target does not need to import GRDB)

extension AppDatabase {
    func observeValue<T: Sendable & Equatable>(_ fetch: @escaping @Sendable (Database) throws -> T)
        -> AsyncThrowingStream<T, Error> {
        let observation = ValueObservation.tracking(fetch).removeDuplicates()
        let writer = self.writer
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    for try await value in observation.values(in: writer) {
                        continuation.yield(value)
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    public func observeAgentSummaries() -> AsyncThrowingStream<[AgentSummary], Error> {
        observeValue { try AppDatabase.fetchAgentSummaries($0) }
    }

    public func observeThreads(agentId: String) -> AsyncThrowingStream<[ChatThread], Error> {
        observeValue { db in
            try ChatThread.filter(Column("agentId") == agentId && Column("channelId") == nil
                                  && Column("source") != ThreadSource.side.rawValue)
                .order(Column("updatedAt").desc).fetchAll(db)
        }
    }

    public func observeMessages(threadId: String) -> AsyncThrowingStream<[ChatMessage], Error> {
        observeValue { db in
            try ChatMessage.filter(Column("threadId") == threadId).order(Column("createdAt"), Column("rowid")).fetchAll(db)
        }
    }
}
