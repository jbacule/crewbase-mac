import Foundation

/// GitHub REST v3 with a personal access token (port of reference/web/server/apps.js).
public struct GitHubClient: Sendable {
    public static let defaultBase = "https://api.github.com"
    let http: HTTPClient

    public init(token: String, baseURL: String? = nil, transport: any HTTPTransport = URLSessionTransport()) {
        http = HTTPClient(app: "GitHub", base: BaseURL.resolve(baseURL, default: Self.defaultBase),
                          headers: ["Authorization": "Bearer \(token)", "Accept": "application/vnd.github+json",
                                    "X-GitHub-Api-Version": "2022-11-28", "User-Agent": "crewbase-mac"],
                          transport: transport)
    }

    public init(credentials: AppCredentials, transport: any HTTPTransport = URLSessionTransport()) {
        self.init(token: credentials["token"] ?? "", baseURL: credentials["baseURL"], transport: transport)
    }

    /// `GET /user` → the login, shown as the connection's account.
    public func verify() async throws -> String {
        let me = try await http.object("GET", "/user")
        guard let login = me.str("login") else { throw AppError.message("GitHub didn't return a user for this token.") }
        return login
    }

    public func listRepos(limit: Int = 30) async throws -> String {
        let repos = try await http.array("GET", "/user/repos", query: [("sort", "updated"), ("per_page", String(min(max(limit, 1), 100)))])
        let lines = repos.map { repo -> String in
            let name = repo.str("full_name") ?? "?"
            let flag = repo.bool("private") ? " (private)" : ""
            let description = repo.str("description") ?? ""
            return "\(name)\(flag)" + (description.isEmpty ? "" : " — \(description)")
        }
        return lines.isEmpty ? "No repositories." : lines.joined(separator: "\n")
    }

    /// Issues and pull requests; `type` is `all`, `issue` or `pr`.
    public func listIssues(repo: String, state: String = "open", type: String = "all") async throws -> String {
        let path = try Self.repoPath(repo)
        let state = ["open", "closed", "all"].contains(state) ? state : "open"
        let items = try await http.array("GET", "\(path)/issues", query: [("state", state), ("per_page", "50")])
        let lines = items.filter { item in
            let isPR = item["pull_request"] != nil
            switch type {
            case "pr", "prs", "pull_request": return isPR
            case "issue", "issues": return !isPR
            default: return true
            }
        }.map { item -> String in
            let kind = item["pull_request"] != nil ? "PR" : "issue"
            let user = item.dict("user")?.str("login") ?? "?"
            return "#\(item.str("number") ?? "?") [\(kind)] \(item.str("title") ?? "") (by \(user)) \(item.str("html_url") ?? "")"
        }
        return lines.isEmpty ? "None." : lines.joined(separator: "\n")
    }

    public func createIssue(repo: String, title: String, body: String) async throws -> String {
        let path = try Self.repoPath(repo)
        let issue = try await http.object("POST", "\(path)/issues", json: ["title": title, "body": body])
        return "Created #\(issue.str("number") ?? "?"): \(issue.str("html_url") ?? "")"
    }

    public func comment(repo: String, number: String, body: String) async throws -> String {
        let path = try Self.repoPath(repo)
        guard let n = Int(number.trimmingCharacters(in: CharacterSet(charactersIn: "# "))), n > 0 else {
            throw AppError.message("The issue or pull request number must be a number.")
        }
        let comment = try await http.object("POST", "\(path)/issues/\(n)/comments", json: ["body": body])
        return "Commented: \(comment.str("html_url") ?? "")"
    }

    /// `owner/name` → `/repos/owner/name`; anything else is refused so input can't reach other paths.
    static func repoPath(_ repo: String) throws -> String {
        let parts = repo.trimmingCharacters(in: .whitespaces).split(separator: "/", omittingEmptySubsequences: false)
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_."))
        guard parts.count == 2, parts.allSatisfy({ part in
            !part.isEmpty && part != "." && part != ".." && part.unicodeScalars.allSatisfy { $0.isASCII && allowed.contains($0) }
        }) else {
            throw AppError.message("Give the repository as owner/name, e.g. octocat/hello-world.")
        }
        return "/repos/\(parts[0])/\(parts[1])"
    }
}
