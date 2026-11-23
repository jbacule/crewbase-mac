import Foundation

/// The protocol version both sides speak. A phone with a newer major version asks for a Mac update.
public let mobileProtocolVersion = 1

/// A flag on a chat list row.
public enum MFlag: String, Codable, Sendable {
    case pinned, muted, markedUnread
}

public struct PushPrefs: Codable, Sendable, Hashable {
    public var replies: Bool
    public var needsYou: Bool
    public var tasks: Bool
    public init(replies: Bool = true, needsYou: Bool = true, tasks: Bool = false) {
        self.replies = replies
        self.needsYou = needsYou
        self.tasks = tasks
    }

    public enum Kind: Sendable { case reply, needsYou, task }

    public func wants(_ kind: Kind) -> Bool {
        switch kind {
        case .reply: replies
        case .needsYou: needsYou
        case .task: tasks
        }
    }
}

/// Something the phone asks the Mac to do. Each carries an id the Mac answers with `result`.
public enum MCommand: Codable, Sendable, Hashable {
    /// Sends to an agent thread (nil threadId starts a new thread) or a channel. `uploadIds` are photos
    /// sent before with `upload` frames.
    case send(chat: SendTarget, text: String, uploadIds: [String])
    case stop(chat: ChatRef)
    case renameThread(threadId: String, title: String)
    case setFlag(id: String, isChannel: Bool, flag: MFlag, value: Bool)
    case moveAgent(agentId: String, spaceId: String?)
    case createChannel(name: String, spaceId: String?, memberIds: [String])
    case updateMembers(channelId: String, add: [String], remove: [String], leadId: String?)
    case addAgentFromTemplate(key: String, spaceId: String?)
    /// Allow or Deny a command or Computer Use prompt; `always` saves the rule.
    case answer(needsYouId: String, kind: MNeedsYouKind, allow: Bool, always: Bool)
    case react(threadId: String, messageId: String, agentId: String, emoji: String)
    case markRead(chat: ChatRef)
    case dismissNeedsYou(id: String)
    /// Phase 22 (PRD 7.25): a queued message (`MSnapshot.queued`) sent now, removed or edited. A Mac before
    /// Phase 22 can't decode these and drops the frame; its snapshots carry no queue, so the phone never offers them.
    case sendQueuedNow(chat: ChatRef, id: String)
    case removeQueued(chat: ChatRef, id: String)
    case editQueued(chat: ChatRef, id: String, text: String)
}

public enum SendTarget: Codable, Sendable, Hashable {
    case agent(agentId: String, threadId: String?)
    case channel(String)
}

/// Frames inside the encryption.
public enum MFrame: Codable, Sendable, Hashable {
    // Phone → Mac
    case hello(version: Int, deviceName: String, model: String)
    case subscribe(ChatRef)
    case unsubscribe
    case threads(agentId: String)
    case command(id: String, MCommand)
    /// A chunk of a photo going up; `index` counts from 0.
    case upload(id: String, name: String, index: Int, count: Int, data: Data)
    case fetchFile(path: String)
    /// Which pushes the phone wants (Settings › Notifications on the phone).
    case pushPrefs(PushPrefs)

    // Mac → phone
    case welcome(version: Int, macName: String)
    case snapshot(MSnapshot)
    /// The opened chat with its latest messages (oldest first).
    case chat(ChatRef, messages: [MMessage])
    /// Messages added or changed in the opened chat; `removed` ids were deleted.
    case messages(ChatRef, upserts: [MMessage], removed: [String])
    case threadList(agentId: String, [MThread])
    case runStarted(chat: ChatRef, messageId: String, agentId: String)
    case runDelta(chat: ChatRef, messageId: String, text: String)
    case runStep(chat: ChatRef, messageId: String, step: MStep)
    /// The run's whole plan checklist, sent each time it changes. Older phones drop it.
    case runPlan(chat: ChatRef, messageId: String, items: [MPlanItem])
    case runFinished(chat: ChatRef, messageId: String, error: String?)
    case result(id: String, ok: Bool, message: String?, threadId: String?)
    case file(path: String, index: Int, count: Int, data: Data)
    case fileMissing(path: String)
    case bye(reason: String)
}

public enum FrameCoding {
    public static func encode(_ frame: MFrame) throws -> Data {
        let encoder = JSONEncoder()
        encoder.dataEncodingStrategy = .base64
        return try encoder.encode(frame)
    }

    public static func decode(_ data: Data) throws -> MFrame {
        let decoder = JSONDecoder()
        decoder.dataDecodingStrategy = .base64
        return try decoder.decode(MFrame.self, from: data)
    }

    /// Photo and file chunks are this many bytes before encryption.
    public static let chunkSize = 192 * 1024

    public static func chunks(_ data: Data) -> [Data] {
        guard !data.isEmpty else { return [Data()] }
        return stride(from: 0, to: data.count, by: chunkSize).map { data.subdata(in: $0..<min($0 + chunkSize, data.count)) }
    }
}

/// Puts chunked uploads and files back together.
public struct ChunkAssembler: Sendable {
    private var parts: [String: [Int: Data]] = [:]
    public init() {}

    /// Returns the whole data once every chunk of `key` has arrived.
    public mutating func add(key: String, index: Int, count: Int, data: Data) -> Data? {
        guard count > 0, index >= 0, index < count else { return nil }
        parts[key, default: [:]][index] = data
        guard let got = parts[key], got.count == count else { return nil }
        parts[key] = nil
        return (0..<count).reduce(into: Data()) { $0.append(got[$1] ?? Data()) }
    }
}
