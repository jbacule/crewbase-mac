import Foundation
import Network

/// Finds the paired Mac on the same network: a `_crewbase._tcp` service whose TXT record names the room.
public enum LANBrowser {
    public static func find(room: String, timeout: Duration = .seconds(2)) async -> NWEndpoint? {
        let browser = NWBrowser(for: .bonjourWithTXTRecord(type: LANService.type, domain: nil), using: .tcp)
        let box = FindBox()
        return await withCheckedContinuation { (continuation: CheckedContinuation<NWEndpoint?, Never>) in
            box.continuation = continuation
            browser.browseResultsChangedHandler = { results, _ in
                for result in results {
                    if case let .bonjour(txt) = result.metadata, txt["room"] == room {
                        box.finish(result.endpoint)
                        return
                    }
                }
            }
            browser.stateUpdateHandler = { state in
                if case .failed = state { box.finish(nil) }
            }
            browser.start(queue: .main)
            Task {
                try? await Task.sleep(for: timeout)
                box.finish(nil)
            }
            box.onFinish = { browser.cancel() }
        }
    }

    private final class FindBox: @unchecked Sendable {
        var continuation: CheckedContinuation<NWEndpoint?, Never>?
        var onFinish: (() -> Void)?
        private let lock = NSLock()

        func finish(_ endpoint: NWEndpoint?) {
            lock.lock()
            let c = continuation
            continuation = nil
            lock.unlock()
            guard let c else { return }
            onFinish?()
            c.resume(returning: endpoint)
        }
    }
}

/// A WebSocket to the Mac on the same network, with the same events as `TextSocket`.
public final class LANClientSocket: @unchecked Sendable {
    private let connection: NWConnection
    private let continuation: AsyncStream<TextSocket.Event>.Continuation
    public let events: AsyncStream<TextSocket.Event>
    private let lock = NSLock()
    private var finished = false

    public init(endpoint: NWEndpoint) {
        let ws = NWProtocolWebSocket.Options()
        ws.autoReplyPing = true
        ws.maximumMessageSize = 4 * 1024 * 1024
        let params = NWParameters.tcp
        params.defaultProtocolStack.applicationProtocols.insert(ws, at: 0)
        connection = NWConnection(to: endpoint, using: params)
        (events, continuation) = AsyncStream.makeStream(of: TextSocket.Event.self, bufferingPolicy: .unbounded)
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .ready: self?.continuation.yield(.open)
            case .failed(let error): self?.finish(code: -1, reason: error.localizedDescription)
            case .cancelled: self?.finish(code: 1000, reason: nil)
            default: break
            }
        }
        connection.start(queue: .global(qos: .userInitiated))
        receive()
        // A Mac that never answers.
        DispatchQueue.global().asyncAfter(deadline: .now() + 6) { [weak self] in
            guard let self, self.connection.state != .ready else { return }
            self.connection.cancel()
        }
    }

    public func send(_ text: String) {
        let meta = NWProtocolWebSocket.Metadata(opcode: .text)
        let context = NWConnection.ContentContext(identifier: "text", metadata: [meta])
        connection.send(content: Data(text.utf8), contentContext: context, isComplete: true, completion: .idempotent)
    }

    public func close() {
        connection.cancel()
    }

    private func receive() {
        connection.receiveMessage { [weak self] data, _, _, error in
            guard let self else { return }
            if let data, !data.isEmpty { continuation.yield(.text(String(decoding: data, as: UTF8.self))) }
            if let error {
                finish(code: -1, reason: error.localizedDescription)
            } else if connection.state != .cancelled {
                receive()
            }
        }
    }

    private func finish(code: Int, reason: String?) {
        lock.lock()
        let already = finished
        finished = true
        lock.unlock()
        guard !already else { return }
        continuation.yield(.closed(code: code, reason: reason))
        continuation.finish()
        connection.cancel()
    }
}
