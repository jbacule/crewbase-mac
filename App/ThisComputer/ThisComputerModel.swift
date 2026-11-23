import AppKit
import CrewbaseCore
import Foundation

/// An agent or channel on the dock.
enum DockEntry: Identifiable, Hashable {
    case agent(Agent)
    case channel(ChannelSummary)

    var ref: DockItemRef {
        switch self {
        case .agent(let agent): .agent(agent.id)
        case .channel(let summary): .channel(summary.id)
        }
    }

    var id: String { "\(ref.kind.rawValue):\(ref.id)" }

    var name: String {
        switch self {
        case .agent(let agent): agent.name
        case .channel(let summary): summary.channel.name
        }
    }
}

/// "<Agent> wants to use your computer": Allow for This Run / Deny, inline in the chat.
struct ComputerAllowPrompt: Equatable, Identifiable {
    var runKey: String
    var agentId: String
    var threadId: String?
    var tool: String
    var askedAt: Date
    var id: String { runKey }
}

/// An agent acting on the computer: drives the island's "<Agent> is using your computer" pill.
struct ComputerActivity: Equatable {
    var agentId: String
    var threadId: String?
    var lastAction: String
    var at: Int64
}

/// A reply that just finished, for the island and the dock's finished-work card.
struct FinishedWork: Equatable, Identifiable {
    var id: String { messageId }
    var messageId: String
    var chatId: String
    var isChannel: Bool
    var threadId: String
    var text: String
    var at: Int64
}

/// Phase 13 (PRD 7.16): App Behavior, the island, the dock's new options and Computer Use.
extension AppModel {
    /// Loads This Computer settings and starts the island, Hold ⌘Q, keep-awake and Computer Use.
    func startThisComputer(_ db: AppDatabase) {
        appBehavior = (try? db.setting(AppBehaviorSettings.key, as: AppBehaviorSettings.self)) ?? AppBehaviorSettings()
        islandSettings = (try? db.setting(IslandSettings.key, as: IslandSettings.self)) ?? IslandSettings()
        dockItems = (try? db.dockItems()) ?? []
        refreshComputerPermissions()
        Task { [weak self] in
            do {
                for try await items in db.observeDockItems() { self?.dockItems = items }
            } catch {
                log.error("Dock list observation failed: \(error.localizedDescription, privacy: .public)")
            }
        }
        let quit = QuitController(model: self)
        quit.install()
        quitController = quit
        let awake = KeepAwakeController(model: self)
        awake.start()
        keepAwake = awake
        let service = ComputerUseService(model: self, database: db)
        service.start()
        computerUse = service
        let approval = CommandApprovalService(model: self, database: db)
        approval.start()
        commandApproval = approval
        devServerManager = DevServerManager(model: self, database: db)
        let island = IslandController(model: self)
        island.install()
        self.island = island
        restoreWorkspaceIfNeeded()
        trackWorkspace()
    }

    // MARK: Settings

    func updateAppBehavior(_ change: (inout AppBehaviorSettings) -> Void) {
        var next = appBehavior
        change(&next)
        guard next != appBehavior else { return }
        appBehavior = next
        setSetting(AppBehaviorSettings.key, next)
    }

    func updateIslandSettings(_ change: (inout IslandSettings) -> Void) {
        var next = islandSettings
        change(&next)
        next.widthScale = IslandSettings.clampScale(next.widthScale)
        next.heightScale = IslandSettings.clampScale(next.heightScale)
        guard next != islandSettings else { return }
        islandSettings = next
        setSetting(IslandSettings.key, next)
    }

    func refreshComputerPermissions() {
        computerPermissions = ComputerUseService.currentPermissions()
    }

    func setComputerUse(_ on: Bool, agentId: String) {
        do {
            try database?.setComputerUse(on, agentId: agentId)
        } catch {
            sendError = error.localizedDescription
        }
    }

    // MARK: Runs

    /// Any run in progress (chats, tasks, routines, channels, workflows).
    var runsActive: Bool { !busyThreads.isEmpty }

