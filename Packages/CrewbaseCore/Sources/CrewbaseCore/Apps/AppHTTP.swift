import Foundation

/// Sends one HTTP request. The app and the tool server use `URLSessionTransport`; tests record
/// requests and answer them with synthetic JSON.
public protocol HTTPTransport: Sendable {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

public struct URLSessionTransport: HTTPTransport {
    public init() {}

    public func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        var request = request
        if request.timeoutInterval > 30 { request.timeoutInterval = 30 }
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw AppError.message("No HTTP response.") }
        return (data, http)
    }
}

public enum AppError: LocalizedError, Sendable, Equatable {
    /// A non-2xx answer: the app's name, the status and the service's own message.
    case http(app: String, status: Int, message: String)
    case message(String)

    public var errorDescription: String? {
        switch self {
        case let .http(app, status, message):
            let detail = message.isEmpty ? "" : ": \(message)"
            switch status {
            case 401: return "\(app) rejected the credentials (401\(detail)). Check the token and try again."
            case 403: return "\(app) refused access (403\(detail)). The token may be missing a permission."
            case 404: return "\(app) couldn't find that (404\(detail))."
            default: return "\(app) answered \(status)\(detail)."
            }
        case .message(let text): return text
        }
    }
}

/// JSON helpers shared by the app clients.
enum JSON {
    static func object(_ data: Data) throws -> [String: Any] {
        guard let value = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw AppError.message("Unexpected response (not a JSON object).")
        }
        return value
    }

    static func array(_ data: Data) throws -> [[String: Any]] {
        guard let value = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            throw AppError.message("Unexpected response (not a JSON list).")
        }
        return value
    }

    static func data(_ object: Any) -> Data {
        (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data()
    }

    /// The service's own error text from a failed response body.
    static func errorMessage(_ data: Data) -> String {
        guard let object = try? JSONSerialization.jsonObject(with: data) else {
            return String(decoding: data.prefix(200), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let dict = object as? [String: Any] {
            if let message = dict["message"] as? String { return message }
            if let error = dict["error"] as? [String: Any], let message = error["message"] as? String { return message }
            if let description = dict["error_description"] as? String { return description }
            if let error = dict["error"] as? String { return error }
            if let messages = dict["errorMessages"] as? [String], !messages.isEmpty { return messages.joined(separator: " ") }
            if let errors = dict["errors"] as? [String: String], !errors.isEmpty {
                return errors.sorted { $0.key < $1.key }.map { "\($0.key): \($0.value)" }.joined(separator: "; ")
            }
        }
        return ""
    }
}

/// Builds requests against one base URL and turns failures into `AppError`.
struct HTTPClient: Sendable {
    let app: String
    let base: URL
    let headers: [String: String]
    let transport: any HTTPTransport

    func request(_ method: String, _ path: String, query: [(String, String)] = [], json: Any? = nil,
                 form: [(String, String)]? = nil) -> URLRequest {
        var components = URLComponents(url: base.appendingPathComponent(path), resolvingAgainstBaseURL: false)
            ?? URLComponents()
        if !query.isEmpty {
            components.percentEncodedQueryItems = query.map {
                URLQueryItem(name: $0.0, value: $0.1.addingPercentEncoding(withAllowedCharacters: .urlQueryValue))
            }
        }
        var request = URLRequest(url: components.url ?? base)
        request.httpMethod = method
        request.timeoutInterval = 30
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        if let json {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = JSON.data(json)
        } else if let form {
            request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            request.httpBody = Data(FormEncoding.encode(form).utf8)
        }
        return request
    }

    /// Sends and returns the body of a 2xx answer.
    func send(_ request: URLRequest) async throws -> Data {
        let (data, response) = try await transport.send(request)
        guard (200..<300).contains(response.statusCode) else {
            throw AppError.http(app: app, status: response.statusCode, message: JSON.errorMessage(data))
        }
        return data
    }

    func object(_ method: String, _ path: String, query: [(String, String)] = [], json: Any? = nil) async throws -> [String: Any] {
        let data = try await send(request(method, path, query: query, json: json))
        return data.isEmpty ? [:] : try JSON.object(data)
    }

    func array(_ method: String, _ path: String, query: [(String, String)] = []) async throws -> [[String: Any]] {
        try JSON.array(try await send(request(method, path, query: query)))
    }
}

enum FormEncoding {
    static func encode(_ pairs: [(String, String)]) -> String {
        pairs.map { "\(escape($0.0))=\(escape($0.1))" }.joined(separator: "&")
    }

    static func escape(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: .urlQueryValue) ?? value
    }
}

extension CharacterSet {
    /// RFC 3986 unreserved characters: everything else in a query value is percent-encoded.
    static let urlQueryValue: CharacterSet = {
        var set = CharacterSet.alphanumerics.intersection(CharacterSet(charactersIn: Unicode.Scalar(0)...Unicode.Scalar(127)))
        set.insert(charactersIn: "-._~")
        return set
    }()
}

/// Base URL overrides are honored only for loopback hosts, so a stub server can stand in for an API
/// in tests and debug runs without ever sending a token to another host.
enum BaseURL {
    static func resolve(_ override: String?, default fallback: String) -> URL {
        if let override, let url = URL(string: override), isLoopback(url) { return url }
        return URL(string: fallback) ?? URL(fileURLWithPath: "/")
    }

    static func isLoopback(_ url: URL) -> Bool {
        guard let host = url.host?.lowercased() else { return false }
        return ["127.0.0.1", "localhost", "::1", "[::1]"].contains(host)
    }
}

/// Small value readers for untyped JSON.
extension Dictionary where Key == String, Value == Any {
    func str(_ key: String) -> String? {
        if let s = self[key] as? String { return s }
        if let n = self[key] as? NSNumber { return n.stringValue }
        return nil
    }

    func dict(_ key: String) -> [String: Any]? { self[key] as? [String: Any] }
    func list(_ key: String) -> [[String: Any]] { self[key] as? [[String: Any]] ?? [] }
    func bool(_ key: String) -> Bool { (self[key] as? Bool) ?? false }
}

/// Tool arguments arrive as strings; these read them with defaults and bounds.
struct ToolArguments: Sendable {
    let values: [String: String]

    init(_ values: [String: String]) {
        self.values = values
    }

    func string(_ key: String) -> String? {
        values[key].map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap { $0.isEmpty ? nil : $0 }
    }

    func required(_ key: String) throws -> String {
        guard let value = string(key) else { throw AppError.message("Missing \(key).") }
        return value
    }

    /// The raw text (kept as typed, for bodies and messages).
    func text(_ key: String) -> String { values[key] ?? "" }

    func int(_ key: String, default value: Int, range: ClosedRange<Int>) -> Int {
        guard let raw = string(key), let parsed = Int(raw) ?? Double(raw).map({ Int($0) }) else { return value }
        return Swift.min(Swift.max(parsed, range.lowerBound), range.upperBound)
    }
}

extension String {
    /// Caps a tool reply so one call can't flood the agent's context.
    func clipped(_ limit: Int = 20_000) -> String {
        count > limit ? String(prefix(limit)) + "\n… (truncated)" : self
    }
}
