import Foundation
import Security

/// Short-lived Google (Gmail and Google Chat) access tokens, cached between tool server processes so each agent run doesn't
/// start with a token refresh.
///
/// The tool server reads app credentials (refresh token, client secret) read-only. This cache is its
/// only Keychain write, and it is deliberately narrow: one separate Keychain service that holds
/// nothing but access tokens (valid about an hour) and their expiry. It can't change or read any
/// other Crewbase secret.
public protocol GmailTokenCache: Sendable {
    func token(for scope: String) -> GmailCachedToken?
    func save(_ token: GmailCachedToken, for scope: String)
    func clear(_ scope: String)
}

public struct GmailCachedToken: Codable, Sendable, Equatable {
    public var accessToken: String
    /// Milliseconds since 1970.
    public var expiresAt: Int64

    public init(accessToken: String, expiresAt: Int64) {
        self.accessToken = accessToken
        self.expiresAt = expiresAt
    }
}

public enum GmailTokenScope {
    /// The cache entry Gmail used before several accounts per scope (one per scope). Cleared on
    /// disconnect so no stale entry lingers.
    public static func key(spaceId: String?) -> String { "gmail.\(spaceId ?? "global")" }

    /// One cache entry per connection (Gmail or Google Chat, any account).
    public static func key(_ connection: AppConnection) -> String {
        "\(connection.app.rawValue).\(connection.spaceId ?? "global").\(connection.id)"
    }
}

public struct KeychainGmailTokenCache: GmailTokenCache {
    /// Not `KeychainStore.service`: access tokens live apart from every other secret.
    public static let service = AppEnvironment.current.namespaced("app.crewbase.mac.gmail-access-tokens")

    public init() {}

    private func query(_ scope: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: Self.service,
         kSecAttrAccount as String: scope]
    }

    public func token(for scope: String) -> GmailCachedToken? {
        var q = query(scope)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return nil }
        return try? JSONDecoder().decode(GmailCachedToken.self, from: data)
    }

    public func save(_ token: GmailCachedToken, for scope: String) {
        guard let data = try? JSONEncoder().encode(token) else { return }
        if SecItemUpdate(query(scope) as CFDictionary, [kSecValueData as String: data] as CFDictionary) == errSecSuccess {
            return
        }
        var add = query(scope)
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlocked
        add[kSecAttrLabel as String] = "Crewbase: Google access token (\(scope))"
        SecItemAdd(add as CFDictionary, nil)
    }

    public func clear(_ scope: String) {
        SecItemDelete(query(scope) as CFDictionary)
    }
}

public final class MemoryGmailTokenCache: GmailTokenCache, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: GmailCachedToken] = [:]

    public init() {}

    public func token(for scope: String) -> GmailCachedToken? { lock.withLock { values[scope] } }
    public func save(_ token: GmailCachedToken, for scope: String) { lock.withLock { values[scope] = token } }
    public func clear(_ scope: String) { lock.withLock { values[scope] = nil } }
}
