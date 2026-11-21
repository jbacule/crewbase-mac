import Foundation
import GRDB

public enum VaultKind: String, Codable, Sendable, CaseIterable {
    case apiKey = "api_key"
    case token
    case note

    public var label: String {
        switch self {
        case .apiKey: "API Key"
        case .token: "Token"
        case .note: "Note"
        }
    }
}

/// A named secret passed to every run as `CREWBASE_SECRET_<NAME>`. The value lives in the Keychain.
public struct VaultItem: Codable, Sendable, Hashable, Identifiable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "vaultItem"
    public var id: String
    public var name: String
    public var kind: VaultKind
    public var createdAt: Int64

    public init(id: String = newID(), name: String, kind: VaultKind, createdAt: Int64 = nowMillis()) {
        self.id = id
        self.name = name
        self.kind = kind
        self.createdAt = createdAt
    }

    /// The environment variable a run sees.
    public var envName: String { Self.envName(for: name) }

    public static func envName(for name: String) -> String {
        "CREWBASE_SECRET_" + RunEnvironment.secretName(name.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    public static func secretKey(id: String) -> String { "vault.\(id)" }
}

public enum VaultError: LocalizedError, Sendable, Equatable {
    case emptyName, emptyValue
    case duplicate(String)

    public var errorDescription: String? {
        switch self {
        case .emptyName: "Name the item."
        case .emptyValue: "Enter the secret value."
        case .duplicate(let env): "Another item already uses \(env). Pick a different name."
        }
    }
}

extension AppDatabase {
    public func vaultItems() throws -> [VaultItem] {
        try writer.read { try VaultItem.order(Column("name").collating(.nocase)).fetchAll($0) }
    }

    public func observeVaultItems() -> AsyncThrowingStream<[VaultItem], Error> {
        observeValue { try VaultItem.order(Column("name").collating(.nocase)).fetchAll($0) }
    }

    /// Saves a new item: the row here, the value in `secrets`. Names must map to distinct variables.
    @discardableResult
    public func createVaultItem(name raw: String, kind: VaultKind, value: String, secrets: any SecretStore) throws -> VaultItem {
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, RunEnvironment.secretName(name).contains(where: { $0 != "_" }) else { throw VaultError.emptyName }
        guard !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw VaultError.emptyValue }
        let item = VaultItem(name: name, kind: kind)
        if try vaultItems().contains(where: { $0.envName == item.envName }) { throw VaultError.duplicate(item.envName) }
        try secrets.setSecret(kind == .note ? value : value.trimmingCharacters(in: .whitespacesAndNewlines),
                              for: VaultItem.secretKey(id: item.id))
        do {
            try writer.write { db in try item.insert(db) }
        } catch {
            try? secrets.setSecret(nil, for: VaultItem.secretKey(id: item.id))
            throw error
        }
        return item
    }

    public func deleteVaultItem(id: String, secrets: any SecretStore) throws {
        try secrets.setSecret(nil, for: VaultItem.secretKey(id: id))
        _ = try writer.write { db in try VaultItem.deleteOne(db, key: id) }
    }

    /// name → value for every item with a stored value, for `RunEnvironment.assemble(vault:)`.
    public func vaultValues(secrets: any SecretStore) -> [String: String] {
        var out: [String: String] = [:]
        for item in (try? vaultItems()) ?? [] {
            if let value = secrets.secret(VaultItem.secretKey(id: item.id)) { out[item.name] = value }
        }
        return out
    }
}
