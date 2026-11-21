import Foundation
import GRDB

/// A connected app, Global (`spaceId == nil`) or for one client space. Unique on (app, spaceId). The
/// credentials live in the Keychain under `AppCredentials.key(app:spaceId:)`.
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

    /// The Keychain key for an app's connection in a space (or Global).
    public static func key(app: AppID, spaceId: String?) -> String {
        "app.\(app.rawValue).\(spaceId ?? "global")"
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
    /// The connection an agent uses for each app: its space's own connection first, then the Global one
    /// for apps the space has not connected, unless the space turned Global fallback off for that app.
    /// Personal agents (no space) use Global connections only. A space never sees another space's
    /// connections.
    public static func resolve(_ connections: [AppConnection], spaceId: String?,
                               fallbackOff: Set<String> = []) -> [AppID: AppConnection] {
        var out: [AppID: AppConnection] = [:]
        for app in AppID.allCases {
            let mine = connections.filter { $0.app == app }
            if let spaceId, let own = mine.first(where: { $0.spaceId == spaceId }) {
                out[app] = own
            } else if let global = mine.first(where: { $0.spaceId == nil }),
                      spaceId == nil || !fallbackOff.contains(app.rawValue) {
                out[app] = global
            }
        }
        return out
    }

    /// The prompt line per usable app, e.g. "GitHub (jbacule)", in catalog order.
    public static func promptLines(_ resolved: [AppID: AppConnection]) -> [String] {
        AppID.allCases.compactMap { app in
            guard let connection = resolved[app] else { return nil }
            let account = connection.account?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return account.isEmpty ? app.info.name : "\(app.info.name) (\(account))"
        }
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

    /// Adds or replaces the connection for (app, spaceId).
    @discardableResult
    public func saveAppConnection(app: AppID, spaceId: String?, account: String?) throws -> AppConnection {
        try writer.write { db in
            let existing = try AppConnection.filter(Column("app") == app.rawValue)
                .filter(spaceId == nil ? Column("spaceId") == nil : Column("spaceId") == spaceId).fetchOne(db)
            var connection = existing ?? AppConnection(app: app, spaceId: spaceId, account: account)
            connection.account = account
            connection.connectedAt = nowMillis()
            try connection.save(db)
            return connection
        }
    }

    public func deleteAppConnection(app: AppID, spaceId: String?) throws {
        try writer.write { db in
            _ = try AppConnection.filter(Column("app") == app.rawValue)
                .filter(spaceId == nil ? Column("spaceId") == nil : Column("spaceId") == spaceId).deleteAll(db)
        }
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

    /// The connections an agent can use right now (fresh read, so moves and disconnects apply at once).
    public func resolvedApps(for agent: Agent) throws -> [AppID: AppConnection] {
        try writer.read { db in
            let connections = try AppConnection.fetchAll(db)
            let space = try agent.spaceId.flatMap { try Space.fetchOne(db, key: $0) }
            return AppResolution.resolve(connections, spaceId: space?.id, fallbackOff: Set(space?.globalFallbackOff ?? []))
        }
    }
}
