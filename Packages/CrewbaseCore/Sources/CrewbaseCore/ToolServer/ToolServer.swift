import CrewbaseSpeech
import Foundation
import GRDB
import Logging
import MCP

/// How a Claude run starts the tool server: this app's own binary with `--mcp-server`.
public struct ToolServerLaunch: Sendable, Hashable {
    public static let flag = "--mcp-server"
    public static let serverName = "crewbase"

    public var executable: String
    public var extraEnvironment: [String: String]

    public init(executable: String, extraEnvironment: [String: String] = [:]) {
        self.executable = executable
        self.extraEnvironment = extraEnvironment
    }

    /// The JSON passed to `claude --mcp-config`.
    /// `threadId` and `messageId` are the run's thread and reply, for `attach_file` and `react`.
    public func mcpConfig(agentId: String, channelId: String? = nil, threadId: String? = nil,
                          messageId: String? = nil) -> String {
        var env = extraEnvironment
        env["CREWBASE_AGENT_ID"] = agentId
        if let channelId { env["CREWBASE_CHANNEL_ID"] = channelId }
        if let threadId { env["CREWBASE_THREAD_ID"] = threadId }
        if let messageId { env["CREWBASE_MESSAGE_ID"] = messageId }
        let object: [String: Any] = [
            "mcpServers": [
                Self.serverName: [
                    "type": "stdio",
                    "command": executable,
                    "args": [Self.flag],
                    "env": env,
                ] as [String: Any],
            ],
        ]
        let data = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes]))
            ?? Data("{}".utf8)
        return String(decoding: data, as: UTF8.self)
    }
}

/// The stdio MCP server an agent run talks to (PRD 7.4). Launched as `Crewbase --mcp-server` with
/// `CREWBASE_AGENT_ID`; `CREWBASE_SUPPORT_DIR` overrides the data folder (tests and debugging).
public enum ToolServer {
    public static func run(environment: [String: String] = ProcessInfo.processInfo.environment) async throws {
        guard let agentId = environment["CREWBASE_AGENT_ID"], !agentId.isEmpty else {
            FileHandle.standardError.write(Data("crewbase tool server: CREWBASE_AGENT_ID is not set\n".utf8))
            return
        }
        var paths = AppPaths.standard
        if let dir = environment["CREWBASE_SUPPORT_DIR"], !dir.isEmpty {
            paths.supportDir = URL(fileURLWithPath: dir, isDirectory: true)
        }
        let database = try AppDatabase.openShared(paths: paths)
        let channelId = environment["CREWBASE_CHANNEL_ID"].flatMap { $0.isEmpty ? nil : $0 }
        let tools = MemoryTools(database: database, agentId: agentId, channelId: channelId)
        let threads = ThreadTools(database: database, agentId: agentId)
        let messages = MessageTools(database: database, agentId: agentId,
                                    threadId: environment["CREWBASE_THREAD_ID"].flatMap { $0.isEmpty ? nil : $0 },
                                    messageId: environment["CREWBASE_MESSAGE_ID"].flatMap { $0.isEmpty ? nil : $0 })
        let apps = AppTools(database: database, secrets: KeychainStore(), agentId: agentId,
                            gmailTokens: KeychainGmailTokenCache())
        let computer = ComputerTools(database: database, agentId: agentId,
                                     threadId: environment["CREWBASE_THREAD_ID"].flatMap { $0.isEmpty ? nil : $0 },
                                     messageId: environment["CREWBASE_MESSAGE_ID"].flatMap { $0.isEmpty ? nil : $0 })
        let approval = CommandApprovalTools(database: database, agentId: agentId,
                                            threadId: environment["CREWBASE_THREAD_ID"].flatMap { $0.isEmpty ? nil : $0 },
                                            messageId: environment["CREWBASE_MESSAGE_ID"].flatMap { $0.isEmpty ? nil : $0 })
        let dev = DevTools(database: database, agentId: agentId,
                           threadId: environment["CREWBASE_THREAD_ID"].flatMap { $0.isEmpty ? nil : $0 },
                           messageId: environment["CREWBASE_MESSAGE_ID"].flatMap { $0.isEmpty ? nil : $0 })
        let transcribe = TranscribeTools(database: database, agentId: agentId)
        let server = Server(name: ToolServerLaunch.serverName, version: "0.1.0",
                            capabilities: .init(tools: .init(listChanged: false)))
        await server.withMethodHandler(ListTools.self) { _ in
            .init(tools: (tools.tools() + threads.tools() + messages.tools() + apps.tools() + computer.tools()
                           + approval.tools() + dev.tools() + transcribe.tools())
                .map(Self.mcpTool))
        }
        await server.withMethodHandler(CallTool.self) { params in
            var arguments: [String: String] = [:]
            for (key, value) in params.arguments ?? [:] {
                arguments[key] = value.stringValue ?? Self.describe(value)
            }
            let reply: ToolReply
            if TranscribeTools.handles(params.name) {
                reply = await transcribe.call(params.name, arguments: arguments)
            } else if DevTools.handles(params.name) {
                reply = await dev.call(params.name, arguments: arguments)
            } else if CommandApprovalTools.handles(params.name) {
                reply = await approval.call(arguments: arguments)
            } else if ComputerTools.handles(params.name) {
                reply = await computer.call(params.name, arguments: arguments)
            } else if AppTools.handles(params.name) {
                reply = await apps.call(params.name, arguments: arguments)
            } else if MessageTools.handles(params.name) {
                reply = messages.call(params.name, arguments: arguments)
            } else if ThreadTools.handles(params.name) {
                reply = threads.call(params.name, arguments: arguments)
            } else {
                reply = tools.call(params.name, arguments: arguments)
            }
            var content: [Tool.Content] = [.text(text: reply.text, annotations: nil, _meta: nil)]
            if let image = reply.imageBase64 {
                content.append(.image(data: image, mimeType: reply.imageMimeType ?? "image/jpeg", annotations: nil, _meta: nil))
            }
            return .init(content: content, isError: reply.isError)
        }
        try await server.start(transport: LineStdioTransport())
        await server.waitUntilCompleted()
    }

