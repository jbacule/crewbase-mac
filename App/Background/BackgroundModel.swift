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
        startScheduler(db)
        startWorkflows(db)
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
            hotKey?.unregister()
        } else if hotKey?.isRegistered != true {
            registerHotKey(dockSettings.hotKey)
        }
    }

    // MARK: Dock data

    /// Pinned agents in dock order (hidden spaces excluded), all of them; the tab shows the first six.
    var pinnedAgents: [Agent] {
        let pinned = visibleAgents.map(\.agent).filter(\.pinnedToDock)
        let byId = Dictionary(uniqueKeysWithValues: pinned.map { ($0.id, $0) })
        return DockOrder.ordered(pinned: pinned.map(\.id), order: dockSettings.order).compactMap { byId[$0] }
    }

    var dockAgents: [Agent] { Array(pinnedAgents.prefix(DockSettings.maxPinned)) }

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

    func moveDockAgent(_ id: String, to index: Int) {
        let ids = DockOrder.move(id, to: index, in: pinnedAgents.map(\.id))
        updateDockSettings { $0.order = ids }
    }

    func setPinned(_ pinned: Bool, agentId: String) {
        guard var agent = agents.first(where: { $0.id == agentId })?.agent else { return }
        agent.pinnedToDock = pinned
        updateAgent(agent)
    }

    // MARK: Replies waiting

    func markSeen(_ agentId: String) {
        if unseenReplies[agentId] != nil { unseenReplies[agentId] = nil }
        // Opening the chat clears Mark Unread.
        if agent(id: agentId)?.markedUnread == true {
            try? database?.setChatFlag(.markedUnread, false, id: agentId, kind: .agent)
        }
    }

    /// True when the person is looking at this thread: in the open dock panel, or in the main window
    /// while it is key.
    func isShowing(threadId: String, agentId: String) -> Bool {
        if let dock, dock.isExpanded, dock.agentId == agentId, dock.threadId == threadId { return true }
        let mainKey = NSApp.isActive && NSApp.keyWindow.map(Self.isMainWindow) == true
        return mainKey && area == .agents && selectedAgentId == agentId && selectedThreadId == threadId
    }

    var needsYouTasks: [TaskRecord] { tasks.filter { $0.status == .needsYou } }

    /// Needs You tasks plus agents with an unseen reply.
    var needsYouCount: Int { needsYouTasks.count + unseenReplies.count + waitingApprovals.count }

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
