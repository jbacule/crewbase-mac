import Foundation

public struct ToolParameter: Sendable, Hashable {
    public var name: String
    public var description: String
    public var required = true
    /// JSON Schema type: "string" or "integer".
    public var type = "string"
}

/// One tool the MCP server offers: its name, description and parameters. Values arrive as strings.
public struct ToolSpec: Sendable, Hashable {
    public var name: String
    public var description: String
    public var parameters: [ToolParameter]

    public init(name: String, description: String, parameters: [(String, String)] = [],
                optional: [(String, String)] = [], integers: Set<String> = []) {
        self.name = name
        self.description = description
        self.parameters = parameters.map { ToolParameter(name: $0.0, description: $0.1, type: integers.contains($0.0) ? "integer" : "string") }
            + optional.map { ToolParameter(name: $0.0, description: $0.1, required: false,
                                           type: integers.contains($0.0) ? "integer" : "string") }
    }
}

public struct ToolReply: Sendable, Equatable {
    public var text: String
    public var isError: Bool
    /// An image to return with the text (Computer Use screenshots), base64.
    public var imageBase64: String?
    public var imageMimeType: String?

    public init(_ text: String, isError: Bool = false) {
        self.text = text
        self.isError = isError
    }
}

/// The memory tools behind the MCP server (PRD 7.4, 7.13), ported from reference/web/server/mcp-server.js.
/// Each call reads the agent fresh, so a move to another space takes effect on the next call.
public struct MemoryTools: Sendable {
    public let database: AppDatabase
    public let agentId: String
    /// Set when the run is a channel run (`CREWBASE_CHANNEL_ID`). With the channel's Keep Memories on,
    /// `save_memory` stores the memory in the channel.
    public let channelId: String?

    public init(database: AppDatabase, agentId: String, channelId: String? = nil) {
        self.database = database
        self.agentId = agentId
        self.channelId = channelId
    }

    /// The channel that keeps this run's memories, if any.
    private func memoryChannel() -> Channel? {
        guard let channelId, let channel = (try? database.channel(id: channelId)) ?? nil, channel.keepMemories else { return nil }
        return channel
    }

    public static let saveMemory = ToolSpec(
        name: "save_memory",
        description: "Save one lasting fact or preference about the user or their work, to remember in future chats. Keep it to one short sentence.",
        parameters: [("text", "The fact to remember, in one short sentence.")])
    public static let listMemories = ToolSpec(
        name: "list_memories",
        description: "List everything you have saved about the user, plus facts shared by everyone working for the same client.")
    public static let forgetMemory = ToolSpec(
        name: "forget_memory",
        description: "Delete one of your saved memories by id.",
        parameters: [("id", "The memory id from list_memories.")])
    public static let saveSpaceMemory = ToolSpec(
        name: "save_space_memory",
        description: "Save one lasting fact about the client you work for (their product, people, rules or preferences), shared with every agent working for that client. Keep it to one short sentence.",
        parameters: [("text", "The fact about the client, in one short sentence.")])

    /// The tools this agent gets: the memory tools, plus `save_space_memory` when it is in a space.
    public func tools() -> [ToolSpec] {
        var list = [Self.saveMemory, Self.listMemories, Self.forgetMemory]
        if (try? database.agent(id: agentId))??.spaceId != nil { list.append(Self.saveSpaceMemory) }
        return list
    }

    public func call(_ name: String, arguments: [String: String]) -> ToolReply {
        do {
            switch name {
            case Self.saveMemory.name: return try save(arguments["text"] ?? "")
            case Self.listMemories.name: return try list()
            case Self.forgetMemory.name: return try forget(arguments["id"] ?? "")
            case Self.saveSpaceMemory.name: return try saveSpace(arguments["text"] ?? "")
            default: return ToolReply("Unknown tool: \(name)", isError: true)
            }
        } catch {
            return ToolReply("Error: \(error.localizedDescription)", isError: true)
        }
    }

    private func agent() throws -> Agent {
        guard let agent = try database.agent(id: agentId) else { throw RunQueueError.agentNotFound }
        return agent
    }

    func save(_ text: String) throws -> ToolReply {
        let agent = try agent()
        if let channel = memoryChannel() {
            switch try database.addMemory(channelId: channel.id, text: text, savedBy: agent.name) {
            case .saved: return ToolReply("Saved in #\(channel.name). Your other chats don't see it.")
            case .full(let max): return ToolReply("#\(channel.name)'s memory is full (\(max)). Ask the user which memory to forget.")
            case .empty: return ToolReply("Nothing to save: the text is empty.", isError: true)
            }
        }
        switch try database.addMemory(agentId: agent.id, text: text, savedBy: agent.name) {
        case .saved: return ToolReply("Saved.")
        case .full(let max): return ToolReply("Memory is full (\(max)). Ask the user which memory to forget.")
        case .empty: return ToolReply("Nothing to save: the text is empty.", isError: true)
        }
    }

    func saveSpace(_ text: String) throws -> ToolReply {
        let agent = try agent()
        guard let spaceId = agent.spaceId, let space = try database.space(id: spaceId) else {
            return ToolReply("You are not in a client space. Use save_memory instead.", isError: true)
        }
        switch try database.addMemory(spaceId: spaceId, text: text, savedBy: agent.name) {
        case .saved: return ToolReply("Saved for everyone working for \(space.name).")
        case .full(let max): return ToolReply("\(space.name)'s shared memory is full (\(max)). Ask the user what to remove in Space Settings.")
        case .empty: return ToolReply("Nothing to save: the text is empty.", isError: true)
        }
    }

    func list() throws -> ToolReply {
        let agent = try agent()
        var lines = try database.memories(agentId: agent.id).map { "\($0.id): \($0.text)" }
        if let channelId, let channel = try database.channel(id: channelId) {
            let kept = try database.channelMemories(channelId: channelId)
            if !kept.isEmpty {
                lines.append("")
                lines.append("Kept in #\(channel.name):")
                lines += kept.map { "\($0.id): \($0.text)" }
            }
        }
        if let spaceId = agent.spaceId, let space = try database.space(id: spaceId) {
            let shared = try database.spaceMemories(spaceId: spaceId)
            if !shared.isEmpty {
                lines.append("")
                lines.append("Shared about \(space.name) (edit these in Space Settings):")
                lines += shared.map { "- \($0.text)" }
            }
        }
        let text = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return ToolReply(text.isEmpty ? "No memories." : text)
    }

    func forget(_ id: String) throws -> ToolReply {
        let agent = try agent()
        let channelOwn = try channelId.map { try database.channelMemories(channelId: $0).contains { $0.id == id } } ?? false
        let own = try database.memories(agentId: agent.id).contains { $0.id == id } || channelOwn
        guard own else {
            return ToolReply("No memory of yours has that id. Shared client memories are removed in Space Settings.",
                             isError: true)
        }
        try database.deleteMemory(id: id)
        return ToolReply("Forgotten.")
    }
}
