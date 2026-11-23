import Foundation

/// The apps agents can use (PRD 7.4, 7.10). Raw values are stored in `appConnection.app`.
public enum AppID: String, Codable, Sendable, CaseIterable, Identifiable {
    case gmail, googleCalendar = "gcal", googleChat = "gchat", slack, jira, notion, github
    public var id: String { rawValue }
    public var info: AppInfo { AppCatalog.info(self) }

    /// Apps a scope (Global or a space) can connect several accounts of. Their tools take an optional
    /// `account` once an agent has more than one. Must match the partial indexes of the
    /// "v14-calendar-accounts" migration.
    public static let severalAccounts: Set<AppID> = [.gmail, .googleCalendar, .googleChat]
    public var allowsSeveralAccounts: Bool { Self.severalAccounts.contains(self) }

    /// Signs in with Google (PKCE on 127.0.0.1) instead of a pasted token.
    public var usesGoogleOAuth: Bool { self == .gmail || self == .googleCalendar || self == .googleChat }

    /// The OAuth scopes the Google sign-in asks for.
    public var googleScopes: [String] {
        switch self {
        case .gmail: GmailOAuth.scopes
        case .googleCalendar: GoogleCalendarClient.scopes
        case .googleChat: GoogleChatClient.scopes
        default: []
        }
    }
}

/// One field in an app's Connect sheet. Every value is saved in the Keychain.
public struct AppField: Sendable, Hashable, Identifiable {
    public var key: String
    public var label: String
    public var placeholder: String
    public var secret: Bool
    public var id: String { key }

    public init(key: String, label: String, placeholder: String = "", secret: Bool = false) {
        self.key = key
        self.label = label
        self.placeholder = placeholder
        self.secret = secret
    }
}

public struct AppInfo: Sendable, Hashable {
    public var id: AppID
    public var name: String
    public var category: String
    public var blurb: String
    /// How to get the credentials, shown at the top of the Connect sheet.
    public var help: String
    public var helpURL: String
    public var fields: [AppField]
    /// Tool names the agent gets once connected.
    public var tools: [String]
    /// The brand mark: a fill color, a foreground color and a glyph.
    public var markColor: String
    public var markForeground: String
    public var glyph: String
    /// Gmail and Google Chat sign in through the browser instead of a pasted token.
    public var usesOAuth: Bool { id.usesGoogleOAuth }
}

public enum AppCatalog {
    public static let categories = ["Productivity", "Documents", "Coding"]

    public static func apps(in category: String) -> [AppInfo] {
        AppID.allCases.map(info).filter { $0.category == category }
    }

