import CrewbaseCore
import Foundation

/// A message sent while its chat or channel was busy, waiting above the composer (PRD 7.3.4, 7.25).
struct QueuedMessage: Identifiable, Equatable, Sendable {
    var id = newID()
    var text: String
    /// Workspace-relative uploads, already copied (a queued message keeps its files).
    var attachments: [String] = []
    var reply: MessageReplyRef?
    /// `$skill` notes for the prompt.
    var promptNote: String?
    var kind: MessageKind?
    /// Channels: the reply bar's message.
    var channelReply: ChannelReplyRef?
    /// Send Now handed it to the running CLI, which hasn't read it yet. It can't be edited meanwhile.
    var sending = false
    var inputId: String?
}

/// Phase 22: Send Now and editing for queued messages (PRD 7.25).
extension AppModel {
    // MARK: Chats and threads

    /// The line under a busy composer: what Return and ⌘Return do.
    func busyHelper(for agent: Agent) -> String {
        if agent.whileWorking.resolved(appDefault: whileWorkingDefault) == .steer {
            return agent.provider.info.liveInput
                ? String(localized: "Return stops this reply and sends your message · ⌘Return sends it without stopping.")
                : String(localized: "Return stops this reply and sends your message now.")
        }
        return String(localized: "Return queues your message until this reply is done · ⌘Return sends it now.")
    }

    static var channelBusyHelper: String {
        String(localized: "Return queues your message until the channel is done · ⌘Return sends it now.")
    }

    /// Fills a busy composer's queued list and Send Now for a thread.
    func configureQueue(_ config: inout ComposerConfig, threadId: String?, agentId: String, onError: @escaping @MainActor (String) -> Void) {
        config.sendNow = { [weak self] text in
            _ = self?.send(text, agentId: agentId, threadId: threadId ?? self?.threadId(for: agentId), now: true, onError: onError)
        }
        guard let threadId else { return }
        config.queued = queuedMessages[threadId] ?? []
        config.removeQueued = { [weak self] in self?.removeQueued(threadId: threadId, id: $0) }
        config.sendQueuedNow = { [weak self] in self?.sendQueuedNow(threadId: threadId, id: $0) }
        config.editQueued = { [weak self] in self?.editQueued(threadId: threadId, id: $0, text: $1) }
    }

    /// The same for a channel's composer.
    func configureChannelQueue(_ config: inout ComposerConfig, channelId: String) {
        config.sendsWhileBusy = true
        config.busyHelper = Self.channelBusyHelper
        config.sendNow = { [weak self] in self?.sendToChannel($0, channelId: channelId, now: true) }
        config.queued = queuedChannelMessages[channelId] ?? []
        config.removeQueued = { [weak self] in self?.removeChannelQueued(channelId: channelId, id: $0) }
        config.sendQueuedNow = { [weak self] in self?.sendChannelQueuedNow(channelId: channelId, id: $0) }
        config.editQueued = { [weak self] in self?.editChannelQueued(channelId: channelId, id: $0, text: $1) }
    }

    /// Queue mode: once the thread is idle, sends the next message that waited for it.
    func sendNextQueued(threadId: String, agentId: String, onError: @escaping @MainActor (String) -> Void) {
        guard queuedMessages[threadId]?.isEmpty == false, let queue else { return }
        Task { [weak self] in
            await queue.waitUntilIdle(threadId: threadId)
            // A Send Now that stops and resumes sends the rest when its own run ends.
            guard let self, !self.steeringThreads.contains(threadId), !self.startingThreads.contains(threadId),
                  !(await queue.isBusy(threadId: threadId)),
                  var list = self.queuedMessages[threadId], !list.isEmpty else { return }
            let next = list.removeFirst()
            self.queuedMessages[threadId] = list.isEmpty ? nil : list
            self.busyThreads[threadId] = nil
            log.info("Queue sends the next message thread=\(threadId, privacy: .public)")
            self.startSend(next, agentId: agentId, threadId: threadId, steer: false, onError: onError)
        }
    }

    func removeQueued(threadId: String, id: String) {
        guard var list = queuedMessages[threadId], let index = list.firstIndex(where: { $0.id == id }),
              !list[index].sending else { return }
        list.remove(at: index)
        queuedMessages[threadId] = list.isEmpty ? nil : list
    }

