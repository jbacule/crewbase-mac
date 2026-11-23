import Foundation
import GRDB

public enum CommandRequestStatus: String, Codable, Sendable {
    case pending, allowed, denied
}

/// A command or write a Developer agent wants to run, waiting for the person's Allow (PRD 7.18).
public struct CommandRequest: Codable, Sendable, Equatable, Identifiable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "commandRequest"

    public var id: String
    public var agentId: String
    public var threadId: String?
    public var messageId: String?
    public var toolName: String
    /// The tool's input as JSON.
    public var input: String
    /// What the card shows: the command line, or "Edit <path>".
    public var summary: String
    /// Why it asks, shown under the command.
    public var reason: String?
    /// What Always Allow saves ("git push"), nil when it can't be saved.
    public var rule: String?
    public var status: CommandRequestStatus
    public var createdAt: Int64
    public var updatedAt: Int64

    public init(id: String = newID(), agentId: String, threadId: String?, messageId: String?, toolName: String,
                input: String, summary: String, reason: String? = nil, rule: String?,
                status: CommandRequestStatus = .pending, createdAt: Int64 = nowMillis()) {
        self.id = id
        self.agentId = agentId
        self.threadId = threadId
        self.messageId = messageId
        self.toolName = toolName
        self.input = input
        self.summary = summary
        self.reason = reason
        self.rule = rule
        self.status = status
        self.createdAt = createdAt
        self.updatedAt = createdAt
    }
}

extension AppDatabase {
    public static let commandRequestNotification = AppEnvironment.current.namespaced("app.crewbase.mac.command-request")
    /// How long a request waits for an answer before it counts as denied.
    public static let commandRequestTTL: Int64 = 30 * 60 * 1000

    public func enqueueCommandRequest(_ request: CommandRequest) throws {
        try writer.write { try request.insert($0) }
    }

    public func pendingCommandRequests(now: Int64 = nowMillis()) throws -> [CommandRequest] {
        try writer.read {
            try CommandRequest.filter(Column("status") == CommandRequestStatus.pending.rawValue
                                      && Column("createdAt") > now - Self.commandRequestTTL)
                .order(Column("createdAt")).fetchAll($0)
        }
    }

    public func commandRequests(threadId: String) throws -> [CommandRequest] {
        try writer.read { try CommandRequest.filter(Column("threadId") == threadId).order(Column("createdAt")).fetchAll($0) }
    }

    public func commandRequest(id: String) throws -> CommandRequest? {
        try writer.read { try CommandRequest.fetchOne($0, key: id) }
    }

    /// Allow or Deny; `alwaysAllow` also saves the request's rule on the agent.
    public func answerCommandRequest(id: String, allow: Bool, alwaysAllow: Bool = false) throws {
        try writer.write { db in
            guard var request = try CommandRequest.fetchOne(db, key: id), request.status == .pending else { return }
            request.status = allow ? .allowed : .denied
            request.updatedAt = nowMillis()
            try request.update(db)
            if allow, alwaysAllow, let rule = request.rule, !rule.isEmpty,
               var agent = try Agent.fetchOne(db, key: request.agentId), !agent.allowedCommands.contains(rule) {
                agent.allowedCommands.append(rule)
                agent.updatedAt = nowMillis()
                try agent.update(db)
            }
        }
    }

    /// Stop: every request still waiting in the thread is denied.
    public func denyCommandRequests(threadId: String) throws {
        try writer.write { db in
            try db.execute(sql: "UPDATE commandRequest SET status = 'denied', updatedAt = ? WHERE threadId = ? AND status = 'pending'",
                           arguments: [nowMillis(), threadId])
        }
    }

    public func pruneCommandRequests(now: Int64 = nowMillis()) throws {
        try writer.write { db in
            try db.execute(sql: "DELETE FROM commandRequest WHERE status != 'pending' OR createdAt < ?",
                           arguments: [now - Self.commandRequestTTL])
        }
    }

    public func setAllowedCommands(_ rules: [String], agentId: String) throws {
        try writer.write { db in
            guard var agent = try Agent.fetchOne(db, key: agentId) else { return }
            agent.allowedCommands = rules
            agent.updatedAt = nowMillis()
            try agent.update(db)
        }
    }
}