    public static func info(_ id: AppID) -> AppInfo {
        switch id {
        case .gmail:
            AppInfo(id: .gmail, name: "Gmail", category: "Productivity", blurb: "Search, read and draft email",
                    help: "In Google Cloud Console, enable the Gmail API, set up the OAuth consent screen, then create an OAuth client ID of type Desktop app. Paste its client ID and secret, then sign in with Google in your browser. Crewbase listens on 127.0.0.1 for Google's reply.",
                    helpURL: "https://console.cloud.google.com/apis/credentials",
                    fields: [AppField(key: "clientId", label: "Client ID", placeholder: "1234-abc.apps.googleusercontent.com"),
                             AppField(key: "clientSecret", label: "Client Secret", placeholder: "GOCSPX-…", secret: true)],
                    tools: ["gmail_search", "gmail_read", "gmail_create_draft"],
                    markColor: "#EA4335", markForeground: "#FFFFFF", glyph: "M")
        case .googleCalendar:
            AppInfo(id: .googleCalendar, name: "Google Calendar", category: "Productivity", blurb: "Read, schedule and change events",
                    help: "Use the same Desktop app OAuth client as Gmail. In its Google Cloud project: enable the Google Calendar API, and under Google Auth Platform › Data Access add the calendar.readonly and calendar.events scopes. Then paste the client ID and secret and sign in. Each space can connect several accounts.",
                    helpURL: "https://console.cloud.google.com/apis/library/calendar-json.googleapis.com",
                    fields: [AppField(key: "clientId", label: "Client ID", placeholder: "1234-abc.apps.googleusercontent.com"),
                             AppField(key: "clientSecret", label: "Client Secret", placeholder: "GOCSPX-…", secret: true)],
                    tools: ["gcal_list_calendars", "gcal_list_events", "gcal_free_busy", "gcal_create_event",
                            "gcal_update_event", "gcal_delete_event"],
                    markColor: "#4285F4", markForeground: "#FFFFFF", glyph: "31")
        case .googleChat:
            AppInfo(id: .googleChat, name: "Google Chat", category: "Productivity", blurb: "Read spaces and messages",
                    help: "Google Workspace accounts only. Use the same Desktop app OAuth client as Gmail. In its Google Cloud project: enable the Google Chat API; open Google Chat API › Configuration, enter an app name, avatar URL and description, leave Interactive Features off, make it available to your own email, and save; under Google Auth Platform › Data Access, add the chat.spaces.readonly and chat.messages.readonly scopes. Then paste the client ID and secret and sign in with your Workspace account.",
                    helpURL: "https://console.cloud.google.com/apis/api/chat.googleapis.com/hangouts-chat",
                    fields: [AppField(key: "clientId", label: "Client ID", placeholder: "1234-abc.apps.googleusercontent.com"),
                             AppField(key: "clientSecret", label: "Client Secret", placeholder: "GOCSPX-…", secret: true)],
                    tools: ["gchat_list_spaces", "gchat_read_space"],
                    markColor: "#00AC47", markForeground: "#FFFFFF", glyph: "C")
        case .slack:
            AppInfo(id: .slack, name: "Slack", category: "Productivity", blurb: "Read channels and post messages",
                    help: "Create a Slack app at api.slack.com/apps, add the bot scopes channels:read, channels:history and chat:write, install it to your workspace, and paste the Bot User OAuth Token. Invite the bot to the channels it should read.",
                    helpURL: "https://api.slack.com/apps",
                    fields: [AppField(key: "token", label: "Bot Token", placeholder: "xoxb-…", secret: true)],
                    tools: ["slack_list_channels", "slack_read_channel", "slack_post_message"],
                    markColor: "#4A154B", markForeground: "#FFFFFF", glyph: "#")
        case .jira:
            AppInfo(id: .jira, name: "Jira", category: "Productivity", blurb: "Search, create and move issues",
                    help: "Jira Cloud only. Create an API token at id.atlassian.com › Security › API tokens, then enter your site URL, the email of that Atlassian account and the token.",
                    helpURL: "https://id.atlassian.com/manage-profile/security/api-tokens",
                    fields: [AppField(key: "site", label: "Site URL", placeholder: "https://your-team.atlassian.net"),
                             AppField(key: "email", label: "Account Email", placeholder: "you@company.com"),
                             AppField(key: "token", label: "API Token", placeholder: "ATATT…", secret: true)],
                    tools: ["jira_search", "jira_get_issue", "jira_create_issue", "jira_comment", "jira_transition"],
                    markColor: "#2684FF", markForeground: "#FFFFFF", glyph: "J")
        case .notion:
            AppInfo(id: .notion, name: "Notion", category: "Documents", blurb: "Search, read and create pages",
                    help: "Create an internal integration at notion.so/my-integrations and copy its secret. Then share the pages agents should see with that integration (••• › Connections).",
                    helpURL: "https://www.notion.so/my-integrations",
                    fields: [AppField(key: "token", label: "Integration Secret", placeholder: "ntn_…", secret: true)],
                    tools: ["notion_search", "notion_read_page", "notion_create_page"],
                    markColor: "#F5F5F4", markForeground: "#111111", glyph: "N")
        case .github:
            AppInfo(id: .github, name: "GitHub", category: "Coding", blurb: "Repositories, issues and pull requests",
                    help: "Create a fine-grained personal access token at github.com/settings/tokens with read access to repositories and read and write access to issues, then paste it here.",
                    helpURL: "https://github.com/settings/personal-access-tokens/new",
                    fields: [AppField(key: "token", label: "Personal Access Token", placeholder: "github_pat_…", secret: true)],
                    tools: ["github_list_repos", "github_list_issues", "github_create_issue", "github_comment"],
                    markColor: "#24292F", markForeground: "#FFFFFF", glyph: "G")
        }
    }

    /// The app a tool name belongs to (`github_list_repos` → GitHub).
    public static func app(forTool name: String) -> AppID? {
        AppID.allCases.first { info($0).tools.contains(name) }
    }
}
