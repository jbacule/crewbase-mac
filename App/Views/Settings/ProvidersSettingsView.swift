import AppKit
import CrewbaseCore
import SwiftUI

/// Settings › Providers: installed CLIs on the left, the selected provider's detail on the right.
struct ProvidersSettingsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 0) {
            ProviderListColumn()
                .frame(width: 240)
            Rectangle().fill(Theme.line).frame(width: 1)
            ScrollView {
                ProviderDetail(provider: model.settingsProvider)
                    .padding(.horizontal, 24)
                    .padding(.vertical, 20)
            }
            .scrollIndicators(.automatic)
            .id(model.settingsProvider)
        }
    }
}

// MARK: - Provider list

private struct ProviderListColumn: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let installed = ProviderID.allCases.filter { model.providers[$0]?.installed == true }
        let missing = ProviderID.allCases.filter { model.providers[$0]?.installed != true }
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Providers").font(.system(size: 15, weight: .semibold))
                Spacer()
                Button {
                    model.checkAgain()
                } label: {
                    if model.checkingSignIn {
                        ProgressView().controlSize(.mini)
                    } else {
                        Image(systemName: "arrow.clockwise")
                    }
                }
                .buttonStyle(CBIconButtonStyle(size: 28, bordered: true))
                .help("Check Again")
                .accessibilityLabel("Check Again")
            }
            .padding(.horizontal, 14)
            .padding(.top, 16)
            .padding(.bottom, 10)

            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    if model.providers.isEmpty {
                        Text("Looking for CLIs…").font(.system(size: 12)).foregroundStyle(Theme.muted)
                            .padding(.horizontal, 8)
                    }
                    if !installed.isEmpty {
                        CBSectionLabel(String(localized: "Installed"), narrow: true).padding(.horizontal, 8).padding(.bottom, 4)
                    }
                    ForEach(installed) { ProviderRow(provider: $0) }
                    if !missing.isEmpty, !model.providers.isEmpty {
                        CBSectionLabel(String(localized: "Not Installed"), narrow: true)
                            .padding(.horizontal, 8).padding(.top, 12).padding(.bottom, 4)
                        ForEach(missing) { ProviderRow(provider: $0) }
                    }
                }
                .padding(.horizontal, 8)
            }

            CBDivider()
            VStack(alignment: .leading, spacing: 7) {
                CBSectionLabel(String(localized: "Default Provider"), narrow: true)
                CBSelect(label: String(localized: "Default Provider"),
                         selection: Binding(get: { model.providerSettings.defaultProvider },
                                            set: { model.setSetting(SettingKey.defaultProvider, $0.rawValue) }),
                         options: ProviderID.allCases.map { ($0, $0.info.name) })
                Text("New agents start on this provider.")
                    .font(.system(size: 11)).foregroundStyle(Theme.faint)
            }
            .padding(14)
        }
        .background(Theme.pane)
    }
}

private struct ProviderRow: View {
    @Environment(AppModel.self) private var model
    let provider: ProviderID
    @State private var hovering = false

