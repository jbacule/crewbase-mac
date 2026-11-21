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
                    .padding(20)
            }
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
                        ProgressView().controlSize(.small)
                    } else {
                        Text("Check Again")
                    }
                }
                .controlSize(.small)
                .help("Look for CLIs and sign-ins again")
            }
            .padding(.horizontal, 14)
            .padding(.top, 16)
            .padding(.bottom, 10)

            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    if model.providers.isEmpty {
                        Text("Looking for CLIs…").font(.system(size: 12)).foregroundStyle(Theme.muted)
                            .padding(.horizontal, 6)
                    }
                    if !installed.isEmpty { SectionLabel(String(localized: "Installed")) }
                    ForEach(installed) { ProviderRow(provider: $0) }
                    if !missing.isEmpty, !model.providers.isEmpty {
                        SectionLabel(String(localized: "Not Installed")).padding(.top, 8)
                        ForEach(missing) { ProviderRow(provider: $0) }
                    }
                }
                .padding(.horizontal, 8)
            }

            Rectangle().fill(Theme.line).frame(height: 1)
            VStack(alignment: .leading, spacing: 6) {
                Text("Default Provider").font(.system(size: 11, weight: .medium)).foregroundStyle(Theme.muted)
                Picker("Default Provider", selection: Binding(
                    get: { model.providerSettings.defaultProvider },
                    set: { model.setSetting(SettingKey.defaultProvider, $0.rawValue) }
                )) {
                    ForEach(ProviderID.allCases) { Text($0.info.name).tag($0) }
                }
                .labelsHidden()
                Text("New agents start on this provider.")
                    .font(.system(size: 10)).foregroundStyle(Theme.faint)
            }
            .padding(14)
        }
        .background(Theme.pane)
    }
}

private struct SectionLabel: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text.uppercased())
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(Theme.faint)
            .padding(.horizontal, 6)
            .padding(.top, 4)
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
                Image(systemName: provider.symbol)
                    .font(.system(size: 13, weight: .semibold))
                    .frame(width: 28, height: 28)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Theme.cardRaised))
                    .foregroundStyle(status?.installed == true ? Theme.accentText : Theme.faint)
                VStack(alignment: .leading, spacing: 2) {
                    Text(provider.info.name).font(.system(size: 13, weight: .medium))
                    Text(subtitle(status)).font(.system(size: 11)).foregroundStyle(Theme.muted).lineLimit(1)
                }
                Spacer(minLength: 4)
                if status?.installed == true, provider.supportsAccounts {
                    SignInDot(state: providerSignIn)
                }
            }
            .padding(.horizontal, 8)
            .frame(height: 46)
            .background(RoundedRectangle(cornerRadius: 10)
                .fill(selected ? Theme.accent.opacity(0.12) : (hovering ? Theme.cardRaised : .clear)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityLabel("\(provider.info.name), \(subtitle(status))")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var providerSignIn: SignInStatus.State? {
        guard provider.supportsAccounts else { return nil }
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

struct SignInDot: View {
    let state: SignInStatus.State?

    var body: some View {
        Circle()
            .fill(color)
            .frame(width: 7, height: 7)
            .help(label)
            .accessibilityLabel(label)
    }

    private var color: Color {
        switch state {
        case .signedIn: Theme.success
        case .signedOut: Theme.waiting
        default: Theme.faint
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
        VStack(alignment: .leading, spacing: 16) {
            ProviderHeader(provider: provider, status: status)
            if status?.installed == true {
                if provider.supportsAccounts {
                    AccountsCard(provider: provider)
                } else {
                    SettingsCard(title: String(localized: "Sign-In"),
                                 subtitle: String(localized: "Sign-in is managed by the \(provider.info.binary) CLI. Run it once in Terminal to sign in, or add an API key below.")) {
                        EmptyView()
                    }
                }
                if provider.info.apiKeyEnv != nil { APIKeyCard(provider: provider) }
                if provider == .claude { ClaudeSetupCard() }
                ModelsCard(provider: provider)
                TestConnectionCard(provider: provider)
            } else if status != nil {
                InstallCard(provider: provider)
            }
        }
        .frame(maxWidth: 640, alignment: .leading)
    }
}

private struct ProviderHeader: View {
    @Environment(AppModel.self) private var model
    let provider: ProviderID
    let status: ProviderStatus?

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: provider.symbol)
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(Theme.accentText)
                .frame(width: 46, height: 46)
                .background(RoundedRectangle(cornerRadius: 13).fill(Theme.cardRaised))
            VStack(alignment: .leading, spacing: 4) {
                Text(provider.info.name).font(.system(size: 20, weight: .semibold))
                Text(provider.info.runtime).font(.system(size: 12)).foregroundStyle(Theme.muted)
                if let status, status.installed {
                    HStack(spacing: 6) {
                        Text(status.version ?? String(localized: "Unknown version"))
                        Text("·").foregroundStyle(Theme.faint)
                        let count = model.agentCount(provider: provider)
                        Text(count == 1 ? String(localized: "1 agent") : String(localized: "\(count) agents"))
                    }
                    .font(.system(size: 12))
                    if let path = status.path {
                        HStack(spacing: 6) {
                            Text(path)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(Theme.muted)
                                .textSelection(.enabled)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Button {
                                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
                            } label: {
                                Image(systemName: "folder")
                            }
                            .buttonStyle(.borderless)
                            .help("Reveal in Finder")
                            .accessibilityLabel("Reveal in Finder")
                        }
                    }
                }
            }
            Spacer()
        }
    }
}

private struct InstallCard: View {
    @Environment(AppModel.self) private var model
    let provider: ProviderID

    var body: some View {
        SettingsCard(title: String(localized: "Not Installed"),
                     subtitle: String(localized: "Crewbase couldn't find \(provider.info.binary) in your login shell's PATH or the usual install folders. Install it in Terminal, then check again.")) {
            HStack {
                Text(provider.info.installHint)
                    .font(.system(size: 12, design: .monospaced))
                    .textSelection(.enabled)
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Theme.cardRaised))
                Button("Copy") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(provider.info.installHint, forType: .string)
                }
                Button("Check Again") { model.checkAgain() }
            }
        }
    }
}

