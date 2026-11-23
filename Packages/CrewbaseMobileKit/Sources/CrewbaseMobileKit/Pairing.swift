import Foundation

/// What the Mac's QR code carries (PRD 7.20): `crewbase://pair?d=<base64url JSON>`.
public struct PairingOffer: Codable, Sendable, Equatable {
    /// The relay's base URL, `https://…` (or `http://localhost:8787` in development).
    public var relay: String
    public var room: String
    /// The Mac's X25519 public key, base64url.
    public var macKey: String
    /// One-time code; the relay and the Mac both check it.
    public var code: String
    /// Milliseconds since 1970 when the code stops working.
    public var exp: Int64
    public var mac: String

    public init(relay: String, room: String, macKey: String, code: String, exp: Int64, mac: String) {
        self.relay = relay
        self.room = room
        self.macKey = macKey
        self.code = code
        self.exp = exp
        self.mac = mac
    }

    /// The link scheme: `crewbase` for the stable apps, `crewbase-dev` for Crewbase Dev, so a dev
    /// phone only pairs with Crewbase Dev on the Mac and the other way round.
    public static func scheme(dev: Bool) -> String { dev ? "crewbase-dev" : "crewbase" }

    /// This app's scheme, from its Info.plist `CrewbaseEnvironment` (stable when missing).
    public static var appScheme: String {
        let value = Bundle.main.object(forInfoDictionaryKey: "CrewbaseEnvironment") as? String
        return scheme(dev: value?.lowercased() == "dev")
    }

    public var url: URL { url(scheme: Self.appScheme) }

    public func url(scheme: String) -> URL {
        let json = (try? JSONEncoder().encode(self)) ?? Data()
        return URL(string: scheme + "://pair?d=" + json.base64URL)!
    }

    public init?(url: URL) { self.init(url: url, scheme: Self.appScheme) }

    public init?(url: URL, scheme: String) {
        guard url.scheme == scheme, url.host == "pair",
              let d = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "d" })?.value,
              let data = Data(base64URL: d), let offer = try? JSONDecoder().decode(PairingOffer.self, from: data)
        else { return nil }
        self = offer
    }

    public init?(string: String) {
        guard let url = URL(string: string.trimmingCharacters(in: .whitespacesAndNewlines)) else { return nil }
        self.init(url: url)
    }

    public var macPublicKey: Data? { Data(base64URL: macKey) }
}

/// Sealed inside the pairing request so the Mac, not only the relay, checks the code.
public struct PairingRequest: Codable, Sendable, Equatable {
    public var code: String
    public var deviceName: String
    public var model: String

    public init(code: String, deviceName: String, model: String) {
        self.code = code
        self.deviceName = deviceName
        self.model = model
    }
}

/// The outer frame on the relay's WebSocket. The relay reads `t`, `device` and the control fields;
/// `b` is ciphertext it never opens.
public struct RelayEnvelope: Codable, Sendable, Equatable {
    public enum Kind: String, Codable, Sendable {
        /// Encrypted frame. Mac → relay names the target `device`; relay → Mac names the sender.
        case msg
        /// Mac → relay: allow a device with this token hash.
        case allow
        /// Mac → relay: remove a device now.
        case revoke
        /// Mac → relay: a pairing code is open until `exp`.
        case pairOpen
        /// Phone (pairing socket) → relay → Mac: a pairing request with the phone's key.
        case pair
        /// Relay → pairing phone: paired, connect again as a device. Or denied.
        case paired, denied
        /// Relay → Mac: a device came online or went offline.
        case presence
        /// Phone → Mac on the same network: the first frame, proving the device with its token.
        case lan
        /// Phone → relay: its APNs token.
        case apns
        /// Mac → relay: send a push to a device with this generic text.
        case push
        /// Relay → anyone: a problem with the request.
        case error
        /// Keep-alive both ways.
        case ping, pong
    }

    public var t: Kind
    public var device: String?
    public var b: String?
    public var token: String?
    public var pub: String?
    public var code: String?
    public var exp: Int64?
    public var online: Bool?
    public var title: String?
    public var body: String?
    public var env: String?
    public var message: String?

    public init(t: Kind, device: String? = nil, b: String? = nil, token: String? = nil, pub: String? = nil,
                code: String? = nil, exp: Int64? = nil, online: Bool? = nil, title: String? = nil,
                body: String? = nil, env: String? = nil, message: String? = nil) {
        self.t = t
        self.device = device
        self.b = b
        self.token = token
        self.pub = pub
        self.code = code
        self.exp = exp
        self.online = online
        self.title = title
        self.body = body
        self.env = env
        self.message = message
    }

    public func encoded() -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return String(data: (try? encoder.encode(self)) ?? Data(), encoding: .utf8) ?? "{}"
    }

    public static func decode(_ text: String) -> RelayEnvelope? {
        try? JSONDecoder().decode(RelayEnvelope.self, from: Data(text.utf8))
    }
}

/// Relay paths (see `relay/src/index.ts`).
public enum RelayPaths {
    public static func mac(base: String, room: String) -> URL? { ws(base, "/v1/rooms/\(room)/mac") }
    public static func device(base: String, room: String, device: String) -> URL? { ws(base, "/v1/rooms/\(room)/device/\(device)") }
    public static func pair(base: String, room: String, device: String, code: String) -> URL? {
        ws(base, "/v1/rooms/\(room)/pair/\(device)?code=\(code)")
    }

    static func ws(_ base: String, _ path: String) -> URL? {
        var s = base.trimmingCharacters(in: .whitespacesAndNewlines)
        while s.hasSuffix("/") { s.removeLast() }
        if s.hasPrefix("https://") { s = "wss://" + s.dropFirst(8) }
        else if s.hasPrefix("http://") { s = "ws://" + s.dropFirst(7) }
        else if !s.hasPrefix("ws") { s = "wss://" + s }
        return URL(string: s + path)
    }
}

/// Bonjour on the same network (PRD 7.20).
public enum LANService {
    public static let type = "_crewbase._tcp"
}
