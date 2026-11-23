import AppKit
import CrewbaseCore
import Foundation

/// UserDefaults for the chat list's filter and sort and the last-viewed thread per agent.
enum ChatSelectionStore {
    static func restoreThreads() -> [String: String] {
        UserDefaults.standard.dictionary(forKey: "lastThreadByAgent") as? [String: String] ?? [:]
    }

    static func saveThreads(_ value: [String: String]) {
        UserDefaults.standard.set(value, forKey: "lastThreadByAgent")
    }

    static func restoreFilter() -> ChatListFilter {
        guard let data = UserDefaults.standard.data(forKey: "chatListFilter"),
              let filter = try? JSONDecoder().decode(ChatListFilter.self, from: data) else { return .none }
        return filter
    }

    static func saveFilter(_ value: ChatListFilter) {
        UserDefaults.standard.set(try? JSONEncoder().encode(value), forKey: "chatListFilter")
    }

    static func restoreSort() -> ChatListSort {
        UserDefaults.standard.string(forKey: "chatListSort").flatMap(ChatListSort.init(rawValue:)) ?? .default
    }

    static func saveSort(_ value: ChatListSort) {
        UserDefaults.standard.set(value.rawValue, forKey: "chatListSort")
    }
}

enum ChannelInspectorPage: Hashable {
    case main, memories, addMember
}

/// A chat that can open in its own window (Open in New Window).
enum ChatWindowTarget: Codable, Hashable {
    case agent(String)
    case channel(String)
}

extension AppModel {
    // MARK: Observation

