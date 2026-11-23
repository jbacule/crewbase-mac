import Foundation
import GRDB

// MARK: - Setting values (PRD 6, Phase 11 agent columns)

/// One model to continue on when the agent's own model hits a usage limit.
public struct BackupModel: Codable, Sendable, Hashable {
    public var provider: ProviderID
    public var model: String
    /// nil follows the provider's default account.
    public var accountId: String?

    public init(provider: ProviderID, model: String, accountId: String? = nil) {
        self.provider = provider
        self.model = model
        self.accountId = accountId
    }
}

/// What a message sent while the agent is working does.
public enum WhileWorking: String, Codable, Sendable, CaseIterable {
    /// Follow Settings › Agent Defaults.
    case `default`
    /// Wait and run after the current reply.
    case queue
    /// Stop the current reply and resume the same session with the new message.
    case steer

    /// The mode in effect: the agent's own, or the app default (Queue unless changed).
    public func resolved(appDefault: WhileWorking?) -> WhileWorking {
        if self != .default { return self }
        if let appDefault, appDefault != .default { return appDefault }
        return .queue
    }
}

/// Notify Me: which of an agent's events post a desktop notification.
public enum NotifyLevel: String, Codable, Sendable, CaseIterable {
    case all
    case needsMe = "needs_me"
    case nothing
}

extension Agent {
    /// The agent running as a backup model: same setup, the backup's provider, model and account.
    public func running(on backup: BackupModel) -> Agent {
        var copy = self
        copy.provider = backup.provider
        copy.model = backup.model
        copy.accountId = backup.accountId
        copy.effort = backup.provider.info.normalizedEffort(effort)
        return copy
    }
}

// MARK: - Usage limits and backup models (PRD 7.3.4 Backup Models)

/// Why a run failed, as far as backup models care.
public enum RunFailureKind: String, Codable, Sendable {
    /// A usage or rate limit (the same signals Pool Accounts and the error summary use).
    case usageLimit
    /// The provider's service failed (overloaded, 5xx).
    case providerError
    case other
}

public enum RunFailure {
    /// Classifies a failed run's error text and stderr.
    public static func classify(_ text: String) -> RunFailureKind {
        let lower = text.lowercased()
        let limitPhrases = ["rate limit", "rate_limit", "usage limit", "limit reached", "quota", "resource_exhausted",
                            "status 429", "(429)", "429 too many", "too many requests", "out of credits"]
        if limitPhrases.contains(where: lower.contains) { return .usageLimit }
        let providerPhrases = ["overloaded", "overloaded_error", "api_error", "internal server error", "status 500",
                               "status 502", "status 503", "status 529", "(500)", "(502)", "(503)", "(529)",
                               "service unavailable", "bad gateway"]
        if providerPhrases.contains(where: lower.contains) { return .providerError }
        return .other
    }

    /// The reset time a limit message carries, in Unix seconds: Claude's "…limit reached|1764000000".
    public static func resetTime(in text: String) -> Int64? {
        guard let regex = try? NSRegularExpression(pattern: #"limit reached\|(\d{9,11})"#, options: [.caseInsensitive]),
              let match = regex.firstMatch(in: text, range: NSRange(location: 0, length: (text as NSString).length))
        else { return nil }
        return Int64((text as NSString).substring(with: match.range(at: 1)))
    }

    /// Which window a limit message names: `five_hour`, `seven_day`, or nil.
    public static func window(in text: String) -> String? {
        let lower = text.lowercased()
        if lower.contains("5-hour") || lower.contains("five_hour") || lower.contains("5 hour") { return RateLimitSnapshot.fiveHour }
        if lower.contains("weekly") || lower.contains("seven_day") || lower.contains("7-day") { return RateLimitSnapshot.sevenDay }
        return nil
    }

    /// The window at or above the pooling threshold with the latest reset, from an account's last snapshot.
    public static func fullWindow(_ snapshot: RateLimitSnapshot?, now: Date = Date()) -> (key: String, resetsAt: Int64?)? {
        guard let snapshot else { return nil }
        return snapshot.windows
            .filter { $0.value.effectiveUtilization(now: now) >= AccountPool.threshold }
            .max { ($0.value.resetsAt ?? 0) < ($1.value.resetsAt ?? 0) }
            .map { ($0.key, $0.value.resetsAt) }
    }
}

/// The chat card shown when a limit stops a run before it wrote anything and Ask before Switching is on.
public struct LimitNotice: Codable, Sendable, Hashable {
    public var provider: ProviderID
    /// The agent's own model id.
    public var model: String
    /// `five_hour`, `seven_day`, or nil when unknown.
    public var window: String?
    /// Unix seconds.
    public var resetsAt: Int64?
    /// The available backups, in order.
    public var options: [BackupModel]
    /// nil while the card waits; "" after Cancel; else the model the person picked.
    public var choice: String?

