import CryptoKit
import Foundation

// End-to-end encryption between the Mac and one phone (PRD 7.20). Pairing swaps X25519 public keys;
// both sides derive per-direction ChaCha20-Poly1305 keys and a relay token with HKDF. The relay only
// ever sees room ids, device ids, the token's hash and ciphertext.

public enum MobileCryptoError: Error, Equatable {
    case badKey
    case badBox
    case replay
}

/// The keys one Mac and one phone share.
public struct SessionKeys: Sendable {
    public let macToDevice: SymmetricKey
    public let deviceToMac: SymmetricKey
    /// Proves the phone to the relay and to the Mac on the same network. Hex.
    public let relayToken: String

    public init(privateKey: Curve25519.KeyAgreement.PrivateKey, peerPublicKey: Data, roomId: String, deviceId: String) throws {
        guard let peer = try? Curve25519.KeyAgreement.PublicKey(rawRepresentation: peerPublicKey) else {
            throw MobileCryptoError.badKey
        }
        let secret = try privateKey.sharedSecretFromKeyAgreement(with: peer)
        func key(_ label: String) -> SymmetricKey {
            secret.hkdfDerivedSymmetricKey(using: SHA256.self, salt: Data(roomId.utf8),
                                           sharedInfo: Data("crewbase/v1/\(label)/\(deviceId)".utf8), outputByteCount: 32)
        }
        macToDevice = key("mac-to-device")
        deviceToMac = key("device-to-mac")
        relayToken = key("relay-token").withUnsafeBytes { Data($0) }.hexString
    }

    /// What the relay stores to check the token: SHA-256 of the token, hex.
    public static func tokenHash(_ token: String) -> String {
        Data(SHA256.hash(data: Data(token.utf8))).hexString
    }
}

/// Seals frames in one direction: a random 4-byte prefix per connection plus an 8-byte counter.
public struct Sealer: Sendable {
    private let key: SymmetricKey
    private let prefix: Data
    private var counter: UInt64 = 0

    public init(key: SymmetricKey) {
        self.key = key
        var bytes = Data(count: 4)
        for i in 0..<4 { bytes[i] = UInt8.random(in: 0...255) }
        prefix = bytes
    }

    public mutating func seal(_ plain: Data) throws -> Data {
        counter += 1
        var nonceData = prefix
        withUnsafeBytes(of: counter.bigEndian) { nonceData.append(contentsOf: $0) }
        let box = try ChaChaPoly.seal(plain, using: key, nonce: ChaChaPoly.Nonce(data: nonceData))
        return box.combined
    }
}

/// Opens frames from the other side and drops replays (a counter at or below the last one seen for
/// that connection prefix).
public struct Opener: Sendable {
    private let key: SymmetricKey
    private var last: [Data: UInt64] = [:]

    public init(key: SymmetricKey) { self.key = key }

    public mutating func open(_ combined: Data) throws -> Data {
        guard combined.count >= 12 + 16, let box = try? ChaChaPoly.SealedBox(combined: combined) else {
            throw MobileCryptoError.badBox
        }
        let nonce = Data(box.nonce)
        let prefix = nonce.prefix(4)
        let counter = nonce.suffix(8).reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
        guard let plain = try? ChaChaPoly.open(box, using: key) else { throw MobileCryptoError.badBox }
        if let seen = last[Data(prefix)], counter <= seen { throw MobileCryptoError.replay }
        last[Data(prefix)] = counter
        return plain
    }
}

extension Data {
    public var hexString: String { map { String(format: "%02x", $0) }.joined() }

    public var base64URL: String {
        base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    public init?(base64URL: String) {
        var s = base64URL.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while s.count % 4 != 0 { s += "=" }
        self.init(base64Encoded: s)
    }
}

/// Random ids and codes.
public enum MobileRandom {
    public static func token(bytes: Int = 16) -> String {
        var data = Data(count: bytes)
        for i in 0..<bytes { data[i] = UInt8.random(in: 0...255) }
        return data.base64URL
    }

    /// A six-digit-like code is too guessable for a code the relay checks; use 10 base32 characters.
    public static func pairingCode() -> String {
        let alphabet = Array("ABCDEFGHJKLMNPQRSTUVWXYZ23456789")
        return String((0..<10).map { _ in alphabet[Int.random(in: 0..<alphabet.count)] })
    }
}
