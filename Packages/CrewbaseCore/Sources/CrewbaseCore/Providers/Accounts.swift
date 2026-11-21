import Foundation

// MARK: - Account choice and pooling (PRD 7.1)

public enum AccountPool {
    /// Usage at or above this share of a limit counts as "full".
    public static let threshold = 0.9

    /// The account a run should use.
    ///
    /// The agent's own account wins; with none (or one from another provider) the space's default
    /// account for the provider is used, then the provider's default account. With pooling on (Claude only), a chosen account at or above 90% of any limit hands
    /// the run to the pooled account below 90% whose limit resets soonest. Accounts with no usage data
    /// count as available and sort after accounts with a known reset time.
    public static func select(agent: Agent, accounts: [Account], poolingEnabled: Bool,
                              spaceDefaultAccountId: String? = nil, now: Date = Date()) -> Account? {
        let candidates = accounts.filter { $0.provider == agent.provider }
        let chosen = candidates.first { $0.id == agent.accountId }
            ?? candidates.first { $0.id == spaceDefaultAccountId }
            ?? candidates.first { $0.isDefault }
            ?? candidates.first { $0.isSystem }
            ?? candidates.first
        guard let chosen, poolingEnabled, agent.provider == .claude else { return chosen }
        guard utilization(chosen, now: now) >= threshold else { return chosen }
        let available = candidates.filter { $0.id != chosen.id && utilization($0, now: now) < threshold }
        let best = available.min { a, b in
            switch (a.rateLimit?.nextReset(now: now), b.rateLimit?.nextReset(now: now)) {
            case let (x?, y?): x == y ? a.createdAt < b.createdAt : x < y
            case (.some, nil): true
            case (nil, .some): false
            case (nil, nil): a.createdAt < b.createdAt
            }
        }
        return best ?? chosen
    }

    public static func utilization(_ account: Account, now: Date = Date()) -> Double {
        account.rateLimit?.peakUtilization(now: now) ?? 0
    }
}

// MARK: - Run environment (PRD 7.2 "Environment for every run")

public enum RunEnvironment {
    /// The environment for one CLI run: the person's environment, plus the agent id, the account's config
    /// folder variable, the provider API key when set, and vault items as CREWBASE_SECRET_<NAME>.
    ///
    /// "This Mac's Sign-In" sets no folder override, so the CLI uses the person's own login exactly as
    /// in Terminal. An added account always overrides any inherited value.
    public static func assemble(base: [String: String], provider: ProviderID, account: Account?,
                                apiKey: String?, agentId: String?,
                                vault: [String: String] = [:]) -> [String: String] {
        var env = base
        // Never let a parent Claude Code session's markers leak into child runs.
        env["CLAUDECODE"] = nil
        if let agentId { env["CREWBASE_AGENT_ID"] = agentId }
        if let variable = provider.info.accountEnv, let dir = account?.configDir {
            env[variable] = dir
        }
        if let variable = provider.info.apiKeyEnv,
           let key = apiKey?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty {
            env[variable] = key
        }
        for (name, value) in vault {
            env["CREWBASE_SECRET_" + secretName(name)] = value
        }
        return env
    }

    public static func secretName(_ name: String) -> String {
        String(name.uppercased().unicodeScalars.map { scalar -> Character in
            scalar.isASCII && CharacterSet.alphanumerics.contains(scalar) ? Character(scalar) : "_"
        })
    }
}

// MARK: - Sign-in status (`claude auth status`, `codex login status`)

public struct SignInStatus: Sendable, Hashable, Codable {
    public enum State: String, Sendable, Codable {
        case signedIn, signedOut, unknown
    }

    public var state: State
    /// e.g. "claude.ai", "ChatGPT", "API key".
    public var method: String?
    public var email: String?
    /// e.g. "max", "pro".
    public var plan: String?
    public var detail: String?

    public init(state: State, method: String? = nil, email: String? = nil, plan: String? = nil,
                detail: String? = nil) {
        self.state = state
        self.method = method
        self.email = email
        self.plan = plan
        self.detail = detail
    }

    public var isSignedIn: Bool { state == .signedIn }

    public static let unknown = SignInStatus(state: .unknown)
}