    var body: some View {
        let status = model.providers[provider]
        let selected = model.settingsProvider == provider
        Button {
            model.settingsProvider = provider
        } label: {
            HStack(spacing: 10) {
                ProviderMark(provider: provider, size: 30, active: status?.installed == true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(provider.info.name).font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.text)
                    Text(subtitle(status)).font(.system(size: 11)).foregroundStyle(Theme.muted).lineLimit(1)
                }
                Spacer(minLength: 4)
                if status?.installed == true, provider.supportsAccounts {
                    SignInDot(state: providerSignIn)
                }
            }
            .padding(.horizontal, 8)
            .frame(height: 48)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(selected ? Theme.accent.opacity(0.12) : (hovering ? Theme.cardRaised : .clear)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .onHover { hovering = $0 }
        .accessibilityLabel("\(provider.info.name), \(subtitle(status))")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var providerSignIn: SignInStatus.State? {
        guard let account = model.defaultAccount(for: provider) else { return nil }
        return model.signIn[account.id]?.state
    }

    private func subtitle(_ status: ProviderStatus?) -> String {
        guard let status else { return String(localized: "Checking…") }
        guard status.installed else { return String(localized: "Not installed") }
        let agents = model.agentCount(provider: provider)
        let version = status.version.map(Self.shortVersion) ?? "?"
        return agents == 1 ? "v\(version) · 1 agent" : "v\(version) · \(agents) agents"
    }

    static func shortVersion(_ raw: String) -> String {
        let token = raw.split(separator: " ").first { $0.first?.isNumber == true }
            ?? raw.split(separator: " ").last ?? Substring(raw)
        return String(token)
    }
}

struct ProviderMark: View {
    let provider: ProviderID
    var size: CGFloat = 30
    var active = true

    var body: some View {
        Image(systemName: provider.symbol)
            .font(.system(size: size * 0.42, weight: .semibold))
            .foregroundStyle(active ? Theme.accentText : Theme.faint)
            .frame(width: size, height: size)
            .background(RoundedRectangle(cornerRadius: size * 0.28, style: .continuous).fill(Theme.cardRaised))
            .overlay(RoundedRectangle(cornerRadius: size * 0.28, style: .continuous).strokeBorder(Theme.line))
            .accessibilityHidden(true)
    }
}

struct SignInDot: View {
    let state: SignInStatus.State?

    var body: some View {
        CBStatusDot(status: status, size: 8)
            .help(label)
            .accessibilityLabel(label)
    }

    private var status: CBStatusDot.Status {
        switch state {
        case .signedIn: .done
        case .signedOut: .waiting
        default: .idle
        }
    }

    private var label: String {
        switch state {
        case .signedIn: String(localized: "Signed in")
        case .signedOut: String(localized: "Signed out")
        default: String(localized: "Sign-in not checked")
        }
    }
}

// MARK: - Provider detail

private struct ProviderDetail: View {
    @Environment(AppModel.self) private var model
    let provider: ProviderID

    var body: some View {
        let status = model.providers[provider]
        VStack(alignment: .leading, spacing: 22) {
            ProviderHeader(provider: provider, status: status)
            if status?.installed == true {
                if provider.supportsAccounts {
                    AccountsSection(provider: provider)
                } else {
                    DetailSection(title: String(localized: "Sign-In")) {
                        CBCard {
                            CBSettingsRow(title: String(localized: "Managed by the CLI"),
                                          subtitle: String(localized: "Run \(provider.info.binary) once in Terminal to sign in, or add an API key below."))
                        }
                    }
                }
                RuntimeSection(provider: provider, status: status)
                ModelsSection(provider: provider)
                TestConnectionSection(provider: provider)
            } else if status != nil {
                InstallSection(provider: provider)
            }
        }
        .frame(maxWidth: 640, alignment: .leading)
    }
}

/// A section label above a card.
private struct DetailSection<Content: View, Accessory: View>: View {
    let title: String
    @ViewBuilder var accessory: () -> Accessory
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .bottom) {
                CBSectionLabel(title)
                Spacer()
                accessory()
            }
            content()
        }
    }
}

extension DetailSection where Accessory == EmptyView {
    init(title: String, @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self.accessory = { EmptyView() }
        self.content = content
    }
}

private struct ProviderHeader: View {
    @Environment(AppModel.self) private var model
    let provider: ProviderID
    let status: ProviderStatus?

    var body: some View {
        HStack(alignment: .center, spacing: 14) {
            ProviderMark(provider: provider, size: 46, active: status?.installed == true)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(provider.info.name).font(.system(size: 20, weight: .semibold))
                    if status?.installed == true {
                        CBBadge(text: String(localized: "Installed"), tone: .success)
                    } else if status != nil {
                        CBBadge(text: String(localized: "Not Installed"))
                    }
                }
                Text(provider.info.runtime).font(.system(size: 12.5)).foregroundStyle(Theme.muted)
            }
            Spacer()
        }
    }
}

private struct InstallSection: View {
    @Environment(AppModel.self) private var model
    let provider: ProviderID

