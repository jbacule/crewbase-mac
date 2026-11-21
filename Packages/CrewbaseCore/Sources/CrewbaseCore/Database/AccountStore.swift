import Foundation
import GRDB

/// Setting keys used by Settings › Providers.
public enum SettingKey {
    public static let useMyClaudeSetup = "useMyClaudeSetup"
    public static let defaultProvider = "defaultProvider"
    public static let timezone = "timezone"
    /// Threads that may run at the same time (0 = no limit). Settings › Agent Defaults.
    public static let maxConcurrentRuns = "maxConcurrentRuns"
    public static func pooling(_ provider: ProviderID) -> String { "pool.\(provider.rawValue)" }
    public static func defaultModel(_ provider: ProviderID) -> String { "defaultModel.\(provider.rawValue)" }
    public static func hiddenModels(_ provider: ProviderID) -> String { "hiddenModels.\(provider.rawValue)" }
}

/// Provider preferences read together by the UI and the run queue.
public struct ProviderSettings: Sendable, Hashable {
    public var useMyClaudeSetup = false
    public var defaultProvider: ProviderID = .claude
    public var pooling: [ProviderID: Bool] = [:]
    public var defaultModels: [ProviderID: String] = [:]
    public var hiddenModels: [ProviderID: Set<String>] = [:]

    public init() {}

    public func defaultModel(_ provider: ProviderID) -> String {
        if let model = defaultModels[provider], provider.info.models.contains(where: { $0.id == model }) {
            return model
        }
        return provider.info.defaultModel
    }

    public func isPooling(_ provider: ProviderID) -> Bool { provider == .claude && pooling[provider] == true }

    /// Models shown in pickers. The agent's current model always stays visible.
    public func visibleModels(_ provider: ProviderID, keeping current: String? = nil) -> [ModelOption] {
        let hidden = hiddenModels[provider] ?? []
        return provider.info.models.filter { !hidden.contains($0.id) || $0.id == current }
    }
}

extension AppDatabase {
    static func fetchProviderSettings(_ db: Database) throws -> ProviderSettings {
        func value<T: Decodable>(_ key: String, _ type: T.Type) throws -> T? {
            guard let raw = try String.fetchOne(db, sql: "SELECT value FROM setting WHERE key = ?", arguments: [key])
            else { return nil }
            return try? JSONDecoder().decode(T.self, from: Data(raw.utf8))
        }
        var s = ProviderSettings()
        s.useMyClaudeSetup = try value(SettingKey.useMyClaudeSetup, Bool.self) ?? false
        if let raw = try value(SettingKey.defaultProvider, String.self), let p = ProviderID(rawValue: raw) {
            s.defaultProvider = p
        }
        for provider in ProviderID.allCases {
            s.pooling[provider] = try value(SettingKey.pooling(provider), Bool.self)
            s.defaultModels[provider] = try value(SettingKey.defaultModel(provider), String.self)
            if let hidden = try value(SettingKey.hiddenModels(provider), [String].self) {
                s.hiddenModels[provider] = Set(hidden)
            }
        }
        return s
    }

    public func providerSettings() throws -> ProviderSettings {
        try writer.read { try Self.fetchProviderSettings($0) }
    }

    public func observeProviderSettings() -> AsyncThrowingStream<ProviderSettings, Error> {
        observeValue { try AppDatabase.fetchProviderSettings($0) }
    }

    public func setModelHidden(_ hidden: Bool, provider: ProviderID, model: String) throws {
        var set = try providerSettings().hiddenModels[provider] ?? []
        if hidden { set.insert(model) } else { set.remove(model) }
        try setSetting(SettingKey.hiddenModels(provider), set.sorted())
    }
}

// MARK: - Accounts

public enum AccountError: LocalizedError, Sendable {
    case notSupported(ProviderID)
    case cannotRemoveSystem

    public var errorDescription: String? {
        switch self {
        case .notSupported(let p): "\(p.info.name) does not support multiple accounts in Crewbase."
        case .cannotRemoveSystem: "This Mac's sign-in can't be removed. Sign out in Terminal instead."
        }
    }
}

extension AppDatabase {
    public func accounts(provider: ProviderID? = nil) throws -> [Account] {
        try writer.read { db in try Self.fetchAccounts(db, provider: provider) }
    }

    static func fetchAccounts(_ db: Database, provider: ProviderID? = nil) throws -> [Account] {
        var request = Account.all()
        if let provider { request = request.filter(Column("provider") == provider.rawValue) }
        // System account first, then in the order they were added.
        return try request.order(sql: "configDir IS NOT NULL, createdAt").fetchAll(db)
    }

