import AppKit
import CrewbaseCore
import Foundation

/// Which agents the agents list (and the Library) shows: everything, one space, or Personal.
enum SpaceFilter: Hashable {
    case all
    case personal
    case space(String)

    /// The space new agents go into: a space's id, or nil for Personal (also for All).
    var spaceId: String? {
        if case .space(let id) = self { return id }
        return nil
    }

    func includes(_ agent: Agent) -> Bool {
        switch self {
        case .all: true
        case .personal: agent.spaceId == nil
        case .space(let id): agent.spaceId == id
        }
    }

    var rawValue: String {
        switch self {
        case .all: "all"
        case .personal: "personal"
        case .space(let id): "space:\(id)"
        }
    }

    init(rawValue: String) {
        if rawValue == "personal" {
            self = .personal
        } else if rawValue.hasPrefix("space:") {
            self = .space(String(rawValue.dropFirst(6)))
        } else {
            self = .all
        }
    }

    static func restore() -> SpaceFilter {
        SpaceFilter(rawValue: UserDefaults.standard.string(forKey: "spaceFilter") ?? "all")
    }

    func persist() {
        UserDefaults.standard.set(rawValue, forKey: "spaceFilter")
    }
}

enum InspectorPage: Hashable {
    case main, profile, instructions, memories, skills
    // Phase 11 (PRD 7.3.4)
    case backupModels, chatColor, permissions, folders, advanced, notifyMe
    // Phase 15 (PRD 7.18)
    case code
}

enum MainSheet: Identifiable {
    case moveAgent(agentId: String, toSpace: String?)
    case deleteAgent(String)
    case newSpace
    case deleteFile(LibraryFile)
    /// The routine editor; nil creates a routine.
    case routine(id: String?)
    case deleteRoutine(String)
    case connectApp(AppID, spaceId: String?)
    case disconnectApp(AppConnection)
    /// Every connection of one app (scope, account, date, Disconnect) with Add Account.
    case appAccounts(AppID)
    /// Install a catalog skill, optionally assigning it to an agent.
    case addSkill(slug: String)
    /// View and edit an installed skill; nil creates one.
    case editSkill(id: String?)
    case deleteSkill(String)
    case deleteWorkflow(String)
    /// New Channel; the space defaults to the one the list shows.
    case newChannel(spaceId: String?)
    case deleteChannel(String)
    case deleteChannelHistory(String)
    /// Agent Settings › Advanced › Delete History: the agent's main chat.
    case deleteAgentHistory(String)
    /// Help › Keyboard Shortcuts.
    case keyboardShortcuts
    /// An image or diagram at full size, with zoom and Download (PRD 7.3.6).
    case viewer(ViewerItem)
    /// Send to Channel: an optional note, then Send.
    case sendToChannel(message: ChatMessage, agentId: String, channelId: String)
    /// New Coding Chat (PRD 7.18): project, worktree or checkout, branch and the task.
    case newCodingChat(agentId: String)

    var id: String {
        switch self {
        case let .moveAgent(a, s): "move-\(a)-\(s ?? "personal")"
        case .deleteAgent(let a): "delete-\(a)"
        case .newSpace: "new-space"
        case .newCodingChat(let a): "new-coding-chat-\(a)"
        case .newChannel(let space): "new-channel-\(space ?? "personal")"
        case .deleteChannel(let id): "delete-channel-\(id)"
        case .deleteChannelHistory(let id): "delete-channel-history-\(id)"
        case .deleteAgentHistory(let id): "delete-agent-history-\(id)"
        case .deleteFile(let f): "delete-file-\(f.id)"
        case .routine(let id): "routine-\(id ?? "new")"
        case .deleteRoutine(let id): "delete-routine-\(id)"
        case let .connectApp(app, space): "connect-\(app.rawValue)-\(space ?? "global")"
        case .disconnectApp(let c): "disconnect-\(c.id)"
        case .appAccounts(let app): "app-accounts-\(app.rawValue)"
        case .addSkill(let slug): "add-skill-\(slug)"
        case .editSkill(let id): "edit-skill-\(id ?? "new")"
        case .deleteSkill(let id): "delete-skill-\(id)"
        case .deleteWorkflow(let id): "delete-workflow-\(id)"
        case .keyboardShortcuts: "keyboard-shortcuts"
        case .viewer(let item): "viewer-\(item.id)"
        case let .sendToChannel(message, _, channel): "send-to-channel-\(message.id)-\(channel)"
        }
    }
}

enum LibraryScope: Hashable {
    case all, recent, uploads
    case agent(String)
}

extension AppModel {
    // MARK: Observation

