import Foundation
import Network

/// One HTTP/1.1 request read from a webhook connection.
public struct WebhookHTTPRequest: Sendable, Equatable {
    public var method: String
    public var path: String
    public var headers: [String: String]
    public var body: Data

    public enum ParseResult: Sendable, Equatable {
        /// More bytes are needed.
        case incomplete
        case request(WebhookHTTPRequest)
        case invalid
        case tooLarge
    }

    /// Parses `data` as one request: request line, headers, and a body of `Content-Length` bytes.
    public static func parse(_ data: Data, maxBody: Int = WebhookServer.maxBody) -> ParseResult {
        let separator = Data("\r\n\r\n".utf8)
        guard let headEnd = data.range(of: separator) else {
            return data.count > 16_384 ? .invalid : .incomplete
        }
        let head = String(decoding: data[data.startIndex..<headEnd.lowerBound], as: UTF8.self)
        var lines = head.components(separatedBy: "\r\n")
        let requestLine = lines.removeFirst().split(separator: " ", omittingEmptySubsequences: true)
        guard requestLine.count >= 3, requestLine[2].hasPrefix("HTTP/1.") else { return .invalid }
        var headers: [String: String] = [:]
        for line in lines where !line.isEmpty {
            guard let colon = line.firstIndex(of: ":") else { return .invalid }
            let name = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            headers[name] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        if headers["transfer-encoding"]?.lowercased().contains("chunked") == true { return .invalid }
        let length: Int
        if let raw = headers["content-length"] {
            guard let value = Int(raw), value >= 0 else { return .invalid }
            length = value
        } else {
            length = 0
        }
        if length > maxBody { return .tooLarge }
        let bodyStart = headEnd.upperBound
        guard data.count - (bodyStart - data.startIndex) >= length else { return .incomplete }
        let body = data[bodyStart..<(bodyStart + length)]
        return .request(WebhookHTTPRequest(method: String(requestLine[0]).uppercased(), path: String(requestLine[1]),
                                           headers: headers, body: Data(body)))
    }
}

public struct WebhookHTTPResponse: Sendable, Equatable {
    public var status: Int
    public var json: [String: String]

    public init(status: Int, json: [String: String]) {
        self.status = status
        self.json = json
    }

    public static func error(_ status: Int, _ message: String) -> WebhookHTTPResponse {
        WebhookHTTPResponse(status: status, json: ["error": message])
    }

    var reason: String {
        switch status {
        case 200: "OK"
        case 202: "Accepted"
        case 400: "Bad Request"
        case 404: "Not Found"
        case 405: "Method Not Allowed"
        case 413: "Payload Too Large"
        default: "Error"
        }
    }

    public func serialized() -> Data {
        let body = (try? JSONSerialization.data(withJSONObject: json, options: [.sortedKeys])) ?? Data("{}".utf8)
        let head = "HTTP/1.1 \(status) \(reason)\r\nContent-Type: application/json\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n"
        return Data(head.utf8) + body
    }
}

/// Routing for `POST /hooks/workflows/<id>`.
public enum WebhookRoute: Sendable, Equatable {
    case workflow(id: String, payload: String)
    case response(WebhookHTTPResponse)

    public static let prefix = "/hooks/workflows/"

    /// Maps a request to a workflow id and its payload (the JSON body as text, for `{{trigger}}`), or to
    /// an error response. An empty body counts as `{}`.
    public static func route(_ request: WebhookHTTPRequest) -> WebhookRoute {
        let path = request.path.split(separator: "?", maxSplits: 1).first.map(String.init) ?? request.path
        guard path.hasPrefix(prefix) else { return .response(.error(404, "Not found.")) }
        let id = String(path.dropFirst(prefix.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !id.isEmpty, !id.contains("/"),
              id.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }) else {
            return .response(.error(404, "Not found."))
        }
        guard request.method == "POST" else { return .response(.error(405, "Use POST.")) }
        let text = String(decoding: request.body, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty { return .workflow(id: id, payload: "{}") }
        guard let data = text.data(using: .utf8),
              (try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])) != nil else {
            return .response(.error(400, "The body must be JSON."))
        }
        return .workflow(id: id, payload: text)
    }
}

/// The persistent webhook listener on 127.0.0.1:4317 (PRD 7.7). It only ever binds the loopback
/// address and accepts local connections. `handler` starts the workflow and answers the request.
public final class WebhookServer: @unchecked Sendable {
    public static let host = "127.0.0.1"
    public static let defaultPort: UInt16 = 4317
    public static let maxBody = 1_048_576

    public typealias Handler = @Sendable (_ workflowId: String, _ payload: String) async -> WebhookHTTPResponse

