import Foundation
import Security

/// Where secrets live. The app uses the Keychain; tests use `MemorySecretStore`.
public protocol SecretStore: Sendable {
    func secret(_ key: String) -> String?
    func setSecret(_ value: String?, for key: String) throws
}

extension SecretStore {
    public static func apiKeyName(_ provider: ProviderID) -> String { "apiKey.\(provider.rawValue)" }

    public func apiKey(for provider: ProviderID) -> String? {
        secret(Self.apiKeyName(provider)).flatMap { $0.isEmpty ? nil : $0 }
    }

    public func setAPIKey(_ value: String?, for provider: ProviderID) throws {
        let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines)
        try setSecret(trimmed?.isEmpty == false ? trimmed : nil, for: Self.apiKeyName(provider))
    }
}

public struct KeychainError: LocalizedError, Sendable {
    public var status: OSStatus
    public var errorDescription: String? {
        let message = SecCopyErrorMessageString(status, nil) as String? ?? "status \(status)"
        return "Keychain: \(message)"
    }
}

/// Generic passwords under one Keychain service (`app.crewbase.mac`, or `app.crewbase.mac.dev` in Crewbase Dev).
public struct KeychainStore: SecretStore {
    public static let service = AppEnvironment.current.namespaced("app.crewbase.mac")
    public let service: String

    public init(service: String = KeychainStore.service) {
        self.service = service
    }

    private func query(_ key: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: key]
    }

    public func secret(_ key: String) -> String? {
        var q = query(key)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &item) == errSecSuccess, let data = item as? Data else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }

    public func setSecret(_ value: String?, for key: String) throws {
        guard let value else {
            let status = SecItemDelete(query(key) as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else { throw KeychainError(status: status) }
            return
        }
        let data = Data(value.utf8)
        let update = SecItemUpdate(query(key) as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if update == errSecSuccess { return }
        guard update == errSecItemNotFound else { throw KeychainError(status: update) }
        var add = query(key)
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlocked
        add[kSecAttrLabel as String] = "Crewbase: \(key)"
        let status = SecItemAdd(add as CFDictionary, nil)
        guard status == errSecSuccess else { throw KeychainError(status: status) }
    }
}

public final class MemorySecretStore: SecretStore, @unchecked Sendable {
    private var values: [String: String]
    private let lock = NSLock()

    public init(_ values: [String: String] = [:]) {
        self.values = values
    }

    public func secret(_ key: String) -> String? {
        lock.lock()
        defer { lock.unlock() }
        return values[key]
    }

    public func setSecret(_ value: String?, for key: String) throws {
        lock.lock()
        values[key] = value
        lock.unlock()
    }
}
