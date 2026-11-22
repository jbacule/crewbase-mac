import Foundation

/// What a member's channel turn knows about the channel.
public struct ChannelPromptContext: Sendable, Hashable {
    public var channelName: String
    public var title: String
    public var instructions: String
    public var members: [ChannelMemberInfo]
    /// The member this prompt is for.
    public var selfId: String
    /// True for the lead's turn on an unmentioned message: it may answer or assign.
    public var asLead: Bool
    /// Channel memories (Keep Memories in This Channel).
    public var memories: [String]
    public var keepMemories: Bool
    /// Members that code (they have a project), as "Name (project)" (PRD 7.18).
    public var coders: [String] = []

    public init(channelName: String, title: String = "", instructions: String = "", members: [ChannelMemberInfo],
                selfId: String, asLead: Bool = false, memories: [String] = [], keepMemories: Bool = false,
                coders: [String] = []) {
        self.coders = coders
        self.channelName = channelName
        self.title = title
        self.instructions = instructions
        self.members = members
        self.selfId = selfId
        self.asLead = asLead
        self.memories = memories
        self.keepMemories = keepMemories
    }
}

/// One line of channel history as a member sees it.
public struct ChannelLine: Sendable, Hashable {
    public var speaker: String
    public var text: String

    public init(speaker: String, text: String) {
        self.speaker = speaker
        self.text = text
    }
}

/// The channel preamble each member's turn gets (PRD 7.3.3).
public enum ChannelPrompt {
    public static let maxUnseen = 30
    public static let userSpeaker = "User"

    /// The channel messages `agentId` hasn't seen before `currentId`, oldest first, at most `maxUnseen`.
    /// A member has seen everything up to the last person's message delivered to it, and its own replies.
    /// Nothing before the latest New Conversation divider counts.
    public static func unseen(_ messages: [ChannelMessage], agentId: String, before currentId: String) -> [ChannelMessage] {
        let end = messages.firstIndex { $0.id == currentId } ?? messages.endIndex
        let history = messages[..<end]
        var start = history.startIndex
        if let divider = history.lastIndex(where: { $0.role == .system && $0.meta.kind == .newConversation }) {
            start = history.index(after: divider)
        }
        if let seen = history[start...].lastIndex(where: { $0.role == .user && ($0.meta.delivered ?? []).contains(agentId) }) {
            start = history.index(after: seen)
        }
        let lines = history[start...].filter { message in
            switch message.role {
            case .system: false
            case .agent: message.agentId != agentId && !message.content.isEmpty
            case .user: true
            }
        }
        return Array(lines.suffix(maxUnseen))
    }

    /// "Name: text" lines for `messages`; names come from `members`, or what the message stored.
    public static func lines(_ messages: [ChannelMessage], members: [ChannelMemberInfo]) -> [ChannelLine] {
        messages.map { message in
            let speaker: String
            switch message.role {
            case .user: speaker = userSpeaker
            default: speaker = members.first { $0.id == message.agentId }?.name ?? message.meta.agentName ?? "Agent"
            }
            var text = message.content.trimmingCharacters(in: .whitespacesAndNewlines)
            if let reply = message.meta.replyTo { text = "(replying to \(reply.agentName): “\(reply.excerpt)”) " + text }
            return ChannelLine(speaker: speaker, text: text)
        }
    }

    /// The full prompt for one member's turn: preamble, unseen history and the person's message.
    public static func build(_ context: ChannelPromptContext, unseen: [ChannelLine], message: String,
                             replyTo: ChannelReplyRef? = nil) -> String {
        let me = context.members.first { $0.id == context.selfId }
        let others = context.members.filter { $0.id != context.selfId }
        var parts: [String] = []
        var header = "You are in the Crewbase channel #\(context.channelName)"
        if !context.title.trimmingCharacters(in: .whitespaces).isEmpty { header += " (\(context.title))" }
        header += ", a group chat between the user and these agents: "
            + context.members.map(\.described).joined(separator: "; ") + "."
        parts.append(header)
        if let me { parts.append("You are \(me.name). Reply only for yourself, briefly; don't speak for other members. Don't start your reply with your name.") }
        let instructions = context.instructions.trimmingCharacters(in: .whitespacesAndNewlines)
        if !instructions.isEmpty { parts.append("Channel instructions:\n\(instructions)") }
        if !context.memories.isEmpty {
            parts.append("What this channel remembers:\n" + context.memories.map { "- \($0)" }.joined(separator: "\n"))
        }
        if context.keepMemories {
            parts.append("save_memory saves to this channel's memory here; your other chats don't see it.")
        }
        if context.asLead {
            parts.append("You lead this channel. Members: "
                         + context.members.map(\.described).joined(separator: "; ") + ".")
            let names = others.map(\.name).joined(separator: ", ")
            parts.append("""
                The user's message below names no one, so it came to you. Usually you answer it yourself, \
                including general questions. Only when the user asks for another member by name, or clearly wants \
                every member's own answer, make your reply's FIRST line exactly `ASSIGN: Name, Name` (member names\
                \(names.isEmpty ? "" : ", e.g. \(names)"), or `ASSIGN: everyone`) and write nothing else.
                """)
            if !context.coders.isEmpty {
                parts.append("These members code in a project: \(context.coders.joined(separator: ", ")). When the message asks for a code change, a fix, a feature or a PR in their project, ASSIGN it to them even if they aren't named. They work in a coding chat of their own and report back here, and you review their work. When you assign coding work, write one line per coding member under the ASSIGN line: `Name: what to do in their project`, so each gets only its own part.")
            }
        }
        if !unseen.isEmpty {
            parts.append("New in the channel since your last turn:\n"
                         + unseen.map { "\($0.speaker): \($0.text)" }.joined(separator: "\n"))
        }
        var text = message.trimmingCharacters(in: .whitespacesAndNewlines)
        if let replyTo { text = "(Replying to \(replyTo.agentName): “\(replyTo.excerpt)”)\n" + text }
        parts.append("The user's message:\n\(text)")
        return parts.joined(separator: "\n\n")
    }
}
