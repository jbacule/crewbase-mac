import AppKit
import CrewbaseCore

/// Settings › Keyboard Shortcuts (PRD 7.19): the shortcuts that work from any app. Toggle Dock lives in the
/// dock settings (`registerHotKey`); the others are registered here and start unset.
extension AppModel {
    /// Every global shortcut that's set, Toggle Dock included.
    var boundGlobalShortcuts: [GlobalShortcutAction: HotKeySpec] {
        var out: [GlobalShortcutAction: HotKeySpec] = [.toggleDock: dockSettings.hotKey]
        for action in GlobalShortcutAction.allCases where action != .toggleDock {
            if let spec = globalShortcuts[action] { out[action] = spec }
        }
        return out
    }

    func loadGlobalShortcuts() {
        globalShortcuts = (try? database?.setting(GlobalShortcuts.key, as: GlobalShortcuts.self)) ?? GlobalShortcuts()
    }

    /// Registers every saved global shortcut (except Toggle Dock), replacing what was registered.
    func registerGlobalShortcuts() {
        loadGlobalShortcuts()
        for key in globalHotKeys.values { key.unregister() }
        globalHotKeys = [:]
        for action in GlobalShortcutAction.allCases where action != .toggleDock {
            guard let spec = globalShortcuts[action] else {
                globalShortcutStates[action] = nil
                continue
            }
            _ = register(action, spec)
        }
    }

    /// Records a shortcut (nil clears it). Returns false, keeping the old one, when it can't be used.
    @discardableResult
    func setGlobalShortcut(_ action: GlobalShortcutAction, _ spec: HotKeySpec?) -> Bool {
        if action == .toggleDock {
            guard let spec else { return false }
            if let other = ShortcutConflicts.duplicate(spec, for: action, in: boundGlobalShortcuts) {
                hotKeyState.failure = String(localized: "Couldn't use \(spec.display): it's already used for \(other.title). \(dockSettings.hotKey.display) stays.")
                return false
            }
            return setDockHotKey(spec)
        }
        guard let spec else {
            globalHotKeys.removeValue(forKey: action)?.unregister()
            globalShortcuts[action] = nil
            globalShortcutStates[action] = nil
            setSetting(GlobalShortcuts.key, globalShortcuts)
            return true
        }
        guard spec.isValid else { return false }
        if let other = ShortcutConflicts.duplicate(spec, for: action, in: boundGlobalShortcuts) {
            var state = globalShortcutStates[action] ?? HotKeyState()
            state.failure = globalShortcuts[action].map { old in
                String(localized: "Couldn't use \(spec.display): it's already used for \(other.title). \(old.display) stays.")
            } ?? String(localized: "Couldn't use \(spec.display): it's already used for \(other.title).")
            globalShortcutStates[action] = state
            return false
        }
        let previous = globalHotKeys.removeValue(forKey: action)
        previous?.unregister()
        guard register(action, spec) else {
            // Put the old one back.
            if let old = globalShortcuts[action] { _ = register(action, old) }
            globalShortcutStates[action]?.failure = String(localized: "\(spec.display) couldn't be registered. Another app may be using it.")
            return false
        }
        globalShortcuts[action] = spec
        setSetting(GlobalShortcuts.key, globalShortcuts)
        return true
    }

    private func register(_ action: GlobalShortcutAction, _ spec: HotKeySpec) -> Bool {
        let key = GlobalHotKey(keyCode: spec.keyCode, modifiers: spec.modifierFlags) { [weak self] in
            self?.performGlobalShortcut(action)
        }
        log.info("Global shortcut \(action.rawValue, privacy: .public) \(spec.display, privacy: .public) registered=\(key.isRegistered)")
        guard key.isRegistered else {
            key.unregister()
            return false
        }
        globalHotKeys[action] = key
        globalShortcutStates[action] = HotKeyState(registered: true, failure: nil,
                                                   conflict: Self.shortcutWarning(spec))
        return true
    }

    /// A warning for keys that work but may not behave: a macOS shortcut, a Crewbase shortcut, or keys
    /// every app uses.
    static func shortcutWarning(_ spec: HotKeySpec) -> String? {
        if let system = SystemShortcuts.conflict(for: spec) {
            return String(localized: "macOS also uses \(spec.display) for “\(system)”, and it may win.")
        }
        if let app = ShortcutConflicts.inApp(spec) {
            return String(localized: "Crewbase uses \(spec.display) for \(app.title). This shortcut takes it over, even inside Crewbase.")
        }
        if ShortcutConflicts.takesOverAppKeys(spec) {
            return String(localized: "Most apps use \(spec.display) themselves. This shortcut takes it over in every app.")
        }
        return nil
    }

    func performGlobalShortcut(_ action: GlobalShortcutAction) {
        log.info("Global shortcut pressed: \(action.rawValue, privacy: .public)")
        switch action {
        case .toggleDock:
            dock?.toggle()
        case .quickAsk:
            // Always opens (never closes) on the last agent, with the cursor in the composer.
            let id = dock?.agentId ?? selectedAgentId ?? dockAgents.first?.id ?? agents.first?.id
            if let id { dock?.open(agentId: id) }
        case .openCrewbase:
            showMainWindow()
            NSApp.activate()
        case .newCodingChat:
            showMainWindow()
            NSApp.activate()
            let coding = agents.map(\.agent).filter { $0.projectPath != nil }
            let pick = coding.first { $0.id == selectedAgentId } ?? coding.max { ($0.updatedAt) < ($1.updatedAt) }
            if let pick {
                area = .agents
                selectAgent(pick.id)
                mainSheet = .newCodingChat(agentId: pick.id)
            } else {
                // No coding agent yet: the catalog has the Builder template.
                openMarketplace(.agents)
            }
        case .dictate:
            speech.dictateFromAnywhere()
        case .stopAllRuns:
            for threadId in Array(busyThreads.keys) { stop(threadId: threadId) }
            for summary in channels where isChannelBusy(summary.id) { stopChannel(summary.id) }
        }
    }
}

extension GlobalShortcutAction {
    var title: String {
        switch self {
        case .toggleDock: String(localized: "Toggle Dock")
        case .quickAsk: String(localized: "Quick Ask Last Agent")
        case .openCrewbase: String(localized: "Open Crewbase")
        case .newCodingChat: String(localized: "New Coding Chat")
        case .stopAllRuns: String(localized: "Stop All Runs")
        case .dictate: String(localized: "Dictate to Last Agent")
        }
    }

    var help: String {
        switch self {
        case .toggleDock: String(localized: "Opens or closes the dock's quick chat.")
        case .quickAsk: String(localized: "Opens the quick chat on the agent you used last, ready to type.")
        case .openCrewbase: String(localized: "Brings the Crewbase window to the front.")
        case .newCodingChat: String(localized: "Opens New Coding Chat for your coding agent.")
        case .stopAllRuns: String(localized: "Stops every agent that's working.")
        case .dictate: String(localized: "Opens the quick chat on the agent you used last and starts dictating.")
        }
    }
}
