import Foundation

/// The app tools behind the MCP server (PRD 7.4). An app's tools are offered only when it resolves for
/// the agent's space (its own connection, else Global unless fallback is off), and every call resolves
/// again, so a disconnect or a move to another space takes effect on the next call.
public struct AppTools: Sendable {
    public let database: AppDatabase
    public let secrets: any SecretStore
    public let agentId: String
    public let transport: any HTTPTransport
    /// Where refreshed Gmail access tokens go (the only thing the tool server writes to the Keychain).
    public let gmailTokens: (any GmailTokenCache)?

    public init(database: AppDatabase, secrets: any SecretStore, agentId: String,
                transport: any HTTPTransport = URLSessionTransport(), gmailTokens: (any GmailTokenCache)? = nil) {
        self.database = database
        self.secrets = secrets
        self.agentId = agentId
        self.transport = transport
        self.gmailTokens = gmailTokens
    }

    public static func handles(_ name: String) -> Bool { AppCatalog.app(forTool: name) != nil }

    // MARK: Specs

    public static func specs(for app: AppID) -> [ToolSpec] {
        switch app {
        case .github:
            [ToolSpec(name: "github_list_repos", description: "List the GitHub repositories the connected account can see, most recently updated first.",
                      optional: [("limit", "How many to list (1–100, default 30).")], integers: ["limit"]),
             ToolSpec(name: "github_list_issues", description: "List issues and pull requests in a GitHub repository.",
                      parameters: [("repo", "The repository as owner/name.")],
                      optional: [("state", "open (default), closed or all."), ("type", "all (default), issue or pr.")]),
             ToolSpec(name: "github_create_issue", description: "Create a GitHub issue. Only when the user asked for it.",
                      parameters: [("repo", "The repository as owner/name."), ("title", "The issue title.")],
                      optional: [("body", "The issue body in Markdown.")]),
             ToolSpec(name: "github_comment", description: "Comment on a GitHub issue or pull request. Only when the user asked for it.",
                      parameters: [("repo", "The repository as owner/name."), ("number", "The issue or pull request number."),
                                   ("body", "The comment in Markdown.")], integers: ["number"])]
        case .slack:
            [ToolSpec(name: "slack_list_channels", description: "List the Slack channels the bot can see, with their ids."),
             ToolSpec(name: "slack_read_channel", description: "Read recent messages from a Slack channel (oldest first).",
                      parameters: [("channel", "The channel id from slack_list_channels.")],
                      optional: [("limit", "How many messages (1–200, default 20).")], integers: ["limit"]),
             ToolSpec(name: "slack_post_message", description: "Post a message to a Slack channel. Only when the user asked for it.",
                      parameters: [("channel", "The channel id from slack_list_channels."), ("text", "The message text.")])]
        case .notion:
            [ToolSpec(name: "notion_search", description: "Search Notion pages and databases shared with the integration.",
                      parameters: [("query", "Words to search for.")]),
             ToolSpec(name: "notion_read_page", description: "Read a Notion page's content as text.",
                      parameters: [("page_id", "The page id from notion_search.")]),
             ToolSpec(name: "notion_create_page", description: "Create a Notion page under a parent page. Only when the user asked for it.",
                      parameters: [("parent_page_id", "The parent page id."), ("title", "The new page's title.")],
                      optional: [("content", "Plain text; each line becomes a paragraph.")])]
        case .jira:
            [ToolSpec(name: "jira_search", description: "Search Jira issues with JQL, e.g. project = ACME AND status != Done ORDER BY updated DESC.",
                      parameters: [("jql", "The JQL query.")],
                      optional: [("limit", "How many issues (1–100, default 20).")], integers: ["limit"]),
             ToolSpec(name: "jira_get_issue", description: "Get one Jira issue: summary, status, assignee, description and recent comments as text.",
                      parameters: [("key", "The issue key, e.g. ACME-12.")]),
             ToolSpec(name: "jira_create_issue", description: "Create a Jira issue. Only when the user asked for it.",
                      parameters: [("project", "The project key, e.g. ACME."), ("summary", "The issue summary.")],
                      optional: [("issue_type", "Task (default), Bug, Story…"), ("description", "Plain text description.")]),
             ToolSpec(name: "jira_comment", description: "Add a comment to a Jira issue. Only when the user asked for it.",
                      parameters: [("key", "The issue key, e.g. ACME-12."), ("body", "The comment as plain text.")]),
             ToolSpec(name: "jira_transition", description: "Move a Jira issue to a status by name (e.g. In Progress, Done) through its available transitions. Only when the user asked for it.",
                      parameters: [("key", "The issue key, e.g. ACME-12."), ("status", "The target status name.")])]
        case .gmail:
            [ToolSpec(name: "gmail_search", description: "Search Gmail with Gmail search syntax (e.g. is:unread newer_than:2d). Returns id, date, sender, subject and snippet.",
                      parameters: [("query", "The Gmail search query.")],
                      optional: [("limit", "How many messages (1–25, default 10).")], integers: ["limit"]),
             ToolSpec(name: "gmail_read", description: "Read one email by id.", parameters: [("id", "The message id from gmail_search.")]),
             ToolSpec(name: "gmail_create_draft", description: "Save an email as a Gmail draft for the user to review. It is never sent.",
                      parameters: [("to", "Recipient email address."), ("subject", "Subject line."), ("body", "Plain text body.")])]
        }
    }

