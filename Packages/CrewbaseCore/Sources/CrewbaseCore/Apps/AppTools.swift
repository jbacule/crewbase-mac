import Foundation

/// The app tools behind the MCP server (PRD 7.4). An app's tools are offered only when it resolves for
/// the agent's space (its own connection, else Global unless fallback is off), and every call resolves
/// again, so a disconnect or a move to another space takes effect on the next call.
public struct AppTools: Sendable {
    public let database: AppDatabase
    public let secrets: any SecretStore
    public let agentId: String
    public let transport: any HTTPTransport
    /// Where refreshed Google (Gmail, Google Chat) access tokens go (the only thing the tool server writes to the Keychain).
    public let gmailTokens: (any GmailTokenCache)?

    public init(database: AppDatabase, secrets: any SecretStore, agentId: String,
                transport: any HTTPTransport = URLSessionTransport(), gmailTokens: (any GmailTokenCache)? = nil) {
        self.database = database
        self.secrets = secrets
        self.agentId = agentId
        self.transport = transport
        self.gmailTokens = gmailTokens
    }

    /// "a@x.com, b@y.com" → ["a@x.com", "b@y.com"].
    static func list(_ raw: String) -> [String] {
        raw.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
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
        case .googleCalendar:
            [ToolSpec(name: "gcal_list_calendars", description: "List the Google Calendars the account can see, with their ids and your access role."),
             ToolSpec(name: "gcal_list_events", description: "List Google Calendar events in a time window (default: the next 7 days), recurring events expanded, by start time. Returns id, start – end, title, location and guests.",
                      optional: [("calendar_id", "Calendar id from gcal_list_calendars (default primary)."),
                                 ("time_min", "Start of the window: 2026-11-24, 2026-11-24T09:00 (local time) or RFC 3339."),
                                 ("time_max", "End of the window, same formats."),
                                 ("query", "Free-text search in titles, descriptions, locations and guests."),
                                 ("limit", "How many events (1–250, default 50).")], integers: ["limit"]),
             ToolSpec(name: "gcal_free_busy", description: "Show busy times in one or more Google Calendars between two times.",
                      parameters: [("time_min", "Start: 2026-11-24T09:00 (local time) or RFC 3339."), ("time_max", "End, same formats.")],
                      optional: [("calendar_ids", "Comma-separated calendar ids or emails (default primary).")]),
             ToolSpec(name: "gcal_create_event", description: "Create a Google Calendar event. Only when the user asked for it. Guests are not emailed unless notify is true.",
                      parameters: [("title", "The event title."),
                                   ("start", "2026-11-24T10:00 (local time), RFC 3339, or 2026-11-24 for an all-day event."),
                                   ("end", "Same format as start. For all-day events, the day after the last day.")],
                      optional: [("calendar_id", "Calendar id (default primary)."), ("description", "Plain text description."),
                                 ("location", "Where."), ("attendees", "Comma-separated guest emails."),
                                 ("notify", "true to email the guests an invitation (default false).")]),
             ToolSpec(name: "gcal_update_event", description: "Change a Google Calendar event; only the fields given change. Only when the user asked for it.",
                      parameters: [("event_id", "The event id from gcal_list_events.")],
                      optional: [("calendar_id", "Calendar id (default primary)."), ("title", "New title."), ("start", "New start."),
                                 ("end", "New end."), ("description", "New description."), ("location", "New location."),
                                 ("attendees", "Comma-separated guest emails; replaces the guest list."),
                                 ("notify", "true to email the guests about the change (default false).")]),
             ToolSpec(name: "gcal_delete_event", description: "Delete a Google Calendar event. Only when the user asked for it.",
                      parameters: [("event_id", "The event id from gcal_list_events.")],
                      optional: [("calendar_id", "Calendar id (default primary)."),
                                 ("notify", "true to email the guests a cancellation (default false).")])]
        case .googleChat:
            [ToolSpec(name: "gchat_list_spaces", description: "List the Google Chat spaces, group chats and direct messages the account is in, with their names (spaces/…).",
                      optional: [("limit", "How many to list (1–1000, default 100).")], integers: ["limit"]),
             ToolSpec(name: "gchat_read_space", description: "Read recent messages from a Google Chat space (oldest first).",
                      parameters: [("space", "The space name from gchat_list_spaces, e.g. spaces/AAAA1234.")],
                      optional: [("limit", "How many messages (1–100, default 25).")], integers: ["limit"])]
        }
    }

    /// The specs for an app the agent has several accounts of: an optional `account` parameter and the
    /// accounts in the description. With one account the specs are unchanged.
    public static func specs(for app: AppID, accounts: [String]) -> [ToolSpec] {
        let specs = specs(for: app)
        guard app.allowsSeveralAccounts, accounts.count > 1, let first = accounts.first else { return specs }
        let list = accounts.joined(separator: ", ")
        return specs.map { spec in
            var spec = spec
            spec.description += " Accounts: \(list). Pass account to choose one; default \(first)."
            spec.parameters.append(ToolParameter(name: "account", description: "Which account to use (its email): \(list). Default \(first).",
                                                 required: false, type: "string"))
            return spec
        }
    }

    /// The connections per app this agent can use right now: resolved, and with Keychain credentials.
    func usableConnections() throws -> [AppID: [AppConnection]] {
        guard let agent = try database.agent(id: agentId) else { throw RunQueueError.agentNotFound }
        return try database.resolvedAppConnections(for: agent)
            .mapValues { $0.filter { AppCredentials.load(secrets, connection: $0) != nil } }
            .filter { !$0.value.isEmpty }
    }

    /// The app tools this agent gets right now.
    public func tools() -> [ToolSpec] {
        guard let usable = try? usableConnections() else { return [] }
        return AppID.allCases.flatMap { app -> [ToolSpec] in
            guard let connections = usable[app] else { return [] }
            return Self.specs(for: app, accounts: connections.compactMap(\.account))
        }
    }

    // MARK: Calls

    public func call(_ name: String, arguments raw: [String: String]) async -> ToolReply {
        guard let app = AppCatalog.app(forTool: name) else { return ToolReply("Unknown tool: \(name)", isError: true) }
        do {
            let connections = try usableConnections()[app] ?? []
            guard let connection = try AppResolution.pick(connections, account: raw["account"]),
                  let credentials = AppCredentials.load(secrets, connection: connection) else {
                return ToolReply("\(app.info.name) is not connected for you. Ask the user to connect it in Marketplace › Apps.", isError: true)
            }
            var text = try await Self.run(name, ToolArguments(raw), credentials: credentials, transport: transport,
                                          gmail: (gmailTokens, GmailTokenScope.key(connection)))
            if connections.count > 1, let account = connection.account { text = "Account: \(account)\n\n" + text }
            return ToolReply(text.clipped())
        } catch {
            return ToolReply("Error: \(error.localizedDescription)", isError: true)
        }
    }

    static func run(_ name: String, _ a: ToolArguments, credentials: AppCredentials, transport: any HTTPTransport,
                    gmail: (cache: (any GmailTokenCache)?, scope: String) = (nil, GmailTokenScope.key(spaceId: nil)))
        async throws -> String {
        let gmailClient = { GmailClient(credentials: credentials, transport: transport, tokenCache: gmail.cache, cacheScope: gmail.scope) }
        let calendarClient = { GoogleCalendarClient(credentials: credentials, transport: transport, tokenCache: gmail.cache,
                                                    cacheScope: gmail.scope) }
        let notify = { (a.string("notify") ?? "").lowercased() == "true" }
        let fields = {
            GoogleCalendarClient.EventFields(summary: a.string("title"), start: a.string("start"), end: a.string("end"),
                                             description: a.values["description"], location: a.string("location"),
                                             attendees: a.string("attendees").map(Self.list))
        }
        let chatClient = { GoogleChatClient(credentials: credentials, transport: transport, tokenCache: gmail.cache, cacheScope: gmail.scope) }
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
        case "gcal_list_calendars":
            return try await calendarClient().listCalendars()
        case "gcal_list_events":
            return try await calendarClient().listEvents(calendar: a.string("calendar_id"), timeMin: a.string("time_min"),
                                                         timeMax: a.string("time_max"), query: a.string("query"),
                                                         limit: a.int("limit", default: 50, range: 1...250))
        case "gcal_free_busy":
            return try await calendarClient().freeBusy(calendars: a.string("calendar_ids").map(Self.list) ?? [],
                                                       timeMin: a.required("time_min"), timeMax: a.required("time_max"))
        case "gcal_create_event":
            _ = try a.required("title")
            return try await calendarClient().createEvent(calendar: a.string("calendar_id"), fields(), notify: notify())
        case "gcal_update_event":
            return try await calendarClient().updateEvent(calendar: a.string("calendar_id"), eventId: a.required("event_id"),
                                                          fields(), notify: notify())
        case "gcal_delete_event":
            return try await calendarClient().deleteEvent(calendar: a.string("calendar_id"), eventId: a.required("event_id"),
                                                          notify: notify())
        case "gchat_list_spaces":
            return try await chatClient().listSpaces(limit: a.int("limit", default: 100, range: 1...1000))
        case "gchat_read_space":
            return try await chatClient().readSpace(a.required("space"), limit: a.int("limit", default: 25, range: 1...100))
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
        case .gmail, .googleCalendar, .googleChat:
            guard let email = credentials["email"], credentials["refreshToken"] != nil else {
                throw AppError.message("Sign in with Google to connect \(app.info.name).")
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