    static func mcpTool(_ spec: ToolSpec) -> Tool {
        var properties: [String: Value] = [:]
        for parameter in spec.parameters {
            properties[parameter.name] = .object(["type": .string(parameter.type), "description": .string(parameter.description)])
        }
        let schema: Value = .object([
            "type": .string("object"),
            "properties": .object(properties),
            "required": .array(spec.parameters.filter(\.required).map { .string($0.name) }),
        ])
        return Tool(name: spec.name, description: spec.description, inputSchema: schema)
    }

    private static func describe(_ value: Value) -> String {
        if let int = value.intValue { return String(int) }
        if let double = value.doubleValue { return String(double) }
        if let bool = value.boolValue { return String(bool) }
        // Objects and arrays (the permission tool's `input`) pass through as JSON.
        if let data = try? JSONEncoder().encode(value) { return String(decoding: data, as: UTF8.self) }
        return ""
    }
}

extension AppDatabase {
    /// Opens the app's database from another process (the tool server): WAL pool, migrations, no seeding
    /// and no folder moves.
    public static func openShared(paths: AppPaths) throws -> AppDatabase {
        var config = Configuration()
        config.busyMode = .timeout(5)
        config.prepareDatabase { db in
            try db.execute(sql: "PRAGMA foreign_keys = ON")
        }
        let pool = try DatabasePool(path: paths.databaseURL.path, configuration: config)
        return try AppDatabase(writer: pool, paths: paths)
    }
}

/// Newline-delimited JSON-RPC over stdin/stdout. Used instead of the SDK's StdioTransport, which traps
/// on file descriptors whose device number is negative (as Node's pipes can be).
actor LineStdioTransport: Transport {
    nonisolated let logger = Logger(label: "crewbase.mcp.stdio", factory: { _ in SwiftLogNoOpLogHandler() })
    private let input = FileHandle.standardInput
    private let output = FileHandle.standardOutput
    private let stream: AsyncThrowingStream<Data, Swift.Error>
    private let continuation: AsyncThrowingStream<Data, Swift.Error>.Continuation

    init() {
        (stream, continuation) = AsyncThrowingStream<Data, Swift.Error>.makeStream()
    }

    func connect() async throws {
        let continuation = self.continuation
        let input = self.input
        Thread.detachNewThread {
            var buffer = Data()
            while true {
                let chunk = input.availableData
                if chunk.isEmpty { break }
                buffer.append(chunk)
                while let newline = buffer.firstIndex(of: 0x0A) {
                    let line = buffer[buffer.startIndex..<newline]
                    buffer.removeSubrange(buffer.startIndex...newline)
                    if !line.allSatisfy({ $0 == 0x20 || $0 == 0x0D }) { continuation.yield(Data(line)) }
                }
            }
            continuation.finish()
        }
    }

    func disconnect() async {
        continuation.finish()
    }

    func send(_ data: Data) async throws {
        var message = data
        message.append(0x0A)
        try output.write(contentsOf: message)
    }

    func receive() -> AsyncThrowingStream<Data, Swift.Error> {
        stream
    }
}
