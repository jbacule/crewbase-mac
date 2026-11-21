import Foundation

/// Atlassian Document Format: Jira Cloud's REST v3 rich text. Agents write and read plain text.
public enum ADF {
    /// Plain text → an ADF document: blank lines split paragraphs, single newlines become hard breaks.
    public static func document(fromPlainText text: String) -> [String: Any] {
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n")
        var paragraphs: [[String: Any]] = []
        var current: [String] = []
        func flush() {
            guard !current.isEmpty else { return }
            var content: [[String: Any]] = []
            for (index, line) in current.enumerated() {
                if index > 0 { content.append(["type": "hardBreak"]) }
                if !line.isEmpty { content.append(["type": "text", "text": line]) }
            }
            paragraphs.append(["type": "paragraph", "content": content])
            current = []
        }
        for line in normalized.components(separatedBy: "\n") {
            if line.trimmingCharacters(in: .whitespaces).isEmpty { flush() } else { current.append(line) }
        }
        flush()
        return ["type": "doc", "version": 1, "content": paragraphs]
    }

    /// An ADF node (or document) → plain text. Unknown nodes contribute their children's text.
    public static func plainText(_ node: Any?) -> String {
        var out = ""
        render(node, into: &out, listPrefix: nil)
        return out.replacingOccurrences(of: "\n\n\n+", with: "\n\n", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func render(_ node: Any?, into out: inout String, listPrefix: String?) {
        if let text = node as? String {
            out += text
            return
        }
        guard let node = node as? [String: Any] else { return }
        let type = node.str("type") ?? ""
        let children = node.list("content")
        let attrs = node.dict("attrs") ?? [:]
        func renderChildren(prefix: String? = nil) {
            for child in children { render(child, into: &out, listPrefix: prefix) }
        }
        switch type {
        case "text": out += node.str("text") ?? ""
        case "hardBreak": out += "\n"
        case "mention": out += attrs.str("text") ?? "@someone"
        case "emoji": out += attrs.str("text") ?? attrs.str("shortName") ?? ""
        case "inlineCard", "blockCard", "embedCard": out += attrs.str("url") ?? ""
        case "status", "date": out += attrs.str("text") ?? attrs.str("timestamp") ?? ""
        case "paragraph", "heading":
            if type == "heading" { out += String(repeating: "#", count: Int(attrs.str("level") ?? "1") ?? 1) + " " }
            renderChildren()
            out += "\n\n"
        case "bulletList": renderChildren(prefix: "- ")
        case "orderedList": renderChildren(prefix: "1. ")
        case "listItem":
            out += listPrefix ?? "- "
            var item = ""
            for child in children { render(child, into: &item, listPrefix: nil) }
            out += item.trimmingCharacters(in: .whitespacesAndNewlines) + "\n"
        case "codeBlock":
            out += "```\n"
            renderChildren()
            out += "\n```\n\n"
        case "blockquote":
            var quote = ""
            for child in children { render(child, into: &quote, listPrefix: nil) }
            out += quote.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: "\n")
                .map { "> \($0)" }.joined(separator: "\n") + "\n\n"
        case "rule": out += "---\n\n"
        case "tableRow":
            var cells: [String] = []
            for child in children {
                var cell = ""
                render(child, into: &cell, listPrefix: nil)
                cells.append(cell.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "\n", with: " "))
            }
            out += "| " + cells.joined(separator: " | ") + " |\n"
        default: renderChildren(prefix: listPrefix)
        }
    }
}

/// Jira Cloud REST v3 with basic auth (account email + API token).
public struct JiraClient: Sendable {
    let http: HTTPClient
    public let site: URL

    public init(site: String, email: String, token: String, transport: any HTTPTransport = URLSessionTransport()) throws {
        let siteURL = try Self.normalizeSite(site)
        self.site = siteURL
        let basic = Data("\(email):\(token)".utf8).base64EncodedString()
        http = HTTPClient(app: "Jira", base: siteURL,
                          headers: ["Authorization": "Basic \(basic)", "Accept": "application/json"], transport: transport)
    }

    public init(credentials: AppCredentials, transport: any HTTPTransport = URLSessionTransport()) throws {
        try self.init(site: credentials["site"] ?? "", email: credentials["email"] ?? "", token: credentials["token"] ?? "",
                      transport: transport)
    }

    /// `https://acme.atlassian.net` (https only; http only for a loopback stub).
    public static func normalizeSite(_ raw: String) throws -> URL {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.contains("://") { text = "https://" + text }
        guard let parsed = URL(string: text), let host = parsed.host, !host.isEmpty, let scheme = parsed.scheme?.lowercased(),
              scheme == "https" || (scheme == "http" && BaseURL.isLoopback(parsed)) else {
            throw AppError.message("Enter your Jira Cloud site, e.g. https://your-team.atlassian.net.")
        }
        var components = URLComponents()
        components.scheme = scheme
        components.host = host
        components.port = parsed.port
        guard let url = components.url else { throw AppError.message("That site URL isn't valid.") }
        return url
    }

    public var host: String { site.host ?? site.absoluteString }

    /// `GET /rest/api/3/myself` → "acme.atlassian.net (Dana)".
    public func verify() async throws -> String {
        let me = try await http.object("GET", "/rest/api/3/myself")
        let name = me.str("displayName") ?? me.str("emailAddress")
        return name.map { "\(host) (\($0))" } ?? host
    }

