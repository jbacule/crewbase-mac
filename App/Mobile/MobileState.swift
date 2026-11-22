import CrewbaseCore
import CrewbaseMobileKit
import CryptoKit
import Foundation

/// A paired iPhone or iPad (PRD 7.20). Public keys aren't secret; they live in settings.
struct MobileDevice: Codable, Equatable, Identifiable {
    var id: String
    var name: String
    var model: String
    /// The phone's X25519 public key, base64url.
    var publicKey: String
    var pairedAt: Int64
    var lastSeen: Int64?
    var pushPrefs: PushPrefs?

    var isPad: Bool { model.lowercased().contains("ipad") }
}

struct MobileSettings: Codable, Equatable {
    static let key = "mobile"
    /// The relay's URL, e.g. https://crewbase-relay.<account>.workers.dev. Empty: relay off.
    var relayURL = ""
    /// Bonjour on the same network.
    var lanEnabled = true
}

/// The Mac's identity: its room on the relay, the secret that claims the room and its X25519 key.
/// Kept in the Keychain.
struct MobileIdentity: Codable {
    static let keychainKey = "mobile.identity"
    var room: String
    var secret: String
    var privateKey: String

    static func loadOrCreate(_ secrets: any SecretStore) -> MobileIdentity {
        if let json = secrets.secret(keychainKey), let data = json.data(using: .utf8),
           let identity = try? JSONDecoder().decode(MobileIdentity.self, from: data) {
            return identity
        }
        let identity = MobileIdentity(room: MobileRandom.token(), secret: MobileRandom.token(bytes: 32),
                                      privateKey: Curve25519.KeyAgreement.PrivateKey().rawRepresentation.base64URL)
        if let data = try? JSONEncoder().encode(identity) {
            try? secrets.setSecret(String(decoding: data, as: UTF8.self), for: keychainKey)
        }
        return identity
    }

    var key: Curve25519.KeyAgreement.PrivateKey {
        (Data(base64URL: privateKey)).flatMap { try? Curve25519.KeyAgreement.PrivateKey(rawRepresentation: $0) }
            ?? Curve25519.KeyAgreement.PrivateKey()
    }
}

enum RelayStatus: Equatable {
    case off
    case connecting
    case connected
    case failed(String)
}

/// "Allow 'Jo's iPhone'?" on the Mac.
struct MobilePairPrompt: Equatable, Identifiable {
    var deviceId: String
    var name: String
    var model: String
    var publicKey: String
    var id: String { deviceId }
}

/// What Settings › Mobile shows.
struct MobileUIState: Equatable {
    var settings = MobileSettings()
    var relay: RelayStatus = .off
    var lanAdvertising = false
    var devices: [MobileDevice] = []
    var online: Set<String> = []
    var offer: PairingOffer?
    var pairPrompt: MobilePairPrompt?
    var pairError: String?
}