    func observeSpaces(_ db: AppDatabase) {
        Task { [weak self] in
            do {
                for try await spaces in db.observeSpaces() {
                    guard let self else { return }
                    self.spaces = spaces
                    // A deleted or archived space can't stay selected.
                    if case .space(let id) = self.spaceFilter,
                       !spaces.contains(where: { $0.id == id && !$0.archived }) {
                        self.spaceFilter = .all
                    }
                    if let id = self.settingsSpaceId, !spaces.contains(where: { $0.id == id }) {
                        self.settingsSpaceId = spaces.first?.id
                    }
                }
            } catch {
                log.error("Space observation failed: \(error.localizedDescription, privacy: .public)")
            }
        }
        Task { [weak self] in
            do {
                for try await skills in db.observeSkills() { self?.skills = skills }
            } catch {
                log.error("Skill observation failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    // MARK: Spaces

    var activeSpaces: [Space] { spaces.filter { !$0.archived } }

    func space(id: String?) -> Space? {
        guard let id else { return nil }
        return spaces.first { $0.id == id }
    }

    func space(for agent: Agent) -> Space? { space(id: agent.spaceId) }

    /// The color mark shown next to an agent's avatar; nil for Personal.
    func spaceColor(for agent: Agent) -> String? { space(for: agent)?.color }

    /// Agents in non-archived spaces (and Personal).
    var visibleAgents: [AgentSummary] {
        let archived = Set(spaces.filter(\.archived).map(\.id))
        return agents.filter { summary in summary.agent.spaceId.map { !archived.contains($0) } ?? true }
    }

    func agents(inSpace spaceId: String?) -> [AgentSummary] {
        agents.filter { $0.agent.spaceId == spaceId }
    }

    /// Agents in the order the agents list shows them (skipping collapsed sections in "All").
    var agentsInListOrder: [AgentSummary] {
        if spaceFilter == .all {
            let sections: [(String, String?)] = activeSpaces.map { ($0.id, $0.id) } + [("personal", nil)]
            return sections.filter { !collapsedSections.contains($0.0) }.flatMap { agents(inSpace: $0.1) }
        }
        return visibleAgents.filter { spaceFilter.includes($0.agent) }
    }

    /// Next / Previous Agent (⌥⌘↓ / ⌥⌘↑): walks the agents list from the keyboard.
    func selectAdjacentAgent(forward: Bool) {
        let list = agentsInListOrder
        guard !list.isEmpty else { return }
        area = .agents
        let index = list.firstIndex { $0.id == selectedAgentId }
        let next = index.map { min(max($0 + (forward ? 1 : -1), 0), list.count - 1) } ?? 0
        selectAgent(list[next].id)
    }

    @discardableResult
    func createSpace(name: String, color: String? = nil, icon: String = "building.2") -> Space? {
        do {
            return try database?.createSpace(name: name, color: color, icon: icon)
        } catch {
            sendError = error.localizedDescription
            return nil
        }
    }

    func updateSpace(_ space: Space) {
        do {
            try database?.updateSpace(space)
        } catch {
            log.error("Update space failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    func setSpaceArchived(_ archived: Bool, _ space: Space) {
        try? database?.setSpaceArchived(archived, spaceId: space.id)
    }

    func setSpaceDefaultAccount(_ space: Space, provider: ProviderID, accountId: String?) {
        try? database?.setSpaceDefaultAccount(spaceId: space.id, provider: provider, accountId: accountId)
    }

    /// Deletes a space; with `moveAgentsToPersonal`, its agents move to Personal first.
    @discardableResult
    func deleteSpace(_ space: Space, moveAgentsToPersonal: Bool = false) -> String? {
        guard let db = database else { return nil }
        do {
            if moveAgentsToPersonal {
                for summary in agents(inSpace: space.id) {
                    guard !isAgentBusy(summary.id) else { throw SpaceError.agentBusy }
                    try db.moveAgent(id: summary.id, toSpace: nil, claudeConfigDirs: db.claudeConfigDirs())
                }
            }
            let connections = appConnections.filter { $0.spaceId == space.id }
            try db.deleteSpace(id: space.id)
            removeAppSecrets(connections)
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    /// Opens Settings › Spaces at a space.
    func openSpaceSettings(_ spaceId: String?) {
        settingsSpaceId = spaceId ?? settingsSpaceId ?? spaces.first?.id
        openSettings(.spaces)
    }

    // MARK: Agents

    func updateAgent(_ agent: Agent) {
        do {
            try database?.updateAgentProfile(agent)
        } catch {
            sendError = error.localizedDescription
        }
    }

    /// Moves an agent (and its folder) to a space; nil is Personal.
    @discardableResult
    func moveAgent(_ agentId: String, toSpace spaceId: String?) -> String? {
        guard let db = database else { return nil }
        guard !isAgentBusy(agentId) else { return SpaceError.agentBusy.errorDescription }
        do {
            try db.moveAgent(id: agentId, toSpace: spaceId, claudeConfigDirs: db.claudeConfigDirs())
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    func deleteAgent(_ agentId: String) {
        guard let db = database else { return }
        if let queue {
            let threads = busyThreads.filter { $0.value == agentId }.map(\.key)
            Task { for t in threads { await queue.stop(threadId: t) } }
        }
        do {
            try db.deleteAgent(id: agentId)
            pendingAttachments[agentId] = nil
            selectedThreadByAgent[agentId] = nil
            if selectedAgentId == agentId {
                selectedAgentId = visibleAgents.first { $0.id != agentId }?.id
                inspectorOpen = false
            }
        } catch {
            sendError = error.localizedDescription
        }
    }

    // MARK: Memories and skills

    @discardableResult
    func addMemory(agentId: String? = nil, spaceId: String? = nil, text: String) -> String? {
        guard let db = database else { return nil }
        do {
            switch try db.addMemory(agentId: agentId, spaceId: spaceId, text: text) {
            case .saved, .empty: return nil
            case .full(let max): return String(localized: "Memory is full (\(max)). Delete one first.")
            }
        } catch {
            return error.localizedDescription
        }
    }

    func deleteMemory(_ memory: Memory) {
        _ = try? database?.deleteMemory(id: memory.id)
    }

    /// Assigns an installed skill, or installs a catalog skill first.
    func setSkill(slug: String, assigned: Bool, agentId: String) {
        guard let db = database else { return }
        do {
            let skill = try skills.first { $0.slug == slug } ?? db.installCatalogSkill(slug: slug)
            guard let skill else { return }
            try db.setSkillAssigned(assigned, agentId: agentId, skillId: skill.id)
        } catch {
            sendError = error.localizedDescription
        }
    }

    // MARK: Attachments and Library

    func attach(_ urls: [URL], agentId: String? = nil) {
        guard let id = agentId ?? selectedAgentId else { return }
        let files = urls.filter { url in
            var isDir: ObjCBool = false
            return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) && !isDir.boolValue
        }
        var list = pendingAttachments[id] ?? []
        for url in files where !list.contains(url) { list.append(url) }
        pendingAttachments[id] = list
    }

    func removeAttachment(_ url: URL, agentId: String) {
        pendingAttachments[agentId]?.removeAll { $0 == url }
    }

    /// Opens a file picker and adds the chosen files to `agentId`'s next message (the selected agent's when
    /// nil). From the dock's quick chat, clicks in the picker don't close the dock.
    func chooseAttachments(agentId: String? = nil) {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.prompt = String(localized: "Attach")
        let run = { [weak self] in
            if panel.runModal() == .OK { self?.attach(panel.urls, agentId: agentId) }
        }
        guard let dock, dock.isExpanded else { return run() }
        dock.keepingOpen {
            // The dock floats over other apps without making Crewbase active, and a modal picker from an
            // inactive app only bounces the Dock icon. Activate first, but keep the main window where it was
            // (behind the app you're in) so only the picker comes forward.
            if !NSApp.isActive {
                let behind = NSApp.windows.filter { $0.isVisible && !($0 is NSPanel) && $0.level == .normal }
                NSApp.activate()
                behind.forEach { $0.orderBack(nil) }
            }
            run()
        }
    }

    /// The agent uploads go to from the Library: the agent being shown, else the selected agent.
    var libraryUploadAgent: Agent? {
        if case .agent(let id) = libraryScope, let agent = agents.first(where: { $0.id == id })?.agent { return agent }
        return selectedAgent ?? visibleAgents.first?.agent
    }

    func upload(_ urls: [URL], to agent: Agent) {
        do {
            _ = try LibraryScanner.copyIntoUploads(urls.filter { !$0.hasDirectoryPath },
                                                   workspace: URL(fileURLWithPath: agent.workspaceDir))
            refreshLibrary()
        } catch {
            sendError = error.localizedDescription
        }
    }

    func chooseUploads() {
        guard let agent = libraryUploadAgent else { return }
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.prompt = String(localized: "Upload")
        panel.message = String(localized: "Files are copied into \(agent.name)'s uploads folder.")
        if panel.runModal() == .OK { upload(panel.urls, to: agent) }
    }

    func refreshLibrary() {
        let list = agents.map(\.agent)
        Task.detached(priority: .utility) {
            let files = LibraryScanner.scan(agents: list)
            await MainActor.run { [weak self] in
                guard let self, self.libraryFiles != files else { return }
                self.libraryFiles = files
            }
        }
    }

    func trashFile(_ file: LibraryFile) {
        do {
            try FileManager.default.trashItem(at: file.url, resultingItemURL: nil)
        } catch {
            sendError = error.localizedDescription
        }
        if libraryPreview == file { libraryPreview = nil }
        refreshLibrary()
    }

    func openLibrary(agentId: String) {
        libraryScope = .agent(agentId)
        librarySpaceFilter = .all
        area = .library
    }
}