    var body: some View {
        DetailSection(title: String(localized: "Install")) {
            CBCard {
                CBSettingsRow(title: String(localized: "\(provider.info.binary) wasn't found"),
                              subtitle: String(localized: "Crewbase looks in your login shell's PATH and the usual install folders. Install it in Terminal, then check again."))
                CBDivider()
                HStack(spacing: 8) {
                    Text(provider.info.installHint)
                        .font(.system(size: 12, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button("Copy") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(provider.info.installHint, forType: .string)
                    }
                    .buttonStyle(.cb(.secondary, .small))
                    Button("Check Again") { model.checkAgain() }
                        .buttonStyle(.cb(.primary, .small))
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }
        }
    }
}

// MARK: Accounts

private struct AccountsSection: View {
    @Environment(AppModel.self) private var model
    let provider: ProviderID

    var body: some View {
        let accounts = model.accounts(for: provider)
        DetailSection(title: String(localized: "Accounts")) {
            Button {
                model.settingsSheet = .addAccount(SignInFlow(provider: provider))
            } label: {
                Label("Add Account", systemImage: "plus")
            }
            .buttonStyle(.cb(.secondary, .small))
        } content: {
            CBCard {
                ForEach(Array(accounts.enumerated()), id: \.element.id) { index, account in
                    if index > 0 { CBDivider() }
                    AccountRow(account: account)
                }
                if provider == .claude {
                    CBDivider()
                    CBSettingsRow(title: String(localized: "Pool Accounts"),
                                  subtitle: String(localized: "When an agent's account reaches 90% of a limit, its run moves to the account below 90% that resets soonest.")) {
                        Toggle("Pool Accounts", isOn: Binding(
                            get: { model.providerSettings.isPooling(.claude) },
                            set: { model.setSetting(SettingKey.pooling(.claude), $0) }
                        ))
                        .toggleStyle(.cb)
                        .accessibilityLabel("Pool Accounts")
                    }
                } else if provider == .codex {
                    CBDivider()
                    CBSettingsRow(title: String(localized: "Usage Limits"),
                                  subtitle: String(localized: "Usage limit not reported by Codex. Each account keeps its sign-in in its own CODEX_HOME folder."))
                }
            }
            Text("Each agent can run on its own account. Agents without one use the default.")
                .font(.system(size: 11.5)).foregroundStyle(Theme.faint)
        }
    }
}

private struct AccountRow: View {
    @Environment(AppModel.self) private var model
    let account: Account

    var body: some View {
        let status = model.signIn[account.id]
        let usage = AccountUsage(account)
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 12) {
                SignInDot(state: status?.state)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 7) {
                        Text(account.displayName).font(.system(size: 14, weight: .medium))
                        if account.isDefault { CBBadge(text: String(localized: "Default"), tone: .accent) }
                    }
                    Text(detail(status)).font(.system(size: 12.5)).foregroundStyle(Theme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                CBMenuButton(accessibilityLabel: String(localized: "Account Actions")) {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 14))
                        .foregroundStyle(Theme.muted)
                        .frame(width: 32, height: 32)
                        .contentShape(Rectangle())
                } menu: {
                    CBMenu(width: 220) {
                        CBMenuRow(title: String(localized: "Rename…"), symbol: "pencil") {
                            model.settingsSheet = .rename(account)
                        }
                        CBMenuRow(title: String(localized: "Make Default"), symbol: "star") { model.makeDefault(account) }
                            .disabled(account.isDefault)
                        if let dir = account.configDir {
                            CBMenuRow(title: String(localized: "Reveal Folder in Finder"), symbol: "folder") {
                                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: dir)])
                            }
                        }
                        CBMenuSeparator()
                        CBMenuRow(title: String(localized: "Remove Account…"), symbol: "trash", destructive: true) {
                            model.settingsSheet = .remove(account)
                        }
                        .disabled(account.isSystem)
                    }
                }
            }
            if usage.reported {
                HStack(spacing: 18) {
                    UsageBar(title: String(localized: "5-Hour"), utilization: usage.fiveHourUsed(),
                             resetsAt: usage.fiveHour?.resetsAt, compact: true)
                    UsageBar(title: String(localized: "Weekly"), utilization: usage.weeklyUsed(),
                             resetsAt: usage.sevenDay?.resetsAt, compact: true)
                }
                .padding(.leading, 20)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    private func detail(_ status: SignInStatus?) -> String {
        var parts: [String] = []
        if account.isSystem { parts.append(String(localized: "Your own CLI sign-in")) }
        switch status?.state {
        case .signedIn:
            var text = String(localized: "Signed in")
            if let method = status?.method { text += " · \(method)" }
            if let plan = status?.plan { text += " · \(plan.capitalized)" }
            parts.append(text)
        case .signedOut: parts.append(String(localized: "Signed out"))
        default: parts.append(status?.detail ?? String(localized: "Checking sign-in…"))
        }
        if let email = status?.email ?? account.email, email != account.displayName { parts.append(email) }
        let count = model.agentCount(using: account)
        parts.append(count == 1 ? String(localized: "1 agent") : String(localized: "\(count) agents"))
        return parts.joined(separator: " · ")
    }
}

// MARK: Runtime, API key, Claude setup

private struct RuntimeSection: View {
    @Environment(AppModel.self) private var model
    let provider: ProviderID
    let status: ProviderStatus?
    @State private var keyDraft = ""
    @State private var keyError: String?

