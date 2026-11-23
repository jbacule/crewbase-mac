import Foundation
import GRDB

/// A connected app, Global (`spaceId == nil`) or for one client space. Unique on (app, spaceId), except
/// apps with several accounts per scope (`AppID.allowsSeveralAccounts`: Gmail, Google Chat), which are
/// unique on (app, spaceId, lowercased account). The credentials live in the Keychain under
/// `AppCredentials.key(_:)`.
public struct AppConnection: Codable, Sendable, Hashable, Identifiable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "appConnection"

    public var id: String
    public var app: AppID
    public var spaceId: String?
    /// Who the connection signs in as, for display ("jbacule", "acme.atlassian.net (Dana)").
    public var account: String?
    public var connectedAt: Int64

    public init(id: String = newID(), app: AppID, spaceId: String?, account: String?, connectedAt: Int64 = nowMillis()) {
        self.id = id
        self.app = app
        self.spaceId = spaceId
        self.account = account
        self.connectedAt = connectedAt
    }

    public var isGlobal: Bool { spaceId == nil }
}

/// The secret fields of one connection (token, site, client ID, refresh token…), stored as one JSON
/// Keychain item per connection.
public struct AppCredentials: Codable, Sendable, Hashable {
    public var values: [String: String]

    public init(_ values: [String: String] = [:]) {
        self.values = values
    }

    public subscript(key: String) -> String? {
        get { values[key].flatMap { $0.isEmpty ? nil : $0 } }
        set { values[key] = newValue }
    }

    /// The legacy Keychain key for an app's connection in a space (or Global): one per app and scope.
    /// Connections saved before several accounts per scope still read it until they are reconnected.
    public static func key(app: AppID, spaceId: String?) -> String {
        "app.\(app.rawValue).\(spaceId ?? "global")"
    }

    /// The Keychain key for one connection.
    public static func key(_ connection: AppConnection) -> String {
        "\(key(app: connection.app, spaceId: connection.spaceId)).\(connection.id)"
    }

    /// The connection's own item, else the legacy per-scope item it was saved under.
    public static func load(_ store: any SecretStore, connection: AppConnection) -> AppCredentials? {
        decode(store.secret(key(connection))) ?? decode(store.secret(key(app: connection.app, spaceId: connection.spaceId)))
    }

    /// Saves under the connection's own key and drops a legacy item this connection was using.
    public func save(_ store: any SecretStore, connection: AppConnection, legacyOwner: Bool) throws {
        let data = try JSONEncoder().encode(self)
        try store.setSecret(String(decoding: data, as: UTF8.self), for: Self.key(connection))
        if legacyOwner { try? Self.remove(store, app: connection.app, spaceId: connection.spaceId) }
    }

    /// True when the connection has no item of its own and reads the legacy per-scope one.
    public static func usesLegacyKey(_ store: any SecretStore, connection: AppConnection) -> Bool {
        store.secret(key(connection)) == nil && store.secret(key(app: connection.app, spaceId: connection.spaceId)) != nil
    }

    /// Removes the connection's own item, or the legacy item when that is the one it reads.
    public static func remove(_ store: any SecretStore, connection: AppConnection) throws {
        if store.secret(key(connection)) != nil {
            try store.setSecret(nil, for: key(connection))
        } else {
            try remove(store, app: connection.app, spaceId: connection.spaceId)
        }
    }

    private static func decode(_ raw: String?) -> AppCredentials? {
        guard let raw, let data = raw.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(AppCredentials.self, from: data)
    }

    public static func load(_ store: any SecretStore, app: AppID, spaceId: String?) -> AppCredentials? {
        guard let raw = store.secret(key(app: app, spaceId: spaceId)), let data = raw.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(AppCredentials.self, from: data)
    }

    public func save(_ store: any SecretStore, app: AppID, spaceId: String?) throws {
        let data = try JSONEncoder().encode(self)
        try store.setSecret(String(decoding: data, as: UTF8.self), for: Self.key(app: app, spaceId: spaceId))
    }

