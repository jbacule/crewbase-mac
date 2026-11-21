import CrewbaseCore
import Foundation
import Observation
import OSLog

enum Area: String, CaseIterable, Identifiable {
    case agents, tasks, schedule, workflows, usage, library, marketplace, settings
    var id: String { rawValue }

    var title: String {
        switch self {
        case .agents: String(localized: "Agents")
        case .tasks: String(localized: "Tasks")
        case .schedule: String(localized: "Schedule")
        case .workflows: String(localized: "Workflows")
        case .usage: String(localized: "Usage")
        case .library: String(localized: "Library")
        case .marketplace: String(localized: "Marketplace")
        case .settings: String(localized: "Settings")
        }
    }

    var symbol: String {
        switch self {
        case .agents: "bubble.left.and.bubble.right"
        case .tasks: "checklist"
        case .schedule: "calendar"
        case .workflows: "point.3.connected.trianglepath.dotted"
        case .usage: "chart.bar"
        case .library: "folder"
        case .marketplace: "square.grid.2x2"
        case .settings: "gearshape"
        }
    }

    static let top: [Area] = [.agents, .tasks, .schedule, .workflows, .usage, .library]
    static let bottom: [Area] = [.marketplace, .settings]
}

/// Text and steps received from the run queue but not yet flushed to the database.
struct LiveReply: Equatable {
    var text = ""
    var steps: [Step] = []
}

let log = Logger(subsystem: "app.crewbase.mac", category: "app")

@MainActor
@Observable
final class AppModel {
    private(set) var database: AppDatabase?
    private(set) var queue: RunQueue?
    let detector: ProviderDetector
    let secrets: any SecretStore
    let signInChecker: SignInChecker
    var launchError: String?

    // Providers and accounts (Settings › Providers, usage rings)
    var accounts: [Account] = []
    var signIn: [String: SignInStatus] = [:] // accountId -> status
    var checkingSignIn = false
    var providerSettings = ProviderSettings()
    var apiKeySaved: [ProviderID: Bool] = [:]
    var testResults: [ProviderID: ConnectionTestState] = [:]
    var settingsSection: SettingsSection = .providers
    var settingsProvider: ProviderID = .claude
    var settingsOpenToken = 0
    /// The dialog shown inside the Settings window.
    var settingsSheet: SettingsSheet?
    /// Usage area filter set by clicking a usage ring.
    var usageAccountId: String?
    #if DEBUG
    var debugPopoverAccountId: String?
    #endif

    var area: Area = .agents
    var agents: [AgentSummary] = []
    // Client spaces (PRD 7.13)
    var spaces: [Space] = []
    var spaceFilter: SpaceFilter = SpaceFilter.restore() {
        didSet { spaceFilter.persist() }
    }
    var collapsedSections: Set<String> = Set(UserDefaults.standard.stringArray(forKey: "collapsedSpaceSections") ?? []) {
        didSet { UserDefaults.standard.set(Array(collapsedSections), forKey: "collapsedSpaceSections") }
    }
    /// Space shown in Settings › Spaces.
    var settingsSpaceId: String?
    var skills: [Skill] = []
    // Agent settings inspector
    var inspectorOpen = false
    var inspectorPage: InspectorPage = .main
    /// The dialog shown over the main window.
    var mainSheet: MainSheet?
    /// Files waiting to be sent with the next message, per agent.
    var pendingAttachments: [String: [URL]] = [:]
    // Library
    var libraryScope: LibraryScope = .all
    var librarySpaceFilter: SpaceFilter = .all
    var libraryFiles: [LibraryFile] = []
    var libraryPreview: LibraryFile?
    var selectedAgentId: String?
    /// The open thread per agent; nil means a new, unsaved chat.
    var selectedThreadByAgent: [String: String] = [:]
    var providers: [ProviderID: ProviderStatus] = [:]