/// The permission tool Claude calls before a Bash command or file write (`--permission-prompt-tool`).
/// Safe calls are allowed at once; the rest wait for the person's answer in the app.
public struct CommandApprovalTools: Sendable {
    public static let toolName = "approve_command"
    /// The name Claude knows it by.
    public static var claudeName: String { "mcp__\(ToolServerLaunch.serverName)__\(toolName)" }

    public let database: AppDatabase
    public let agentId: String
    public let threadId: String?
    public let messageId: String?
    public var timeout: TimeInterval = TimeInterval(AppDatabase.commandRequestTTL / 1000)
    public var pollInterval: TimeInterval = 0.25

    public init(database: AppDatabase, agentId: String, threadId: String?, messageId: String?) {
        self.database = database
        self.agentId = agentId
        self.threadId = threadId
        self.messageId = messageId
    }

    public static func handles(_ name: String) -> Bool { name == toolName }

    public func tools() -> [ToolSpec] {
        guard let agent = try? database.agent(id: agentId), agent.permission == .developer else { return [] }
        var spec = ToolSpec(name: Self.toolName,
                            description: "Crewbase's permission check for commands and file writes. Claude Code calls it; don't call it yourself.",
                            parameters: [("tool_name", "The tool to run."), ("input", "The tool's input.")],
                            optional: [("tool_use_id", "The tool use id.")])
        if let i = spec.parameters.firstIndex(where: { $0.name == "input" }) { spec.parameters[i].type = "object" }
        return [spec]
    }

    /// The folders a run may write in without asking.
    func roots(agent: Agent, thread: ChatThread?) -> [String] {
        var list = [agent.workspaceDir, database.paths.sharedDir.path] + agent.extraFolders
        if let dir = thread?.workDir ?? agent.projectPath { list.append(dir) }
        return list
    }

    public func call(arguments: [String: String],
                     notify: @Sendable () -> Void = CommandApprovalTools.postNotification) async -> ToolReply {
        let toolName = arguments["tool_name"] ?? ""
        let input = arguments["input"].flatMap { $0.isEmpty ? nil : $0 } ?? "{}"
        guard let agent = try? database.agent(id: agentId) else { return Self.deny("Agent not found.") }
        let thread = threadId.flatMap { try? database.thread(id: $0) }
        switch ApprovalPolicy.decide(toolName: toolName, input: input, roots: roots(agent: agent, thread: thread),
                                     allowed: agent.allowedCommands) {
        case .allow:
            return Self.allow(input)
        case let .deny(message):
            return Self.deny(message)
        case let .ask(summary, reason, rule):
            let request = CommandRequest(agentId: agentId, threadId: threadId, messageId: messageId, toolName: toolName,
                                         input: input, summary: summary, reason: reason, rule: rule)
            do {
                try database.enqueueCommandRequest(request)
            } catch {
                return Self.deny("Couldn't reach Crewbase to ask the person: \(error.localizedDescription)")
            }
            notify()
            let deadline = Date().addingTimeInterval(timeout)
            var nudged = Date()
            while Date() < deadline {
                try? await Task.sleep(for: .seconds(pollInterval))
                guard let row = try? database.commandRequest(id: request.id) else { continue }
                switch row.status {
                case .allowed: return Self.allow(input)
                case .denied:
                    return Self.deny("The person denied this. Don't try it again another way; say what you wanted to do and ask how to go on.")
                case .pending:
                    if Date().timeIntervalSince(nudged) > 3 {
                        notify()
                        nudged = Date()
                    }
                }
            }
            try? database.answerCommandRequest(id: request.id, allow: false)
            return Self.deny("Nobody answered the Allow prompt in time. Stop here and tell the person what is waiting.")
        }
    }

    static func allow(_ input: String) -> ToolReply {
        ToolReply("{\"behavior\":\"allow\",\"updatedInput\":\(input)}")
    }

    static func deny(_ message: String) -> ToolReply {
        let data = (try? JSONSerialization.data(withJSONObject: ["behavior": "deny", "message": message])) ?? Data()
        return ToolReply(String(decoding: data, as: UTF8.self))
    }

    @Sendable public static func postNotification() {
        DistributedNotificationCenter.default().postNotificationName(
            Notification.Name(AppDatabase.commandRequestNotification), object: nil, userInfo: nil, deliverImmediately: true)
    }
}
