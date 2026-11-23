import CrewbaseMobileKit
import CryptoKit
import Foundation
import Observation
import UIKit

/// The paired Mac, kept in the Keychain.
struct StoredPairing: Codable, Equatable {
    var relay: String
    var room: String
    var macKey: String
    var macName: String
    var deviceId: String
    var privateKey: String
}

/// A run streaming into the open chat.
struct LiveRun: Equatable {
    var chatKey: String
    var agentId: String
    var text = ""
    var steps: [MStep] = []
    var plan: [MPlanItem]?
    var done = false
}

/// What the phone has open: an agent thread (nil until the first message), or a channel.
enum ChatTarget: Hashable, Identifiable {
    case agent(agentId: String, threadId: String?)
    case channel(String)

    var id: String {
        switch self {
        case let .agent(a, t): "a:\(a):\(t ?? "")"
        case let .channel(c): "c:\(c)"
        }
    }

    var ref: ChatRef? {
        switch self {
        case let .agent(a, t?): .thread(agentId: a, threadId: t)
        case .agent: nil
        case let .channel(c): .channel(c)
        }
    }

    var agentId: String? {
        if case let .agent(a, _) = self { return a }
        return nil
    }
}

enum LinkKind: Equatable {
    case none, connecting, relay, lan
}

enum PairingState: Equatable {
    case idle
    case waiting
    case failed(String)
}

