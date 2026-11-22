import Foundation

/// Plain-text transcripts of a chat, for Branch from Here and Side Question (PRD 7.3.6).
public enum ChatTranscript {
    /// At most this many of the latest messages go into a transcript.
    public static let maxMessages = 60
    /// Each message is cut to this many characters.
    public static let maxMessageLength = 4_000
    /// The whole transcript is cut (oldest lines first) to this many characters.
    public static let maxLength = 40_000

    public static let sideQuestionTitle = "Side Question"

    /// "Person: …" and "<Agent>: …" lines, oldest first. Dividers and empty replies are skipped.
    public static func lines(_ messages: [ChatMessage], agentName: String) -> String {
        var lines: [String] = []
        for message in messages.suffix(maxMessages) {
            let text = message.content.trimmingCharacters(in: .whitespacesAndNewlines)
            guard message.role != .system, !text.isEmpty else { continue }
            let speaker = message.role == .user ? "Person" : agentName
            var body = text.count > maxMessageLength ? String(text.prefix(maxMessageLength)) + " […]" : text
            if let files = message.meta.attachments, !files.isEmpty {
                body += "\n(Attached: " + files.map { ($0 as NSString).lastPathComponent }.joined(separator: ", ") + ")"
            }
            lines.append("\(speaker): \(body)")
        }
        var out = lines.joined(separator: "\n\n")
        while out.count > maxLength, !lines.isEmpty {
            lines.removeFirst()
            out = "[…]\n\n" + lines.joined(separator: "\n\n")
        }
        return out
    }

    /// The transcript a branched thread's first run starts with.
    public static func branchSeed(messages: [ChatMessage], agentName: String) -> String? {
        let transcript = lines(messages, agentName: agentName)
        guard !transcript.isEmpty else { return nil }
        return """
            This chat was branched from an earlier conversation between you (\(agentName)) and the person. \
            Treat the transcript below as what was said so far, then answer the new message.

            <transcript>
            \(transcript)
            </transcript>
            """
    }

    /// The prompt of a run without a session in a thread that carries a seed transcript.
    public static func seeded(_ prompt: String, seed: String?) -> String {
        guard let seed, !seed.isEmpty else { return prompt }
        return seed + "\n\nNew message:\n" + prompt
    }

    public static func branchTitle(_ sourceTitle: String) -> String {
        let base = sourceTitle == ChatThread.defaultTitle ? "Chat" : sourceTitle
        return String("Branch of \(base)".prefix(ChatThread.titleLength))
    }

    public static func branchDivider(agentName: String) -> String { "Branched from \(agentName)" }

    /// A Side Question's prompt: the question, with the chat it is about. The first question carries
    /// the transcript; later ones carry only the messages added since (`newMessages`).
    public static func sideQuestion(_ question: String, chat messages: [ChatMessage], agentName: String,
                                    threadId: String, first: Bool) -> String {
        let transcript = lines(messages, agentName: agentName)
        if first {
            return """
                The person has a side question about your chat with them (thread id \(threadId)). Answer it from \
                that chat. This is a separate pane: nothing you write here goes back into the chat, so don't \
                continue the chat's work here.

                <chat>
                \(transcript.isEmpty ? "(The chat is empty.)" : transcript)
                </chat>

                Side question:
                \(question)
                """
        }
        guard !transcript.isEmpty else { return question }
        return """
            New in the chat since your last answer:
            <chat>
            \(transcript)
            </chat>

            Side question:
            \(question)
            """
    }
}

/// Send to Channel (PRD 7.3.6): an agent chat message posted in a channel as the person's quoted context.
public enum ChannelShare {
    /// "Shared from <Agent>:" and the message as a quote, then the person's own note if any.
    public static func format(agentName: String, content: String, note: String = "") -> String {
        let quoted = content.trimmingCharacters(in: .whitespacesAndNewlines)
            .components(separatedBy: "\n")
            .map { $0.isEmpty ? ">" : "> \($0)" }
            .joined(separator: "\n")
        var text = "Shared from \(agentName):\n\n\(quoted)"
        let extra = note.trimmingCharacters(in: .whitespacesAndNewlines)
        if !extra.isEmpty { text += "\n\n\(extra)" }
        return text
    }

    /// Only a share with the person's own text is routed to members; a bare share is just posted.
    public static func routes(note: String) -> Bool {
        !note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

/// Reply (PRD 7.3.6): the quoted message goes in front of the person's text in the prompt.
public enum ReplyPrompt {
    /// The author stored on a reply to the person's own message.
    public static let youAuthor = "You"

    public static func build(_ text: String, replyTo: MessageReplyRef) -> String {
        // Written as the person: "my earlier message", or the agent's own "your message".
        let whose = replyTo.author == youAuthor ? "my earlier message" : "your message"
        return "(Replying to \(whose): “\(replyTo.excerpt)”)\n\n\(text)"
    }
}