    public init(provider: ProviderID, model: String, window: String?, resetsAt: Int64?, options: [BackupModel],
                choice: String? = nil) {
        self.provider = provider
        self.model = model
        self.window = window
        self.resetsAt = resetsAt
        self.options = options
        self.choice = choice
    }

    /// "5-hour limit", "weekly limit" or "usage limit".
    public var windowLabel: String {
        switch window {
        case RateLimitSnapshot.fiveHour: "5-hour limit"
        case RateLimitSnapshot.sevenDay: "weekly limit"
        default: "usage limit"
        }
    }
}

/// What to do after a run failed.
public enum BackupDecision: Sendable, Equatable {
    case none
    /// Show the card with these backups (indexes into the agent's list).
    case ask(options: [Int])
    /// Continue on this backup until `until` (Unix milliseconds).
    case switchTo(index: Int, until: Int64)
}

/// The facts the decision needs, gathered by the run queue.
public struct BackupContext: Sendable {
    public var agent: Agent
    public var kind: RunFailureKind
    /// The failed run had already written text.
    public var producedText: Bool
    /// Only chat threads can show the card; tasks, routines, channels and workflows switch.
    public var source: ThreadSource
    /// Every account (any provider), with their latest rate-limit snapshots.
    public var accounts: [Account]
    public var installed: Set<ProviderID>
    /// The account the failed run used.
    public var failingAccountId: String?
    /// When the limit ends, in Unix seconds, if known.
    public var resetsAt: Int64?
    public var now: Date

    public init(agent: Agent, kind: RunFailureKind, producedText: Bool, source: ThreadSource, accounts: [Account],
                installed: Set<ProviderID>, failingAccountId: String?, resetsAt: Int64?, now: Date = Date()) {
        self.agent = agent
        self.kind = kind
        self.producedText = producedText
        self.source = source
        self.accounts = accounts
        self.installed = installed
        self.failingAccountId = failingAccountId
        self.resetsAt = resetsAt
        self.now = now
    }
}

public enum BackupPolicy {
    /// How long the agent stays on a backup after a provider error, or after a limit with no known reset.
    public static let pauseAfterProviderError: Int64 = 10 * 60 * 1000

    /// The account a backup runs on: its own, else the provider's default account.
    public static func account(for backup: BackupModel, in accounts: [Account]) -> Account? {
        let list = accounts.filter { $0.provider == backup.provider }
        return list.first { $0.id == backup.accountId } ?? list.first { $0.isDefault } ?? list.first { $0.isSystem }
            ?? list.first
    }

    /// Indexes of the backups that can take over now: installed, not the agent's own model and account,
    /// not the account that just hit its limit, and on an account under 90% (usage-ring data; accounts
    /// without data count as available).
    public static func available(_ context: BackupContext) -> [Int] {
        let agent = context.agent
        let ownAccount = AccountPool.select(agent: agent, accounts: context.accounts, poolingEnabled: false)
        return agent.backupModels.indices.filter { index in
            let backup = agent.backupModels[index]
            guard context.installed.contains(backup.provider),
                  backup.provider.info.models.contains(where: { $0.id == backup.model }) || backup.model == "default"
            else { return false }
            let account = Self.account(for: backup, in: context.accounts)
            if backup.provider == agent.provider, backup.model == agent.model, account?.id == ownAccount?.id { return false }
            if context.kind == .usageLimit, let failing = context.failingAccountId, account?.id == failing { return false }
            if let account, AccountPool.utilization(account, now: context.now) >= AccountPool.threshold { return false }
            return true
        }
    }

    /// When the agent goes back to its own model, in Unix milliseconds.
    public static func returnTime(kind: RunFailureKind, resetsAt: Int64?, now: Date) -> Int64 {
        let nowMs = Int64((now.timeIntervalSince1970 * 1000).rounded())
        if kind == .usageLimit, let resetsAt, resetsAt * 1000 > nowMs { return resetsAt * 1000 }
        return nowMs + pauseAfterProviderError
    }