// MARK: Accounts

private struct AccountsCard: View {
    @Environment(AppModel.self) private var model
    let provider: ProviderID
    @State private var flow: SignInFlow?

    var body: some View {
        let accounts = model.accounts(for: provider)
        SettingsCard(title: String(localized: "Accounts"),
                     subtitle: String(localized: "Each agent can run on its own account. Agents without one use the default.")) {
            Button("Add Account") { flow = SignInFlow(provider: provider) }
        } content: {
            VStack(spacing: 0) {
                ForEach(Array(accounts.enumerated()), id: \.element.id) { index, account in
                    if index > 0 { Rectangle().fill(Theme.line).frame(height: 1) }
                    AccountRow(account: account)
                }
            }
            if provider == .claude {
                Rectangle().fill(Theme.line).frame(height: 1)
                Toggle(isOn: Binding(
                    get: { model.providerSettings.isPooling(.claude) },
                    set: { model.setSetting(SettingKey.pooling(.claude), $0) }
                )) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Pool Accounts").font(.system(size: 12, weight: .medium))
                        Text("When an agent's account reaches 90% of a limit, its run moves to the account below 90% that resets soonest.")
                            .font(.system(size: 11)).foregroundStyle(Theme.muted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .toggleStyle(.switch)
                .controlSize(.small)
            } else if provider == .codex {
                Text("Codex keeps each account's sign-in in its own CODEX_HOME folder. Usage limits are not reported by Codex.")
                    .font(.system(size: 11)).foregroundStyle(Theme.faint)
            }
        }
        .sheet(item: $flow) { flow in
            AddAccountSheet(flow: flow) { self.flow = nil }
        }
    }
}

private struct AccountRow: View {
    @Environment(AppModel.self) private var model
    let account: Account
    @State private var renaming = false
    @State private var newName = ""
    @State private var confirmRemove = false

    var body: some View {
        let status = model.signIn[account.id]
        let usage = AccountUsage(account)
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                SignInDot(state: status?.state).padding(.top, 5)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(account.displayName).font(.system(size: 13, weight: .medium))
                        if account.isDefault { Badge(text: String(localized: "Default")) }
                    }
                    Text(detail(status)).font(.system(size: 11)).foregroundStyle(Theme.muted)
                }
                Spacer()
                Menu {
                    Button("Rename…") {
                        newName = account.displayName
                        renaming = true
                    }
                    Button("Make Default") { model.makeDefault(account) }
                        .disabled(account.isDefault)
                    if let dir = account.configDir {
                        Button("Reveal Folder in Finder") {
                            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: dir)])
                        }
                    }
                    Divider()
                    Button("Remove Account…", role: .destructive) { confirmRemove = true }
                        .disabled(account.isSystem)
                } label: {
                    Image(systemName: "ellipsis")
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .accessibilityLabel("Account Actions")
            }
            if usage.reported {
                HStack(spacing: 16) {
                    UsageBar(title: String(localized: "5-Hour"), utilization: usage.fiveHourUsed(),
                             resetsAt: usage.fiveHour?.resetsAt, compact: true)
                    UsageBar(title: String(localized: "Weekly"), utilization: usage.weeklyUsed(),
                             resetsAt: usage.sevenDay?.resetsAt, compact: true)
                }
                .padding(.leading, 17)
            }
        }
        .padding(.vertical, 10)
        .alert("Rename Account", isPresented: $renaming) {
            TextField("Name", text: $newName)
            Button("Save") { model.renameAccount(account, to: newName) }
            Button("Cancel", role: .cancel) {}
        }
        .confirmationDialog("Remove \(account.displayName)?", isPresented: $confirmRemove) {
            Button("Remove Account", role: .destructive) { model.removeAccount(account) }
        } message: {
            Text("Agents using it switch to the default account. Its sign-in folder moves to the Trash.")
        }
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