    public static func remove(_ store: any SecretStore, app: AppID, spaceId: String?) throws {
        try store.setSecret(nil, for: key(app: app, spaceId: spaceId))
    }
}

// MARK: - Resolution (PRD 7.13 "Tool server and apps")

public enum AppResolution {
    /// The connections an agent uses for each app: its space's own connections first, then the Global
    /// ones for apps the space has not connected, unless the space turned Global fallback off for that
    /// app. Personal agents (no space) use Global connections only. A space never sees another space's
    /// connections. Apps with several accounts list them oldest first; the first is the default.
    public static func resolveAll(_ connections: [AppConnection], spaceId: String?,
                                  fallbackOff: Set<String> = []) -> [AppID: [AppConnection]] {
        var out: [AppID: [AppConnection]] = [:]
        for app in AppID.allCases {
            let mine = connections.filter { $0.app == app }.sorted { $0.connectedAt < $1.connectedAt }
            let own = spaceId.map { id in mine.filter { $0.spaceId == id } } ?? []
            if !own.isEmpty {
                out[app] = own
            } else if spaceId == nil || !fallbackOff.contains(app.rawValue) {
                let global = mine.filter { $0.spaceId == nil }
                if !global.isEmpty { out[app] = global }
            }
        }
        return out
    }

    /// The default (first) connection per app, see `resolveAll`.
    public static func resolve(_ connections: [AppConnection], spaceId: String?,
                               fallbackOff: Set<String> = []) -> [AppID: AppConnection] {
        resolveAll(connections, spaceId: spaceId, fallbackOff: fallbackOff).compactMapValues(\.first)
    }

    /// The prompt line per usable app, e.g. "GitHub (jbacule)", in catalog order.
    public static func promptLines(_ resolved: [AppID: AppConnection]) -> [String] {
        promptLines(resolved.mapValues { [$0] })
    }

    /// "Gmail (a@x.com, b@x.com)" when an app has several accounts.
    public static func promptLines(_ resolved: [AppID: [AppConnection]]) -> [String] {
        AppID.allCases.compactMap { app in
            guard let connections = resolved[app], !connections.isEmpty else { return nil }
            let accounts = connections.compactMap { $0.account?.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            return accounts.isEmpty ? app.info.name : "\(app.info.name) (\(accounts.joined(separator: ", ")))"
        }
    }

    /// The connection a tool call means: the one whose account matches `account` (case-insensitive),
    /// else the default. Throws for an unknown account.
    public static func pick(_ connections: [AppConnection], account: String?) throws -> AppConnection? {
        let wanted = account?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !wanted.isEmpty else { return connections.first }
        if let match = connections.first(where: { ($0.account ?? "").caseInsensitiveCompare(wanted) == .orderedSame }) {
            return match
        }
        let names = connections.compactMap(\.account).joined(separator: ", ")
        throw AppError.message("No connected account \(wanted). Use one of: \(names).")
    }
}

// MARK: - Listing (Marketplace › Apps)

public enum AppConnectionList {
    /// Global first, then spaces by name, then oldest first within a scope (the default account first).
    public static func sorted(_ connections: [AppConnection], scopeName: (String?) -> String) -> [AppConnection] {
        connections.sorted { a, b in
            if a.isGlobal != b.isGlobal { return a.isGlobal }
            let (na, nb) = (scopeName(a.spaceId), scopeName(b.spaceId))
            if na != nb { return na.localizedStandardCompare(nb) == .orderedAscending }
            if a.connectedAt != b.connectedAt { return a.connectedAt < b.connectedAt }
            return a.id < b.id
        }
    }