    var busyThreads: [String: String] = [:] // threadId -> agentId
    var live: [String: LiveReply] = [:] // messageId -> reply
    var sendError: String?
    private var deltaCounts: [String: Int] = [:]

    var searchText = "" {
        didSet { scheduleSearch() }
    }
    var searchHits: [SearchHit] = []
    var searchFocusToken = 0
    var composerFocusToken = 0

    private var searchTask: Task<Void, Never>?
    private var started = false

    init() {
        let detector = ProviderDetector()
        self.detector = detector
        self.secrets = KeychainStore()
        self.signInChecker = SignInChecker(detector: detector)
    }

    var selectedAgent: Agent? {
        agents.first { $0.id == selectedAgentId }?.agent
    }

    var selectedThreadId: String? {
        guard let id = selectedAgentId else { return nil }
        return selectedThreadByAgent[id]
    }

    func isAgentBusy(_ agentId: String) -> Bool {
        busyThreads.values.contains(agentId)
    }

    func isThreadBusy(_ threadId: String?) -> Bool {
        guard let threadId else { return false }
        return busyThreads[threadId] != nil
    }

    // MARK: Startup

    func start() {
        guard !started else { return }
        started = true
        do {
            let db = try AppDatabase.openStandard()
            database = db
            let toolServer = Bundle.main.executablePath.map { ToolServerLaunch(executable: $0) }
            let queue = RunQueue(database: db, detector: detector, secrets: secrets, toolServer: toolServer)
            self.queue = queue
            log.info("Database open at \(db.paths.databaseURL.path, privacy: .public)")
            observeAgents(db)
            observeSpaces(db)
            observeAccounts(db)
            listen(queue)
            loadAPIKeyState()
            Task {
                await refreshProviders()
                await refreshSignIns()
            }
            #if DEBUG
            DebugAutomation.run(self)
            #endif
        } catch {
            launchError = error.localizedDescription
            log.error("Database failed to open: \(error.localizedDescription, privacy: .public)")
        }
    }

    func refreshProviders(force: Bool = false) async {
        providers = await detector.detect(force: force)
        for (id, s) in providers.sorted(by: { $0.key.rawValue < $1.key.rawValue }) {
            log.info("Provider \(id.rawValue, privacy: .public): installed=\(s.installed) path=\(s.path ?? "-", privacy: .public) version=\(s.version ?? "-", privacy: .public)")
        }
    }

