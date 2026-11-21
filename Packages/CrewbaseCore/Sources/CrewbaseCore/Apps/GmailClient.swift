import Foundation

/// Gmail API with a stored refresh token. Searches, reads and saves drafts; it never sends.
///
/// The tool server opens app credentials read-only. A refreshed access token goes to the narrow
/// `GmailTokenCache` (when given), so the next run reuses it until it expires.
public actor GmailClient {
    public static let defaultBase = "https://gmail.googleapis.com"
    private var credentials: AppCredentials
    private let transport: any HTTPTransport
    private let base: URL
    private let tokenURL: String
    private let now: @Sendable () -> Int64
    private let tokenCache: (any GmailTokenCache)?
    private let cacheScope: String

    public init(credentials: AppCredentials, transport: any HTTPTransport = URLSessionTransport(),
                tokenCache: (any GmailTokenCache)? = nil, cacheScope: String = GmailTokenScope.key(spaceId: nil),
                now: @escaping @Sendable () -> Int64 = nowMillis) {
        self.credentials = credentials
        self.tokenCache = tokenCache
        self.cacheScope = cacheScope
        self.transport = transport
        base = BaseURL.resolve(credentials["baseURL"], default: Self.defaultBase)
        tokenURL = credentials["tokenURL"].flatMap { URL(string: $0) }.map { BaseURL.isLoopback($0) ? $0.absoluteString : GmailOAuth.tokenURL }
            ?? GmailOAuth.tokenURL
        self.now = now
    }

    /// The current access token, refreshed when it expires within a minute.
    func accessToken() async throws -> String {
        if let token = credentials["accessToken"], let expires = Int64(credentials["expiresAt"] ?? ""), expires > now() + 60_000 {
            return token
        }
        if let cached = tokenCache?.token(for: cacheScope), cached.expiresAt > now() + 60_000 {
            credentials["accessToken"] = cached.accessToken
            credentials["expiresAt"] = String(cached.expiresAt)
            return cached.accessToken
        }
        guard let refresh = credentials["refreshToken"], let id = credentials["clientId"], let secret = credentials["clientSecret"] else {
            throw AppError.message("Gmail is not connected. Connect it in Marketplace › Apps.")
        }
        let (data, response) = try await transport.send(GmailOAuth.refreshRequest(refreshToken: refresh, clientId: id,
                                                                                  clientSecret: secret, tokenURL: tokenURL))
        let token = try GmailOAuth.parseToken(data, status: response.statusCode)
        let expiresAt = now() + Int64(token.expiresIn) * 1000
        credentials["accessToken"] = token.accessToken
        credentials["expiresAt"] = String(expiresAt)
        tokenCache?.save(GmailCachedToken(accessToken: token.accessToken, expiresAt: expiresAt), for: cacheScope)
        return token.accessToken
    }

    private func client() async throws -> HTTPClient {
        HTTPClient(app: "Gmail", base: base, headers: ["Authorization": "Bearer \(try await accessToken())"], transport: transport)
    }

    public func search(query: String, limit: Int = 10) async throws -> String {
        let http = try await client()
        let list = try await http.object("GET", "/gmail/v1/users/me/messages",
                                         query: [("q", query), ("maxResults", String(min(max(limit, 1), 25)))])
        var lines: [String] = []
        for message in list.list("messages") {
            guard let id = message.str("id"), Self.isMessageId(id) else { continue }
            let msg = try await http.object("GET", "/gmail/v1/users/me/messages/\(id)",
                                            query: [("format", "metadata"), ("metadataHeaders", "From"),
                                                    ("metadataHeaders", "Subject"), ("metadataHeaders", "Date")])
            let headers = Self.headers(msg)
            lines.append("\(id) | \(headers["date"] ?? "") | \(headers["from"] ?? "") | \(headers["subject"] ?? "") | \(msg.str("snippet") ?? "")")
        }
        return lines.isEmpty ? "No messages." : lines.joined(separator: "\n")
    }

    public func read(id: String) async throws -> String {
        guard Self.isMessageId(id) else { throw AppError.message("Use a message id from gmail_search.") }
        let msg = try await client().object("GET", "/gmail/v1/users/me/messages/\(id)", query: [("format", "full")])
        let headers = Self.headers(msg)
        let body = Self.bodyText(msg.dict("payload"))
        return """
        From: \(headers["from"] ?? "")
        To: \(headers["to"] ?? "")
        Date: \(headers["date"] ?? "")
        Subject: \(headers["subject"] ?? "")

        \(body.clipped(20_000))
        """
    }

    public func createDraft(to: String, subject: String, body: String) async throws -> String {
        let raw = Self.rawMessage(to: to, subject: subject, body: body)
        let r = try await client().object("POST", "/gmail/v1/users/me/drafts", json: ["message": ["raw": raw]])
        return "Draft saved (id \(r.str("id") ?? "?")). It was not sent; open Gmail to review and send it."
    }

    // MARK: Helpers

    static func isMessageId(_ id: String) -> Bool {
        !id.isEmpty && id.count < 64 && id.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) }
    }

    /// Lowercased header name → value.
    static func headers(_ message: [String: Any]) -> [String: String] {
        var out: [String: String] = [:]
        for header in message.dict("payload")?.list("headers") ?? [] {
            if let name = header.str("name")?.lowercased(), out[name] == nil { out[name] = header.str("value") ?? "" }
        }
        return out
    }

    /// The first text/plain part, else HTML with tags removed.
    static func bodyText(_ part: [String: Any]?) -> String {
        guard let part else { return "" }
        if let plain = firstPart(part, mime: "text/plain") { return plain }
        if let html = firstPart(part, mime: "text/html") {
            return html.replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
                .replacingOccurrences(of: "[ \t]+", with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return decode(part.dict("body")?.str("data")) ?? ""
    }

    private static func firstPart(_ part: [String: Any], mime: String) -> String? {
        if part.str("mimeType") == mime, let text = decode(part.dict("body")?.str("data")) { return text }
        for child in part.list("parts") {
            if let text = firstPart(child, mime: mime) { return text }
        }
        return nil
    }

    static func decode(_ base64url: String?) -> String? {
        guard var text = base64url, !text.isEmpty else { return nil }
        text = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while text.count % 4 != 0 { text += "=" }
        return Data(base64Encoded: text).map { String(decoding: $0, as: UTF8.self) }
    }

    /// An RFC 2822 message, base64url-encoded for `drafts.create`. Header values lose line breaks so
    /// input can't add headers; a non-ASCII subject is RFC 2047 encoded.
    static func rawMessage(to: String, subject: String, body: String) -> String {
        let clean = { (s: String) in s.components(separatedBy: .newlines).joined(separator: " ").trimmingCharacters(in: .whitespaces) }
        let subjectLine = clean(subject)
        let encodedSubject = subjectLine.allSatisfy(\.isASCII)
            ? subjectLine
            : "=?UTF-8?B?\(Data(subjectLine.utf8).base64EncodedString())?="
        let text = "To: \(clean(to))\r\nSubject: \(encodedSubject)\r\nMIME-Version: 1.0\r\n"
            + "Content-Type: text/plain; charset=utf-8\r\nContent-Transfer-Encoding: 8bit\r\n\r\n"
            + body.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\n", with: "\r\n")
        return GmailOAuth.base64URL(Data(text.utf8))
    }
}
