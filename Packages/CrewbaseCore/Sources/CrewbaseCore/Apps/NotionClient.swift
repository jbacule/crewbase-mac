import Foundation

/// Notion API (version 2022-06-28) with an internal integration secret.
public struct NotionClient: Sendable {
    public static let defaultBase = "https://api.notion.com/v1"
    public static let version = "2022-06-28"
    let http: HTTPClient

    public init(token: String, baseURL: String? = nil, transport: any HTTPTransport = URLSessionTransport()) {
        http = HTTPClient(app: "Notion", base: BaseURL.resolve(baseURL, default: Self.defaultBase),
                          headers: ["Authorization": "Bearer \(token)", "Notion-Version": Self.version],
                          transport: transport)
    }

    public init(credentials: AppCredentials, transport: any HTTPTransport = URLSessionTransport()) {
        self.init(token: credentials["token"] ?? "", baseURL: credentials["baseURL"], transport: transport)
    }

    /// `GET /users/me` → the integration's name or workspace.
    public func verify() async throws -> String {
        let me = try await http.object("GET", "/users/me")
        return me.str("name") ?? me.dict("bot")?.str("workspace_name") ?? "Notion integration"
    }

    public func search(_ query: String) async throws -> String {
        let r = try await http.object("POST", "/search", json: ["query": query, "page_size": 20])
        let lines = r.list("results").map { item -> String in
            let object = item.str("object") ?? "page"
            let title: String
            if object == "page" {
                let property = (item.dict("properties") ?? [:]).values.compactMap { $0 as? [String: Any] }
                    .first { $0.str("type") == "title" }
                title = Self.plain(property?["title"])
            } else {
                title = Self.plain(item["title"])
            }
            return "\(object) \(item.str("id") ?? "?") — \(title.isEmpty ? "(untitled)" : title) \(item.str("url") ?? "")"
        }
        return lines.isEmpty ? "No results. Pages must be shared with the integration." : lines.joined(separator: "\n")
    }

    public func readPage(_ pageId: String) async throws -> String {
        let id = try Self.pageId(pageId)
        let r = try await http.object("GET", "/blocks/\(id)/children", query: [("page_size", "100")])
        let text = Self.blocksText(r.list("results"))
        return text.isEmpty ? "The page is empty." : text
    }

    public func createPage(parentPageId: String, title: String, content: String) async throws -> String {
        let parent = try Self.pageId(parentPageId)
        let r = try await http.object("POST", "/pages", json: Self.createPageBody(parent: parent, title: title, content: content))
        return "Created page: \(r.str("url") ?? r.str("id") ?? "")"
    }

    static func createPageBody(parent: String, title: String, content: String) -> [String: Any] {
        let children: [[String: Any]] = content.components(separatedBy: "\n")
            .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.prefix(100).map { line in
                ["object": "block", "type": "paragraph",
                 "paragraph": ["rich_text": [["type": "text", "text": ["content": String(line.prefix(2000))]]]]]
            }
        return ["parent": ["page_id": parent],
                "properties": ["title": ["title": [["text": ["content": title]]]]],
                "children": children]
    }

    static func blocksText(_ blocks: [[String: Any]]) -> String {
        blocks.compactMap { block -> String? in
            guard let type = block.str("type") else { return nil }
            let value = block.dict(type) ?? [:]
            let text = plain(value["rich_text"])
            switch type {
            case "heading_1": return "# \(text)"
            case "heading_2": return "## \(text)"
            case "heading_3": return "### \(text)"
            case "bulleted_list_item", "toggle": return "- \(text)"
            case "numbered_list_item": return "1. \(text)"
            case "to_do": return "[\(value.bool("checked") ? "x" : " ")] \(text)"
            case "quote", "callout": return "> \(text)"
            case "code": return "```\n\(text)\n```"
            case "divider": return "---"
            case "child_page": return "[page] \(value.str("title") ?? "") (\(block.str("id") ?? ""))"
            default: return text.isEmpty ? nil : text
            }
        }.joined(separator: "\n")
    }

    /// Joins `plain_text` of a rich text array.
    static func plain(_ value: Any?) -> String {
        ((value as? [[String: Any]]) ?? []).compactMap { $0.str("plain_text") ?? $0.dict("text")?.str("content") }.joined()
    }

    /// Accepts a bare id, a dashed UUID or a notion.so URL ending in the id.
    static func pageId(_ raw: String) throws -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        let tail = trimmed.split(separator: "/").last.map(String.init) ?? trimmed
        let hex = tail.split(separator: "?").first.map(String.init) ?? tail
        let compact = hex.replacingOccurrences(of: "-", with: "")
        let candidate = String(compact.suffix(32))
        guard candidate.count == 32, candidate.allSatisfy(\.isHexDigit) else {
            throw AppError.message("That isn't a Notion page id. Use an id from notion_search.")
        }
        return candidate
    }
}