    var body: some View {
        DetailSection(title: String(localized: "Runtime")) {
            CBCard {
                CBSettingsRow(title: String(localized: "Version"),
                              subtitle: status?.version ?? String(localized: "Unknown")) {
                    let count = model.agentCount(provider: provider)
                    CBBadge(text: count == 1 ? String(localized: "1 agent") : String(localized: "\(count) agents"))
                }
                if let path = status?.path {
                    CBDivider()
                    CBSettingsRow(title: String(localized: "Path"), subtitle: path) {
                        Button {
                            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
                        } label: {
                            Image(systemName: "folder")
                        }
                        .buttonStyle(.cbIcon)
                        .help("Reveal in Finder")
                        .accessibilityLabel("Reveal in Finder")
                    }
                }
                if provider == .claude {
                    CBDivider()
                    CBSettingsRow(title: String(localized: "Use My Claude Code Setup"),
                                  subtitle: String(localized: "On: runs load your ~/.claude settings, skills, plugins, hooks and MCP servers. Off: only project and local settings and Crewbase's own tools.")) {
                        Toggle("Use My Claude Code Setup", isOn: Binding(
                            get: { model.providerSettings.useMyClaudeSetup },
                            set: { model.setSetting(SettingKey.useMyClaudeSetup, $0) }
                        ))
                        .toggleStyle(.cb)
                        .accessibilityLabel("Use My Claude Code Setup")
                    }
                }
                if let variable = provider.info.apiKeyEnv {
                    CBDivider()
                    apiKeyRow(variable)
                }
            }
        }
    }

    @ViewBuilder
    private func apiKeyRow(_ variable: String) -> some View {
        let saved = model.apiKeySaved[provider] == true
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("API Key").font(.system(size: 14, weight: .medium))
                if saved { CBBadge(text: String(localized: "Saved in Keychain"), tone: .success) }
            }
            Text("Optional. Stored in your Keychain and passed to runs as \(variable). With a key, the CLI may bill the API instead of your subscription.")
                .font(.system(size: 12.5)).foregroundStyle(Theme.muted)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                CBTextField(placeholder: saved ? String(localized: "Replace saved key") : String(localized: "Paste API key"),
                            text: $keyDraft, secure: true, monospaced: true) { save() }
                Button("Save", action: save)
                    .buttonStyle(.cb(.primary))
                    .disabled(keyDraft.trimmingCharacters(in: .whitespaces).isEmpty)
                if saved {
                    Button("Remove") { keyError = model.saveAPIKey(nil, for: provider) }
                        .buttonStyle(.cbDanger)
                }
            }
            if let keyError {
                Text(keyError).font(.system(size: 12)).foregroundStyle(Theme.error)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    private func save() {
        guard !keyDraft.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        keyError = model.saveAPIKey(keyDraft, for: provider)
        if keyError == nil { keyDraft = "" }
    }
}

// MARK: Models

private struct ModelsSection: View {
    @Environment(AppModel.self) private var model
    let provider: ProviderID

    var body: some View {
        let info = provider.info
        let settings = model.providerSettings
        let hidden = settings.hiddenModels[provider] ?? []
        DetailSection(title: String(localized: "Models")) {
            CBCard {
                CBSettingsRow(title: String(localized: "Default Model"),
                              subtitle: String(localized: "New agents and provider switches start here.")) {
                    CBSelect(label: String(localized: "Default Model"),
                             selection: Binding(get: { settings.defaultModel(provider) },
                                                set: { model.setSetting(SettingKey.defaultModel(provider), $0) }),
                             options: info.models.map { ($0.id, $0.name) }, width: 210)
                }
                if info.models.count > 1 {
                    CBDivider()
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Show in Model Picker").font(.system(size: 14, weight: .medium))
                        ForEach(info.models) { option in
                            Toggle(isOn: Binding(
                                get: { !hidden.contains(option.id) },
                                set: { model.setModelHidden(!$0, provider: provider, model: option.id) }
                            )) {
                                HStack(spacing: 8) {
                                    Text(option.name).font(.system(size: 13))
                                    Text(option.id).font(.system(size: 11.5, design: .monospaced)).foregroundStyle(Theme.faint)
                                }
                            }
                            .toggleStyle(.cb)
                            .disabled(option.id == settings.defaultModel(provider))
                        }
                        Text("Agents already using a hidden model keep it.")
                            .font(.system(size: 11.5)).foregroundStyle(Theme.faint)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                }
            }
        }
    }
}

// MARK: Test Connection