/// Crewbase Mobile's state (PRD 7.20): the pairing, the connection to the Mac and what it last sent.
@MainActor
@Observable
final class MobileStore {
    var pairing: StoredPairing?
    var pairingState: PairingState = .idle
    var link: LinkKind = .none
    /// The Mac answered (welcome); false shows "Your Mac is offline" and makes chats read-only.
    var macOnline = false
    var snapshot: MSnapshot?
    var lastSyncedAt: Date?
    var chats: [String: [MMessage]] = [:]
    var live: [String: LiveRun] = [:]
    var threads: [String: [MThread]] = [:]
    var files: [String: Data] = [:]
    var openChat: ChatTarget?
    var error: String?
    /// Replies whose suggested next prompt was used or dismissed here (PRD 7.24). The phone never makes its
    /// own AI calls; suggestions come from the Mac with each reply.
    var dismissedSuggestions: Set<String> = []
    var spaceFilter: String? = UserDefaults.standard.string(forKey: "spaceFilter") {
        didSet { UserDefaults.standard.set(spaceFilter, forKey: "spaceFilter") }
    }
    var preferLAN = UserDefaults.standard.object(forKey: "preferLAN") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(preferLAN, forKey: "preferLAN")
            reconnect()
        }
    }
    var pushPrefs: PushPrefs = MobileStore.loadPushPrefs() {
        didSet {
            if let data = try? JSONEncoder().encode(pushPrefs) { UserDefaults.standard.set(data, forKey: "pushPrefs") }
            send(.pushPrefs(pushPrefs))
        }
    }

    @ObservationIgnored private var socket: (send: (String) -> Void, close: () -> Void)?
    @ObservationIgnored private var keys: SessionKeys?
    @ObservationIgnored private var sealer: Sealer?
    @ObservationIgnored private var opener: Opener?
    @ObservationIgnored private var connectTask: Task<Void, Never>?
    @ObservationIgnored private var pingTask: Task<Void, Never>?
    @ObservationIgnored private var results: [String: (Bool, String?, String?) -> Void] = [:]
    @ObservationIgnored private var fileParts = ChunkAssembler()
    @ObservationIgnored private var requestedFiles: Set<String> = []
    @ObservationIgnored private var active = true
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored var apnsToken: String?
    @ObservationIgnored private var apnsSentFor: String? = UserDefaults.standard.string(forKey: "apnsSentFor")

    init() {
        pairing = Keychain.load()
        if let pairing { keys = Self.keys(for: pairing) }
        loadCache()
    }

    static func loadPushPrefs() -> PushPrefs {
        (UserDefaults.standard.data(forKey: "pushPrefs")).flatMap { try? JSONDecoder().decode(PushPrefs.self, from: $0) } ?? PushPrefs()
    }

    static func keys(for p: StoredPairing) -> SessionKeys? {
        guard let raw = Data(base64URL: p.privateKey), let key = try? Curve25519.KeyAgreement.PrivateKey(rawRepresentation: raw),
              let mac = Data(base64URL: p.macKey) else { return nil }
        return try? SessionKeys(privateKey: key, peerPublicKey: mac, roomId: p.room, deviceId: p.deviceId)
    }

    var macName: String { snapshot?.macName ?? pairing?.macName ?? "Mac" }
    var needsYou: [MNeedsYou] { snapshot?.needsYou ?? [] }
    var canSend: Bool { macOnline && link != .none && link != .connecting }

    func agent(_ id: String?) -> MAgent? { snapshot?.agents.first { $0.id == id } }
    func channel(_ id: String?) -> MChannel? { snapshot?.channels.first { $0.id == id } }
    func space(_ id: String?) -> MSpace? { snapshot?.spaces.first { $0.id == id } }

    // MARK: Pairing

    func pair(with offer: PairingOffer) {
        guard offer.exp > Int64(Date().timeIntervalSince1970 * 1000) else {
            pairingState = .failed(String(localized: "This code has expired. Make a new one on your Mac."))
            return
        }
        guard let macPub = offer.macPublicKey else {
            pairingState = .failed(String(localized: "That isn't a Crewbase pairing code."))
            return
        }
        let key = Curve25519.KeyAgreement.PrivateKey()
        let deviceId = MobileRandom.token()
        guard let keys = try? SessionKeys(privateKey: key, peerPublicKey: macPub, roomId: offer.room, deviceId: deviceId),
              let url = RelayPaths.pair(base: offer.relay, room: offer.room, device: deviceId, code: offer.code) else {
            pairingState = .failed(String(localized: "That isn't a Crewbase pairing code."))
            return
        }
        pairingState = .waiting
        let stored = StoredPairing(relay: offer.relay, room: offer.room, macKey: offer.macKey, macName: offer.mac,
                                   deviceId: deviceId, privateKey: key.rawRepresentation.base64URL)
        let request = PairingRequest(code: offer.code, deviceName: UIDevice.current.name, model: UIDevice.current.model)
        Task {
            let socket = TextSocket(url: url)
            var sealer = Sealer(key: keys.deviceToMac)
            var outcome: PairingState = .failed(String(localized: "Couldn't reach your Mac. Check that Crewbase is open and try a new code."))
            for await event in socket.events {
                switch event {
                case .open:
                    if let body = try? JSONEncoder().encode(request), let sealed = try? sealer.seal(body) {
                        socket.send(RelayEnvelope(t: .pair, b: sealed.base64EncodedString(),
                                                  pub: key.publicKey.rawRepresentation.base64URL).encoded())
                    }
                case .text(let text):
                    guard let envelope = RelayEnvelope.decode(text) else { continue }
                    if envelope.t == .paired {
                        outcome = .idle
                        socket.close()
                    } else if envelope.t == .denied {
                        outcome = .failed(String(localized: "Your Mac didn’t allow this device."))
                        socket.close()
                    } else if envelope.t == .error, envelope.message == "macOffline" {
                        outcome = .failed(String(localized: "Your Mac is offline. Open Crewbase on it and try again."))
                        socket.close()
                    }
                case .closed(let code, _):
                    if code == 403, case .failed = outcome {
                        outcome = .failed(String(localized: "This code has expired or was already used. Make a new one on your Mac."))
                    }
                }
            }
            if outcome == .idle {
                Keychain.save(stored)
                self.pairing = stored
                self.keys = keys
                self.pairingState = .idle
                self.reconnect()
            } else {
                self.pairingState = outcome
            }
        }
    }

    func unpair() {
        disconnect()
        Keychain.delete()
        pairing = nil
        keys = nil
        snapshot = nil
        chats = [:]
        threads = [:]
        openChat = nil
        try? FileManager.default.removeItem(at: Self.cacheURL)
    }

    // MARK: Connection

    func setActive(_ value: Bool) {
        active = value
        if value { reconnect() } else { disconnect() }
    }

    func reconnect() {
        disconnect()
        guard pairing != nil, active else { return }
        connectTask = Task { [weak self] in
            var delay = 1.0
            while !Task.isCancelled {
                guard let self else { return }
                await self.connectOnce()
                if Task.isCancelled { return }
                try? await Task.sleep(for: .seconds(delay))
                delay = min(delay * 2, 20)
            }
        }
        pingTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(25))
                self?.socket?.send(RelayEnvelope(t: .ping).encoded())
            }
        }
    }

    private func disconnect() {
        connectTask?.cancel()
        pingTask?.cancel()
        socket?.close()
        socket = nil
        link = .none
        macOnline = false
    }

    /// One connection: the Mac on the same network when it answers, else the relay. Returns when it ends.
    private func connectOnce() async {
        guard let pairing, let keys else { return }
        link = .connecting
        sealer = Sealer(key: keys.deviceToMac)
        if opener == nil { opener = Opener(key: keys.macToDevice) }
        if preferLAN, let endpoint = await LANBrowser.find(room: pairing.room) {
            let lan = LANClientSocket(endpoint: endpoint)
            socket = (lan.send, lan.close)
            var proved = false
            for await event in lan.events {
                switch event {
                case .open:
                    lan.send(RelayEnvelope(t: .lan, device: pairing.deviceId, token: keys.relayToken).encoded())
                case .text(let text):
                    guard let envelope = RelayEnvelope.decode(text) else { continue }
                    if envelope.t == .paired {
                        proved = true
                        link = .lan
                        sayHello()
                        sendAPNSOverRelayIfNeeded()
                    } else {
                        handle(envelope)
                    }
                case .closed:
                    break
                }
            }
            socket = nil
            macOnline = false
            if proved { return }
            link = .connecting
        }
        guard let url = RelayPaths.device(base: pairing.relay, room: pairing.room, device: pairing.deviceId) else { return }
        let relay = TextSocket(url: url, bearer: keys.relayToken)
        socket = (relay.send, relay.close)
        for await event in relay.events {
            switch event {
            case .open:
                link = .relay
                sendAPNS(on: relay.send)
            case .text(let text):
                if let envelope = RelayEnvelope.decode(text) { handle(envelope) }
            case let .closed(code, _):
                if code == 403 || code == 4003 {
                    // The Mac removed this device.
                    error = String(localized: "This device was removed on your Mac. Pair it again to reconnect.")
                    unpair()
                    return
                }
            }
        }
        socket = nil
        link = .none
        macOnline = false
    }

    private func sayHello() {
        send(.hello(version: mobileProtocolVersion, deviceName: UIDevice.current.name, model: UIDevice.current.model))
        send(.pushPrefs(pushPrefs))
        if let ref = openChat?.ref { send(.subscribe(ref)) }
    }

    private func handle(_ envelope: RelayEnvelope) {
        switch envelope.t {
        case .presence:
            if envelope.online == true {
                sayHello()
            } else {
                macOnline = false
            }
        case .msg:
            guard let b = envelope.b, let data = Data(base64Encoded: b), let plain = try? opener?.open(data),
                  let frame = try? FrameCoding.decode(plain) else { return }
            handle(frame)
        case .error:
            if envelope.message == "macOffline" { macOnline = false }
        default:
            break
        }
    }

    func send(_ frame: MFrame) {
        guard let socket, let plain = try? FrameCoding.encode(frame), let sealed = try? sealer?.seal(plain) else { return }
        socket.send(RelayEnvelope(t: .msg, b: sealed.base64EncodedString()).encoded())
    }

    // MARK: Push

    func setAPNSToken(_ token: String) {
        apnsToken = token
        if link == .relay { socket.map { sendAPNS(on: $0.send) } } else if link == .lan { sendAPNSOverRelayIfNeeded() }
    }

    private func sendAPNS(on send: (String) -> Void) {
        guard let apnsToken else { return }
        send(RelayEnvelope(t: .apns, token: apnsToken, env: Self.apnsEnvironment).encoded())
        apnsSentFor = apnsToken
        UserDefaults.standard.set(apnsToken, forKey: "apnsSentFor")
    }

    /// The APNs host the token belongs to. The Simulator and development-signed builds (Xcode, Debug or
    /// Release) use the sandbox; TestFlight and App Store builds have no embedded profile and use production.
    static let apnsEnvironment: String = {
        #if targetEnvironment(simulator)
        return "sandbox"
        #else
        guard let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
              let data = try? Data(contentsOf: url),
              let text = String(data: data, encoding: .isoLatin1),
              let start = text.range(of: "<plist"), let end = text.range(of: "</plist>", range: start.upperBound..<text.endIndex),
              let plist = try? PropertyListSerialization.propertyList(
                  from: Data(text[start.lowerBound..<end.upperBound].utf8), format: nil) as? [String: Any],
              let entitlements = plist["Entitlements"] as? [String: Any]
        else { return "production" }
        return (entitlements["aps-environment"] as? String) == "production" ? "production" : "sandbox"
        #endif
    }()

    /// On the same network the relay never hears from the phone, so tell it the push token once.
    private func sendAPNSOverRelayIfNeeded() {
        guard let apnsToken, apnsSentFor != apnsToken, let pairing, let keys,
              let url = RelayPaths.device(base: pairing.relay, room: pairing.room, device: pairing.deviceId) else { return }
        let socket = TextSocket(url: url, bearer: keys.relayToken)
        Task {
            for await event in socket.events {
                if case .open = event {
                    self.sendAPNS(on: socket.send)
                    try? await Task.sleep(for: .seconds(1))
                    socket.close()
                }
            }
        }
    }

    // MARK: Frames

    private func handle(_ frame: MFrame) {
        switch frame {
        case .welcome:
            macOnline = true
            error = nil
        case .snapshot(let s):
            snapshot = s
            lastSyncedAt = Date()
            scheduleSave()
        case let .chat(ref, messages):
            chats[ref.key] = messages
            for m in messages where !m.streaming { finishLive(m.id) }
            scheduleSave()
        case let .messages(ref, upserts, removed):
            var list = chats[ref.key] ?? []
            for m in upserts {
                if let i = list.firstIndex(where: { $0.id == m.id }) { list[i] = m } else { list.append(m) }
                if !m.streaming { finishLive(m.id) }
            }
            list.removeAll { removed.contains($0.id) }
            list.sort { $0.createdAt < $1.createdAt }
            chats[ref.key] = list
            scheduleSave()
        case let .threadList(agentId, list):
            threads[agentId] = list
        case let .runStarted(ref, messageId, agentId):
            live[messageId] = LiveRun(chatKey: ref.key, agentId: agentId)
        case let .runDelta(ref, messageId, text):
            live[messageId, default: LiveRun(chatKey: ref.key, agentId: "")].text += text
        case let .runStep(ref, messageId, step):
            live[messageId, default: LiveRun(chatKey: ref.key, agentId: "")].steps.append(step)
        case let .runPlan(ref, messageId, items):
            live[messageId, default: LiveRun(chatKey: ref.key, agentId: "")].plan = items
        case let .runFinished(_, messageId, runError):
            live[messageId]?.done = true
            if let runError, !runError.isEmpty { error = runError }
            Task {
                try? await Task.sleep(for: .seconds(3))
                self.live[messageId] = nil
            }
        case let .result(id, ok, message, threadId):
            results.removeValue(forKey: id)?(ok, message, threadId)
            if !ok, let message { error = message }
        case let .file(path, index, count, data):
            if let whole = fileParts.add(key: path, index: index, count: count, data: data) {
                files[path] = whole
            }
        case .fileMissing(let path):
            files[path] = Data()
        case .bye(let reason):
            error = reason
        default:
            break
        }
    }

    private func finishLive(_ messageId: String) {
        if live[messageId]?.done == true { live[messageId] = nil }
    }

    // MARK: Chats

    func open(_ target: ChatTarget?) {
        openChat = target
        if let ref = target?.ref {
            send(.subscribe(ref))
            send(.command(id: MobileRandom.token(bytes: 6), .markRead(chat: ref)))
        } else {
            send(.unsubscribe)
        }
        if let agentId = target?.agentId { send(.threads(agentId: agentId)) }
    }

    func openAgent(_ agentId: String) {
        open(.agent(agentId: agentId, threadId: agent(agentId)?.mainThreadId))
    }

    func messages(for target: ChatTarget) -> [MMessage] {
        target.ref.flatMap { chats[$0.key] } ?? []
    }

    /// Live runs in this chat whose message hasn't arrived yet.
    func pendingLive(for target: ChatTarget) -> [(String, LiveRun)] {
        guard let key = target.ref?.key else { return [] }
        let known = Set(messages(for: target).map(\.id))
        return live.filter { $0.value.chatKey == key && !known.contains($0.key) }.sorted { $0.key < $1.key }.map { ($0.key, $0.value) }
    }

    /// The chat's suggested next prompt: on its latest finished reply, while the chat is idle.
    func nextPrompt(for target: ChatTarget) -> MMessage? {
        MNextPrompt.current(in: messages(for: target), busy: isBusy(target), dismissed: dismissedSuggestions)
    }

    func isBusy(_ target: ChatTarget) -> Bool {
        switch target {
        case let .agent(agentId, threadId):
            if let threadId, let t = threads[agentId]?.first(where: { $0.id == threadId }), t.busy { return true }
            guard let key = target.ref?.key else { return false }
            return live.values.contains { $0.chatKey == key && !$0.done } || agent(agentId)?.status == .working && threadId == agent(agentId)?.mainThreadId
        case .channel(let id):
            return channel(id)?.busy == true || live.values.contains { $0.chatKey == "c:" + id && !$0.done }
        }
    }

    func command(_ command: MCommand, then: ((Bool, String?, String?) -> Void)? = nil) {
        guard canSend else {
            error = String(localized: "Your Mac is offline. Messages can be sent once it’s back.")
            return
        }
        let id = MobileRandom.token(bytes: 8)
        if let then { results[id] = then }
        send(.command(id: id, command))
    }

    func sendMessage(_ text: String, photos: [Data], in target: ChatTarget) {
        var uploadIds: [String] = []
        for photo in photos {
            let id = MobileRandom.token(bytes: 8)
            let chunks = FrameCoding.chunks(photo)
            for (i, chunk) in chunks.enumerated() {
                send(.upload(id: id, name: "photo-\(id).jpg", index: i, count: chunks.count, data: chunk))
            }
            uploadIds.append(id)
        }
        let sendTarget: SendTarget = switch target {
        case let .agent(a, t): .agent(agentId: a, threadId: t)
        case let .channel(c): .channel(c)
        }
        command(.send(chat: sendTarget, text: text, uploadIds: uploadIds)) { [weak self] ok, _, threadId in
            guard let self, ok, case let .agent(agentId, nil) = target, let threadId,
                  self.openChat == target else { return }
            self.open(.agent(agentId: agentId, threadId: threadId))
        }
    }

    // MARK: Queued messages (PRD 7.25)

    /// Messages queued on the Mac for this chat, in order. Empty with a Mac before Phase 22.
    func queued(for target: ChatTarget) -> [MQueued] {
        guard let ref = target.ref else { return [] }
        return (snapshot?.queued ?? []).filter { $0.chat == ref }
    }

    func sendQueuedNow(_ item: MQueued) {
        command(.sendQueuedNow(chat: item.chat, id: item.id))
    }

    func removeQueued(_ item: MQueued) {
        command(.removeQueued(chat: item.chat, id: item.id))
    }

    func editQueued(_ item: MQueued, text: String) {
        command(.editQueued(chat: item.chat, id: item.id, text: text))
    }

    func stop(_ target: ChatTarget) {
        guard let ref = target.ref else { return }
        command(.stop(chat: ref))
    }

    func requestFile(_ path: String) {
        guard files[path] == nil, !requestedFiles.contains(path), canSend else { return }
        requestedFiles.insert(path)
        send(.fetchFile(path: path))
    }

    // MARK: Cache (read-only when the Mac is offline)

    private struct Cache: Codable {
        var snapshot: MSnapshot?
        var chats: [String: [MMessage]]
        var savedAt: Date
    }

    static var cacheURL: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("crewbase-cache.json")
    }

    private func loadCache() {
        guard pairing != nil, let data = try? Data(contentsOf: Self.cacheURL),
              let cache = try? JSONDecoder().decode(Cache.self, from: data) else { return }
        snapshot = cache.snapshot
        chats = cache.chats
        lastSyncedAt = cache.savedAt
    }

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task {
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            // The 30 most recent chats, 80 messages each.
            let recent = self.chats.sorted { ($0.value.last?.createdAt ?? 0) > ($1.value.last?.createdAt ?? 0) }.prefix(30)
            let cache = Cache(snapshot: self.snapshot, chats: Dictionary(uniqueKeysWithValues: recent.map { ($0.key, Array($0.value.suffix(80))) }),
                              savedAt: self.lastSyncedAt ?? Date())
            if let data = try? JSONEncoder().encode(cache) {
                try? data.write(to: Self.cacheURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            }
        }
    }
}

/// The pairing in the Keychain (this device only).
enum Keychain {
    private static var query: [String: Any] { [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "app.crewbase.ios",
        kSecAttrAccount as String: "pairing",
    ] }

    static func load() -> StoredPairing? {
        var q = query
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        return try? JSONDecoder().decode(StoredPairing.self, from: data)
    }

    static func save(_ pairing: StoredPairing) {
        delete()
        guard let data = try? JSONEncoder().encode(pairing) else { return }
        var q = query
        q[kSecValueData as String] = data
        q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status = SecItemAdd(q as CFDictionary, nil)
        if status != errSecSuccess { NSLog("Crewbase: saving the pairing failed (%d)", status) }
    }

    static func delete() {
        SecItemDelete(query as CFDictionary)
    }
}
