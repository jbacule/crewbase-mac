import Foundation

/// Slack Web API with a bot token. Slack answers 200 with `ok: false` on errors.
public struct SlackClient: Sendable {
    public static let defaultBase = "https://slack.com/api"
    let http: HTTPClient

    public init(token: String, baseURL: String? = nil, transport: any HTTPTransport = URLSessionTransport()) {
        http = HTTPClient(app: "Slack", base: BaseURL.resolve(baseURL, default: Self.defaultBase),
                          headers: ["Authorization": "Bearer \(token)"], transport: transport)
    }

    public init(credentials: AppCredentials, transport: any HTTPTransport = URLSessionTransport()) {
        self.init(token: credentials["token"] ?? "", baseURL: credentials["baseURL"], transport: transport)
    }

    private func call(_ method: String, _ path: String, query: [(String, String)] = [], json: Any? = nil) async throws -> [String: Any] {
        let body = try await http.object(method, path, query: query, json: json)
        guard body.bool("ok") else {
            let error = body.str("error") ?? "unknown_error"
            let hint = error == "invalid_auth" || error == "not_authed"
                ? " Check the bot token (it starts with xoxb-)."
                : (error == "not_in_channel" ? " Invite the bot to the channel first." : "")
            throw AppError.message("Slack said \(error).\(hint)")
        }
        return body
    }

    /// `auth.test` → "Team (bot user)".
    public func verify() async throws -> String {
        let r = try await call("GET", "auth.test")
        let team = r.str("team") ?? "Slack"
        if let user = r.str("user") { return "\(team) (\(user))" }
        return team
    }

    public func listChannels() async throws -> String {
        let r = try await call("GET", "conversations.list", query: [("limit", "200"), ("exclude_archived", "true")])
        let lines = r.list("channels").map { c in
            "#\(c.str("name") ?? "?") (\(c.str("id") ?? "?"))" + (c.bool("is_member") ? "" : " — bot not a member")
        }
        return lines.isEmpty ? "No channels the bot can see." : lines.joined(separator: "\n")
    }

    public func readChannel(_ channel: String, limit: Int = 20) async throws -> String {
        let r = try await call("GET", "conversations.history",
                               query: [("channel", Self.channelId(channel)), ("limit", String(min(max(limit, 1), 200)))])
        let formatter = ISO8601DateFormatter()
        let lines = r.list("messages").reversed().map { m -> String in
            let ts = Double(m.str("ts") ?? "") ?? 0
            let who = m.str("user") ?? m.str("bot_id") ?? "?"
            return "[\(formatter.string(from: Date(timeIntervalSince1970: ts)))] \(who): \(m.str("text") ?? "")"
        }
        return lines.isEmpty ? "No messages." : lines.joined(separator: "\n")
    }

    public func postMessage(channel: String, text: String) async throws -> String {
        let r = try await call("POST", "chat.postMessage", json: ["channel": Self.channelId(channel), "text": text])
        return "Posted to \(channel) (ts \(r.str("ts") ?? "?"))"
    }

    /// Accepts "#general" or an id; Slack wants the id or the bare name.
    static func channelId(_ channel: String) -> String {
        let trimmed = channel.trimmingCharacters(in: .whitespaces)
        return trimmed.hasPrefix("#") ? String(trimmed.dropFirst()) : trimmed
    }
}
