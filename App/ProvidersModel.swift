import AppKit
import CrewbaseCore
import Foundation
import Observation

enum SettingsSection: String, CaseIterable, Identifiable {
    case general, keyboardShortcuts, providers, spaces, agentDefaults, memory, vault
    // This Computer (PRD 7.16). Agent Dock replaces the old Dock page.
    case appBehavior, island, agentDock, computerUse, voice, mobile
    var id: String { rawValue }

    /// The sections above the This Computer group, and the group itself.
    static let main: [SettingsSection] = [.general, .keyboardShortcuts, .providers, .spaces, .agentDefaults, .memory, .vault]
    static let thisComputer: [SettingsSection] = [.appBehavior, .island, .agentDock, .computerUse, .voice, .mobile]

    /// Older names still open the page (debug arguments, saved state).
    init?(name: String) {
        if name == "dock" {
            self = .agentDock
        } else if name == "speech" {
            self = .voice
        } else if let section = SettingsSection(rawValue: name) {
            self = section
        } else {
            return nil
        }
    }

    var title: String {
        switch self {
        case .general: String(localized: "General")
        case .keyboardShortcuts: String(localized: "Shortcuts")
        case .providers: String(localized: "Providers")
        case .spaces: String(localized: "Spaces")
        case .agentDefaults: String(localized: "Agent Defaults")
        case .memory: String(localized: "Memory")
        case .vault: String(localized: "Vault")
        case .appBehavior: String(localized: "App Behavior")
        case .island: String(localized: "Dynamic Island")
        case .agentDock: String(localized: "Agent Dock")
        case .computerUse: String(localized: "Computer Use")
        case .voice: String(localized: "Voice")
        case .mobile: String(localized: "Mobile")
        }
    }

    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .keyboardShortcuts: "keyboard"
        case .providers: "cpu"
        case .spaces: "square.stack.3d.up"
        case .agentDefaults: "person.crop.circle"
        case .memory: "brain"
        case .vault: "key"
        case .appBehavior: "power"
        case .island: "capsule.portrait"
        case .agentDock: "dock.rectangle"
        case .computerUse: "cursorarrow.rays"
        case .voice: "waveform"
        case .mobile: "iphone"
        }
    }
}

enum ConnectionTestState: Equatable {
    case running
    case finished(ConnectionTestResult)
}

extension ProviderID {
    /// A neutral SF Symbol per provider (no brand marks).
    var symbol: String {
        switch self {
        case .claude: "sparkle"
        case .codex: "hexagon"
        case .gemini: "diamond"
        case .opencode: "chevron.left.forwardslash.chevron.right"
        }
    }

    var supportsAccounts: Bool { info.accountEnv != nil }
}

extension AppModel {
    // MARK: Observation

