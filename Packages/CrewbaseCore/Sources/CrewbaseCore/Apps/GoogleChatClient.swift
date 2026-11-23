import Foundation

/// Google Chat API with user authentication (a stored refresh token from the same Desktop app OAuth
/// client as Gmail). Read-only: lists the spaces the user is in and reads their recent messages.
/// Works for Google Workspace accounts; the Cloud project needs the Chat API enabled and configured.
public actor GoogleChatClient {
    public static let defaultBase = "https://chat.googleapis.com"
    public static let scopes = ["https://www.googleapis.com/auth/chat.spaces.readonly",
                                "https://www.googleapis.com/auth/chat.messages.readonly",
                                GmailOAuth.emailScope]
    private let transport: any HTTPTransport
    private let base: URL
    private let tokens: GoogleTokenSource

    public init(credentials: AppCredentials, transport: any HTTPTransport = URLSessionTransport(),
                tokenCache: (any GmailTokenCache)? = nil, cacheScope: String = "gchat.global",
                now: @escaping @Sendable () -> Int64 = nowMillis) {
        self.transport = transport
        base = BaseURL.resolve(credentials["baseURL"], default: Self.defaultBase)
        tokens = GoogleTokenSource(credentials: credentials, transport: transport, tokenCache: tokenCache,
                                   cacheScope: cacheScope, appName: "Google Chat", now: now)
    }

    private func client() async throws -> HTTPClient {
        HTTPClient(app: "Google Chat", base: base, headers: ["Authorization": "Bearer \(try await tokens.accessToken())"],
                   transport: transport)
    }

    /// One line per space: `spaces/AAAA | Name | SPACE`. Direct messages have no display name.
    public func listSpaces(limit: Int = 100) async throws -> String {
        let r = try await client().object("GET", "/v1/spaces", query: [("pageSize", String(min(max(limit, 1), 1000)))])
        let lines = r.list("spaces").compactMap { space -> String? in
            guard let name = space.str("name") else { return nil }
            let type = space.str("spaceType") ?? space.str("type") ?? ""
            let title = space.str("displayName") ?? (type == "DIRECT_MESSAGE" ? "Direct message" : "")
            return "\(name) | \(title) | \(type)"
        }
        return lines.isEmpty ? "No spaces." : lines.joined(separator: "\n")
    }

    /// The most recent messages in a space, oldest first: `time | sender | text`.
    public func readSpace(_ space: String, limit: Int = 25) async throws -> String {
        let name = try Self.spaceName(space)
        let r = try await client().object("GET", "/v1/\(name)/messages",
                                          query: [("pageSize", String(min(max(limit, 1), 100))), ("orderBy", "createTime desc")])
        let lines = r.list("messages").reversed().map { message -> String in
            let sender = message.dict("sender")
            let who = sender?.str("displayName") ?? sender?.str("name") ?? "?"
            let text = (message.str("text") ?? message.str("argumentText") ?? "")
                .replacingOccurrences(of: "\n", with: " ")
            let thread = message.dict("thread")?.str("name").map { " [\($0)]" } ?? ""
            return "\(message.str("createTime") ?? "") | \(who)\(thread) | \(text.clipped(2_000))"
        }
        return lines.isEmpty ? "No messages." : lines.joined(separator: "\n")
    }

    /// Accepts `spaces/AAAA` or just `AAAA`; rejects anything that could reach another path.
    static func spaceName(_ raw: String) throws -> String {
        let id = raw.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "spaces/", with: "",
                                                                                       options: .anchored)
        guard !id.isEmpty, id.count < 128, id.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }) else {
            throw AppError.message("Use a space name from gchat_list_spaces, like spaces/AAAA1234.")
        }
        return "spaces/\(id)"
    }
}
