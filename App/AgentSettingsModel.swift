import AppKit
import CrewbaseCore
import CrewbaseMobileKit
import Foundation

/// Phase 11: agent settings (PRD 7.3.4) — saving the inspector's sub-pages, While Working, the limit
/// card, New Chat and Delete History, and Notify Me.
extension AppModel {
    /// Saves an agent's Phase 11 settings (backup models, chat color, folders, advanced, Notify Me).
    func updateAgentSettings(_ agent: Agent) {
        do {
            try database?.updateAgentSettings(agent)
        } catch {
            sendError = error.localizedDescription
        }
    }

    /// Applies a change to the agent's current settings and saves them.
    func changeAgentSettings(_ agentId: String, _ change: (inout Agent) -> Void) {
        guard var agent = agent(id: agentId) else { return }
        change(&agent)
        updateAgentSettings(agent)
    }

    /// Mute sets Notify Me to Nothing; Unmute sets All Activity.
    func setAgentMuted(_ muted: Bool, agentId: String) {
        try? database?.setAgentMuted(muted, agentId: agentId)
    }

    func loadWhileWorkingDefault() {
        let saved = (try? database?.setting(SettingKey.whileWorkingDefault, as: WhileWorking.self)) ?? nil
        whileWorkingDefault = saved.map { $0 == .default ? .queue : $0 } ?? .queue
    }

    func setWhileWorkingDefault(_ value: WhileWorking) {
        whileWorkingDefault = value
        try? database?.setSetting(SettingKey.whileWorkingDefault, value)
    }

    // MARK: Queue

    /// Queue mode: once the thread is idle, sends the next message that waited for it.
    func sendNextQueued(threadId: String, agentId: String, onError: @escaping @MainActor (String) -> Void) {
        guard queuedMessages[threadId]?.isEmpty == false, let queue else { return }
        Task { [weak self] in
            await queue.waitUntilIdle(threadId: threadId)
            guard let self, var list = self.queuedMessages[threadId], !list.isEmpty else { return }
            let next = list.removeFirst()
            self.queuedMessages[threadId] = list.isEmpty ? nil : list
            self.busyThreads[threadId] = nil
            log.info("Queue sends the next message thread=\(threadId, privacy: .public)")
            _ = self.send(next, agentId: agentId, threadId: threadId, onError: onError)
        }
    }

    func removeQueued(threadId: String, at index: Int) {
        guard var list = queuedMessages[threadId], list.indices.contains(index) else { return }
        list.remove(at: index)
        queuedMessages[threadId] = list.isEmpty ? nil : list
    }

    // MARK: Limit card (Backup Models)

    /// A backup picked on the limit card: the last request runs again on it, which stays in use until the
    /// limit resets (10 minutes when the reset is unknown).
    func continueOnBackup(messageId: String, threadId: String, agentId: String, option: BackupModel) {
        guard let db = database, let queue, let agent = agent(id: agentId) else { return }
        guard var message = (try? db.messages(threadId: threadId))?.first(where: { $0.id == messageId }),
              var notice = message.meta.limit else { return }
        notice.choice = option.provider.info.shortModelName(option.model)
        message.meta.limit = notice
        try? db.writer.write { [message] in try message.update($0) }
        let until = BackupPolicy.returnTime(kind: .usageLimit, resetsAt: notice.resetsAt, now: Date())
        busyThreads[threadId] = agent.id
        log.info("Limit card: continue on \(option.provider.rawValue, privacy: .public):\(option.model, privacy: .public)")
        Task { [weak self] in
            do {
                try await queue.continueOnBackup(agentId: agent.id, threadId: threadId, backup: option, until: until)
            } catch RunQueueError.stopped {
            } catch {
                self?.sendError = error.localizedDescription
                self?.busyThreads[threadId] = nil
            }
        }
    }

    func agentId(forThread threadId: String) -> String? {
        (try? database?.thread(id: threadId))??.agentId
    }

    /// Cancel on the limit card: the reply stays as the error it was.
    func dismissLimitCard(messageId: String, threadId: String) {
        guard let db = database,
              var message = (try? db.messages(threadId: threadId))?.first(where: { $0.id == messageId }),
              message.meta.limit != nil else { return }
        message.meta.limit?.choice = ""
        try? db.writer.write { [message] in try message.update($0) }
    }

    /// Backup and account names for a backup row: "Sonnet 5.5 · jo@studio.dev".
    func backupLabel(_ backup: BackupModel, includeAccount: Bool = true) -> String {
        let name = backup.provider.info.shortModelName(backup.model)
        guard includeAccount, backup.provider.supportsAccounts else { return name }
        let account = backup.accountId.flatMap { id in accounts.first { $0.id == id } }
            ?? defaultAccount(for: backup.provider)
        return account.map { "\(name) · \($0.displayName)" } ?? name
    }

    // MARK: Advanced › New Chat and Delete History

    /// New Chat: the main chat starts a fresh session under a divider; earlier messages stay.
    func startNewChat(agentId: String) {
        guard let db = database, let main = try? db.mainThread(agentId: agentId) else { return }
        if isThreadBusy(main.id) { stop(threadId: main.id) }
        do {
            try db.startNewChat(threadId: main.id)
            showToast(CBToastMessage(text: String(localized: "Started a new chat")))
        } catch {
            sendError = error.localizedDescription
        }
    }

    /// Delete History (after the confirm): the main chat's messages go and the agent forgets them.
    func deleteAgentHistory(agentId: String) {
        guard let db = database, let main = try? db.mainThread(agentId: agentId) else { return }
        if isThreadBusy(main.id) { stop(threadId: main.id) }
        do {
            try db.deleteChatHistory(threadId: main.id)
        } catch {
            sendError = error.localizedDescription
        }
    }

    // MARK: Notify Me

    /// A finished chat reply nobody is looking at: posts per the agent's Notify Me level.
    func notifyReply(threadId: String, agentId: String, messageId: String) {
        guard let db = database, let agent = agent(id: agentId),
              let message = (try? db.messages(threadId: threadId))?.first(where: { $0.id == messageId }),
              !message.content.isEmpty else { return }
        guard NotifyPolicy.shouldNotify(agent.notifyLevel, .reply(message.content)) else {
            log.info("Notification skipped: \(agent.name, privacy: .public) Notify Me is \(agent.notifyLevel.rawValue, privacy: .public)")
            return
        }
        mobileBridge?.push(title: String(localized: "\(agent.name) replied"), body: String(localized: "Tap to read the reply."), kind: .reply)
        notifier?.post(title: agent.name, body: Self.preview(message.content),
                       target: .init(kind: .reply, agentId: agentId, threadId: threadId))
    }

    /// A reply's first lines for a notification body.
    static func preview(_ text: String) -> String {
        let flat = text.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
        return flat.count > 180 ? String(flat.prefix(179)) + "…" : flat
    }
}
