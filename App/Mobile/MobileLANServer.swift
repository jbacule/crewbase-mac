import CrewbaseMobileKit
import Foundation
import Network

/// Same network (PRD 7.20): a WebSocket listener advertised with Bonjour. A phone proves itself with
/// the same token it gives the relay (`lan` envelope), then frames flow with the same encryption.
@MainActor
final class MobileLANServer {
    private let room: String
    private let name: String
    private var listener: NWListener?
    private var connections: [ObjectIdentifier: (NWConnection, String?)] = [:]

    var onState: ((Bool) -> Void)?
    var authenticate: ((String, String) -> Bool)?
    var onOpen: ((String, @escaping (String) -> Void) -> Void)?
    var onMessage: ((String, Data) -> Void)?
    var onClose: ((String) -> Void)?

    init(room: String, name: String) {
        self.room = room
        self.name = name
    }

    func start() {
        let ws = NWProtocolWebSocket.Options()
        ws.autoReplyPing = true
        ws.maximumMessageSize = 4 * 1024 * 1024
        let params = NWParameters.tcp
        params.defaultProtocolStack.applicationProtocols.insert(ws, at: 0)
        params.includePeerToPeer = false
        guard let listener = try? NWListener(using: params) else {
            onState?(false)
            return
        }
        // The TXT record names the room, so a phone only joins the Mac it's paired with.
        let txt = NWTXTRecord(["room": room, "v": String(mobileProtocolVersion)])
        listener.service = NWListener.Service(name: name, type: LANService.type, txtRecord: txt)
        listener.stateUpdateHandler = { [weak self] state in
            Task { @MainActor in
                switch state {
                case .ready: self?.onState?(true)
                case .failed, .cancelled: self?.onState?(false)
                default: break
                }
            }
        }
        listener.newConnectionHandler = { [weak self] connection in
            Task { @MainActor in self?.accept(connection) }
        }
        listener.start(queue: .main)
        self.listener = listener
    }

    func stop() {
        listener?.cancel()
        listener = nil
        for (connection, _) in connections.values { connection.cancel() }
        connections = [:]
    }

    func drop(device: String) {
        for (key, entry) in connections where entry.1 == device {
            entry.0.cancel()
            connections[key] = nil
        }
    }

    private func accept(_ connection: NWConnection) {
        let key = ObjectIdentifier(connection)
        connections[key] = (connection, nil)
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed, .cancelled:
                Task { @MainActor in self?.closed(key) }
            default:
                break
            }
        }
        connection.start(queue: .main)
        receive(connection, key: key)
        // A connection that doesn't prove itself soon is dropped.
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(10))
            if self?.connections[key]?.1 == nil { connection.cancel() }
        }
    }

    private func closed(_ key: ObjectIdentifier) {
        guard let entry = connections.removeValue(forKey: key) else { return }
        if let device = entry.1 { onClose?(device) }
    }

    private func receive(_ connection: NWConnection, key: ObjectIdentifier) {
        connection.receiveMessage { [weak self] data, _, _, error in
            Task { @MainActor in
                guard let self else { return }
                if let data, let text = String(data: data, encoding: .utf8), let envelope = RelayEnvelope.decode(text) {
                    self.handle(envelope, connection: connection, key: key)
                }
                if error == nil, self.connections[key] != nil {
                    self.receive(connection, key: key)
                } else {
                    connection.cancel()
                    self.closed(key)
                }
            }
        }
    }

    private func handle(_ envelope: RelayEnvelope, connection: NWConnection, key: ObjectIdentifier) {
        let device = connections[key]?.1
        switch (envelope.t, device) {
        case (.lan, nil):
            guard let id = envelope.device, let token = envelope.token, authenticate?(id, token) == true else {
                connection.cancel()
                return
            }
            // One connection per device.
            for (other, entry) in connections where entry.1 == id && other != key { entry.0.cancel() }
            connections[key] = (connection, id)
            onOpen?(id) { [weak connection] text in
                guard let connection else { return }
                MobileLANServer.sendText(text, on: connection)
            }
            MobileLANServer.sendText(RelayEnvelope(t: .paired).encoded(), on: connection)
        case (.msg, let id?):
            if let b = envelope.b, let data = Data(base64Encoded: b) { onMessage?(id, data) }
        case (.ping, _):
            MobileLANServer.sendText(RelayEnvelope(t: .pong).encoded(), on: connection)
        default:
            break
        }
    }

    nonisolated static func sendText(_ text: String, on connection: NWConnection) {
        let meta = NWProtocolWebSocket.Metadata(opcode: .text)
        let context = NWConnection.ContentContext(identifier: "text", metadata: [meta])
        connection.send(content: Data(text.utf8), contentContext: context, isComplete: true, completion: .idempotent)
    }
}