    /// Ask (card) when the run wrote nothing in a chat and Ask before Switching is on; otherwise switch to
    /// the first available backup in order.
    public static func decide(_ context: BackupContext) -> BackupDecision {
        guard context.kind != .other, !context.agent.backupModels.isEmpty else { return .none }
        let options = available(context)
        guard let first = options.first else { return .none }
        if context.agent.askBeforeSwitching, !context.producedText, context.source == .chat {
            return .ask(options: options)
        }
        return .switchTo(index: first, until: returnTime(kind: context.kind, resetsAt: context.resetsAt, now: context.now))
    }

    /// The one-line note the backup reads before the last request.
    public static func continuationNote(fromModel: String, kind: RunFailureKind, partial: Bool) -> String {
        let why = kind == .providerError ? "had a provider error" : "hit its usage limit"
        let what = partial ? "while answering; your earlier partial answer is already shown, so continue from there"
                           : "before answering"
        return "(Note: \(fromModel) \(why) \(what). You are continuing the same work on a backup model.)"
    }
}

/// An agent running on a backup model until `until`. Saved so it survives a relaunch.
public struct ActiveBackup: Codable, Sendable, Hashable {
    public var backup: BackupModel
    /// Unix milliseconds.
    public var until: Int64
    public var kind: RunFailureKind
    /// The backup's CLI session per thread, so the agent's own sessions stay untouched.
    public var sessions: [String: String]

    public init(backup: BackupModel, until: Int64, kind: RunFailureKind, sessions: [String: String] = [:]) {
        self.backup = backup
        self.until = until
        self.kind = kind
        self.sessions = sessions
    }

    public func isActive(now: Int64 = nowMillis()) -> Bool { until > now }
}

extension SettingKey {
    public static func activeBackup(_ agentId: String) -> String { "activeBackup.\(agentId)" }
    /// Settings › Agent Defaults › While Working (Queue unless changed).
    public static let whileWorkingDefault = "whileWorkingDefault"
}

extension AppDatabase {
    /// The backup an agent runs on now; an expired one is cleared.
    public func activeBackup(agentId: String, now: Int64 = nowMillis()) throws -> ActiveBackup? {
        guard let value = try setting(SettingKey.activeBackup(agentId), as: ActiveBackup.self) else { return nil }
        if value.isActive(now: now) { return value }
        try clearActiveBackup(agentId: agentId)
        return nil
    }

    public func setActiveBackup(_ value: ActiveBackup, agentId: String) throws {
        try setSetting(SettingKey.activeBackup(agentId), value)
    }

    public func clearActiveBackup(agentId: String) throws {
        try writer.write { db in
            try db.execute(sql: "DELETE FROM setting WHERE key = ?", arguments: [SettingKey.activeBackup(agentId)])
        }
    }
}

// MARK: - Steer (PRD 7.3.4 Advanced › While Working)

public enum SteerPrompt {
    public static let prefix = "(The person added this while you were working:)"

    /// The prompt for the resumed session: the prefix line, then the new message.
    public static func build(_ text: String) -> String {
        "\(prefix)\n\(text.trimmingCharacters(in: .whitespacesAndNewlines))"
    }
}

// MARK: - Agent Starts New Chats

public enum NewChatPolicy {
    /// More than this many input plus cache tokens on the main thread's last run starts a new chat.
    public static let tokenThreshold = 150_000
    public static let dividerText = "Started a new chat to keep things fast"
    public static let newChatDivider = "New chat"
    public static let summaryPrompt = """
        This chat is getting long, so we're about to start a fresh one. Before that, call save_memory with a short \
        summary (at most five sentences) of what we've worked on, decisions made and anything still open, so you \
        can pick it up later. Then reply with just: Saved.
        """

    /// Input plus cache tokens of a run. (`inputTokens` already includes cache writes; see the parsers.)
    public static func contextTokens(_ run: RunRecord) -> Int {
        run.inputTokens + run.cacheRead
    }