    private func observeAgents(_ db: AppDatabase) {
        Task { [weak self] in
            do {
                for try await summaries in db.observeAgentSummaries() {
                    guard let self else { return }
                    self.agents = summaries
                    if self.selectedAgentId == nil || !summaries.contains(where: { $0.id == self.selectedAgentId }) {
                        self.selectAgent(summaries.first?.id)
                    }
                }
            } catch {
                log.error("Agent observation failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    private func listen(_ queue: RunQueue) {
        Task { [weak self] in
            let events = await queue.events()
            for await event in events {
                guard let self else { return }
                self.handle(event)
            }
        }
    }

    private func handle(_ event: RunEvent) {
        switch event {
        case let .queued(threadId, agentId):
            busyThreads[threadId] = agentId
        case let .started(threadId, agentId, messageId, _):
            busyThreads[threadId] = agentId
            live[messageId] = LiveReply()
        case let .delta(_, messageId, text):
            live[messageId, default: LiveReply()].text += text
            deltaCounts[messageId, default: 0] += 1
        case let .step(_, messageId, step):
            live[messageId, default: LiveReply()].steps.append(step)
        case let .finished(threadId, _, messageId, status, error):
            busyThreads[threadId] = nil
            let deltas = deltaCounts.removeValue(forKey: messageId) ?? 0
            log.info("Run finished thread=\(threadId, privacy: .public) status=\(status.rawValue, privacy: .public) deltas=\(deltas) error=\(error ?? "-", privacy: .public)")
            // Keep the overlay briefly so the view never falls back to an older flushed copy.
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(2))
                self?.live[messageId] = nil
            }
        }
    }

    // MARK: Selection

    func selectAgent(_ id: String?) {
        selectedAgentId = id
        guard let id, let db = database else { return }
        if selectedThreadByAgent[id] == nil, let latest = try? db.threads(agentId: id).first {
            selectedThreadByAgent[id] = latest.id
        }
        composerFocusToken += 1
    }

    func openThread(_ threadId: String?, agentId: String) {
        area = .agents
        selectedAgentId = agentId
        selectedThreadByAgent[agentId] = threadId
        composerFocusToken += 1
    }

    func newChat() {
        guard let agentId = selectedAgentId else { return }
        area = .agents
        selectedThreadByAgent[agentId] = nil
        composerFocusToken += 1
    }

    /// Creates an agent in `spaceId`, or by default in the space the agents list shows, and opens its
    /// settings.
    @discardableResult
    func createAgent(inSpace spaceId: String?? = nil, name: String = String(localized: "New Agent"),
                     openSettings: Bool = true) -> Agent? {
        guard let db = database else { return nil }
        do {
            let provider = providerSettings.defaultProvider
            let target = spaceId ?? spaceFilter.spaceId
            let agent = try db.createAgent(name: name, provider: provider,
                                           model: providerSettings.defaultModel(provider), spaceId: target)
            selectedAgentId = agent.id
            selectedThreadByAgent[agent.id] = nil
            area = .agents
            if case .space(let id) = spaceFilter, id != target { spaceFilter = .all }
            if spaceFilter == .personal, target != nil { spaceFilter = .all }
            if openSettings {
                inspectorPage = .main
                inspectorOpen = true
            }
            return agent
        } catch {
            sendError = error.localizedDescription
            return nil
        }
    }

    // MARK: Chat

    func send(_ raw: String) {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let db = database, let queue, let agentId = selectedAgentId, let agent = selectedAgent else { return }
        let files = pendingAttachments[agentId] ?? []
        guard !text.isEmpty || !files.isEmpty else { return }
        if text.isEmpty { text = String(localized: "Please take a look at the attached files.") }
        sendError = nil
        do {
            let attachments = try LibraryScanner.copyIntoUploads(files, workspace: URL(fileURLWithPath: agent.workspaceDir))
            pendingAttachments[agentId] = nil
            let threadId: String
            if let existing = selectedThreadId {
                threadId = existing
            } else {
                threadId = try db.createThread(agentId: agentId).id
                selectedThreadByAgent[agentId] = threadId
            }
            if busyThreads[threadId] != nil { return }
            busyThreads[threadId] = agentId
            Task { [weak self] in
                do {
                    try await queue.send(agentId: agentId, threadId: threadId, text: text, attachments: attachments)
                } catch RunQueueError.stopped {
                    // Stopped while queued.
                } catch {
                    self?.sendError = error.localizedDescription
                    self?.busyThreads[threadId] = nil
                }
            }
        } catch {
            sendError = error.localizedDescription
        }
    }

    func stop() {
        guard let threadId = selectedThreadId, let queue else { return }
        Task { await queue.stop(threadId: threadId) }
    }

    func setModel(agentId: String, provider: ProviderID, model: String, effort: String?) {
        guard let db = database else { return }
        do {
            try db.updateAgentModel(agentId: agentId, provider: provider, model: model, effort: effort)
        } catch {
            sendError = error.localizedDescription
        }
    }

    // MARK: Search

    private func scheduleSearch() {
        searchTask?.cancel()
        let query = searchText
        guard let db = database, !query.trimmingCharacters(in: .whitespaces).isEmpty else {
            searchHits = []
            return
        }
        searchTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled else { return }
            let hits = (try? db.search(query)) ?? []
            guard !Task.isCancelled else { return }
            self?.searchHits = hits
        }
    }
}