    /// A run ended: remember finished work, and clear its computer-use pill and allow prompt.
    func runEnded(threadId: String, agentId: String, messageId: String, status: RunStatus) {
        if let activity = computerActivity[agentId], activity.threadId == nil || activity.threadId == threadId {
            computerActivity[agentId] = nil
        }
        if let prompt = computerAllowPrompts.values.first(where: { $0.threadId == threadId }) {
            computerUse?.answer(runKey: prompt.runKey, allow: false)
        }
        computerLedger.forget(messageId)
        guard status == .done, !sideThreads.values.contains(threadId), !workflowThreads.contains(threadId),
              !isShowing(threadId: threadId, agentId: agentId),
              let message = (try? database?.messages(threadId: threadId))?.first(where: { $0.id == messageId }),
              !message.content.isEmpty else { return }
        let channelId = channelThreads[threadId]
        let work = FinishedWork(messageId: messageId, chatId: channelId ?? agentId, isChannel: channelId != nil,
                                threadId: threadId, text: message.content, at: nowMillis())
        finishedWork.removeAll { $0.chatId == work.chatId || nowMillis() - $0.at > IslandItems.finishedDuration * 2 }
        finishedWork.insert(work, at: 0)
        // Drop it once the island and the dock card are done with it.
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(Int(IslandItems.finishedDuration) + 500))
            self?.finishedWork.removeAll { $0.messageId == messageId }
        }
        dock?.showFinished(work)
    }

    // MARK: Island items

    /// Every agent, channel and waiting workflow approval as the island sees them.
    private var islandChats: [IslandChat] {
        var chats = agents.map { summary in
            IslandChat(id: summary.id, name: summary.agent.name, avatar: summary.agent.avatar, color: summary.agent.color,
                       notifyLevel: summary.agent.notifyLevel, muted: summary.agent.muted)
        }
        for summary in channels {
            chats.append(IslandChat(id: summary.id, isChannel: true, name: summary.channel.name,
                                    avatar: summary.members.first?.avatar ?? "#", color: summary.members.first?.color ?? "#2DD4BF",
                                    muted: summary.channel.muted))
        }
        for approval in waitingApprovals {
            chats.append(IslandChat(id: "workflow:\(approval.workflowId)", name: approval.workflowName, avatar: "⏸"))
        }
        return chats
    }

    var islandInput: IslandItems.Input {
        var working: [IslandSignal] = []
        var seenChannels = Set<String>()
        for (threadId, agentId) in busyThreads {
            let at = runStartedAt[threadId] ?? nowMillis()
            if let channelId = channelThreads[threadId] {
                if seenChannels.insert(channelId).inserted { working.append(IslandSignal(chatId: channelId, at: at)) }
            } else if !sideThreads.values.contains(threadId) {
                working.append(IslandSignal(chatId: agentId, text: currentPlanStep(threadId: threadId) ?? "",
                                            at: at, threadId: threadId))
            }
        }
        var needsYou: [IslandSignal] = []
        var unread: [IslandSignal] = []
        for (agentId, at) in unseenReplies {
            let text = unseenReplyText[agentId] ?? ""
            if NotifyPolicy.endsWithQuestion(text) {
                needsYou.append(IslandSignal(chatId: agentId, text: text, at: at))
            } else {
                unread.append(IslandSignal(chatId: agentId, text: text, at: at))
            }
        }
        for task in needsYouTasks {
            needsYou.append(IslandSignal(chatId: task.agentId, text: task.summary.isEmpty ? task.prompt : task.summary,
                                         at: task.updatedAt, threadId: task.threadId))
        }
        for approval in waitingApprovals {
            needsYou.append(IslandSignal(chatId: "workflow:\(approval.workflowId)", text: approval.message, at: approval.since))
        }
        for request in commandPrompts {
            needsYou.append(IslandSignal(chatId: request.agentId, text: request.summary, at: request.createdAt,
                                         threadId: request.threadId))
        }
        for prompt in computerAllowPrompts.values {
            needsYou.append(IslandSignal(chatId: prompt.agentId, text: String(localized: "Wants to use your computer"),
                                         at: Int64(prompt.askedAt.timeIntervalSince1970 * 1000), threadId: prompt.threadId))
        }
        for summary in channels where summary.isUnread {
            unread.append(IslandSignal(chatId: summary.id, text: summary.lastMessage ?? "", at: summary.lastReplyAt ?? 0))
        }
        let finished = finishedWork.map { IslandSignal(chatId: $0.chatId, text: $0.text, at: $0.at, threadId: $0.threadId) }
        let using = computerActivity.values.map { IslandSignal(chatId: $0.agentId, text: $0.lastAction, at: $0.at,
                                                               threadId: $0.threadId) }
        return IslandItems.Input(chats: islandChats, working: working, needsYou: needsYou, finished: finished,
                                 unread: unread, usingComputer: using)
    }

    /// What the island shows right now.
    var islandItems: [IslandItem] {
        #if DEBUG
        if let forced = debugIslandItems { return forced }
        #endif
        var items = IslandItems.derive(islandInput)
        // Dictation leads while it listens (PRD 7.21).
        if speech.isActive, let key = speech.activeKey {
            items.insert(IslandItem(kind: .listening, chatId: "speech:\(key)", name: speech.activeName ?? "Crewbase",
                                    at: nowMillis()), at: 0)
        }
        return items
    }

    /// True while an agent waits for the person (the dock strip's teal wash).
    var agentAsks: Bool {
        #if DEBUG
        if debugDockWash { return true }
        #endif
        return islandItems.contains { $0.kind == .needsYou || $0.kind == .computerUse }
    }

    /// Opens what an island item is about: its chat in the main window, or the dock's quick chat when the
    /// main window is closed.
    func openIslandItem(_ item: IslandItem) {
        if item.kind == .listening {
            // Back to the composer that listens.
            if speech.activeKey == DictationKeys.dock, let id = dock?.agentId { dock?.open(agentId: id) } else if speech.activeKey != DictationKeys.dock { showMainWindow() }
            return
        }
        if item.chatId.hasPrefix("workflow:") {
            area = .workflows
            showMainWindow()
            return
        }
        if item.isChannel {
            selectChannel(item.chatId)
            area = .agents
            showMainWindow()
            return
        }
        let mainOpen = mainWindow?.isVisible == true
        if !mainOpen, let dock {
            dock.open(agentId: item.chatId, threadId: item.threadId)
            return
        }
        openInMainWindow(agentId: item.chatId, threadId: item.threadId)
    }

    /// The island pill's Stop: stops the run that is using the computer and denies further actions.
    func stopComputerUse(agentId: String) {
        let threads = busyThreads.filter { $0.value == agentId }.map(\.key)
        let activity = computerActivity[agentId]
        for threadId in threads where activity?.threadId == nil || activity?.threadId == threadId { stop(threadId: threadId) }
        computerActivity[agentId] = nil
        for prompt in computerAllowPrompts.values where prompt.agentId == agentId {
            computerUse?.answer(runKey: prompt.runKey, allow: false)
        }
    }

    // MARK: Restore the Last Workspace

    /// Debug automation runs neither restore nor save the workspace.
    static var debugAutomationActive: Bool {
        #if DEBUG
        DebugAutomation.isActive
        #else
        false
        #endif
    }

    var workspaceSnapshot: WorkspaceSnapshot {
        WorkspaceSnapshot(area: area == .settings ? Area.agents.rawValue : area.rawValue, agentId: selectedAgentId,
                          channelId: selectedChannelId,
                          chatWindows: openChatWindows.map { target in
                              switch target {
                              case .agent(let id): "agent:\(id)"
                              case .channel(let id): "channel:\(id)"
                              }
                          }.sorted())
    }

    /// Saves what the main window shows whenever it changes.
    private func trackWorkspace() {
        withObservationTracking {
            _ = workspaceSnapshot
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                if self.workspaceRestored, !Self.debugAutomationActive {
                    self.setSetting(WorkspaceSnapshot.key, self.workspaceSnapshot)
                }
                self.trackWorkspace()
            }
        }
    }

    /// Once agents and channels have loaded, reopens the last area, chat and pop-out windows.
    private func restoreWorkspaceIfNeeded() {
        guard appBehavior.restoreWorkspace, !Self.debugAutomationActive,
              let saved = (try? database?.setting(WorkspaceSnapshot.key, as: WorkspaceSnapshot.self)) ?? nil else {
            workspaceRestored = true
            return
        }
        Task { [weak self] in
            for _ in 0..<50 {
                guard let self else { return }
                if !self.agents.isEmpty { break }
                try? await Task.sleep(for: .milliseconds(100))
            }
            guard let self else { return }
            let snapshot = saved.pruned(agentIds: Set(self.agents.map(\.id)), channelIds: Set(self.channels.map(\.id)))
            if let area = Area(rawValue: snapshot.area), area != .settings { self.area = area }
            if let channelId = snapshot.channelId {
                self.selectChannel(channelId)
            } else if let agentId = snapshot.agentId {
                self.selectAgent(agentId)
            }
            // Give the main window a moment to appear, then reopen pop-out chats that aren't open yet.
            try? await Task.sleep(for: .milliseconds(600))
            for key in snapshot.chatWindows {
                let parts = key.split(separator: ":", maxSplits: 1).map(String.init)
                guard parts.count == 2 else { continue }
                let target: ChatWindowTarget = parts[0] == "agent" ? .agent(parts[1]) : .channel(parts[1])
                if !self.openChatWindows.contains(target) { self.openChatWindowAction?(target) }
            }
            log.info("Restored workspace area=\(snapshot.area, privacy: .public) windows=\(snapshot.chatWindows.count)")
            self.workspaceRestored = true
        }
    }
}
