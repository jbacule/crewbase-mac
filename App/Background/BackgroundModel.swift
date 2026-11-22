import AppKit
import CrewbaseCore
import Foundation
import ServiceManagement

/// Phase 4: the dock, the menu bar and running with the main window closed.
extension AppModel {
    static let workspaceNameKey = "workspaceName"
    static let defaultWorkspaceName = String(localized: "My Crew")

    /// Loads dock and General settings, starts watching tasks and replies, and installs the dock and the
    /// global hotkey. Never called by the `--mcp-server` process, which returns before any UI starts.
    func startBackground(_ db: AppDatabase) {
        dockSettings = (try? db.setting(DockSettings.key, as: DockSettings.self)) ?? DockSettings()
        workspaceName = (try? db.setting(Self.workspaceNameKey, as: String.self)) ?? ""
        Task { [weak self] in
            do {
                for try await tasks in db.observeTasks() {
                    self?.tasks = tasks
                    self?.updateDockTileBadge()
                }
            } catch {
                log.error("Task observation failed: \(error.localizedDescription, privacy: .public)")
            }
        }
        Task { [weak self] in
            do {
                for try await replies in db.observeRecentReplies(limit: 4) { self?.recentReplies = replies }
            } catch {
                log.error("Reply observation failed: \(error.localizedDescription, privacy: .public)")
            }
        }
        installNotifier()
        let dock = DockController(model: self)
        self.dock = dock
        dock.install()
        registerHotKey(dockSettings.hotKey)
        registerGlobalShortcuts()
        startScheduler(db)
        startWorkflows(db)
        startThisComputer(db)
    }

    // MARK: Dock hotkey

    /// Registers `spec` as the dock's global shortcut, replacing the current one. Returns false (and keeps
    /// the old shortcut) when the system refuses it.
    @discardableResult
    func registerHotKey(_ spec: HotKeySpec) -> Bool {
        let previous = hotKey
        previous?.unregister()
        let next = GlobalHotKey(keyCode: spec.keyCode, modifiers: spec.modifierFlags) { [weak self] in
            self?.dock?.toggle()
        }
        let conflict = SystemShortcuts.conflict(for: spec)
        log.info("Global hotkey \(spec.display, privacy: .public) registered=\(next.isRegistered) status=\(next.status) conflict=\(conflict ?? "-", privacy: .public)")
        if next.isRegistered {
            hotKey = next
            hotKeyState = HotKeyState(registered: true, failure: nil, conflict: conflict)
            return true
        }
        next.unregister()
        // Put the old shortcut back, if there was one.
        if let previous, let old = previous.spec {
            hotKey = GlobalHotKey(keyCode: old.keyCode, modifiers: old.modifierFlags) { [weak self] in self?.dock?.toggle() }
        } else {
            hotKey = nil
        }
        hotKeyState = HotKeyState(registered: hotKey?.isRegistered == true,
                                  failure: String(localized: "\(spec.display) couldn't be registered. Another app may be using it."),
                                  conflict: conflict)
        return false
    }

    /// Records a new dock shortcut from Settings › Dock: saved only when it registers.
    @discardableResult
    func setDockHotKey(_ spec: HotKeySpec) -> Bool {
        guard spec.isValid else { return false }
        guard registerHotKey(spec) else { return false }
        updateDockSettings { $0.hotKey = spec }
        return true
    }

    /// Lets the shortcut recorder see the current combination instead of the dock toggling.
    func suspendHotKey(_ suspended: Bool) {
        if suspended {
            // A new recording starts fresh: the last attempt's error goes.
            hotKeyState.failure = nil
            for action in globalShortcutStates.keys { globalShortcutStates[action]?.failure = nil }
            hotKey?.unregister()
            for key in globalHotKeys.values { key.unregister() }
            globalHotKeys = [:]
        } else {
            if hotKey?.isRegistered != true { registerHotKey(dockSettings.hotKey) }
            registerGlobalShortcuts()
        }
    }

    // MARK: Dock data

