import AppKit
import CrewbaseCore
import CrewbaseMobileKit
import CryptoKit
import Foundation

/// Crewbase Mobile on the Mac (PRD 7.20). Keeps an outgoing WebSocket to the relay (and a Bonjour
/// listener on the same network), opens each phone's frames and answers them with the same model
/// functions the Mac UI uses, so Allow cards, Queue or Steer and spaces behave the same.
@MainActor
final class MobileBridge {
    private unowned let model: AppModel
    private let database: AppDatabase
    private let identity: MobileIdentity
    private let macKey: Curve25519.KeyAgreement.PrivateKey

    private var socket: TextSocket?
    private var relayTask: Task<Void, Never>?
    private var pingTask: Task<Void, Never>?
    private var snapshotTimer: Timer?
    private var sessions: [String: DeviceSession] = [:]
    private var pairingCode: (code: String, exp: Int64)?
    private var lan: MobileLANServer?

    static let pairingSeconds: Int64 = 5 * 60

    /// One phone's keys and what it has open.
    final class DeviceSession {
        let deviceId: String
        let keys: SessionKeys
        var sealer: Sealer
        var opener: Opener
        var subscription: ChatRef?
        var subscriptionTask: Task<Void, Never>?
        var sentMessages: [String: MMessage] = [:]
        var lastSnapshot: Data?
        var helloDone = false
        var uploads = ChunkAssembler()
        var uploadURLs: [String: URL] = [:]
        var lanSend: ((String) -> Void)?

        init(deviceId: String, keys: SessionKeys) {
            self.deviceId = deviceId
            self.keys = keys
            sealer = Sealer(key: keys.macToDevice)
            opener = Opener(key: keys.deviceToMac)
        }
    }

    init(model: AppModel, database: AppDatabase) {
        self.model = model
        self.database = database
        identity = MobileIdentity.loadOrCreate(model.secrets)
        macKey = identity.key
    }

    // MARK: Start and Settings