    /// Edit in place (Return saves): an empty text with no files removes the message.
    func editQueued(threadId: String, id: String, text: String) {
        guard var list = queuedMessages[threadId], let index = list.firstIndex(where: { $0.id == id }),
              !list[index].sending else { return }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty, list[index].attachments.isEmpty {
            list.remove(at: index)
        } else {
            let item = list[index]
            let text = trimmed.isEmpty ? String(localized: "Please take a look at the attached files.") : trimmed
            list[index].text = text
            // The prompt notes follow the new text: `$skill` picks and `[Image #N]` mentions.
            let skill = item.kind == nil ? SkillMentions.promptNote(for: text, skills: skills) : nil
            let images = ImageTokens.promptNote(for: text, images: item.attachments.filter { AttachmentKind.of($0) == .image })
            let note = [skill, images].compactMap { $0 }.joined(separator: "\n\n")
            list[index].promptNote = note.isEmpty ? nil : note
        }
        queuedMessages[threadId] = list.isEmpty ? nil : list
    }

    /// Send Now: Claude reads the message at its next step and keeps its progress; other providers stop
    /// and resume the same session with it, as Steer does. Other queued messages keep their places.
    func sendQueuedNow(threadId: String, id: String) {
        guard var list = queuedMessages[threadId], let index = list.firstIndex(where: { $0.id == id }),
              !list[index].sending, let queue else { return }
        let item = list[index]
        let onError: @MainActor (String) -> Void = { [weak self] in self?.sendError = $0 }
        guard let agentId = busyThreads[threadId] ?? threadAgentId(threadId) else { return }
        guard busyThreads[threadId] != nil || startingThreads.contains(threadId) else {
            // The run just ended: it goes now, ahead of the others.
            list.remove(at: index)
            queuedMessages[threadId] = list.isEmpty ? nil : list
            startSend(item, agentId: agentId, threadId: threadId, steer: false, onError: onError)
            return
        }
        // The input's id is known before it's written, so a read reported at once still finds this row.
        let inputId = UUID().uuidString.lowercased()
        list[index].sending = true
        list[index].inputId = inputId
        queuedMessages[threadId] = list
        let live = agent(id: agentId)?.provider.info.liveInput == true
        Task { [weak self] in
            let delivered = await queue.deliverLive(agentId: agentId, threadId: threadId, text: item.text,
                                                    attachments: item.attachments, kind: item.kind, replyTo: item.reply,
                                                    promptNote: item.promptNote, id: inputId)
            guard let self else { return }
            if delivered != nil {
                log.info("Send Now live thread=\(threadId, privacy: .public) input=\(inputId, privacy: .public)")
                return
            }
            guard var list = self.queuedMessages[threadId], let index = list.firstIndex(where: { $0.id == item.id }) else { return }
            if live {
                // Claude's reply is finishing (its stdin is closed): the message goes first, right after it.
                var next = list.remove(at: index)
                next.sending = false
                next.inputId = nil
                list.insert(next, at: 0)
                self.queuedMessages[threadId] = list
                log.info("Send Now goes next thread=\(threadId, privacy: .public)")
                self.sendNextQueued(threadId: threadId, agentId: agentId, onError: onError)
                return
            }
            // No live input: stop and resume with it, like Steer.
            list.remove(at: index)
            self.queuedMessages[threadId] = list.isEmpty ? nil : list
            log.info("Send Now steers thread=\(threadId, privacy: .public)")
            self.startSend(item, agentId: agentId, threadId: threadId, steer: await queue.isBusy(threadId: threadId),
                           onError: onError)
        }
    }

    /// The CLI read a Send Now message: it's in the chat now.
    func queuedInputRead(threadId: String, inputId: String) {
        guard var list = queuedMessages[threadId] else { return }
        list.removeAll { $0.inputId == inputId }
        queuedMessages[threadId] = list.isEmpty ? nil : list
    }

    /// After a run: inputs it read are gone; ones it never read are queued again, first.
    func settleQueuedInputs(threadId: String, read: [String]) {
        guard var list = queuedMessages[threadId] else { return }
        list.removeAll { $0.inputId.map(read.contains) ?? false }
        // Unread ones go first, in the order they were sent.
        let unread = list.filter(\.sending).map { item -> QueuedMessage in
            var copy = item
            copy.sending = false
            copy.inputId = nil
            return copy
        }
        list = unread + list.filter { !$0.sending }
        queuedMessages[threadId] = list.isEmpty ? nil : list
    }

    private func updateQueued(threadId: String, id: String, _ change: (inout QueuedMessage) -> Void) {
        guard var list = queuedMessages[threadId], let index = list.firstIndex(where: { $0.id == id }) else { return }
        change(&list[index])
        queuedMessages[threadId] = list
    }

    private func threadAgentId(_ threadId: String) -> String? {
        (try? database?.thread(id: threadId))?.agentId
    }