    /// The app tools this agent gets right now.
    public func tools() -> [ToolSpec] {
        guard let agent = try? database.agent(id: agentId), let resolved = try? database.resolvedApps(for: agent) else { return [] }
        return AppID.allCases.filter { resolved[$0] != nil && AppCredentials.load(secrets, app: $0, spaceId: resolved[$0]?.spaceId) != nil }
            .flatMap(Self.specs)
    }

    // MARK: Calls

    public func call(_ name: String, arguments raw: [String: String]) async -> ToolReply {
        guard let app = AppCatalog.app(forTool: name) else { return ToolReply("Unknown tool: \(name)", isError: true) }
        do {
            guard let agent = try database.agent(id: agentId) else { throw RunQueueError.agentNotFound }
            guard let connection = try database.resolvedApps(for: agent)[app],
                  let credentials = AppCredentials.load(secrets, app: app, spaceId: connection.spaceId) else {
                return ToolReply("\(app.info.name) is not connected for you. Ask the user to connect it in Marketplace › Apps.", isError: true)
            }
            let text = try await Self.run(name, ToolArguments(raw), credentials: credentials, transport: transport,
                                          gmail: (gmailTokens, GmailTokenScope.key(spaceId: connection.spaceId)))
            return ToolReply(text.clipped())
        } catch {
            return ToolReply("Error: \(error.localizedDescription)", isError: true)
        }
    }