    public static func shouldStartNewChat(enabled: Bool, lastRun: RunRecord?) -> Bool {
        guard enabled, let lastRun else { return false }
        return contextTokens(lastRun) > tokenThreshold
    }
}

extension AppDatabase {
    /// The latest finished run of a thread.
    public func lastRun(threadId: String) throws -> RunRecord? {
        try writer.read { db in
            // Suggestion calls carry the thread's id but say nothing about its session's size.
            try RunRecord.filter(Column("threadId") == threadId && Column("finishedAt") != nil
                                 && Column("source") != ThreadSource.suggestion.rawValue)
                .order(Column("startedAt").desc).fetchOne(db)
        }
    }

    /// New Chat: the agent starts a fresh session; the messages stay, under a divider.
    public func startNewChat(threadId: String, divider: String = NewChatPolicy.newChatDivider) throws {
        try writer.write { db in
            try db.execute(sql: "UPDATE thread SET sessionId = NULL, updatedAt = ? WHERE id = ?",
                           arguments: [nowMillis(), threadId])
            try ChatMessage(threadId: threadId, role: .system, content: divider).insert(db)
        }
    }

    /// Delete History: the messages go and the agent forgets them (no session to resume).
    public func deleteChatHistory(threadId: String) throws {
        try writer.write { db in
            try db.execute(sql: "DELETE FROM message WHERE threadId = ?", arguments: [threadId])
            try db.execute(sql: "UPDATE thread SET sessionId = NULL WHERE id = ?", arguments: [threadId])
        }
    }

    public func deleteMessage(id: String) throws {
        try writer.write { db in _ = try ChatMessage.deleteOne(db, key: id) }
    }

    /// Saves the Phase 11 settings of an agent (everything the inspector's sub-pages edit).
    public func updateAgentSettings(_ agent: Agent) throws {
        try writer.write { db in
            guard var current = try Agent.fetchOne(db, key: agent.id) else { return }
            current.chatColor = agent.chatColor
            current.backupModels = agent.backupModels
            current.askBeforeSwitching = agent.askBeforeSwitching
            current.whileWorking = agent.whileWorking
            current.extraFolders = agent.extraFolders
            current.excludedFolders = agent.excludedFolders
            current.autoNewChat = agent.autoNewChat
            current.showPlanFirst = agent.showPlanFirst
            current.notifyLevel = agent.notifyLevel
            current.worktreeByDefault = agent.worktreeByDefault
            current.worktreeCopyFiles = agent.worktreeCopyFiles
            current.allowedCommands = agent.allowedCommands
            current.autoMode = agent.autoMode
            // Mute and Notify Me › Nothing are the same switch.
            current.muted = agent.notifyLevel == .nothing
            current.updatedAt = nowMillis()
            try current.update(db)
        }
    }

    /// Mute sets Notify Me to Nothing; Unmute sets All Activity.
    public func setAgentMuted(_ muted: Bool, agentId: String) throws {
        try writer.write { db in
            try db.execute(sql: "UPDATE agent SET muted = ?, notifyLevel = ? WHERE id = ?",
                           arguments: [muted, (muted ? NotifyLevel.nothing : NotifyLevel.all).rawValue, agentId])
        }
    }
}

// MARK: - Folders (PRD 7.3.4 Rules › Folders)

public enum FolderAccess {
    /// Claude permission rules for an absolute path: `//` marks a path from the filesystem root.
    public static func claudeDenyRules(for path: String) -> [String] {
        let clean = normalized(path)
        let root = "/" + clean
        return ["Read(\(root)/**)", "Edit(\(root)/**)", "Write(\(root)/**)"]
    }

    /// Drops a trailing slash and resolves `~`.
    public static func normalized(_ path: String) -> String {
        var p = (path as NSString).expandingTildeInPath
        while p.count > 1, p.hasSuffix("/") { p.removeLast() }
        return p
    }

    /// Folders passed with `--add-dir`: Shared, then the added folders; duplicates and the workspace dropped.
    public static func addedDirectories(shared: String?, extra: [String], workspace: String) -> [String] {
        var seen = Set([normalized(workspace)])
        var out: [String] = []
        for path in ([shared].compactMap { $0 } + extra).map(normalized) where !seen.contains(path) {
            seen.insert(path)
            out.append(path)
        }
        return out
    }
}

// MARK: - Notify Me (PRD 7.3.4)

public enum NotifyEvent: Sendable, Equatable {
    /// A chat reply the person isn't looking at.
    case reply(String)
    case taskNeedsYou
    case taskFailed
    case routineFailed
    case approval
}

public enum NotifyPolicy {
    /// All Activity posts everything; Needs Me posts replies that end with a question, tasks that reach
    /// Needs You and approvals; Nothing posts nothing.
    public static func shouldNotify(_ level: NotifyLevel, _ event: NotifyEvent) -> Bool {
        switch level {
        case .all: return true
        case .nothing: return false
        case .needsMe:
            switch event {
            case .reply(let text): return endsWithQuestion(text)
            case .taskNeedsYou, .approval: return true
            case .taskFailed, .routineFailed: return false
            }
        }
    }