    /// The chats on the dock in order, resolved (hidden and deleted ones dropped).
    var onDockEntries: [DockEntry] {
        let agentsById = Dictionary(uniqueKeysWithValues: visibleAgents.map { ($0.id, $0.agent) })
        let channelsById = Dictionary(uniqueKeysWithValues: channels.map { ($0.id, $0) })
        return dockItems.compactMap { ref in
            switch ref.kind {
            case .agent: agentsById[ref.id].map(DockEntry.agent)
            case .channel: channelsById[ref.id].flatMap { $0.channel.hidden || pendingDeletes[$0.id] != nil ? nil : .channel($0) }
            }
        }
    }

    /// What the tab shows: the first six chats on the dock, then chats with news (Show Agents with New
    /// Messages).
    var dockEntries: (pinned: [DockEntry], extra: [DockEntry]) {
        let all = onDockEntries
        let byRef = Dictionary(all.map { ($0.ref, $0) }, uniquingKeysWith: { first, _ in first })
        let attention = dockAttention
        let roster = DockRoster.visible(onDock: all.map(\.ref), attention: attention.map(\.ref),
                                        showAttention: dockSettings.showAttention)
        let attentionByRef = Dictionary(attention.map { ($0.ref, $0) }, uniquingKeysWith: { first, _ in first })
        return (roster.pinned.compactMap { byRef[$0] }, roster.extra.compactMap { attentionByRef[$0] })
    }

    /// Chats with an unread reply or waiting for the person, newest first.
    var dockAttention: [DockEntry] {
        var out: [(DockEntry, Int64)] = []
        for summary in visibleAgents where !summary.agent.muted {
            let agent = summary.agent
            if let at = unseenReplies[agent.id] { out.append((.agent(agent), at)) } else if agent.markedUnread {
                out.append((.agent(agent), summary.lastAt ?? 0))
            } else if let task = needsYouTasks.first(where: { $0.agentId == agent.id }) {
                out.append((.agent(agent), task.updatedAt))
            } else if computerAllowPrompts.values.contains(where: { $0.agentId == agent.id }) {
                out.append((.agent(agent), nowMillis()))
            } else if let request = commandPrompts.first(where: { $0.agentId == agent.id }) {
                out.append((.agent(agent), request.createdAt))
            }
        }
        for summary in channels where summary.isUnread && !summary.channel.hidden && !summary.channel.muted
            && pendingDeletes[summary.id] == nil {
            out.append((.channel(summary), summary.lastReplyAt ?? 0))
        }
        return out.sorted { $0.1 > $1.1 }.map(\.0)
    }

    /// Agents on the dock (channels left out), for the hotkey's default.
    var dockAgents: [Agent] {
        dockEntries.pinned.compactMap { if case .agent(let agent) = $0 { agent } else { nil } }
    }

    /// Agents the dock's "+" offers: those in the agents list's current space filter.
    var dockPickerAgents: [Agent] {
        visibleAgents.map(\.agent).filter { spaceFilter.includes($0) }
    }

    func updateDockSettings(_ change: (inout DockSettings) -> Void) {
        var next = dockSettings
        change(&next)
        guard next != dockSettings else { return }
        dockSettings = next
        setSetting(DockSettings.key, next)
    }

    func isOnDock(_ ref: DockItemRef) -> Bool { dockItems.contains(ref) }

    /// Agents on the Dock's toggle (and the inspector's Show on the Dock).
    func setOnDock(_ ref: DockItemRef, _ on: Bool) {
        var next = dockItems
        if on { if !next.contains(ref) { next.append(ref) } } else { next.removeAll { $0 == ref } }
        saveDockItems(next)
    }

    /// Moves a chat to `index` of the Agents on the Dock list as shown (hidden or deleted chats left out).
    func moveDockItem(_ ref: DockItemRef, to index: Int) {
        saveDockItems(DockRoster.move(ref, toVisibleIndex: index, in: dockItems, visible: onDockEntries.map(\.ref)))
    }

