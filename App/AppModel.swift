import CrewbaseCore
import CrewbaseSpeech
import CrewbaseWhisper
import Foundation
import SwiftUI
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

/// Text, steps and plan received from the run queue but not yet flushed to the database.
struct LiveReply: Equatable {
    var text = ""
    var steps: [Step] = []
    var plan: [PlanItem]?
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
    /// Settings shows as a panel over the main window, like a large dialog.
    var settingsOpen = false
    /// The dialog shown inside Settings.
    var settingsSheet: SettingsSheet?
    #if DEBUG
    /// A chat row whose menu opens without a click (debug automation).
    var debugRowMenuId: String?
    #endif
    /// Usage area filter set by clicking a usage ring.
    var usageAccountId: String?
    #if DEBUG
    var debugPopoverAccountId: String?
    /// A synthetic token the next Connect sheet fills in and submits (debug automation).
    @ObservationIgnored var debugConnectToken: String?
    /// Text the Skills page's search field starts with (debug automation).
    @ObservationIgnored var debugSkillSearch: String?
    #endif

    var area: Area = .agents
    var agents: [AgentSummary] = []
    // Spaces (PRD 7.13)
    var spaces: [Space] = []
    var spaceFilter: SpaceFilter = SpaceFilter.restore() {
        didSet {
            spaceFilter.persist()
            // Tasks and Schedule follow the agents list's choice until picked there.
            tasksSpaceOverride = nil
            scheduleSpaceOverride = nil
            usageSpaceOverride = nil
            workflowsSpaceOverride = nil
        }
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
    var selectedAgentId: String? {
        didSet { if selectedAgentId != nil { selectedChannelId = nil } }
    }
    /// The side thread shown per agent; nil shows the agent's main chat (or its draft thread). Saved, so
    /// each agent reopens on the thread last viewed.
    var selectedThreadByAgent: [String: String] = ChatSelectionStore.restoreThreads() {
        didSet { ChatSelectionStore.saveThreads(selectedThreadByAgent) }
    }
    /// Agents showing a draft "New Thread" tab: nothing is saved until the first message is sent.
    var draftThreadAgents: Set<String> = []
    /// Each agent's main chat (its first chat thread), once known.
    var mainThreadByAgent: [String: String] = [:]
    /// Where the "NEW" divider goes when a chat opened with unseen replies: replies after this time.
    var newDividerAfter: [String: Int64] = [:]
    @ObservationIgnored var lastViewedAt: [String: Int64] = [:]

    // Chat list (PRD 7.3.1) and channels (7.3.3)
    var channels: [ChannelSummary] = []
    var selectedChannelId: String? {
        didSet { if selectedChannelId != nil { selectedAgentId = nil } }
    }
    var chatFilter: ChatListFilter = ChatSelectionStore.restoreFilter() {
        didSet { ChatSelectionStore.saveFilter(chatFilter) }
    }
    var chatSort: ChatListSort = ChatSelectionStore.restoreSort() {
        didSet { ChatSelectionStore.saveSort(chatSort) }
    }
    var filterPopoverOpen = false
    var newMenuOpen = false
    var hiddenSectionOpen = false
    /// A chat row being dragged (Manual sort and Drag Here to Pin).
    var draggingChatId: String?
    var toast: CBToastMessage?
    /// Agents and channels deleted but still undoable: hidden now, deleted when the toast ends or the app quits.
    var pendingDeletes: [String: ChatListEntry.Kind] = [:]
    /// Chats open in their own window (Open in New Window).
    var openChatWindows: Set<ChatWindowTarget> = []
    var channelInspectorOpen = false
    var channelInspectorPage: ChannelInspectorPage = .main
    /// Channel thread id → channel id, for the per-member "Working…" rows.
    var channelThreads: [String: String] = [:]
    /// Channels with a send in progress (routing through the lead, members running).
    var channelSending: Set<String> = []
    @ObservationIgnored var channelSendTasks: [String: Task<Void, Never>] = [:]
    /// The agent message the channel composer replies to.
    var channelReplyTo: [String: ChannelReplyRef] = [:]
    var channelError: String?
    var providers: [ProviderID: ProviderStatus] = [:]

    var busyThreads: [String: String] = [:] // threadId -> agentId
    /// Messages sent during a run in Queue mode, waiting for the thread (thread id → texts, in order).
    /// Messages waiting for a busy thread (PRD 7.3.4, 7.25), by thread id.
    var queuedMessages: [String: [QueuedMessage]] = [:]
    /// Messages waiting for a busy channel, by channel id.
    var queuedChannelMessages: [String: [QueuedMessage]] = [:]
    /// Threads and channels a Send Now is stopping and resuming; the queue waits for them.
    var steeringThreads: Set<String> = []
    /// Threads whose next run `startSend` is starting, until that run ends; the queue waits for them.
    var startingThreads: Set<String> = []
    var steeringChannels: Set<String> = []
    /// Settings › Agent Defaults › While Working.
    var whileWorkingDefault: WhileWorking = .queue
    var live: [String: LiveReply] = [:] // messageId -> reply
    /// The plan of each running thread, for the coding bar, the dock and the island.
    var livePlans: [String: [PlanItem]] = [:] // threadId -> plan
    /// Suggested next prompts (PRD 7.24) by composer key (`NextPromptKey`), until used or dismissed.
    var nextPrompts: [String: NextPromptState] = [:]
    var nextPromptSettings = NextPromptSettings()

    // Rich messages (PRD 7.3.6)
    /// The message the composer replies to, per agent (only while that thread shows).
    var replyTo: [String: ChatReplyTarget] = [:]
    /// The right-side pane per agent: preview tabs and Side Question.
    var sidePanes: [String: SidePaneState] = [:]
    /// Chat thread id → its Side Question thread.
    var sideThreads: [String: String] = [:]
    /// Side Question thread id → the latest chat message it has been told about.
    @ObservationIgnored var sideSeenUpTo: [String: Int64] = [:]
    /// A message to scroll to (Pinned Messages), with a token so the same one can be picked again.
    var scrollTarget: (messageId: String, token: Int)?
    /// Where the scrolled-to message lands (center for Pinned Messages).
    @ObservationIgnored var scrollAnchor: UnitPoint = .center
    #if DEBUG
    /// Debug automation: a message whose action menu shows ("<message id>|menu|react|channel").
    var debugMessageMenu: String?
    var debugPlusMenu = false
    var debugPinnedMenu = false
    var debugSkillPicker = false
    #endif
    var sendError: String?
    private var deltaCounts: [String: Int] = [:]

    var searchText = "" {
        didSet { scheduleSearch() }
    }
    var searchHits: [SearchHit] = []
    var searchFocusToken = 0
    var composerFocusToken = 0

    // Dock and background (Phase 4)
    var dockSettings = DockSettings()
    var workspaceName = ""
    /// Background tasks, newest first.
    var tasks: [TaskRecord] = []
    var recentReplies: [RecentReply] = []
    /// Agents with a reply that finished while nobody was looking (agent id → time).
    var unseenReplies: [String: Int64] = [:]
    @ObservationIgnored var dock: DockController?
    @ObservationIgnored var hotKey: GlobalHotKey?
    /// Opens (or brings back) the main window; set by the first scene that appears.
    @ObservationIgnored var openMainWindowAction: (() -> Void)?
    /// Opens a chat in its own window (set with `openMainWindowAction`).
    @ObservationIgnored var openChatWindowAction: ((ChatWindowTarget) -> Void)?
    /// Opens the About window (set with `openMainWindowAction`).
    @ObservationIgnored var openAboutAction: (() -> Void)?
    @ObservationIgnored var taskByThread: [String: String] = [:]

    // Tasks and Schedule (Phase 5)
    var routines: [RoutineInfo] = []
    /// The routine that runs next, for the menu bar.
    var upcomingRoutine: UpcomingRoutine?
    /// Routines with a run in progress.
    var runningRoutineIds: Set<String> = []
    var tasksSpaceOverride: SpaceFilter?
    var scheduleSpaceOverride: SpaceFilter?
    /// Schedule shows only this agent's routines (from the agent inspector's Routines row).
    var scheduleAgentId: String?
    /// Any day in the month the Schedule calendar shows.
    var scheduleMonth = Date()
    var hotKeyState = HotKeyState()
    @ObservationIgnored var notifier: Notifier?
    @ObservationIgnored var schedulerTask: Task<Void, Never>?
    /// Routine run threads: their replies show as notes, not as unseen replies.
    @ObservationIgnored var routineThreads: Set<String> = []

    // Usage (Phase 6)
    var usageSpaceOverride: SpaceFilter?
    var usageAgentId: String?
    var usageMetric: UsageMetric = .cost
    var usageDays = 30
    var usageDimension: UsageDimension = .model
    var usageReport: UsageReport?
    var usageError: String?
    @ObservationIgnored var usageGeneration = 0
    #if DEBUG
    /// Day key (`yyyy-MM-dd`) whose chart tooltip shows without hovering, for snapshots.
    var debugUsageHoverDay: String?
    #endif

    // Marketplace and Vault (Phase 7)
    var marketplacePage: MarketplacePage = .apps
    var appConnections: [AppConnection] = []
    var vaultItems: [VaultItem] = []
    var skillAgentCounts: [String: Int] = [:]
    /// Gmail sign-ins waiting for the browser, keyed by connection scope.
    @ObservationIgnored var gmailSignIns: [String: Task<Void, Never>] = [:]

    // Workflows (Phase 8)
    var workflows: [WorkflowSummary] = []
    /// Runs waiting on Approve or Reject, newest first (menu bar, notifications, rail badge).
    var waitingApprovals: [WaitingApproval] = []
    /// The open workflow editor; nil shows the workflows list.
    var workflowEditor: WorkflowEditor?
    var workflowsSpaceOverride: SpaceFilter?
    var webhookState: WebhookServer.State = .stopped
    /// Runs whose engine walk is in progress in this process.
    var activeWorkflowRuns: Set<String> = []
    @ObservationIgnored var workflowEngine: WorkflowEngine?
    @ObservationIgnored var webhookServer: WebhookServer?
    /// Agent-step threads: their replies show in the run log, not as unseen replies.
    @ObservationIgnored var workflowThreads: Set<String> = []

    // This Computer (Phase 13, PRD 7.16)
    var appBehavior = AppBehaviorSettings()
    var islandSettings = IslandSettings()
    /// Agents on the Dock, in order (agents and channels).
    var dockItems: [DockItemRef] = []
    var computerPermissions = ComputerPermissions(screenRecording: false, accessibility: false)
    /// Allow prompts showing in chats (run reply message id → prompt).
    var computerAllowPrompts: [String: ComputerAllowPrompt] = [:]
    /// Commands Developer agents wait to run until the person allows them (PRD 7.18), oldest first.
    var commandPrompts: [CommandRequest] = []
    @ObservationIgnored var commandApproval: CommandApprovalService?
    /// Shortcuts that work from any app besides Toggle Dock (Settings › Keyboard Shortcuts).
    var globalShortcuts = GlobalShortcuts()
    var globalShortcutStates: [GlobalShortcutAction: HotKeyState] = [:]
    @ObservationIgnored var globalHotKeys: [GlobalShortcutAction: GlobalHotKey] = [:]
    /// Coding chats' dev servers (thread id → server).
    var devServers: [String: DevServerInfo] = [:]
    @ObservationIgnored var devServerManager: DevServerManager?
    /// Agents operating the computer right now (agent id → activity), for the island's pill.
    var computerActivity: [String: ComputerActivity] = [:]
    /// Replies that just finished, for the island and the dock's finished-work card (newest first).
    var finishedWork: [FinishedWork] = []
    /// The latest reply text per agent with an unseen reply, to tell questions from plain replies.
    var unseenReplyText: [String: String] = [:]
    /// When each running thread started.
    var runStartedAt: [String: Int64] = [:]
    var keepAwakeReason: KeepAwakePolicy.Reason?
    #if DEBUG
    /// Island items forced by debug automation (shown instead of the derived ones).
    var debugIslandItems: [IslandItem]?
    var debugIslandExpanded = false
    /// Forces the dock's hidden strip and its wash.
    var debugDockWash = false
    #endif
    @ObservationIgnored var computerUse: ComputerUseService?
    // Crewbase Mobile (PRD 7.20)
    var mobile = MobileUIState()
    @ObservationIgnored var mobileBridge: MobileBridge?
    /// Check for Updates and the update banner (PRD 7.22).
    let updates = UpdatesModel()
    /// Speech to text in the composers (PRD 7.21).
    @ObservationIgnored lazy var speech = SpeechModel(model: self)
    @ObservationIgnored var island: IslandController?
    @ObservationIgnored var quitController: QuitController?
    @ObservationIgnored var keepAwake: KeepAwakeController?
    @ObservationIgnored var computerLedger = ComputerAllowLedger()
    /// Restore the Last Workspace has run (until then nothing is saved over the last snapshot).
    @ObservationIgnored var workspaceRestored = false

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
        return threadId(for: id)
    }