    func start() {
        model.mobile.settings = (try? database.setting(MobileSettings.key, as: MobileSettings.self)) ?? MobileSettings()
        model.mobile.devices = (try? database.setting(Self.devicesKey, as: [MobileDevice].self)) ?? []
        #if DEBUG
        let defaults = UserDefaults.standard
        if let relay = defaults.string(forKey: "debugMobileRelay") { model.mobile.settings.relayURL = relay }
        if let file = defaults.string(forKey: "debugMobileOfferFile") {
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(3))
                self?.newPairingOffer()
                try? self?.model.mobile.offer?.url.absoluteString.write(toFile: file, atomically: true, encoding: .utf8)
                if defaults.bool(forKey: "debugMobileShowSettings") {
                    self?.model.settingsSection = .mobile
                    self?.model.settingsOpen = true
                    if defaults.bool(forKey: "debugMobilePrompt") {
                        self?.model.mobile.pairPrompt = MobilePairPrompt(deviceId: "debug", name: "Jo’s iPhone", model: "iPhone",
                                                                         publicKey: "")
                    }
                }
                log.info("debug: mobile offer written relay=\(String(describing: self?.model.mobile.relay), privacy: .public)")
            }
        }
        let removeAfter = defaults.double(forKey: "debugMobileRemoveAfter")
        if removeAfter > 0 {
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(removeAfter))
                guard let self else { return }
                for device in self.model.mobile.devices { self.removeDevice(device.id) }
                log.info("debug: mobile devices removed")
            }
        }
        #endif
        connectRelay()
        updateLAN()
        snapshotTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.pushSnapshots() }
        }
    }

    static let devicesKey = "mobileDevices"
    /// Devices removed while the relay was unreachable; their revoke is sent when it reconnects.
    static let pendingRevokesKey = "mobilePendingRevokes"

    func updateSettings(_ change: (inout MobileSettings) -> Void) {
        let before = model.mobile.settings
        change(&model.mobile.settings)
        try? database.setSetting(MobileSettings.key, model.mobile.settings)
        if before.relayURL != model.mobile.settings.relayURL { connectRelay() }
        if before.lanEnabled != model.mobile.settings.lanEnabled { updateLAN() }
    }

    private func saveDevices() {
        try? database.setSetting(Self.devicesKey, model.mobile.devices)
    }

    // MARK: Relay

    private func connectRelay() {
        relayTask?.cancel()
        pingTask?.cancel()
        socket?.close()
        socket = nil
        let base = model.mobile.settings.relayURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !base.isEmpty, let url = RelayPaths.mac(base: base, room: identity.room) else {
            model.mobile.relay = .off
            return
        }
        relayTask = Task { [weak self] in
            var delay = 1.0
            while !Task.isCancelled {
                guard let self else { return }
                self.model.mobile.relay = .connecting
                let socket = TextSocket(url: url, bearer: self.identity.secret)
                self.socket = socket
                var opened = false
                for await event in socket.events {
                    switch event {
                    case .open:
                        opened = true
                        delay = 1
                        self.model.mobile.relay = .connected
                        self.relayOpened()
                    case .text(let text):
                        if let envelope = RelayEnvelope.decode(text) { self.handleRelay(envelope) }
                    case let .closed(code, reason):
                        log.info("Mobile relay closed code=\(code) \(reason ?? "", privacy: .public)")
                        if !opened || code == 403 {
                            self.model.mobile.relay = .failed(code == 403 ? String(localized: "The relay refused this Mac.")
                                                                         : String(localized: "Can't reach the relay."))
                        }
                    }
                }
                self.socket = nil
                // Phones on the relay are gone with it; LAN sessions stay.
                self.model.mobile.online = self.model.mobile.online.filter { self.sessions[$0]?.lanSend != nil }
                if Task.isCancelled { return }
                try? await Task.sleep(for: .seconds(delay))
                delay = min(delay * 2, 30)
            }
        }
        pingTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(25))
                self?.socket?.send(RelayEnvelope(t: .ping).encoded())
            }
        }
    }

    private func relayOpened() {
        let pending = (try? database.setting(Self.pendingRevokesKey, as: [String].self)) ?? []
        if !pending.isEmpty, let socket {
            for id in pending { socket.send(RelayEnvelope(t: .revoke, device: id).encoded()) }
            try? database.setSetting(Self.pendingRevokesKey, [String]())
        }
        if let pairing = pairingCode, pairing.exp > nowMillis() {
            socket?.send(RelayEnvelope(t: .pairOpen, code: pairing.code, exp: pairing.exp).encoded())
        }
    }

    private func handleRelay(_ envelope: RelayEnvelope) {
        switch envelope.t {
        case .presence:
            guard let device = envelope.device else { return }
            if envelope.online == true {
                model.mobile.online.insert(device)
                touch(device)
            } else if sessions[device]?.lanSend == nil {
                model.mobile.online.remove(device)
                endSession(device)
            }
        case .msg:
            guard let device = envelope.device, let b = envelope.b, let data = Data(base64Encoded: b) else { return }
            receive(sealed: data, from: device, viaLAN: false)
        case .pair:
            handlePairRequest(envelope)
        case .error:
            log.info("Mobile relay error: \(envelope.message ?? "", privacy: .public)")
        default:
            break
        }
    }

    // MARK: Pairing

    /// Settings › Mobile › Pair iPhone or iPad: a code that works once for five minutes.
    func newPairingOffer() {
        let base = model.mobile.settings.relayURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !base.isEmpty else {
            model.mobile.offer = nil
            return
        }
        let code = MobileRandom.pairingCode()
        let exp = nowMillis() + Self.pairingSeconds * 1000
        pairingCode = (code, exp)
        socket?.send(RelayEnvelope(t: .pairOpen, code: code, exp: exp).encoded())
        model.mobile.pairError = nil
        model.mobile.offer = PairingOffer(relay: base, room: identity.room,
                                          macKey: macKey.publicKey.rawRepresentation.base64URL, code: code, exp: exp,
                                          mac: Host.current().localizedName ?? "Mac")
    }

    private func handlePairRequest(_ envelope: RelayEnvelope) {
        guard let device = envelope.device, let pub = envelope.pub, let pubData = Data(base64URL: pub),
              let b = envelope.b, let sealed = Data(base64Encoded: b),
              let keys = try? SessionKeys(privateKey: macKey, peerPublicKey: pubData, roomId: identity.room, deviceId: device)
        else { return }
        var opener = Opener(key: keys.deviceToMac)
        guard let plain = try? opener.open(sealed),
              let request = try? JSONDecoder().decode(PairingRequest.self, from: plain) else {
            log.info("Mobile pairing request didn't open")
            return
        }
        guard let pairing = pairingCode, pairing.exp > nowMillis(), request.code == pairing.code else {
            socket?.send(RelayEnvelope(t: .denied, device: device).encoded())
            model.mobile.pairError = String(localized: "A phone used an expired code. Make a new code and scan again.")
            return
        }
        model.mobile.pairPrompt = MobilePairPrompt(deviceId: device, name: String(request.deviceName.prefix(60)),
                                                   model: String(request.model.prefix(40)), publicKey: pub)
        log.info("Mobile pairing request from \(request.deviceName, privacy: .public)")
        #if DEBUG
        if UserDefaults.standard.bool(forKey: "debugMobileAutoAllow") {
            answerPairPrompt(allow: true)
            return
        }
        #endif
        // The person is likely at Settings › Mobile; bring it forward.
        model.settingsSection = .mobile
        model.settingsOpen = true
        NSApp.activate()
    }

    func answerPairPrompt(allow: Bool) {
        guard let prompt = model.mobile.pairPrompt else { return }
        model.mobile.pairPrompt = nil
        guard allow, let pubData = Data(base64URL: prompt.publicKey),
              let keys = try? SessionKeys(privateKey: macKey, peerPublicKey: pubData, roomId: identity.room,
                                          deviceId: prompt.deviceId) else {
            socket?.send(RelayEnvelope(t: .denied, device: prompt.deviceId).encoded())
            return
        }
        model.mobile.devices.removeAll { $0.id == prompt.deviceId }
        model.mobile.devices.append(MobileDevice(id: prompt.deviceId, name: prompt.name, model: prompt.model,
                                                 publicKey: prompt.publicKey, pairedAt: nowMillis(), lastSeen: nowMillis()))
        saveDevices()
        socket?.send(RelayEnvelope(t: .allow, device: prompt.deviceId, token: SessionKeys.tokenHash(keys.relayToken)).encoded())
        pairingCode = nil
        model.mobile.offer = nil
        log.info("Mobile paired \(prompt.name, privacy: .public)")
    }

    /// Remove: the relay forgets the device's token and closes its socket now.
    func removeDevice(_ id: String) {
        if model.mobile.relay == .connected, let socket {
            socket.send(RelayEnvelope(t: .revoke, device: id).encoded())
        } else {
            // Without this the relay would keep the device's token until the room is reset.
            var pending = (try? database.setting(Self.pendingRevokesKey, as: [String].self)) ?? []
            if !pending.contains(id) { pending.append(id) }
            try? database.setSetting(Self.pendingRevokesKey, pending)
        }
        sessions[id]?.lanSend.map { $0(RelayEnvelope(t: .error, message: "removed").encoded()) }
        lan?.drop(device: id)
        endSession(id)
        model.mobile.devices.removeAll { $0.id == id }
        model.mobile.online.remove(id)
        saveDevices()
    }

    private func touch(_ device: String) {
        guard let i = model.mobile.devices.firstIndex(where: { $0.id == device }) else { return }
        model.mobile.devices[i].lastSeen = nowMillis()
        saveDevices()
    }

    // MARK: Sessions

    private func session(for device: String) -> DeviceSession? {
        if let s = sessions[device] { return s }
        guard let record = model.mobile.devices.first(where: { $0.id == device }),
              let pub = Data(base64URL: record.publicKey),
              let keys = try? SessionKeys(privateKey: macKey, peerPublicKey: pub, roomId: identity.room, deviceId: device)
        else { return nil }
        let s = DeviceSession(deviceId: device, keys: keys)
        sessions[device] = s
        return s
    }

    private func endSession(_ device: String) {
        sessions[device]?.subscriptionTask?.cancel()
        sessions[device] = nil
    }

    private func receive(sealed: Data, from device: String, viaLAN: Bool) {
        guard let s = session(for: device) else { return }
        guard let plain = try? s.opener.open(sealed), let frame = try? FrameCoding.decode(plain) else {
            log.info("Mobile frame from \(device, privacy: .public) didn't open")
            return
        }
        handle(frame, from: s)
    }

    private func send(_ frame: MFrame, to s: DeviceSession) {
        guard let plain = try? FrameCoding.encode(frame), let sealed = try? s.sealer.seal(plain) else { return }
        let b = sealed.base64EncodedString()
        if let lanSend = s.lanSend {
            lanSend(RelayEnvelope(t: .msg, b: b).encoded())
        } else {
            socket?.send(RelayEnvelope(t: .msg, device: s.deviceId, b: b).encoded())
        }
    }

    // MARK: Frames

    private func handle(_ frame: MFrame, from s: DeviceSession) {
        switch frame {
        case let .hello(_, deviceName, _):
            s.helloDone = true
            model.mobile.online.insert(s.deviceId)
            touch(s.deviceId)
            if let i = model.mobile.devices.firstIndex(where: { $0.id == s.deviceId }), model.mobile.devices[i].name != deviceName,
               !deviceName.isEmpty {
                model.mobile.devices[i].name = String(deviceName.prefix(60))
                saveDevices()
            }
            send(.welcome(version: mobileProtocolVersion, macName: Host.current().localizedName ?? "Mac"), to: s)
            s.lastSnapshot = nil
            pushSnapshot(to: s)
            if let ref = s.subscription { subscribe(s, to: ref) }
        case .subscribe(let ref):
            subscribe(s, to: ref)
        case .unsubscribe:
            s.subscriptionTask?.cancel()
            s.subscription = nil
            s.sentMessages = [:]
        case .threads(let agentId):
            send(.threadList(agentId: agentId, model.mobileThreads(agentId: agentId)), to: s)
        case let .command(id, command):
            run(command, id: id, from: s)
        case let .upload(id, name, index, count, data):
            guard count <= 200, let whole = s.uploads.add(key: id, index: index, count: count, data: data) else { return }
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("crewbase-mobile", isDirectory: true)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let safe = name.replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: ":", with: "_")
            let url = dir.appendingPathComponent("\(MobileRandom.token(bytes: 4))-\(safe.isEmpty ? "photo.jpg" : safe)")
            if (try? whole.write(to: url)) != nil { s.uploadURLs[id] = url }
        case .fetchFile(let path):
            sendFile(path, to: s)
        case .pushPrefs(let prefs):
            if let i = model.mobile.devices.firstIndex(where: { $0.id == s.deviceId }) {
                model.mobile.devices[i].pushPrefs = prefs
                saveDevices()
            }
        default:
            break
        }
    }

    private func pushSnapshots() {
        guard !sessions.isEmpty else { return }
        for s in sessions.values where s.helloDone { pushSnapshot(to: s) }
    }

    private func pushSnapshot(to s: DeviceSession) {
        let snapshot = model.mobileSnapshot()
        guard let data = try? JSONEncoder().encode(snapshot), data != s.lastSnapshot else { return }
        s.lastSnapshot = data
        var stamped = snapshot
        stamped.at = nowMillis()
        send(.snapshot(stamped), to: s)
    }

    private func subscribe(_ s: DeviceSession, to ref: ChatRef) {
        s.subscriptionTask?.cancel()
        s.subscription = ref
        s.sentMessages = [:]
        let db = database
        s.subscriptionTask = Task { [weak self, weak s] in
            var first = true
            do {
                switch ref {
                case let .thread(_, threadId):
                    for try await messages in db.observeMessages(threadId: threadId) {
                        guard let self, let s else { return }
                        let extras = try? db.threadExtras(threadId: threadId)
                        let mapped = messages.suffix(80).map { AppModel.mobileMessage($0, extras: extras) }
                        self.deliver(mapped, ref: ref, to: s, first: first)
                        first = false
                    }
                case .channel(let channelId):
                    for try await messages in db.observeChannelMessages(channelId: channelId) {
                        guard let self, let s else { return }
                        let mapped = messages.suffix(80).map { AppModel.mobileMessage($0) }
                        self.deliver(mapped, ref: ref, to: s, first: first)
                        first = false
                    }
                }
            } catch {
                log.error("Mobile subscription failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    private func deliver(_ messages: [MMessage], ref: ChatRef, to s: DeviceSession, first: Bool) {
        guard s.subscription == ref else { return }
        if first {
            s.sentMessages = Dictionary(messages.map { ($0.id, $0) }, uniquingKeysWith: { $1 })
            send(.chat(ref, messages: messages), to: s)
            return
        }
        let upserts = messages.filter { s.sentMessages[$0.id] != $0 }
        let ids = Set(messages.map(\.id))
        let oldest = messages.first?.createdAt ?? 0
        let removed = s.sentMessages.values.filter { !ids.contains($0.id) && $0.createdAt >= oldest }.map(\.id)
        s.sentMessages = Dictionary(messages.map { ($0.id, $0) }, uniquingKeysWith: { $1 })
        guard !upserts.isEmpty || !removed.isEmpty else { return }
        send(.messages(ref, upserts: upserts, removed: removed), to: s)
    }

    // MARK: Run Events

    /// Streams a run to phones that have its chat open.
    func runEvent(_ event: RunEvent) {
        guard !sessions.isEmpty else { return }
        func targets(_ threadId: String) -> [(DeviceSession, ChatRef)] {
            let channelId = model.channelThreads[threadId]
            return sessions.values.compactMap { s in
                guard let ref = s.subscription else { return nil }
                switch ref {
                case let .thread(_, t) where t == threadId: return (s, ref)
                case let .channel(c) where c == channelId: return (s, ref)
                default: return nil
                }
            }
        }
        switch event {
        case let .started(threadId, agentId, messageId, _):
            for (s, ref) in targets(threadId) { send(.runStarted(chat: ref, messageId: messageId, agentId: agentId), to: s) }
        case let .delta(threadId, messageId, text):
            for (s, ref) in targets(threadId) { send(.runDelta(chat: ref, messageId: messageId, text: text), to: s) }
        case let .step(threadId, messageId, step):
            for (s, ref) in targets(threadId) {
                send(.runStep(chat: ref, messageId: messageId, step: MStep(name: step.name, detail: step.detail)), to: s)
            }
        case let .finished(threadId, _, messageId, _, error):
            for (s, ref) in targets(threadId) { send(.runFinished(chat: ref, messageId: messageId, error: error), to: s) }
        case let .plan(threadId, messageId, items):
            let plan = AppModel.mobilePlan(items)
            for (s, ref) in targets(threadId) { send(.runPlan(chat: ref, messageId: messageId, items: plan), to: s) }
        case let .inputDelivered(threadId, _, previous, messageId):
            // Send Now split the reply: the first part is done and a new one streams (older phones too). The
            // person's message arrives with the message diff.
            guard previous != messageId, let agentId = model.busyThreads[threadId] else { break }
            for (s, ref) in targets(threadId) {
                send(.runFinished(chat: ref, messageId: previous, error: nil), to: s)
                send(.runStarted(chat: ref, messageId: messageId, agentId: agentId), to: s)
            }
        case .queued, .suggestion:
            // A suggestion reaches phones through the reply's saved meta (MMessage.suggestion).
            break
        }
    }

    // MARK: Pushes

    /// A push to phones that aren't connected, with generic text only (PRD 7.20).
    func push(title: String, body: String, kind: PushPrefs.Kind) {
        guard socket != nil else { return }
        for device in model.mobile.devices where !model.mobile.online.contains(device.id)
            && (device.pushPrefs ?? PushPrefs()).wants(kind) {
            socket?.send(RelayEnvelope(t: .push, device: device.id, title: title, body: body).encoded())
        }
    }

    // MARK: Commands

    private func run(_ command: MCommand, id: String, from s: DeviceSession) {
        func done(_ ok: Bool = true, _ message: String? = nil, threadId: String? = nil) {
            send(.result(id: id, ok: ok, message: message, threadId: threadId), to: s)
        }
        switch command {
        case let .send(target, text, uploadIds):
            switch target {
            case let .agent(agentId, threadId):
                let files = uploadIds.compactMap { s.uploadURLs.removeValue(forKey: $0) }
                if !files.isEmpty { model.pendingAttachments[agentId, default: []].append(contentsOf: files) }
                var error: String?
                let thread = model.send(text, agentId: agentId, threadId: threadId, onError: { error = $0 })
                if let thread {
                    done(true, nil, threadId: thread)
                } else {
                    done(false, error ?? String(localized: "Couldn't send."))
                }
            case .channel(let channelId):
                // A busy channel queues it, as on the Mac (PRD 7.25).
                model.sendToChannel(text, channelId: channelId)
                done()
            }
        case let .sendQueuedNow(ref, queuedId):
            switch ref {
            case let .thread(_, threadId): model.sendQueuedNow(threadId: threadId, id: queuedId)
            case .channel(let channelId): model.sendChannelQueuedNow(channelId: channelId, id: queuedId)
            }
            done()
        case let .removeQueued(ref, queuedId):
            switch ref {
            case let .thread(_, threadId): model.removeQueued(threadId: threadId, id: queuedId)
            case .channel(let channelId): model.removeChannelQueued(channelId: channelId, id: queuedId)
            }
            done()
        case let .editQueued(ref, queuedId, text):
            switch ref {
            case let .thread(_, threadId): model.editQueued(threadId: threadId, id: queuedId, text: text)
            case .channel(let channelId): model.editChannelQueued(channelId: channelId, id: queuedId, text: text)
            }
            done()
        case .stop(let ref):
            switch ref {
            case let .thread(_, threadId): model.stop(threadId: threadId)
            case .channel(let channelId): model.stopChannel(channelId)
            }
            done()
        case let .renameThread(threadId, title):
            do {
                try database.renameThread(id: threadId, title: title)
                done()
            } catch { done(false, error.localizedDescription) }
        case let .setFlag(entryId, isChannel, flag, value):
            if flag == .muted, !isChannel {
                model.setAgentMuted(value, agentId: entryId)
            } else if let chatFlag = ChatListFlag(rawValue: flag.rawValue) {
                try? database.setChatFlag(chatFlag, value, id: entryId, kind: isChannel ? .channel : .agent)
                if flag == .markedUnread, !value {
                    if isChannel { try? database.markChannelRead(id: entryId) } else { model.unseenReplies[entryId] = nil }
                }
            }
            done()
        case let .moveAgent(agentId, spaceId):
            if let error = model.moveAgent(agentId, toSpace: spaceId) { done(false, error) } else { done() }
        case let .createChannel(name, spaceId, memberIds):
            // `createChannel` returns an error message, or nil once the channel exists (and is selected).
            if let error = model.createChannel(name: name, spaceId: spaceId, memberIds: memberIds) {
                done(false, error)
            } else {
                done(true, model.selectedChannelId)
            }
        case let .updateMembers(channelId, add, remove, leadId):
            // Add first and set the lead before removing, so the old lead can be dropped in the same change.
            model.channelError = nil
            for agentId in add { model.addChannelMember(channelId, agentId: agentId) }
            if let leadId {
                do { try database.setChannelLead(channelId: channelId, agentId: leadId) } catch {
                    model.channelError = error.localizedDescription
                }
            }
            for agentId in remove { model.removeChannelMember(channelId, agentId: agentId) }
            if let error = model.channelError { done(false, error) } else { done() }
        case let .addAgentFromTemplate(key, spaceId):
            guard let entry = AgentCatalog.entry(key: key), let agent = model.addCatalogAgent(entry) else {
                done(false, String(localized: "Couldn't add the agent."))
                return
            }
            if agent.spaceId != spaceId { _ = model.moveAgent(agent.id, toSpace: spaceId) }
            done(true, agent.id)
        case let .answer(needsYouId, kind, allow, always):
            switch kind {
            case .command: model.commandApproval?.answer(needsYouId, allow: allow, always: always)
            case .computer: model.computerUse?.answer(runKey: needsYouId, allow: allow)
            case .task, .reply: dismissNeedsYou(needsYouId)
            }
            done()
        case let .react(threadId, messageId, agentId, emoji):
            if let message = (try? database.messages(threadId: threadId))?.first(where: { $0.id == messageId }) {
                model.react(emoji, to: message, agentId: agentId)
            }
            done()
        case .markRead(let ref):
            switch ref {
            case let .thread(agentId, _): model.markSeen(agentId)
            case .channel(let channelId): try? database.markChannelRead(id: channelId)
            }
            done()
        case .dismissNeedsYou(let needsYouId):
            dismissNeedsYou(needsYouId)
            done()
        }
    }

    private func dismissNeedsYou(_ id: String) {
        if id.hasPrefix("reply:") {
            model.markSeen(String(id.dropFirst(6)))
        } else if model.tasks.contains(where: { $0.id == id }) {
            try? database.updateTask(id: id, status: .done)
        }
    }

    // MARK: Files

    /// Sends a file the phone asked for: only files in an agent's workspace or attached to a message.
    private func sendFile(_ path: String, to s: DeviceSession) {
        let url = URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath()
        let roots = model.agents.map { URL(fileURLWithPath: $0.agent.workspaceDir).standardizedFileURL.resolvingSymlinksInPath().path + "/" }
        let allowed = roots.contains { url.path.hasPrefix($0) } && !Worktree.isSecretEnv(url.path)
        guard allowed, let data = try? Data(contentsOf: url), data.count <= 15 * 1024 * 1024 else {
            send(.fileMissing(path: path), to: s)
            return
        }
        let chunks = FrameCoding.chunks(data)
        for (i, chunk) in chunks.enumerated() {
            send(.file(path: path, index: i, count: chunks.count, data: chunk), to: s)
        }
    }

    // MARK: Same Network

    private func updateLAN() {
        lan?.stop()
        lan = nil
        model.mobile.lanAdvertising = false
        guard model.mobile.settings.lanEnabled else { return }
        let server = MobileLANServer(room: identity.room, name: Host.current().localizedName ?? "Mac")
        server.onState = { [weak self] advertising in self?.model.mobile.lanAdvertising = advertising }
        server.authenticate = { [weak self] device, token in
            guard let self, let s = self.session(for: device) else { return false }
            return token.count == s.keys.relayToken.count && token == s.keys.relayToken
        }
        server.onOpen = { [weak self] device, sendText in
            guard let self, let s = self.session(for: device) else { return }
            s.lanSend = sendText
            self.model.mobile.online.insert(device)
            self.touch(device)
        }
        server.onMessage = { [weak self] device, sealed in
            self?.receive(sealed: sealed, from: device, viaLAN: true)
        }
        server.onClose = { [weak self] device in
            guard let self, let s = self.sessions[device] else { return }
            s.lanSend = nil
            // Still reachable through the relay only if the relay says so; the phone says hello again.
            self.model.mobile.online.remove(device)
            self.endSession(device)
        }
        server.start()
        lan = server
    }
}