public enum SignInStatusParser {
    /// Arguments for the provider's read-only status command.
    public static func statusArguments(for provider: ProviderID) -> [String]? {
        switch provider {
        case .claude: ["auth", "status", "--json"]
        case .codex: ["login", "status"]
        case .gemini, .opencode: nil
        }
    }

    public static func parse(provider: ProviderID, stdout: String, stderr: String, exitCode: Int32) -> SignInStatus {
        switch provider {
        case .claude: parseClaude(stdout: stdout, stderr: stderr, exitCode: exitCode)
        case .codex: parseCodex(output: stdout + "\n" + stderr, exitCode: exitCode)
        case .gemini, .opencode: .unknown
        }
    }

    /// `claude auth status --json` prints an object with `loggedIn`, `authMethod`, and `email` when known.
    /// It exits 1 when signed out.
    static func parseClaude(stdout: String, stderr: String, exitCode: Int32) -> SignInStatus {
        guard let obj = firstJSONObject(in: stdout) else {
            let text = (stdout + "\n" + stderr).lowercased()
            if text.contains("not logged in") || text.contains("not signed in") {
                return SignInStatus(state: .signedOut)
            }
            let tail = lastLine(stderr) ?? lastLine(stdout)
            return SignInStatus(state: .unknown, detail: tail)
        }
        let loggedIn = obj["loggedIn"] as? Bool ?? false
        let method = (obj["authMethod"] as? String).flatMap { $0 == "none" ? nil : $0 }
        let email = (obj["email"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        let plan = obj["subscriptionType"] as? String
        return SignInStatus(state: loggedIn ? .signedIn : .signedOut, method: method, email: email, plan: plan)
    }

    /// `codex login status` prints "Logged in using ChatGPT", "Logged in using an API key - sk-…" or
    /// "Not logged in" (exit 1). It never prints an email.
    static func parseCodex(output: String, exitCode: Int32) -> SignInStatus {
        let lines = output.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
        if lines.contains(where: { $0.lowercased().hasPrefix("not logged in") }) {
            return SignInStatus(state: .signedOut)
        }
        if let line = lines.first(where: { $0.lowercased().hasPrefix("logged in") }) {
            var method: String?
            if let range = line.range(of: "using ", options: .caseInsensitive) {
                let rest = line[range.upperBound...]
                let cut = rest.range(of: " - ").map { rest[..<$0.lowerBound] } ?? rest
                method = String(cut).trimmingCharacters(in: .whitespaces)
                if method?.lowercased().hasPrefix("an ") == true { method = String(method?.dropFirst(3) ?? "") }
            }
            return SignInStatus(state: .signedIn, method: method)
        }
        return SignInStatus(state: exitCode == 0 ? .unknown : .signedOut, detail: lines.last)
    }

    static func firstJSONObject(in text: String) -> [String: Any]? {
        guard let start = text.firstIndex(of: "{"), let end = text.lastIndex(of: "}"), start < end,
              let data = String(text[start...end]).data(using: .utf8) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    static func lastLine(_ text: String) -> String? {
        text.split(whereSeparator: \.isNewline).last.map { $0.trimmingCharacters(in: .whitespaces) }
            .flatMap { $0.isEmpty ? nil : $0 }
    }
}

// MARK: - Sign-in output (`claude auth login`, `codex login`)

public enum SignInEvent: Sendable, Equatable {
    /// A sign-in page address the person may need to open.
    case url(URL)
    /// The CLI says it opened the browser itself.
    case browserOpened
    /// The CLI waits for a pasted authorization code on stdin.
    case needsCode
    /// A device code to type on the sign-in page (Codex device auth).
    case deviceCode(String)
    /// The CLI reports success.
    case succeeded
    /// The CLI reports a failure.
    case failed(String)
    /// Any other line worth showing.
    case message(String)
}

/// Reads sign-in output line by line. The installed CLIs either open the browser themselves (and print
/// a fallback URL) or print a URL and wait for a code; the parser recognizes both and ignores the rest.
public struct SignInOutputParser: Sendable {
    public private(set) var seenURLs: [URL] = []
    public private(set) var browserOpened = false
    public private(set) var wantsCode = false

    public init() {}

    public static func clean(_ line: String) -> String {
        PlainTextParser.stripANSI(line)
            .replacingOccurrences(of: "\r", with: "")
            .replacingOccurrences(of: "\u{1B}\\][^\u{07}]*\u{07}", with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public mutating func consume(_ raw: String) -> [SignInEvent] {
        let line = Self.clean(raw)
        guard !line.isEmpty else { return [] }
        let lower = line.lowercased()
        var events: [SignInEvent] = []

        if lower.contains("opening browser") || lower.contains("opened your browser")
            || lower.contains("browser has been opened") || lower.contains("opening your browser")
            || lower.contains("browser did not open") || lower.contains("browser didn't open")
            || lower.contains("browser didn’t open") {
            browserOpened = true
            events.append(.browserOpened)
        }
        for url in Self.urls(in: line) where !seenURLs.contains(url) {
            seenURLs.append(url)
            events.append(.url(url))
        }
        if Self.asksForCode(lower), !wantsCode {
            wantsCode = true
            events.append(.needsCode)
        }
        if let code = Self.deviceCode(in: line) {
            events.append(.deviceCode(code))
        }
        if Self.isSuccess(lower) {
            events.append(.succeeded)
        } else if Self.isFailure(lower) {
            events.append(.failed(line))
        }
        if events.isEmpty { events.append(.message(line)) }
        return events
    }

    /// A prompt such as "Paste code here > " often has no line break; the sign-in reader passes the
    /// unfinished line here so the code field can appear while the CLI waits.
    public mutating func consumePartial(_ raw: String) -> [SignInEvent] {
        let lower = Self.clean(raw).lowercased()
        guard !wantsCode, Self.asksForCode(lower) else { return [] }
        wantsCode = true
        return [.needsCode]
    }

    static func urls(in line: String) -> [URL] {
        guard let regex = try? NSRegularExpression(pattern: #"https?://[^\s<>"'`]+"#) else { return [] }
        let ns = line as NSString
        return regex.matches(in: line, range: NSRange(location: 0, length: ns.length)).compactMap { match in
            var s = ns.substring(with: match.range)
            while let last = s.last, ".,;:)]".contains(last) { s.removeLast() }
            // Local callback servers are not pages for the person to open.
            guard let url = URL(string: s), let host = url.host,
                  host != "localhost", host != "127.0.0.1" else { return nil }
            return url
        }
    }

    static func asksForCode(_ lower: String) -> Bool {
        let phrases = ["paste code", "paste the code", "paste your code", "enter the code", "enter code",
                       "authorization code", "paste the authorization", "code here"]
        guard phrases.contains(where: lower.contains) else { return false }
        // Device-auth instructions ("enter this one-time code on the page") are not a stdin prompt.
        return !(lower.contains("one-time code") || lower.contains("on the page") || lower.contains("device"))
    }

    /// Codex `--device-auth` prints a code such as "ABCD-1234" for the person to type on the web page.
    static func deviceCode(in line: String) -> String? {
        let lower = line.lowercased()
        guard lower.contains("code"), lower.contains("one-time") || lower.contains("device") || lower.contains("enter") else {
            return nil
        }
        guard let regex = try? NSRegularExpression(pattern: #"\b([A-Z0-9]{4,5}-[A-Z0-9]{4,5})\b"#),
              let match = regex.firstMatch(in: line, range: NSRange(location: 0, length: (line as NSString).length))
        else { return nil }
        return (line as NSString).substring(with: match.range(at: 1))
    }

    static func isSuccess(_ lower: String) -> Bool {
        ["login successful", "successfully logged in", "logged in successfully", "signed in successfully",
         "successfully signed in", "you are now logged in", "login complete"].contains(where: lower.contains)
    }

    static func isFailure(_ lower: String) -> Bool {
        if lower.hasPrefix("error") { return true }
        return ["login failed", "authentication failed", "sign-in failed", "invalid code", "oauth error",
                "timed out", "raw mode is not supported"].contains(where: lower.contains)
    }
}

/// The command that signs an account in. It runs with the account's folder in `accountEnv`.
public enum SignInCommand {
    public static func arguments(for provider: ProviderID) -> [String]? {
        switch provider {
        case .claude: ["auth", "login"]
        case .codex: ["login"]
        case .gemini, .opencode: nil
        }
    }
}