    // MARK: Channels

    /// Sends the next queued channel message once the channel is idle.
    func sendNextChannelQueued(_ channelId: String) {
        guard queuedChannelMessages[channelId]?.isEmpty == false else { return }
        Task { [weak self] in
            // Let the run's own bookkeeping (busy threads, the send task) settle first.
            try? await Task.sleep(for: .milliseconds(150))
            guard let self, !self.isChannelBusy(channelId), var list = self.queuedChannelMessages[channelId],
                  let index = list.firstIndex(where: { !$0.sending }) else { return }
            let next = list.remove(at: index)
            self.queuedChannelMessages[channelId] = list.isEmpty ? nil : list
            if let reply = next.channelReply { self.channelReplyTo[channelId] = reply }
            log.info("Channel queue sends the next message channel=\(channelId, privacy: .public)")
            self.sendToChannel(next.text, channelId: channelId)
        }
    }

    func removeChannelQueued(channelId: String, id: String) {
        guard var list = queuedChannelMessages[channelId], let index = list.firstIndex(where: { $0.id == id }),
              !list[index].sending else { return }
        list.remove(at: index)
        queuedChannelMessages[channelId] = list.isEmpty ? nil : list
    }

    func editChannelQueued(channelId: String, id: String, text: String) {
        guard var list = queuedChannelMessages[channelId], let index = list.firstIndex(where: { $0.id == id }),
              !list[index].sending else { return }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { list.remove(at: index) } else { list[index].text = trimmed }
        queuedChannelMessages[channelId] = list.isEmpty ? nil : list
    }

    /// Send Now in a channel goes to the members replying now: live where their CLI takes it, else they
    /// stop and resume with it. With nobody replying yet (the lead is still deciding), it goes next.
    func sendChannelQueuedNow(channelId: String, id: String) {
        guard var list = queuedChannelMessages[channelId], let index = list.firstIndex(where: { $0.id == id }),
              !list[index].sending, let db = database, let queue else { return }
        let item = list[index]
        let members = Array(workingMembers(channelId: channelId)).sorted()
        guard !members.isEmpty else {
            list.remove(at: index)
            list.insert(item, at: 0)
            queuedChannelMessages[channelId] = list
            if !isChannelBusy(channelId) { sendNextChannelQueued(channelId) }
            return
        }
        list[index].sending = true
        queuedChannelMessages[channelId] = list
        let service = ChannelService(database: db, queue: queue)
        Task { [weak self] in
            do {
                let (user, missed) = try await service.deliverNow(channelId: channelId, text: item.text, to: members,
                                                                  replyTo: item.channelReply)
                guard let self else { return }
                self.queuedChannelMessages[channelId]?.removeAll { $0.id == item.id }
                if self.queuedChannelMessages[channelId]?.isEmpty == true { self.queuedChannelMessages[channelId] = nil }
                log.info("Channel Send Now channel=\(channelId, privacy: .public) live=\(members.count - missed.count) steer=\(missed.count)")
                guard !missed.isEmpty else { return }
                self.steerChannelMembers(missed, channelId: channelId, user: user, service: service)
            } catch {
                self?.channelError = error.localizedDescription
                self?.updateChannelQueued(channelId: channelId, id: item.id) { $0.sending = false }
            }
        }
    }

    /// Stops the members' runs and resumes each with the person's message (already posted), Steer line first.
    private func steerChannelMembers(_ agentIds: [String], channelId: String, user: ChannelMessage,
                                     service: ChannelService) {
        guard let db = database, let queue else { return }
        let threads = agentIds.compactMap { try? db.channelThread(channelId: channelId, agentId: $0).id }
        steeringChannels.insert(channelId)
        Task { [weak self] in
            for thread in threads { await queue.stop(threadId: thread) }
            for thread in threads { await queue.waitUntilIdle(threadId: thread) }
            do {
                _ = try await service.send(channelId: channelId, text: user.content, replyTo: user.meta.replyTo,
                                           routeTo: agentIds, steer: true, existing: user) { threadId, _ in
                    await MainActor.run { self?.channelThreads[threadId] = channelId }
                }
            } catch {
                self?.channelError = error.localizedDescription
            }
            self?.steeringChannels.remove(channelId)
            self?.sendNextChannelQueued(channelId)
        }
    }

    private func updateChannelQueued(channelId: String, id: String, _ change: (inout QueuedMessage) -> Void) {
        guard var list = queuedChannelMessages[channelId], let index = list.firstIndex(where: { $0.id == id }) else { return }
        change(&list[index])
        queuedChannelMessages[channelId] = list
    }
}
