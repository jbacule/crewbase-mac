import CrewbaseCore
import Foundation

/// One composer's suggested next prompt (PRD 7.24) and the reply it follows.
struct NextPromptState: Equatable {
    var messageId: String
    var text: String
}

/// Which composer a suggestion belongs to: a chat thread (main chat, thread tab, the dock's quick chat) or
/// a channel.
enum NextPromptKey {
    static func thread(_ id: String) -> String { "t:" + id }
    static func channel(_ id: String) -> String { "c:" + id }
}

extension AppModel {
    /// The suggestion a composer shows when it's empty, nil when there is none or Suggest Next Prompt is off.
    func nextPrompt(for key: String?) -> String? {
        guard let key, let state = nextPrompts[key] else { return nil }
        return state.text
    }

    /// Tab used it, or typing, pasting, dictating, attaching or Esc dismissed it.
    func dismissNextPrompt(_ key: String?) {
        guard let key, nextPrompts[key] != nil else { return }
        nextPrompts[key] = nil
    }

    /// A run starting in a thread clears its composer's suggestion, and its channel's.
    func clearNextPrompt(threadId: String) {
        nextPrompts[NextPromptKey.thread(threadId)] = nil
        if let channelId = channelThreads[threadId] { nextPrompts[NextPromptKey.channel(channelId)] = nil }
    }

    // MARK: Settings

    func loadNextPromptSettings(_ db: AppDatabase) {
        nextPromptSettings = db.nextPromptSettings()
    }

    func setSuggestNextPrompt(_ enabled: Bool) {
        var next = nextPromptSettings
        next.enabled = enabled
        saveNextPromptSettings(next)
    }

    func setSuggestNextPrompt(_ mode: NextPromptMode, agentId: String) {
        var next = nextPromptSettings
        next.setMode(mode, agentId: agentId)
        saveNextPromptSettings(next)
    }

    private func saveNextPromptSettings(_ settings: NextPromptSettings) {
        guard settings != nextPromptSettings else { return }
        nextPromptSettings = settings
        try? database?.saveNextPromptSettings(settings)
        // Turning it off hides what's showing; the run queue reads the setting at each run.
        for (key, state) in nextPrompts where !suggests(key: key, state: state) { nextPrompts[key] = nil }
    }

    private func suggests(key: String, state: NextPromptState) -> Bool {
        if key.hasPrefix("t:"), let agentId = (try? database?.thread(id: String(key.dropFirst(2))))??.agentId {
            return nextPromptSettings.isOn(agentId: agentId)
        }
        if key.hasPrefix("c:"), let summary = channels.first(where: { $0.id == String(key.dropFirst(2)) }),
           let lead = Channel.effectiveLead(summary.channel.leadAgentId, members: summary.members.map(\.id)) {
            return nextPromptSettings.isOn(agentId: lead)
        }
        return nextPromptSettings.enabled
    }

    // MARK: Channels

    /// After a channel message is answered: one fast-model call on the lead's account, unless a member's
    /// run failed or stopped, or the channel moved on.
    func suggestForChannel(_ channelId: String, request: String, replies: [ChannelMessage]) {
        guard let db = database, !replies.isEmpty, replies.allSatisfy({ $0.meta.status == .done }),
              let latest = replies.max(by: { $0.createdAt < $1.createdAt }),
              let summary = channels.first(where: { $0.id == channelId }),
              let leadId = Channel.effectiveLead(summary.channel.leadAgentId, members: summary.members.map(\.id)),
              let lead = summary.members.first(where: { $0.id == leadId }),
              nextPromptSettings.isOn(agentId: lead.id),
              NextPrompt.fallbackModel(for: lead.provider) != nil else { return }
        let reply = replies.sorted { $0.createdAt < $1.createdAt }.map { message in
            let name = message.meta.agentName ?? summary.members.first { $0.id == message.agentId }?.name ?? ""
            return name.isEmpty ? message.content : "\(name): \(message.content)"
        }.joined(separator: "\n\n")
        let threadId = (try? db.channelThread(channelId: channelId, agentId: lead.id))?.id ?? channelId
        let service = NextPromptService(database: db, detector: detector, secrets: secrets)
        Task { [weak self] in
            guard let text = await service.suggest(agent: lead, threadId: threadId,
                                                   request: NextPromptRequest(lastRequest: request, reply: reply)) else { return }
            guard let self, !self.isChannelBusy(channelId),
                  (try? db.setChannelSuggestion(channelId: channelId, messageId: latest.id, text: text)) == true else { return }
            self.nextPrompts[NextPromptKey.channel(channelId)] = NextPromptState(messageId: latest.id, text: text)
            log.info("Suggestion for channel \(channelId, privacy: .public)")
        }
    }
}