    /// The scopes the connections are in, each once, in `sorted` order: ["Global", "Veritrust", "GUSI"].
    public static func scopes(_ connections: [AppConnection], scopeName: (String?) -> String) -> [String] {
        var seen = Set<String>()
        return sorted(connections, scopeName: scopeName).map { scopeName($0.spaceId) }.filter { seen.insert($0).inserted }
    }
}

// MARK: - Store

extension AppDatabase {
    public func appConnections() throws -> [AppConnection] {
        try writer.read { try AppConnection.order(Column("connectedAt")).fetchAll($0) }
    }

    public func observeAppConnections() -> AsyncThrowingStream<[AppConnection], Error> {
        observeValue { try AppConnection.order(Column("connectedAt")).fetchAll($0) }
    }

    /// The existing connection a save for (app, spaceId, account) replaces: the scope's only one, or for
    /// apps with several accounts the one with the same account (case-insensitive).
    public func existingAppConnection(app: AppID, spaceId: String?, account: String?) throws -> AppConnection? {
        try writer.read { db in try Self.existing(db, app: app, spaceId: spaceId, account: account) }
    }

    private static func existing(_ db: Database, app: AppID, spaceId: String?, account: String?) throws -> AppConnection? {
        let inScope = try AppConnection.filter(Column("app") == app.rawValue)
            .filter(spaceId == nil ? Column("spaceId") == nil : Column("spaceId") == spaceId).fetchAll(db)
        guard app.allowsSeveralAccounts else { return inScope.first }
        let wanted = (account ?? "").lowercased()
        return inScope.first { ($0.account ?? "").lowercased() == wanted }
    }

    /// Adds or replaces the connection for (app, spaceId), or for (app, spaceId, account) when the app
    /// allows several accounts per scope. Keeps the id (and so the Keychain key) of a replaced row;
    /// `connectedAt` stays too, so the default account doesn't change on a reconnect.
    @discardableResult
    public func saveAppConnection(app: AppID, spaceId: String?, account: String?) throws -> AppConnection {
        try writer.write { db in
            let existing = try Self.existing(db, app: app, spaceId: spaceId, account: account)
            var connection = existing ?? AppConnection(app: app, spaceId: spaceId, account: account)
            connection.account = account
            try connection.save(db)
            return connection
        }
    }

    /// Removes every connection of an app in one scope.
    public func deleteAppConnection(app: AppID, spaceId: String?) throws {
        try writer.write { db in
            _ = try AppConnection.filter(Column("app") == app.rawValue)
                .filter(spaceId == nil ? Column("spaceId") == nil : Column("spaceId") == spaceId).deleteAll(db)
        }
    }

    public func deleteAppConnection(id: String) throws {
        try writer.write { db in _ = try AppConnection.deleteOne(db, key: id) }
    }

    /// Turns Global fallback for one app on or off in a space ("Only Use This Space's Connection").
    public func setGlobalFallback(off: Bool, app: AppID, spaceId: String) throws {
        try writer.write { db in
            guard var space = try Space.fetchOne(db, key: spaceId) else { return }
            var set = Set(space.globalFallbackOff)
            if off { set.insert(app.rawValue) } else { set.remove(app.rawValue) }
            space.globalFallbackOff = AppID.allCases.map(\.rawValue).filter(set.contains)
            space.updatedAt = nowMillis()
            try space.update(db)
        }
    }

    /// The default connection per app an agent can use right now (fresh read, so moves and disconnects
    /// apply at once).
    public func resolvedApps(for agent: Agent) throws -> [AppID: AppConnection] {
        try resolvedAppConnections(for: agent).compactMapValues(\.first)
    }

    /// Every connection per app an agent can use right now (several for Gmail and Google Chat).
    public func resolvedAppConnections(for agent: Agent) throws -> [AppID: [AppConnection]] {
        try writer.read { db in
            let connections = try AppConnection.fetchAll(db)
            let space = try agent.spaceId.flatMap { try Space.fetchOne(db, key: $0) }
            return AppResolution.resolveAll(connections, spaceId: space?.id, fallbackOff: Set(space?.globalFallbackOff ?? []))
        }
    }
}