    public func observeAccounts() -> AsyncThrowingStream<[Account], Error> {
        observeValue { try AppDatabase.fetchAccounts($0) }
    }

    public func account(id: String) throws -> Account? {
        try writer.read { try Account.fetchOne($0, key: id) }
    }

    /// Creates a new, empty config folder for an account that is about to sign in. The row is not
    /// inserted until sign-in succeeds (see `insertAccount`).
    public func makeAccountFolder(id: String) throws -> URL {
        let dir = paths.accountsDir.appendingPathComponent(id, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        return dir
    }

    @discardableResult
    public func insertAccount(id: String, provider: ProviderID, configDir: String, email: String?,
                              label: String? = nil) throws -> Account {
        guard provider.info.accountEnv != nil else { throw AccountError.notSupported(provider) }
        return try writer.write { db in
            let count = try Account.filter(Column("provider") == provider.rawValue).fetchCount(db)
            let name = label ?? email ?? "\(provider.info.name) Account \(count + 1)"
            let account = Account(id: id, provider: provider, label: name, email: email, configDir: configDir)
            try account.insert(db)
            return account
        }
    }

    public func renameAccount(id: String, label: String) throws {
        let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
        try writer.write { db in
            try db.execute(sql: "UPDATE account SET label = ? WHERE id = ?", arguments: [trimmed, id])
        }
    }

    public func updateAccountEmail(id: String, email: String?) throws {
        try writer.write { db in
            try db.execute(sql: "UPDATE account SET email = ? WHERE id = ?", arguments: [email, id])
        }
    }

    /// Makes an account the provider's default. Agents with no account of their own follow it.
    public func setDefaultAccount(id: String) throws {
        try writer.write { db in
            guard let account = try Account.fetchOne(db, key: id) else { return }
            try db.execute(sql: "UPDATE account SET isDefault = (id = ?) WHERE provider = ?",
                           arguments: [id, account.provider.rawValue])
        }
    }

    /// Removes an added account. Agents using it fall back to the default account; its folder goes to
    /// the Trash so nothing is lost by mistake.
    public func removeAccount(id: String) throws {
        let removed: Account? = try writer.write { db in
            guard let account = try Account.fetchOne(db, key: id) else { return nil }
            guard !account.isSystem else { throw AccountError.cannotRemoveSystem }
            try db.execute(sql: "UPDATE agent SET accountId = NULL WHERE accountId = ?", arguments: [id])
            _ = try account.delete(db)
            if account.isDefault {
                try db.execute(sql: "UPDATE account SET isDefault = 1 WHERE provider = ? AND configDir IS NULL",
                               arguments: [account.provider.rawValue])
            }
            return account
        }
        if let dir = removed?.configDir, dir.hasPrefix(paths.accountsDir.path) {
            let url = URL(fileURLWithPath: dir)
            // The folder is Crewbase's own; delete it if the volume has no Trash.
            if (try? FileManager.default.trashItem(at: url, resultingItemURL: nil)) == nil {
                try? FileManager.default.removeItem(at: url)
            }
        }
    }

    /// Stores a run's latest rate-limit event on its account, merged with what was known before.
    public func recordRateLimit(accountId: String, snapshot: RateLimitSnapshot) throws {
        try writer.write { db in try Self.recordRateLimit(db, accountId: accountId, snapshot: snapshot) }
    }

    static func recordRateLimit(_ db: Database, accountId: String, snapshot: RateLimitSnapshot) throws {
        guard var account = try Account.fetchOne(db, key: accountId) else { return }
        account.rateLimit = account.rateLimit?.merging(snapshot) ?? snapshot
        try account.update(db)
    }

    /// The account a run of this agent uses right now, after pooling.
    public func resolveAccount(for agent: Agent, now: Date = Date()) throws -> Account? {
        try writer.read { db in
            let accounts = try Self.fetchAccounts(db, provider: agent.provider)
            let settings = try Self.fetchProviderSettings(db)
            let space = try agent.spaceId.flatMap { try Space.fetchOne(db, key: $0) }
            return AccountPool.select(agent: agent, accounts: accounts,
                                      poolingEnabled: settings.isPooling(agent.provider),
                                      spaceDefaultAccountId: space?.defaultAccountId(for: agent.provider), now: now)
        }
    }

    /// Sets which account an agent uses; nil follows the provider's default.
    public func setAgentAccount(agentId: String, accountId: String?) throws {
        try writer.write { db in
            try db.execute(sql: "UPDATE agent SET accountId = ?, updatedAt = ? WHERE id = ?",
                           arguments: [accountId, nowMillis(), agentId])
        }
    }
}