    public enum State: Sendable, Equatable {
        case stopped, starting, ready(port: UInt16), failed(String)
        /// Another app already listens on the port (Settings › General › Webhooks can move it).
        case addressInUse(port: UInt16)
    }

    public let port: UInt16
    private let handler: Handler
    private let lock = NSLock()
    private var listener: NWListener?
    private var _state: State = .stopped
    private let queue = DispatchQueue(label: "crewbase.webhooks")
    private let onState: @Sendable (State) -> Void

    public init(port: UInt16 = WebhookServer.defaultPort, onState: @escaping @Sendable (State) -> Void = { _ in },
                handler: @escaping Handler) {
        self.port = port
        self.handler = handler
        self.onState = onState
    }

    public var state: State { lock.withLock { _state } }

    public static func url(workflowId: String, port: UInt16 = defaultPort) -> String {
        "http://\(host):\(port)\(WebhookRoute.prefix)\(workflowId)"
    }

    private func set(_ state: State) {
        lock.withLock { _state = state }
        onState(state)
    }

    public func start() {
        guard lock.withLock({ listener == nil }) else { return }
        guard let nwPort = NWEndpoint.Port(rawValue: port) else {
            set(.failed("Invalid port \(port)."))
            return
        }
        do {
            let parameters = NWParameters.tcp
            // Bind the loopback address only; never 0.0.0.0.
            parameters.requiredLocalEndpoint = NWEndpoint.hostPort(host: NWEndpoint.Host(Self.host), port: nwPort)
            parameters.acceptLocalOnly = true
            parameters.allowLocalEndpointReuse = true
            let listener = try NWListener(using: parameters)
            lock.withLock { self.listener = listener }
            set(.starting)
            listener.newConnectionHandler = { [weak self] connection in self?.handle(connection) }
            listener.stateUpdateHandler = { [weak self] state in
                guard let self else { return }
                switch state {
                case .ready: self.set(.ready(port: self.port))
                case .failed(let error), .waiting(let error):
                    // A taken port shows up as `.waiting` (or `.failed`) with EADDRINUSE; stop rather
                    // than wait for the other app to let go.
                    if case .posix(let code) = error, code == .EADDRINUSE {
                        self.set(.addressInUse(port: self.port))
                    } else {
                        self.set(.failed(error.localizedDescription))
                    }
                    listener.cancel()
                    self.lock.withLock { if self.listener === listener { self.listener = nil } }
                case .cancelled:
                    self.lock.withLock { if self.listener === listener { self.listener = nil } }
                default: break
                }
            }
            listener.start(queue: queue)
        } catch {
            set(.failed(error.localizedDescription))
        }
    }

    public func stop() {
        let current = lock.withLock { () -> NWListener? in
            let l = listener
            listener = nil
            return l
        }
        current?.cancel()
        set(.stopped)
    }

    private func handle(_ connection: NWConnection) {
        // Belt and braces: drop anything that isn't from this Mac.
        if case let .hostPort(host, _) = connection.endpoint {
            let text = "\(host)"
            if !(text == "127.0.0.1" || text == "::1" || text.hasPrefix("127.") || text == "localhost") {
                connection.cancel()
                return
            }
        }
        connection.start(queue: queue)
        receive(connection, buffer: Data(), continued: false)
    }

    private func receive(_ connection: NWConnection, buffer: Data, continued: Bool) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, complete, error in
            guard let self else { return }
            var buffer = buffer
            if let data { buffer.append(data) }
            switch WebhookHTTPRequest.parse(buffer) {
            case .incomplete:
                if complete || error != nil {
                    self.respond(connection, .error(400, "Incomplete request."))
                    return
                }
                // curl sends `Expect: 100-continue` before larger bodies.
                var sent = continued
                if !sent, let end = buffer.range(of: Data("\r\n\r\n".utf8)),
                   String(decoding: buffer[..<end.lowerBound], as: UTF8.self).lowercased().contains("expect: 100-continue") {
                    connection.send(content: Data("HTTP/1.1 100 Continue\r\n\r\n".utf8), completion: .idempotent)
                    sent = true
                }
                self.receive(connection, buffer: buffer, continued: sent)
            case .invalid:
                self.respond(connection, .error(400, "Malformed request."))
            case .tooLarge:
                self.respond(connection, .error(413, "The body is larger than 1 MB."))
            case .request(let request):
                switch WebhookRoute.route(request) {
                case .response(let response):
                    self.respond(connection, response)
                case let .workflow(id, payload):
                    let handler = self.handler
                    Task {
                        let response = await handler(id, payload)
                        self.respond(connection, response)
                    }
                }
            }
        }
    }

    private func respond(_ connection: NWConnection, _ response: WebhookHTTPResponse) {
        connection.send(content: response.serialized(), completion: .contentProcessed { _ in connection.cancel() })
    }
}