    func observeAccounts(_ db: AppDatabase) {
        Task { [weak self] in
            do {
                for try await accounts in db.observeAccounts() {
                    guard let self else { return }
                    let added = Set(accounts.map(\.id)).subtracting(self.accounts.map(\.id))
                    self.accounts = accounts
                    if !added.isEmpty, !self.accounts.isEmpty { Task { await self.refreshSignIns() } }
                }
            } catch {
                log.error("Account observation failed: \(error.localizedDescription, privacy: .public)")
            }
        }
        Task { [weak self] in
            do {
                for try await settings in db.observeProviderSettings() {
                    self?.providerSettings = settings
                }
            } catch {
                log.error("Settings observation failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    func refreshSignIns(force: Bool = false) async {
        checkingSignIn = true
        defer { checkingSignIn = false }
        for account in accounts where providers[account.provider]?.installed == true {
            let status = await signInChecker.status(for: account, force: force)
            signIn[account.id] = status
            log.info("Sign-in \(account.provider.rawValue, privacy: .public)/\(account.isSystem ? "system" : account.id, privacy: .public): \(status.state.rawValue, privacy: .public)")
            if let email = status.email, account.email != email, !account.isSystem {
                try? database?.updateAccountEmail(id: account.id, email: email)
            }
        }
    }

    /// Check Again: re-detects CLIs and sign-ins, ignoring the 60-second cache.
    func checkAgain() {
        Task {
            await refreshProviders(force: true)
            await refreshSignIns(force: true)
        }
    }

    // MARK: Accounts

    func accounts(for provider: ProviderID) -> [Account] {
        accounts.filter { $0.provider == provider }
    }

    func defaultAccount(for provider: ProviderID) -> Account? {
        let list = accounts(for: provider)
        return list.first { $0.isDefault } ?? list.first { $0.isSystem } ?? list.first
    }

    /// The account an agent is set to (before pooling): its own, else its space's default, else the
    /// provider's default.
    func account(for agent: Agent) -> Account? {
        if let id = agent.accountId, let account = accounts.first(where: { $0.id == id && $0.provider == agent.provider }) {
            return account
        }
        return fallbackAccount(for: agent)
    }

    /// What "Default" means for an agent: its space's default account, else the provider's default.
    func fallbackAccount(for agent: Agent) -> Account? {
        if let id = space(for: agent)?.defaultAccountId(for: agent.provider),
           let account = accounts.first(where: { $0.id == id && $0.provider == agent.provider }) {
            return account
        }
        return defaultAccount(for: agent.provider)
    }

    func agentCount(using account: Account) -> Int {
        agents.filter { self.account(for: $0.agent)?.id == account.id }.count
    }

    func agentCount(provider: ProviderID) -> Int {
        agents.filter { $0.agent.provider == provider }.count
    }

    /// Rings in the rail: signed-in (or not yet checked) Claude accounts, then ChatGPT accounts.
    var ringAccounts: [Account] {
        let order: [ProviderID] = [.claude, .codex]
        return order.flatMap { provider -> [Account] in
            guard providers[provider]?.installed != false else { return [] }
            return accounts(for: provider).filter { signIn[$0.id]?.state != .signedOut }
        }
    }

    func setAgentAccount(agentId: String, accountId: String?) {
        do {
            try database?.setAgentAccount(agentId: agentId, accountId: accountId)
        } catch {
            sendError = error.localizedDescription
        }
    }

    func renameAccount(_ account: Account, to label: String) {
        try? database?.renameAccount(id: account.id, label: label)
    }

    func makeDefault(_ account: Account) {
        try? database?.setDefaultAccount(id: account.id)
    }

    func removeAccount(_ account: Account) {
        do {
            try database?.removeAccount(id: account.id)
            signIn[account.id] = nil
            Task { await signInChecker.forget(account.id) }
        } catch {
            log.error("Remove account failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Agent Settings › Usage: Usage for one agent across every space and account.
    func openUsage(agentId: String) {
        usageAccountId = nil
        usageSpaceOverride = .all
        usageAgentId = agentId
        area = .usage
    }

    /// A usage ring's click: Usage for that account across every agent and space.
    func openUsage(account: Account) {
        usageAccountId = account.id
        usageAgentId = nil
        usageSpaceOverride = .all
        area = .usage
    }

    // MARK: Settings values

    func setSetting<T: Encodable>(_ key: String, _ value: T) {
        do {
            try database?.setSetting(key, value)
        } catch {
            log.error("Setting \(key, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    func setModelHidden(_ hidden: Bool, provider: ProviderID, model: String) {
        try? database?.setModelHidden(hidden, provider: provider, model: model)
    }

    func loadAPIKeyState() {
        for provider in ProviderID.allCases where provider.info.apiKeyEnv != nil {
            apiKeySaved[provider] = secrets.apiKey(for: provider) != nil
        }
    }

    /// Saves (or with nil, removes) a provider API key in the Keychain.
    @discardableResult
    func saveAPIKey(_ value: String?, for provider: ProviderID) -> String? {
        do {
            try secrets.setAPIKey(value, for: provider)
            apiKeySaved[provider] = secrets.apiKey(for: provider) != nil
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    // MARK: Test Connection

    func testConnection(_ provider: ProviderID) {
        guard let db = database, testResults[provider] != .running else { return }
        testResults[provider] = .running
        let tester = ConnectionTester(database: db, detector: detector, secrets: secrets)
        Task {
            let result = await tester.test(provider: provider)
            testResults[provider] = .finished(result)
            log.info("Test Connection \(provider.rawValue, privacy: .public): ok=\(result.ok) model=\(result.model, privacy: .public) reply=\(result.reply.prefix(60), privacy: .public) error=\(result.error ?? "-", privacy: .public) ms=\(result.durationMs)")
        }
    }

    func openSettings(_ section: SettingsSection = .providers, provider: ProviderID? = nil) {
        settingsSection = section
        if let provider { settingsProvider = provider }
        settingsOpen = true
        showMainWindow()
    }

    /// ⌘, and the rail's gear: Settings at the section it was last on.
    func showSettings() { openSettings(settingsSection) }

    func closeSettings() {
        settingsSheet = nil
        settingsOpen = false
    }
}

// MARK: - Add Account

/// One Add Account attempt: runs the CLI's sign-in with a new account folder, then confirms with the
/// status command using the same folder.
@MainActor
@Observable
final class SignInFlow: Identifiable {
    enum Phase: Equatable {
        case ready, running, verifying, done(String), failed(String)
    }

    let id = UUID()
    let provider: ProviderID
    private(set) var phase: Phase = .ready
    private(set) var lines: [String] = []
    private(set) var pageURL: URL?
    private(set) var browserOpened = false
    private(set) var wantsCode = false
    private(set) var deviceCode: String?
    private(set) var openedURL = false
    var code = ""

    private var session: SignInSession?
    private var accountId = newID()
    private var folder: URL?

    init(provider: ProviderID) {
        self.provider = provider
    }

    var isRunning: Bool { phase == .running || phase == .verifying }

    func start(model: AppModel) {
        guard let db = model.database, !isRunning else { return }
        lines = []
        pageURL = nil
        browserOpened = false
        wantsCode = false
        deviceCode = nil
        openedURL = false
        accountId = newID()
        Task {
            let status = await model.detector.status(provider)
            guard let path = status.path else {
                phase = .failed(String(localized: "\(provider.info.name) isn't installed on this Mac."))
                return
            }
            do {
                let dir = try db.makeAccountFolder(id: accountId)
                folder = dir
                let session = SignInSession(provider: provider, accountId: accountId, configDir: dir)
                self.session = session
                let stream = try session.start(executable: path, baseEnvironment: await model.detector.runEnvironment())
                phase = .running
                var exitCode: Int32 = -1
                var failure: String?
                for await update in stream {
                    switch update {
                    case .event(let event):
                        if case .failed(let message) = event { failure = message }
                        handle(event)
                    case .exited(let code):
                        exitCode = code
                    }
                }
                await finish(model: model, exitCode: exitCode, failure: failure)
            } catch {
                cleanUp()
                phase = .failed(error.localizedDescription)
            }
        }
    }

    private func handle(_ event: SignInEvent) {
        switch event {
        case .url(let url):
            if pageURL == nil { pageURL = url }
            // When the CLI opens the browser itself it says so; otherwise open the page for the person.
            Task {
                try? await Task.sleep(for: .seconds(1))
                if !browserOpened, !openedURL, let page = pageURL {
                    openedURL = true
                    NSWorkspace.shared.open(page)
                }
            }
        case .browserOpened:
            browserOpened = true
        case .needsCode:
            wantsCode = true
        case .deviceCode(let code):
            deviceCode = code
        case .message(let text), .failed(let text):
            lines.append(text)
            if lines.count > 40 { lines.removeFirst(lines.count - 40) }
        case .succeeded:
            lines.append(String(localized: "The CLI reported a successful sign-in."))
        }
    }

    private func finish(model: AppModel, exitCode: Int32, failure: String?) async {
        session = nil
        guard phase == .running, let folder, let db = model.database else { return }
        phase = .verifying
        let probe = Account(id: accountId, provider: provider, label: "", configDir: folder.path)
        let status = await model.signInChecker.status(for: probe, force: true)
        guard status.isSignedIn else {
            cleanUp()
            let reason = failure ?? lines.last ?? String(localized: "The sign-in didn't finish (exit code \(exitCode)).")
            phase = .failed(reason)
            return
        }
        do {
            let account = try db.insertAccount(id: accountId, provider: provider, configDir: folder.path,
                                               email: status.email)
            model.signIn[account.id] = status
            phase = .done(account.displayName)
        } catch {
            cleanUp()
            phase = .failed(error.localizedDescription)
        }
    }

    func submitCode() {
        session?.submitCode(code)
        lines.append(String(localized: "Code sent."))
        code = ""
    }

    func openPage() {
        guard let pageURL else { return }
        openedURL = true
        NSWorkspace.shared.open(pageURL)
    }

    func cancel() {
        let wasRunning = isRunning
        session?.cancel()
        session = nil
        if wasRunning {
            phase = .failed(String(localized: "Sign-in canceled."))
        }
        cleanUp()
    }

    private func cleanUp() {
        if let folder { try? FileManager.default.removeItem(at: folder) }
        folder = nil
    }
}