    static func run(_ name: String, _ a: ToolArguments, credentials: AppCredentials, transport: any HTTPTransport,
                    gmail: (cache: (any GmailTokenCache)?, scope: String) = (nil, GmailTokenScope.key(spaceId: nil)))
        async throws -> String {
        let gmailClient = { GmailClient(credentials: credentials, transport: transport, tokenCache: gmail.cache, cacheScope: gmail.scope) }
        switch name {
        case "github_list_repos":
            return try await GitHubClient(credentials: credentials, transport: transport).listRepos(limit: a.int("limit", default: 30, range: 1...100))
        case "github_list_issues":
            return try await GitHubClient(credentials: credentials, transport: transport)
                .listIssues(repo: a.required("repo"), state: a.string("state") ?? "open", type: a.string("type") ?? "all")
        case "github_create_issue":
            return try await GitHubClient(credentials: credentials, transport: transport)
                .createIssue(repo: a.required("repo"), title: a.required("title"), body: a.text("body"))
        case "github_comment":
            return try await GitHubClient(credentials: credentials, transport: transport)
                .comment(repo: a.required("repo"), number: a.required("number"), body: a.required("body"))
        case "slack_list_channels":
            return try await SlackClient(credentials: credentials, transport: transport).listChannels()
        case "slack_read_channel":
            return try await SlackClient(credentials: credentials, transport: transport)
                .readChannel(a.required("channel"), limit: a.int("limit", default: 20, range: 1...200))
        case "slack_post_message":
            return try await SlackClient(credentials: credentials, transport: transport)
                .postMessage(channel: a.required("channel"), text: a.required("text"))
        case "notion_search":
            return try await NotionClient(credentials: credentials, transport: transport).search(a.text("query"))
        case "notion_read_page":
            return try await NotionClient(credentials: credentials, transport: transport).readPage(a.required("page_id"))
        case "notion_create_page":
            return try await NotionClient(credentials: credentials, transport: transport)
                .createPage(parentPageId: a.required("parent_page_id"), title: a.required("title"), content: a.text("content"))
        case "jira_search":
            return try await JiraClient(credentials: credentials, transport: transport)
                .search(jql: a.required("jql"), limit: a.int("limit", default: 20, range: 1...100))
        case "jira_get_issue":
            return try await JiraClient(credentials: credentials, transport: transport).getIssue(a.required("key"))
        case "jira_create_issue":
            return try await JiraClient(credentials: credentials, transport: transport)
                .createIssue(project: a.required("project"), issueType: a.string("issue_type") ?? "Task",
                             summary: a.required("summary"), description: a.text("description"))
        case "jira_comment":
            return try await JiraClient(credentials: credentials, transport: transport).comment(key: a.required("key"), body: a.required("body"))
        case "jira_transition":
            return try await JiraClient(credentials: credentials, transport: transport)
                .transition(key: a.required("key"), status: a.required("status"))
        case "gmail_search":
            return try await gmailClient()
                .search(query: a.text("query"), limit: a.int("limit", default: 10, range: 1...25))
        case "gmail_read":
            return try await gmailClient().read(id: a.required("id"))
        case "gmail_create_draft":
            return try await gmailClient()
                .createDraft(to: a.required("to"), subject: a.text("subject"), body: a.text("body"))
        default:
            throw AppError.message("Unknown tool: \(name)")
        }
    }
}

// MARK: - Connecting (verification)

public enum AppConnector {
    /// Checks pasted credentials with one read-only call and returns the account to display.
    /// Gmail is verified by its sign-in instead (`GmailOAuth.signIn`).
    public static func verify(_ app: AppID, credentials: AppCredentials,
                              transport: any HTTPTransport = URLSessionTransport()) async throws -> String {
        for field in app.info.fields where credentials[field.key] == nil {
            throw AppError.message("Fill in \(field.label).")
        }
        switch app {
        case .github: return try await GitHubClient(credentials: credentials, transport: transport).verify()
        case .slack: return try await SlackClient(credentials: credentials, transport: transport).verify()
        case .notion: return try await NotionClient(credentials: credentials, transport: transport).verify()
        case .jira: return try await JiraClient(credentials: credentials, transport: transport).verify()
        case .gmail:
            guard let email = credentials["email"], credentials["refreshToken"] != nil else {
                throw AppError.message("Sign in with Google to connect Gmail.")
            }
            return email
        }
    }

    /// Trims pasted values and normalizes the Jira site.
    public static func clean(_ app: AppID, _ values: [String: String]) throws -> AppCredentials {
        var out = AppCredentials()
        for (key, value) in values { out[key] = value.trimmingCharacters(in: .whitespacesAndNewlines) }
        if app == .jira, let site = out["site"] { out["site"] = try JiraClient.normalizeSite(site).absoluteString }
        return out
    }
}