struct Badge: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 10, weight: .semibold))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Capsule().fill(Theme.accent.opacity(0.16)))
            .foregroundStyle(Theme.accentText)
    }
}

// MARK: API key

private struct APIKeyCard: View {
    @Environment(AppModel.self) private var model
    let provider: ProviderID
    @State private var value = ""
    @State private var error: String?

    var body: some View {
        let saved = model.apiKeySaved[provider] == true
        let variable = provider.info.apiKeyEnv ?? ""
        SettingsCard(title: String(localized: "API Key"),
                     subtitle: String(localized: "Optional. Stored in your Keychain and passed to runs as \(variable). With a key, the CLI may bill the API instead of your subscription.")) {
            if saved { Badge(text: String(localized: "Saved in Keychain")) }
        } content: {
            HStack {
                SecureField(saved ? String(localized: "Replace saved key") : String(localized: "Paste API key"), text: $value)
                    .textFieldStyle(.roundedBorder)
                    .accessibilityLabel("API Key")
                Button("Save") {
                    error = model.saveAPIKey(value, for: provider)
                    if error == nil { value = "" }
                }
                .disabled(value.trimmingCharacters(in: .whitespaces).isEmpty)
                if saved {
                    Button("Remove", role: .destructive) { error = model.saveAPIKey(nil, for: provider) }
                }
            }
            if let error {
                Text(error).font(.system(size: 11)).foregroundStyle(Theme.error)
            }
        }
    }
}

// MARK: Claude setup

private struct ClaudeSetupCard: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        SettingsCard(title: String(localized: "Runtime")) {
            Toggle(isOn: Binding(
                get: { model.providerSettings.useMyClaudeSetup },
                set: { model.setSetting(SettingKey.useMyClaudeSetup, $0) }
            )) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Use My Claude Code Setup").font(.system(size: 12, weight: .medium))
                    Text("On: runs load your ~/.claude settings, skills, plugins, hooks and MCP servers. Off: runs use only project and local settings and Crewbase's own tools.")
                        .font(.system(size: 11)).foregroundStyle(Theme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .toggleStyle(.switch)
            .controlSize(.small)
        }
    }
}

// MARK: Models

private struct ModelsCard: View {
    @Environment(AppModel.self) private var model
    let provider: ProviderID

    var body: some View {
        let info = provider.info
        let settings = model.providerSettings
        let hidden = settings.hiddenModels[provider] ?? []
        SettingsCard(title: String(localized: "Models"),
                     subtitle: String(localized: "Hidden models don't appear in the model picker. Agents already using one keep it.")) {
            HStack {
                Text("Default Model").font(.system(size: 12, weight: .medium))
                Spacer()
                Picker("Default Model", selection: Binding(
                    get: { settings.defaultModel(provider) },
                    set: { model.setSetting(SettingKey.defaultModel(provider), $0) }
                )) {
                    ForEach(info.models) { Text($0.name).tag($0.id) }
                }
                .labelsHidden()
                .frame(width: 220)
            }
            if info.models.count > 1 {
                VStack(spacing: 6) {
                    ForEach(info.models) { option in
                        Toggle(isOn: Binding(
                            get: { !hidden.contains(option.id) },
                            set: { model.setModelHidden(!$0, provider: provider, model: option.id) }
                        )) {
                            HStack {
                                Text(option.name).font(.system(size: 12))
                                Text(option.id).font(.system(size: 11, design: .monospaced)).foregroundStyle(Theme.faint)
                            }
                        }
                        .toggleStyle(.checkbox)
                        .disabled(option.id == settings.defaultModel(provider))
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
        }
    }
}

// MARK: Test Connection

private struct TestConnectionCard: View {
    @Environment(AppModel.self) private var model
    let provider: ProviderID

    var body: some View {
        let state = model.testResults[provider]
        SettingsCard(title: String(localized: "Test Connection"),
                     subtitle: String(localized: "Runs “\(ConnectionTester.prompt)” once with \(provider.info.modelName(provider.info.testModel)) on the default account. Nothing is saved to your chats.")) {
            Button {
                model.testConnection(provider)
            } label: {
                if state == .running {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text("Testing…")
                    }
                } else {
                    Text("Test Connection")
                }
            }
            .disabled(state == .running)
        } content: {
            if case .finished(let result) = state {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: result.ok ? "checkmark.circle.fill" : "xmark.octagon.fill")
                        .foregroundStyle(result.ok ? Theme.success : Theme.error)
                    VStack(alignment: .leading, spacing: 3) {
                        if result.ok {
                            Text("Reply: \(result.reply)").font(.system(size: 12, weight: .medium))
                        } else {
                            Text(result.error ?? String(localized: "Failed"))
                                .font(.system(size: 12))
                                .foregroundStyle(Theme.error)
                                .textSelection(.enabled)
                        }
                        Text("\(provider.info.modelName(result.model)) · \(RelativeTime.duration(ms: result.durationMs))")
                            .font(.system(size: 11)).foregroundStyle(Theme.faint)
                    }
                }
            }
        }
    }
}