    public func search(jql: String, limit: Int = 20) async throws -> String {
        let body: [String: Any] = ["jql": jql, "maxResults": min(max(limit, 1), 100),
                                   "fields": ["summary", "status", "assignee", "issuetype", "priority", "updated"]]
        let r = try await http.object("POST", "/rest/api/3/search/jql", json: body)
        let lines = r.list("issues").map { issue -> String in
            let f = issue.dict("fields") ?? [:]
            let status = f.dict("status")?.str("name") ?? "?"
            let type = f.dict("issuetype")?.str("name") ?? ""
            let assignee = f.dict("assignee")?.str("displayName") ?? "Unassigned"
            return "\(issue.str("key") ?? "?") [\(status)] \(f.str("summary") ?? "")" + (type.isEmpty ? "" : " · \(type)")
                + " · \(assignee)"
        }
        return lines.isEmpty ? "No issues match." : lines.joined(separator: "\n")
    }

    public func getIssue(_ key: String) async throws -> String {
        let key = try Self.issueKey(key)
        let issue = try await http.object("GET", "/rest/api/3/issue/\(key)",
                                          query: [("fields", "summary,status,assignee,reporter,issuetype,priority,description,comment,created,updated")])
        return Self.formatIssue(issue, site: site)
    }

    static func formatIssue(_ issue: [String: Any], site: URL) -> String {
        let f = issue.dict("fields") ?? [:]
        let key = issue.str("key") ?? "?"
        var lines = ["\(key): \(f.str("summary") ?? "")",
                     "Status: \(f.dict("status")?.str("name") ?? "?")",
                     "Type: \(f.dict("issuetype")?.str("name") ?? "?")",
                     "Assignee: \(f.dict("assignee")?.str("displayName") ?? "Unassigned")",
                     "Reporter: \(f.dict("reporter")?.str("displayName") ?? "?")",
                     "Link: \(site.absoluteString)/browse/\(key)"]
        if let priority = f.dict("priority")?.str("name") { lines.insert("Priority: \(priority)", at: 3) }
        let description = ADF.plainText(f["description"])
        lines.append("")
        lines.append("Description:")
        lines.append(description.isEmpty ? "(none)" : description)
        let comments = f.dict("comment")?.list("comments") ?? []
        if !comments.isEmpty {
            lines.append("")
            lines.append("Recent comments:")
            for comment in comments.suffix(10) {
                let author = comment.dict("author")?.str("displayName") ?? "?"
                let created = String((comment.str("created") ?? "").prefix(16))
                lines.append("- \(author) (\(created)): \(ADF.plainText(comment["body"]))")
            }
        }
        return lines.joined(separator: "\n")
    }

    public func createIssue(project: String, issueType: String, summary: String, description: String) async throws -> String {
        let body = Self.createIssueBody(project: project, issueType: issueType, summary: summary, description: description)
        let r = try await http.object("POST", "/rest/api/3/issue", json: body)
        let key = r.str("key") ?? "?"
        return "Created \(key): \(site.absoluteString)/browse/\(key)"
    }

    static func createIssueBody(project: String, issueType: String, summary: String, description: String) -> [String: Any] {
        var fields: [String: Any] = ["project": ["key": project.trimmingCharacters(in: .whitespaces).uppercased()],
                                     "issuetype": ["name": issueType.isEmpty ? "Task" : issueType],
                                     "summary": summary]
        if !description.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            fields["description"] = ADF.document(fromPlainText: description)
        }
        return ["fields": fields]
    }

    public func comment(key: String, body: String) async throws -> String {
        let key = try Self.issueKey(key)
        _ = try await http.object("POST", "/rest/api/3/issue/\(key)/comment", json: ["body": ADF.document(fromPlainText: body)])
        return "Commented on \(key): \(site.absoluteString)/browse/\(key)"
    }

    /// Moves an issue to a named status through one of its available transitions.
    public func transition(key: String, status: String) async throws -> String {
        let key = try Self.issueKey(key)
        let r = try await http.object("GET", "/rest/api/3/issue/\(key)/transitions")
        let transitions = r.list("transitions")
        guard let match = Self.matchTransition(transitions, status: status), let id = match.str("id") else {
            let names = transitions.compactMap { $0.dict("to")?.str("name") ?? $0.str("name") }
            throw AppError.message("\(key) can't move to “\(status)” from here. Available: \(names.isEmpty ? "none" : names.joined(separator: ", ")).")
        }
        _ = try await http.object("POST", "/rest/api/3/issue/\(key)/transitions", json: ["transition": ["id": id]])
        return "Moved \(key) to \(match.dict("to")?.str("name") ?? match.str("name") ?? status)."
    }

    /// The transition whose target status (or name) matches, ignoring case and spacing.
    static func matchTransition(_ transitions: [[String: Any]], status: String) -> [String: Any]? {
        let want = status.trimmingCharacters(in: .whitespaces).lowercased()
        return transitions.first { ($0.dict("to")?.str("name") ?? "").lowercased() == want }
            ?? transitions.first { ($0.str("name") ?? "").lowercased() == want }
    }

    /// `ACME-12` only, so a key can't reach other API paths.
    static func issueKey(_ raw: String) throws -> String {
        let key = raw.trimmingCharacters(in: .whitespaces).uppercased()
        guard key.range(of: #"^[A-Z][A-Z0-9_]*-[0-9]+$"#, options: .regularExpression) != nil else {
            throw AppError.message("Give the issue key, e.g. ACME-12.")
        }
        return key
    }
}