    /// True when the last sentence is a question, ignoring trailing Markdown, quotes, emoji and spaces.
    public static func endsWithQuestion(_ text: String) -> Bool {
        var trimmed = Substring(text)
        let ignored = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "*_`\"'”’)]»~"))
        while let last = trimmed.unicodeScalars.last,
              ignored.contains(last) || last.properties.isEmojiPresentation || (last.properties.isEmoji && last.value > 0x2000) {
            trimmed = trimmed.dropLast()
        }
        return trimmed.hasSuffix("?") || trimmed.hasSuffix("？")
    }
}

// MARK: - Chat Color (PRD 7.3.4 Brain › Chat Color)

public enum ChatColor {
    /// 12 swatches: the agent colors plus four more.
    public static let swatches: [(hex: String, name: String)] = [
        ("#2DD4BF", "Teal"), ("#60A5FA", "Blue"), ("#A78BFA", "Violet"), ("#F472B6", "Pink"),
        ("#FB923C", "Orange"), ("#FBBF24", "Amber"), ("#34D399", "Green"), ("#F87171", "Red"),
        ("#22D3EE", "Cyan"), ("#818CF8", "Indigo"), ("#A3E635", "Lime"), ("#94A3B8", "Slate"),
    ]

    public static let darkText = "#0E1012"
    public static let lightText = "#E8EAED"

    public static func name(_ hex: String?) -> String {
        guard let hex else { return "None" }
        return swatches.first { $0.hex.caseInsensitiveCompare(hex) == .orderedSame }?.name ?? hex.uppercased()
    }

    /// `#RRGGBB` (or `RRGGBB`, `#RGB`) uppercased with a `#`, or nil when it isn't a color.
    public static func normalizedHex(_ raw: String) -> String? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        if s.hasPrefix("#") { s.removeFirst() }
        if s.count == 3 { s = s.map { "\($0)\($0)" }.joined() }
        guard s.count == 6, s.allSatisfy(\.isHexDigit) else { return nil }
        return "#" + s
    }

    /// WCAG relative luminance of a hex color.
    public static func luminance(_ hex: String) -> Double {
        guard let clean = normalizedHex(hex), let value = UInt32(clean.dropFirst(), radix: 16) else { return 0 }
        func channel(_ shift: UInt32) -> Double {
            let c = Double((value >> shift) & 0xFF) / 255
            return c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * channel(16) + 0.7152 * channel(8) + 0.0722 * channel(0)
    }

    public static func contrast(_ a: String, _ b: String) -> Double {
        let la = luminance(a), lb = luminance(b)
        return (max(la, lb) + 0.05) / (min(la, lb) + 0.05)
    }

    /// The bubble text color with the better contrast on `background` (dark ink or light text).
    public static func textColor(on background: String) -> String {
        contrast(background, darkText) >= contrast(background, lightText) ? darkText : lightText
    }
}

// MARK: - Channel replies (PRD 7.3.5)

public enum ChannelReplyText {
    /// Removes a leading "<Name>:" (also bold "**Name:**" or "**Name**:") that an agent put before its reply.
    public static func stripNamePrefix(_ text: String, name: String) -> String {
        let trimmedName = name.trimmingCharacters(in: .whitespaces)
        guard !trimmedName.isEmpty else { return text }
        let escaped = NSRegularExpression.escapedPattern(for: trimmedName)
        let pattern = #"^\s*(?:\*\*|__)?\s*"# + escaped + #"\s*(?:\*\*|__)?\s*:\s*(?:\*\*|__)?[ \t]*\n?"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return text }
        let ns = text as NSString
        guard let match = regex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) else { return text }
        let rest = ns.substring(from: match.range.upperBound)
        return rest.isEmpty ? text : rest
    }
}