    /// The thread an agent's chat shows: nil for a draft (or a main chat not started yet).
    func threadId(for agentId: String) -> String? {
        if draftThreadAgents.contains(agentId) { return nil }
        return selectedThreadByAgent[agentId] ?? mainThreadByAgent[agentId]
    }

    /// True while the agent shows a side thread or a draft (not its main chat).
    func isOnSideThread(_ agentId: String) -> Bool {
        draftThreadAgents.contains(agentId) || selectedThreadByAgent[agentId] != nil
    }

    func isAgentBusy(_ agentId: String) -> Bool {
        busyThreads.values.contains(agentId)
    }

    /// The plan step a running thread is on, as "Running the tests · 2 of 5".
    func currentPlanStep(threadId: String) -> String? {
        guard busyThreads[threadId] != nil, let plan = livePlans[threadId], let item = plan.currentItem else { return nil }
        return "\(item.label(working: true)) · \(plan.completedCount + 1) of \(plan.count)"
    }

    /// The plan step of the agent's running thread, if one keeps a plan.
    func currentPlanStep(agentId: String) -> String? {
        busyThreads.filter { $0.value == agentId }.keys.sorted().lazy.compactMap { self.currentPlanStep(threadId: $0) }.first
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
            // Side Question threads live only while their pane tab is open.
            _ = try? db.deleteSideThreads()
            let toolServer = Bundle.main.executablePath.map { ToolServerLaunch(executable: $0) }
            let maxRuns = (try? db.setting(SettingKey.maxConcurrentRuns, as: Int.self)).flatMap { $0 } ?? 0
            let whisper = WhisperEngine(modelsDir: SpeechSettings.modelsDir(db.paths))
            let queue = RunQueue(database: db, detector: detector, secrets: secrets, maxConcurrent: maxRuns,
                                 toolServer: toolServer, transcriber: SettingsTranscriber(database: db, whisper: whisper),
                                 suggestsNextPrompts: true)
            self.queue = queue
            loadNextPromptSettings(db)
            speech.load(db, whisper: whisper)
            log.info("Database open at \(db.paths.databaseURL.path, privacy: .public)")
            observeAgents(db)
            observeChannels(db)
            observeSpaces(db)
            observeAccounts(db)
            observeMarketplace(db)
            listen(queue)
            loadAPIKeyState()
            startBackground(db)
            mobileBridge = MobileBridge(model: self, database: db)
            mobileBridge?.start()
            updates.start()
            loadWhileWorkingDefault()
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
        mobileBridge?.runEvent(event)
        switch event {
        case let .queued(threadId, agentId):
            busyThreads[threadId] = agentId
            clearNextPrompt(threadId: threadId)
        case let .started(threadId, agentId, messageId, _):
            busyThreads[threadId] = agentId
            clearNextPrompt(threadId: threadId)
            runStartedAt[threadId] = nowMillis()
            live[messageId] = LiveReply()
            livePlans[threadId] = nil
            if let taskId = taskByThread[threadId] { try? database?.updateTask(id: taskId, status: .working) }
        case let .delta(_, messageId, text):
            live[messageId, default: LiveReply()].text += text
            deltaCounts[messageId, default: 0] += 1
        case let .step(_, messageId, step):
            live[messageId, default: LiveReply()].steps.append(step)
        case let .plan(threadId, messageId, items):
            live[messageId, default: LiveReply()].plan = items
            livePlans[threadId] = items
        case let .suggestion(threadId, messageId, text):
            nextPrompts[NextPromptKey.thread(threadId)] = NextPromptState(messageId: messageId, text: text)
        case let .inputDelivered(threadId, inputId, previous, messageId):
            // Send Now was read (PRD 7.25): the reply so far is final in the database; the run goes on in
            // `messageId`.
            queuedInputRead(threadId: threadId, inputId: inputId)
            if previous != messageId {
                live[messageId] = LiveReply()
                live[previous] = nil
                deltaCounts[messageId] = deltaCounts.removeValue(forKey: previous)
            }
            log.info("Send Now read thread=\(threadId, privacy: .public) input=\(inputId, privacy: .public)")
        case let .finished(threadId, agentId, messageId, status, error):
            busyThreads[threadId] = nil
            runStartedAt[threadId] = nil
            livePlans[threadId] = nil
            runEnded(threadId: threadId, agentId: agentId, messageId: messageId, status: status)
            if let channelId = channelThreads[threadId] { sendNextChannelQueued(channelId) }
            // Send Now inputs the run never read go back in line, also after runs `startSend` didn't start.
            if queuedMessages[threadId]?.contains(where: \.sending) == true {
                settleQueuedInputs(threadId: threadId, read: [])
                if !startingThreads.contains(threadId) {
                    sendNextQueued(threadId: threadId, agentId: agentId) { [weak self] in self?.sendError = $0 }
                }
            }
            if status == .done, let reply = (try? database?.messages(threadId: threadId))?.first(where: { $0.id == messageId }) {
                speech.replyFinished(agentId: agentId, text: reply.content)
            }
            if status == .done, taskByThread[threadId] == nil, !routineThreads.contains(threadId),
               !sideThreads.values.contains(threadId),
               !workflowThreads.contains(threadId), channelThreads[threadId] == nil,
               !isShowing(threadId: threadId, agentId: agentId) {
                unseenReplies[agentId] = nowMillis()
                unseenReplyText[agentId] = (try? database?.messages(threadId: threadId))?
                    .first(where: { $0.id == messageId })?.content ?? ""
                // The reply is flushed by now; Notify Me decides whether it posts.
                notifyReply(threadId: threadId, agentId: agentId, messageId: messageId)
            }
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
        if let previous = selectedAgentId, previous != id { lastViewedAt[previous] = nowMillis() }
        if let id, isAgentUnread(id) { newDividerAfter[id] = lastViewedAt[id] ?? 0 } else if let id { newDividerAfter[id] = nil }
        selectedAgentId = id
        if let id { markSeen(id) }
        guard let id, let db = database else { return }
        refreshMainThread(id)
        // A saved side thread that no longer exists falls back to the main chat.
        if let side = selectedThreadByAgent[id], (try? db.thread(id: side)) == nil {
            selectedThreadByAgent[id] = nil
        }
        composerFocusToken += 1
    }

    /// Opening a finished task's chat, in the main window or the dock, marks it done (PRD 7.5).
    func markTaskOpened(threadId: String?) {
        guard let threadId, let task = tasks.first(where: { $0.threadId == threadId }),
              task.status.opened != task.status else { return }
        try? database?.markTaskOpened(id: task.id)
    }

    func refreshMainThread(_ agentId: String) {
        if let main = try? database?.mainThread(agentId: agentId) { mainThreadByAgent[agentId] = main.id }
    }

    /// Opens a thread: the main chat, or a side thread as a tab (focusing its tab if already open).
    func openThread(_ threadId: String?, agentId: String) {
        markSeen(agentId)
        markTaskOpened(threadId: threadId)
        area = .agents
        if selectedAgentId != agentId { selectAgent(agentId) }
        draftThreadAgents.remove(agentId)
        refreshMainThread(agentId)
        if let threadId, threadId != mainThreadByAgent[agentId] {
            selectedThreadByAgent[agentId] = threadId
            try? database?.addOpenTab(agentId: agentId, threadId: threadId)
        } else {
            selectedThreadByAgent[agentId] = nil
        }
        composerFocusToken += 1
    }

    /// ⌘T / "+": a draft "New Thread" tab. ⌘N does the same.
    func newChat() {
        guard let agentId = selectedAgentId else { return }
        newThread(agentId: agentId)
    }

    func newThread(agentId: String) {
        area = .agents
        if selectedAgentId != agentId { selectAgent(agentId) }
        draftThreadAgents.insert(agentId)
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

    /// Sends from the main window's composer to the selected agent and thread.
    func send(_ raw: String) {
        guard let agentId = selectedAgentId else { return }
        send(raw, agentId: agentId)
    }

    /// Sends from a chat view to the thread the agent shows (a draft or unstarted main chat is created).
    func send(_ raw: String, agentId: String) {
        sendError = nil
        _ = send(raw, agentId: agentId, threadId: threadId(for: agentId), onError: { [weak self] in
            self?.sendError = $0
        })
    }

    /// A thread was just created by a first send: the agent's main chat if it had none, else a side
    /// thread that opens as a tab in place of the draft.
    private func threadCreated(_ threadId: String, agentId: String) {
        refreshMainThread(agentId)
        draftThreadAgents.remove(agentId)
        if mainThreadByAgent[agentId] != threadId {
            selectedThreadByAgent[agentId] = threadId
            try? database?.addOpenTab(agentId: agentId, threadId: threadId)
        }
    }

    /// Sends a message to any agent, in `threadId` or a new chat. Returns the thread used, or nil when
    /// nothing was sent.
    @discardableResult
    func send(_ raw: String, agentId: String, threadId: String?, kind: MessageKind? = nil, now: Bool = false,
              onError: @escaping @MainActor (String) -> Void) -> String? {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let db = database, let queue,
              let agent = agents.first(where: { $0.id == agentId })?.agent else { return nil }
        let files = kind == nil ? pendingAttachments[agentId] ?? [] : []
        guard !text.isEmpty || !files.isEmpty else { return nil }
        if text.isEmpty { text = String(localized: "Please take a look at the attached files.") }
        // Reply and `$skill` picks shape the prompt only (PRD 7.3.6).
        var reply: MessageReplyRef?
        if kind == nil, let target = replyTo[agentId], target.threadId == threadId {
            reply = target.ref
            replyTo[agentId] = nil
        }
        let skillNote = kind == nil ? SkillMentions.promptNote(for: text, skills: skills) : nil
        do {
            let attachments = try LibraryScanner.prepareUploads(files, workspace: URL(fileURLWithPath: agent.workspaceDir))
            if kind == nil { pendingAttachments[agentId] = nil }
            let target = try threadId ?? db.createThread(agentId: agentId).id
            if threadId == nil { threadCreated(target, agentId: agentId) }
            // A message sent while the agent works: Steer stops and resumes now, Queue waits (PRD 7.3.4);
            // ⌘Return (`now`) sends it now (PRD 7.25).
            // `[Image #N]` mentions (pasted images, PRD 7.25) tell the agent which file each one is.
            let images = attachments.filter { AttachmentKind.of($0) == .image }
            let note = [skillNote, ImageTokens.promptNote(for: text, images: images)].compactMap { $0 }.joined(separator: "\n\n")
            let item = QueuedMessage(text: text, attachments: attachments, reply: reply,
                                     promptNote: note.isEmpty ? nil : note, kind: kind)
            if busyThreads[target] != nil {
                let steer = agent.whileWorking.resolved(appDefault: whileWorkingDefault) == .steer
                if now || !steer {
                    queuedMessages[target, default: []].append(item)
                    if now { sendQueuedNow(threadId: target, id: item.id) }
                    return target
                }
                startSend(item, agentId: agentId, threadId: target, steer: true, onError: onError)
                return target
            }
            startSend(item, agentId: agentId, threadId: target, steer: false, onError: onError)
            return target
        } catch {
            onError(error.localizedDescription)
            return nil
        }
    }

    /// Starts a run for a message (or steers the running one with it). The thread's queue goes on after it.
    func startSend(_ item: QueuedMessage, agentId: String, threadId target: String, steer: Bool,
                   onError: @escaping @MainActor (String) -> Void) {
        guard let queue else { return }
        busyThreads[target] = agentId
        markSeen(agentId)
        markTaskOpened(threadId: target)
        if steer { steeringThreads.insert(target) }
        startingThreads.insert(target)
        Task { [weak self] in
            var read: [String] = []
            do {
                let result: RunResult
                if steer {
                    log.info("Steer thread=\(target, privacy: .public)")
                    result = try await queue.steer(agentId: agentId, threadId: target, text: item.text,
                                                   attachments: item.attachments, kind: item.kind, replyTo: item.reply,
                                                   promptNote: item.promptNote)
                } else {
                    result = try await queue.send(agentId: agentId, threadId: target, text: item.text,
                                                  attachments: item.attachments, kind: item.kind, replyTo: item.reply,
                                                  promptNote: item.promptNote)
                }
                read = result.readInputs
            } catch RunQueueError.stopped {
                // Stopped while queued.
            } catch RunQueueError.alreadyRunning {
                // Another run got there first: this message waits for it, first in line.
                self?.queuedMessages[target, default: []].insert(item, at: 0)
            } catch {
                onError(error.localizedDescription)
                self?.busyThreads[target] = nil
            }
            self?.startingThreads.remove(target)
            if steer { self?.steeringThreads.remove(target) }
            self?.settleQueuedInputs(threadId: target, read: read)
            self?.sendNextQueued(threadId: target, agentId: agentId, onError: onError)
        }
    }

    /// Runs `prompt` as a background task: a task row and its own thread (source `task`). The task moves
    /// to Needs You, Failed or Stopped when the run ends.
    @discardableResult
    func startTask(agentId: String, prompt raw: String, withAttachments: Bool = false) -> TaskRecord? {
        var prompt = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let files = withAttachments ? pendingAttachments[agentId] ?? [] : []
        guard !prompt.isEmpty || !files.isEmpty, let db = database, let queue else { return nil }
        if prompt.isEmpty { prompt = String(localized: "Please take a look at the attached files.") }
        do {
            var attachments: [String] = []
            if !files.isEmpty, let agent = agents.first(where: { $0.id == agentId })?.agent {
                attachments = try LibraryScanner.prepareUploads(files, workspace: URL(fileURLWithPath: agent.workspaceDir))
                pendingAttachments[agentId] = nil
            }
            let task = try db.createTask(agentId: agentId, prompt: prompt)
            guard let threadId = task.threadId else { return nil }
            taskByThread[threadId] = task.id
            busyThreads[threadId] = agentId
            log.info("Task \(task.id, privacy: .public) started thread=\(threadId, privacy: .public)")
            Task { [weak self] in
                var status = TaskStatus.failed
                var summary = ""
                do {
                    let result = try await queue.send(agentId: agentId, threadId: threadId, text: prompt, attachments: attachments, source: .task)
                    status = TaskStatus(finished: result.status)
                    summary = TaskRecord.summarize(result.error.map { "Failed: \($0)" } ?? result.text)
                } catch RunQueueError.stopped {
                    status = .stopped
                } catch {
                    summary = TaskRecord.summarize(error.localizedDescription)
                    self?.busyThreads[threadId] = nil
                }
                // A task whose chat is on screen when it ends has been seen.
                if status == .needsYou, self?.isShowing(threadId: threadId, agentId: agentId) == true { status = .done }
                try? db.updateTask(id: task.id, status: status, summary: summary)
                self?.taskByThread[threadId] = nil
                self?.taskEnded(task, status: status, summary: summary)
                log.info("Task \(task.id, privacy: .public) ended status=\(status.rawValue, privacy: .public)")
            }
            return task
        } catch {
            sendError = error.localizedDescription
            return nil
        }
    }

    func stop() {
        if let channelId = selectedChannelId {
            stopChannel(channelId)
            return
        }
        guard let threadId = selectedThreadId else { return }
        stop(threadId: threadId)
    }

    func stop(threadId: String) {
        // Commands waiting for an Allow in this chat are denied, so the run can end.
        try? database?.denyCommandRequests(threadId: threadId)
        commandApproval?.refresh()
        guard let queue else { return }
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
