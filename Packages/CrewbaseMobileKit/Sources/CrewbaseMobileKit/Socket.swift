import Foundation

/// A text WebSocket: the relay's envelopes are JSON text frames.
public final class TextSocket: NSObject, @unchecked Sendable, URLSessionWebSocketDelegate {
    public enum Event: Sendable {
        case open
        case text(String)
        case closed(code: Int, reason: String?)
    }

    private var session: URLSession!
    private let continuation: AsyncStream<Event>.Continuation
    public let events: AsyncStream<Event>
    private let lock = NSLock()
    private var finished = false

    public init(url: URL, bearer: String? = nil) {
        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        if let bearer { request.setValue("Bearer \(bearer)", forHTTPHeaderField: "Authorization") }
        (events, continuation) = AsyncStream.makeStream(of: Event.self, bufferingPolicy: .unbounded)
        super.init()
        session = URLSession(configuration: .ephemeral, delegate: self, delegateQueue: nil)
        let real = session.webSocketTask(with: request)
        real.maximumMessageSize = 4 * 1024 * 1024
        realTask = real
        real.resume()
        receive()
    }

    private var realTask: URLSessionWebSocketTask?

    public func send(_ text: String) {
        realTask?.send(.string(text)) { [weak self] error in
            if let error { self?.finish(code: -1, reason: error.localizedDescription) }
        }
    }

    public func close() {
        realTask?.cancel(with: .normalClosure, reason: nil)
        finish(code: 1000, reason: nil)
    }

    private func receive() {
        realTask?.receive { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(.string(let text)):
                continuation.yield(.text(text))
                receive()
            case .success(.data(let data)):
                continuation.yield(.text(String(decoding: data, as: UTF8.self)))
                receive()
            case .success:
                receive()
            case .failure(let error):
                let code = realTask.map { Int($0.closeCode.rawValue) } ?? -1
                let reason = realTask?.closeReason.flatMap { String(data: $0, encoding: .utf8) } ?? error.localizedDescription
                finish(code: code, reason: reason)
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
        session.invalidateAndCancel()
    }

    public func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didOpenWithProtocol protocol: String?) {
        continuation.yield(.open)
    }

    public func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask,
                           didCloseWith closeCode: URLSessionWebSocketTask.CloseCode, reason: Data?) {
        finish(code: closeCode.rawValue, reason: reason.flatMap { String(data: $0, encoding: .utf8) })
    }

    public func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let status = (task.response as? HTTPURLResponse)?.statusCode
        finish(code: status ?? -1, reason: error?.localizedDescription)
    }
}