    func observeChannels(_ db: AppDatabase) {
        Task { [weak self] in
            do {
                for try await list in db.observeChannelSummaries() {
                    guard let self else { return }
                    self.channels = list
                    if let id = self.selectedChannelId, !list.contains(where: { $0.id == id }) {
                        self.selectedChannelId = nil
                        self.channelInspectorOpen = false
                        if self.selectedAgentId == nil { self.selectAgent(self.agents.first?.id) }
                    }
                }
            } catch {
                log.error("Channel observation failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    var selectedChannel: ChannelSummary? {
        channels.first { $0.id == selectedChannelId }
    }

    func channel(id: String?) -> ChannelSummary? {
        guard let id else { return nil }
        return channels.first { $0.id == id }
    }

    // MARK: Chat list

    func isAgentUnread(_ agentId: String) -> Bool {
        unseenReplies[agentId] != nil || agent(id: agentId)?.markedUnread == true
    }

    /// Members of the channel with a run in progress.
    func workingMembers(channelId: String) -> Set<String> {
        Set(busyThreads.compactMap { thread, agent in channelThreads[thread] == channelId ? agent : nil })
    }

    func isChannelBusy(_ channelId: String) -> Bool {
        channelSending.contains(channelId) || steeringChannels.contains(channelId)
            || !workingMembers(channelId: channelId).isEmpty
    }

    /// Every agent and channel in a visible space, as the filter and sort see them.
    var chatEntries: [ChatListEntry] {
        let archived = Set(spaces.filter(\.archived).map(\.id))
        let agentRows = agents.filter { $0.agent.spaceId.map { !archived.contains($0) } ?? true }.map { summary in
            ChatListEntry(id: summary.id, kind: .agent, name: summary.agent.name, spaceId: summary.agent.spaceId,
                          lastActivity: summary.lastAt, createdAt: summary.agent.createdAt,
                          unread: isAgentUnread(summary.id) && summary.id != selectedAgentId, working: isAgentBusy(summary.id),
                          pinned: summary.agent.pinned, hidden: summary.agent.hidden, listOrder: summary.agent.listOrder)
        }
        let channelRows = channels.filter { $0.channel.spaceId.map { !archived.contains($0) } ?? true }.map { summary in
            ChatListEntry(id: summary.id, kind: .channel, name: summary.channel.name, spaceId: summary.channel.spaceId,
                          lastActivity: summary.lastAt, createdAt: summary.channel.createdAt,
                          unread: summary.isUnread && summary.id != selectedChannelId, working: isChannelBusy(summary.id),
                          pinned: summary.channel.pinned, hidden: summary.channel.hidden,
                          listOrder: summary.channel.listOrder)
        }
        return (agentRows + channelRows).filter { pendingDeletes[$0.id] == nil }.filter { entry in
            switch spaceFilter {
            case .all: true
            case .personal: entry.spaceId == nil
            case .space(let id): entry.spaceId == id
            }
        }
    }

    var chatLayout: ChatListLayout {
        ChatList.layout(chatEntries, filter: chatFilter, sort: chatSort)
    }

    func selectChat(_ entry: ChatListEntry) {
        switch entry.kind {
        case .agent: selectAgent(entry.id)
        case .channel: selectChannel(entry.id)
        }
    }

    func selectChannel(_ id: String) {
        if let previous = selectedAgentId { lastViewedAt[previous] = nowMillis() }
        area = .agents
        inspectorOpen = false
        selectedChannelId = id
        try? database?.markChannelRead(id: id)
        composerFocusToken += 1
    }

    // MARK: Toast and delayed delete

    /// Shows a toast; one it replaces counts as expired.
    func showToast(_ message: CBToastMessage) {
        let previous = toast
        toast = message
        previous?.onExpire?()
    }

    func dismissToast(expired: Bool) {
        let current = toast
        toast = nil
        if expired { current?.onExpire?() }
    }

    /// Delete Agent / Delete Channel after the confirm: the row goes at once, "<Name> deleted" offers Undo
    /// for 8 seconds, and the delete happens when the toast ends (or the app quits).
    func requestDelete(id: String, kind: ChatListEntry.Kind) {
        let name = kind == .agent ? agent(id: id)?.name : channel(id: id)?.channel.name
        pendingDeletes[id] = kind
        if selectedAgentId == id || selectedChannelId == id {
            inspectorOpen = false
            channelInspectorOpen = false
            if let next = chatLayout.section(nil).first ?? chatEntries.first { selectChat(next) } else { selectedAgentId = nil }
        }
        showToast(CBToastMessage(text: String(localized: "\(name ?? String(localized: "Chat")) deleted"),
                                 actionTitle: String(localized: "Undo"),
                                 action: { [weak self] in self?.pendingDeletes[id] = nil },
                                 duration: 8,
                                 onExpire: { [weak self] in self?.commitDelete(id) }))
    }

    private func commitDelete(_ id: String) {
        guard let kind = pendingDeletes.removeValue(forKey: id) else { return }
        switch kind {
        case .agent: deleteAgent(id)
        case .channel: deleteChannel(id)
        }
    }

    func commitPendingDeletes() {
        for id in Array(pendingDeletes.keys) { commitDelete(id) }
    }

    func setFlag(_ flag: ChatListFlag, _ value: Bool, entry: ChatListEntry) {
        if flag == .muted, entry.kind == .agent {
            // Mute is Notify Me › Nothing; Unmute is All Activity (PRD 7.3.4).
            setAgentMuted(value, agentId: entry.id)
            return
        }
        try? database?.setChatFlag(flag, value, id: entry.id, kind: entry.kind)
        if flag == .markedUnread, !value, entry.kind == .agent { unseenReplies[entry.id] = nil }
        if flag == .markedUnread, !value, entry.kind == .channel { try? database?.markChannelRead(id: entry.id) }
        if flag == .hidden, value {
            let name = entry.name
            showToast(CBToastMessage(text: String(localized: "\(name) is hidden"), actionTitle: String(localized: "Undo"),
                                     action: { [weak self] in self?.setFlag(.hidden, false, entry: entry) }))
        }
    }

    /// Manual sort: drop `moved` before `target` (nil = end) inside its space section.
    func moveChat(_ moved: String, before target: String?, inSection spaceId: String?) {
        let section = ChatList.sorted(chatEntries.filter { $0.spaceId == spaceId && !$0.pinned && !$0.hidden }, by: .manual)
            .map(\.id)
        guard section.contains(moved) else { return }
        try? database?.setListOrder(ChatList.reorder(section, moving: moved, before: target))
        chatSort = .manual
    }

    func duplicateAgent(_ agentId: String) {
        do {
            if let copy = try database?.duplicateAgent(id: agentId) { selectAgent(copy.id) }
        } catch {
            sendError = error.localizedDescription
        }
    }

    // MARK: Channels

    @discardableResult
    func createChannel(name: String, spaceId: String?, memberIds: [String]) -> String? {
        guard let db = database else { return nil }
        do {
            let channel = try db.createChannel(name: name, spaceId: spaceId, memberIds: memberIds)
            if case .space(let id) = spaceFilter, id != spaceId { spaceFilter = .all }
            if spaceFilter == .personal, spaceId != nil { spaceFilter = .all }
            selectChannel(channel.id)
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    func updateChannel(_ channel: Channel) {
        do { try database?.updateChannel(channel) } catch { channelError = error.localizedDescription }
    }

    func deleteChannel(_ id: String) {
        stopChannel(id)
        do {
            try database?.deleteChannel(id: id)
            if selectedChannelId == id {
                selectedChannelId = nil
                channelInspectorOpen = false
                selectAgent(agents.first?.id)
            }
        } catch {
            channelError = error.localizedDescription
        }
    }

    func addChannelMember(_ channelId: String, agentId: String) {
        do { try database?.addChannelMember(channelId: channelId, agentId: agentId) } catch {
            channelError = error.localizedDescription
        }
    }

    func removeChannelMember(_ channelId: String, agentId: String) {
        do { try database?.removeChannelMember(channelId: channelId, agentId: agentId) } catch {
            channelError = error.localizedDescription
        }
    }

    /// Sends the person's message to a channel; members answer in parallel within the agents-at-once limit.
    /// While the channel answers, the message waits in its queue; `now` (⌘Return) sends it to the members
    /// replying now (PRD 7.25).
    func sendToChannel(_ raw: String, channelId: String, now: Bool = false) {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, let db = database, let queue else { return }
        if isChannelBusy(channelId) {
            let item = QueuedMessage(text: text, channelReply: channelReplyTo.removeValue(forKey: channelId))
            queuedChannelMessages[channelId, default: []].append(item)
            if now { sendChannelQueuedNow(channelId: channelId, id: item.id) }
            return
        }
        channelError = nil
        nextPrompts[NextPromptKey.channel(channelId)] = nil
        let replyTo = channelReplyTo.removeValue(forKey: channelId)
        channelSending.insert(channelId)
        var service = ChannelService(database: db, queue: queue)
        // Coding handoffs (PRD 7.18) run on their own, so the channel stays free while a member codes.
        let runner = ChannelService(database: db, queue: queue)
        service.onHandoff = { started in
            Task { await runner.runHandoff(started) }
        }
        channelSendTasks[channelId] = Task { [weak self] in
            do {
                let result = try await service.send(channelId: channelId, text: text, replyTo: replyTo) { threadId, _ in
                    await MainActor.run { self?.channelThreads[threadId] = channelId }
                }
                log.info("Channel \(channelId, privacy: .public) route=\(result.route.reason.rawValue, privacy: .public) agents=\(result.route.agentIds.count) replies=\(result.replies.count)")
                self?.channelReplied(channelId)
                self?.suggestForChannel(channelId, request: text, replies: result.replies)
            } catch {
                self?.channelError = error.localizedDescription
            }
            self?.channelSending.remove(channelId)
            self?.channelSendTasks[channelId] = nil
            self?.sendNextChannelQueued(channelId)
        }
    }

    /// Replies that arrive while the channel is open count as read.
    private func channelReplied(_ channelId: String) {
        let looking = (NSApp.isActive && area == .agents && selectedChannelId == channelId)
            || dock?.shownChannelId == channelId
        if looking { try? database?.markChannelRead(id: channelId) }
    }

    /// Stop stops every run in the channel.
    func stopChannel(_ channelId: String) {
        guard let db = database, let queue else { return }
        let service = ChannelService(database: db, queue: queue)
        Task { await service.stopAll(channelId: channelId) }
    }

    func deleteChannelMessage(_ id: String) {
        try? database?.deleteChannelMessage(id: id)
    }

    func replyInChannel(to message: ChannelMessage) {
        let name = message.agentId.flatMap { agent(id: $0)?.name } ?? message.meta.agentName ?? "Agent"
        let first = message.content.split(separator: "\n").first.map(String.init) ?? ""
        channelReplyTo[message.channelId] = ChannelReplyRef(messageId: message.id, agentId: message.agentId,
                                                            agentName: name, excerpt: String(first.prefix(120)))
        composerFocusToken += 1
    }

    func copyToPasteboard(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    // MARK: Windows

    /// Opens a chat in its own window; set by the main scene (`openWindow(value:)`).
    func openInNewWindow(_ target: ChatWindowTarget) {
        openChatWindowAction?(target)
    }
}

// MARK: - Thread tabs (PRD 7.3.2)

extension AppModel {
    func stop(agentId: String) {
        guard let threadId = threadId(for: agentId) else { return }
        stop(threadId: threadId)
    }

    /// The tab order: the main chat (nil), the open side threads, then a draft ("draft").
    func tabOrder(agentId: String) -> [String?] {
        var order: [String?] = [nil]
        order += ((try? database?.openTabs(agentId: agentId)) ?? []).map { Optional($0) }
        if draftThreadAgents.contains(agentId) { order.append("draft") }
        return order
    }

    private func currentTab(agentId: String) -> String? {
        if draftThreadAgents.contains(agentId) { return "draft" }
        return selectedThreadByAgent[agentId]
    }

    private func showTab(_ tab: String?, agentId: String) {
        if tab == "draft" { newThread(agentId: agentId) } else { openThread(tab, agentId: agentId) }
    }

    /// ✕ or ⌘W: hides a tab (nil closes the draft). The thread stays in ▾. Closing the shown tab moves to
    /// the tab before it.
    func closeTab(_ threadId: String?, agentId: String) {
        let order = tabOrder(agentId: agentId)
        let key = threadId ?? "draft"
        let wasShown = currentTab(agentId: agentId) == key
        let index = order.firstIndex(of: key) ?? 0
        if let threadId { try? database?.closeOpenTab(agentId: agentId, threadId: threadId) } else { draftThreadAgents.remove(agentId) }
        guard wasShown else { return }
        showTab(index > 0 ? order[index - 1] : nil, agentId: agentId)
    }

    /// ⌘W in the agents area: closes the shown side-thread tab; on the main chat it closes the window.
    func closeCurrentTab() {
        guard area == .agents, selectedChannelId == nil, let agentId = selectedAgentId,
              let tab = currentTab(agentId: agentId) else {
            NSApp.keyWindow?.performClose(nil)
            return
        }
        closeTab(tab == "draft" ? nil : tab, agentId: agentId)
    }

    /// ⌃Tab / ⌃⇧Tab.
    func cycleTab(forward: Bool) {
        guard area == .agents, let agentId = selectedAgentId else { return }
        let order = tabOrder(agentId: agentId)
        guard order.count > 1 else { return }
        let index = order.firstIndex(of: currentTab(agentId: agentId)) ?? 0
        let next = (index + (forward ? 1 : order.count - 1)) % order.count
        showTab(order[next], agentId: agentId)
    }
}