private struct TestConnectionSection: View {
    @Environment(AppModel.self) private var model
    let provider: ProviderID

    var body: some View {
        let state = model.testResults[provider]
        DetailSection(title: String(localized: "Test Connection")) {
            CBCard {
                CBSettingsRow(title: String(localized: "Send a Test Message"),
                              subtitle: String(localized: "Runs “\(ConnectionTester.prompt)” once with \(provider.info.modelName(provider.info.testModel)) on the default account. Nothing is saved to your chats.")) {
                    Button {
                        model.testConnection(provider)
                    } label: {
                        if state == .running {
                            HStack(spacing: 6) {
                                ProgressView().controlSize(.mini).tint(Theme.accentInk)
                                Text("Testing…")
                            }
                        } else {
                            Text("Test Connection")
                        }
                    }
                    .buttonStyle(.cbPrimary)
                    .disabled(state == .running)
                }
                if case .finished(let result) = state {
                    CBDivider()
                    HStack(alignment: .top, spacing: 10) {
                        CBStatusDot(status: result.ok ? .done : .error).padding(.top, 4)
                        VStack(alignment: .leading, spacing: 3) {
                            if result.ok {
                                Text("Reply: \(result.reply)").font(.system(size: 13, weight: .medium))
                            } else {
                                Text(result.error ?? String(localized: "Failed"))
                                    .font(.system(size: 12, design: .monospaced))
                                    .foregroundStyle(Theme.error)
                                    .textSelection(.enabled)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            Text("\(provider.info.modelName(result.model)) · \(RelativeTime.duration(ms: result.durationMs))")
                                .font(.system(size: 11.5)).foregroundStyle(Theme.faint)
                        }
                        Spacer()
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                }
            }
        }
    }
}

// MARK: - Sheets (drawn inside the Settings window)

enum SettingsSheet {
    case addAccount(SignInFlow)
    case rename(Account)
    case remove(Account)
    case newSpace
    case deleteSpace(Space)
    case connectApp(AppID, spaceId: String?)
    case disconnectApp(AppConnection)
    case newVaultItem
    case deleteVaultItem(VaultItem)
}

struct SettingsSheetView: View {
    @Environment(AppModel.self) private var model
    let sheet: SettingsSheet

    var body: some View {
        switch sheet {
        case .newSpace:
            NewSpaceSheet { model.settingsSheet = nil } created: { model.settingsSpaceId = $0.id }
        case .deleteSpace(let space):
            DeleteSpaceSheet(space: space)
        case let .connectApp(app, spaceId):
            ConnectAppSheet(app: app, spaceId: spaceId) { model.settingsSheet = nil }
        case .disconnectApp(let connection):
            DisconnectAppSheet(connection: connection) { model.settingsSheet = nil }
        case .newVaultItem:
            NewVaultItemSheet { model.settingsSheet = nil }
        case .deleteVaultItem(let item):
            DeleteVaultItemSheet(item: item) { model.settingsSheet = nil }
        case .addAccount(let flow):
            AddAccountSheet(flow: flow) { model.settingsSheet = nil }
        case .rename(let account):
            RenameAccountSheet(account: account)
        case .remove(let account):
            CBSheetPanel(title: String(localized: "Remove Account"), width: 420, close: { model.settingsSheet = nil }) {
                Text("Remove \(account.displayName)?").font(.system(size: 14, weight: .medium))
                Text("Agents using it switch to the default account. Its sign-in folder moves to the Trash.")
                    .font(.system(size: 12.5)).foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            } footer: {
                Button("Cancel") { model.settingsSheet = nil }.buttonStyle(.cbGhost)
                Button("Remove Account") {
                    model.removeAccount(account)
                    model.settingsSheet = nil
                }
                .buttonStyle(.cbDanger)
            }
        }
    }
}

private struct RenameAccountSheet: View {
    @Environment(AppModel.self) private var model
    let account: Account
    @State private var name = ""

    var body: some View {
        CBSheetPanel(title: String(localized: "Rename Account"), width: 420, close: { model.settingsSheet = nil }) {
            CBTextField(placeholder: String(localized: "Account Name"), text: $name) { save() }
        } footer: {
            Button("Cancel") { model.settingsSheet = nil }.buttonStyle(.cbGhost)
            Button("Save", action: save)
                .buttonStyle(.cbPrimary)
                .keyboardShortcut(.defaultAction)
                .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
        }
        .onAppear { name = account.displayName }
    }

    private func save() {
        model.renameAccount(account, to: name)
        model.settingsSheet = nil
    }
}