    func saveDockItems(_ items: [DockItemRef]) {
        guard items != dockItems else { return }
        dockItems = items
        do {
            try database?.setDockItems(items)
        } catch {
            log.error("Saving the dock list failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    func setPinned(_ pinned: Bool, agentId: String) {
        setOnDock(.agent(agentId), pinned)
    }

    // MARK: Replies waiting

    func markSeen(_ agentId: String) {
        if unseenReplies[agentId] != nil { unseenReplies[agentId] = nil }
        if unseenReplyText[agentId] != nil { unseenReplyText[agentId] = nil }
        // The island's Done pill is about this chat: it has been seen.
        if finishedWork.contains(where: { $0.chatId == agentId }) { finishedWork.removeAll { $0.chatId == agentId } }
        // Opening the chat clears Mark Unread.
        if agent(id: agentId)?.markedUnread == true {
            try? database?.setChatFlag(.markedUnread, false, id: agentId, kind: .agent)
        }
    }

    /// True when the person is looking at this thread: in the open dock panel, or in the main window
    /// while it is key.
    func isShowing(threadId: String, agentId: String) -> Bool {
        if let dock, dock.shownAgentId == agentId, dock.threadId == threadId { return true }
        let mainKey = NSApp.isActive && NSApp.keyWindow.map(Self.isMainWindow) == true
        return mainKey && area == .agents && selectedAgentId == agentId && selectedThreadId == threadId
    }

    var needsYouTasks: [TaskRecord] { tasks.filter { $0.status == .needsYou } }

    /// Needs You tasks plus agents with an unseen reply.
    var needsYouCount: Int { needsYouTasks.count + unseenReplies.count + waitingApprovals.count + commandPrompts.count }

    /// Agents with a run in progress, in agents-list order.
    var runningAgents: [Agent] {
        let busy = Set(busyThreads.values)
        return agents.map(\.agent).filter { busy.contains($0.id) }
    }

    func agent(id: String) -> Agent? { agents.first { $0.id == id }?.agent }

    // MARK: Main window

    static func isMainWindow(_ window: NSWindow) -> Bool {
        window.identifier?.rawValue.hasPrefix("main") == true
    }

    var mainWindow: NSWindow? { NSApp.windows.first(where: Self.isMainWindow) }

    /// Shows the main window, reopening it if it was closed, and brings the app forward.
    func showMainWindow() {
        NSApp.activate()
        if let window = mainWindow, window.isVisible || window.isMiniaturized {
            window.deminiaturize(nil)
            window.makeKeyAndOrderFront(nil)
        } else if let open = openMainWindowAction {
            open()
        } else {
            mainWindow?.makeKeyAndOrderFront(nil)
        }
    }

    /// Help › Keyboard Shortcuts: the shortcuts sheet over the main window.
    func showKeyboardShortcuts() {
        showMainWindow()
        mainSheet = .keyboardShortcuts
    }

    func showAbout() {
        NSApp.activate()
        openAboutAction?()
    }

    /// Opens a thread (nil for a new chat) in the main window.
    func openInMainWindow(agentId: String, threadId: String?) {
        openThread(threadId, agentId: agentId)
        showMainWindow()
    }

    // MARK: General settings

    func setWorkspaceName(_ name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        workspaceName = trimmed
        setSetting(Self.workspaceNameKey, trimmed)
    }

    var displayWorkspaceName: String { workspaceName.isEmpty ? Self.defaultWorkspaceName : workspaceName }
}

/// Launch at login through `SMAppService.mainApp`.
enum LoginItem {
    static var status: SMAppService.Status { SMAppService.mainApp.status }

    /// On when registered, or registered and waiting for approval in System Settings › Login Items.
    static var isOn: Bool { status == .enabled || status == .requiresApproval }

    static var needsApproval: Bool { status == .requiresApproval }

    /// Registers or unregisters the app; returns an error message on failure.
    @discardableResult
    static func set(_ on: Bool) -> String? {
        do {
            if on {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    static var statusName: String {
        switch status {
        case .enabled: "enabled"
        case .notRegistered: "notRegistered"
        case .requiresApproval: "requiresApproval"
        case .notFound: "notFound"
        @unknown default: "unknown"
        }
    }
}
