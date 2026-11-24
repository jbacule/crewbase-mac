import AppKit
import CrewbaseCore
import SwiftUI
import UniformTypeIdentifiers

/// Help text under or above a group in the inspector.
struct HelpText: View {
    let text: String
    var body: some View {
        Text(text).font(.system(size: 12)).foregroundStyle(Theme.muted).lineSpacing(2)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Title and help on the left, a control on the right.
private struct OptionRow<Trailing: View>: View {
    let title: String
    var help: String?
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        HStack(alignment: help == nil ? .center : .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 13.5)).foregroundStyle(Theme.text)
                    .fixedSize(horizontal: help == nil, vertical: true)
                if let help {
                    Text(help).font(.system(size: 12)).foregroundStyle(Theme.muted).lineSpacing(1.5)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            trailing()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }
}

private struct ToggleRow: View {
    let title: String
    var help: String?
    let isOn: Bool
    let set: (Bool) -> Void

    var body: some View {
        OptionRow(title: title, help: help) {
            Toggle(title, isOn: Binding(get: { isOn }, set: { set($0) }))
                .toggleStyle(.cb)
                .labelsHidden()
        }
    }
}

struct PageSection: View {
    let title: String
    var body: some View {
        CBSectionLabel(title, narrow: true).padding(.top, 8).padding(.bottom, -2)
    }
}

/// A "+ Add …" row at the bottom of a card.
private struct AddRow: View {
    let title: String
    var enabled = true
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: "plus").font(.system(size: 11, weight: .semibold))
                Text(title).font(.system(size: 13.5)).lineLimit(1)
                Spacer()
            }
            .foregroundStyle(enabled ? Theme.muted : Theme.faint)
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(hovering && enabled ? Theme.cardRaised : .clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .disabled(!enabled)
        .onHover { hovering = $0 }
    }
}

// MARK: - Backup Models

struct BackupModelsPage: View {
    @Environment(AppModel.self) private var model
    let agent: Agent
    @State private var adding = false
    @State private var dropTarget: Int?

    var body: some View {
        let own = agent.provider.info.shortModelName(agent.model)
        VStack(alignment: .leading, spacing: 10) {
            HelpText(text: agent.askBeforeSwitching
                     ? String(localized: "When \(own) reaches its usage limit before \(agent.name) starts to write, \(agent.name) asks you which model to use.")
                     : String(localized: "When \(own) reaches its usage limit, \(agent.name) switches to the first available model in the order."))
            CBCard {
                ToggleRow(title: String(localized: "Ask before Switching"), isOn: agent.askBeforeSwitching) { on in
                    model.changeAgentSettings(agent.id) { $0.askBeforeSwitching = on }
                }
            }
            PageSection(title: String(localized: "Order"))
            CBCard {
                ForEach(Array(agent.backupModels.enumerated()), id: \.offset) { index, backup in
                    BackupRow(agent: agent, index: index, backup: backup, dropTarget: $dropTarget)
                    CBDivider()
                }
                if adding {
                    AddBackupForm(agent: agent) { adding = false }
                } else {
                    AddRow(title: String(localized: "Add Backup Model")) { adding = true }
                }
            }
            HelpText(text: String(localized: "When a usage limit stops \(agent.name) after it starts to work, \(agent.name) continues the same work on the first available model in the order. It goes back to \(own) when the limit ends, or 10 minutes after a provider error."))
                .padding(.top, 2)
            if agent.backupModels.count > 1 {
                Text("Drag rows to change the order.").font(.system(size: 11)).foregroundStyle(Theme.faint)
            }
        }
    }
}

private struct BackupRow: View {
    @Environment(AppModel.self) private var model
    let agent: Agent
    let index: Int
    let backup: BackupModel
    @Binding var dropTarget: Int?
    @State private var hovering = false

    var body: some View {
        let account = backup.provider.supportsAccounts
            ? (backup.accountId.flatMap { id in model.accounts.first { $0.id == id } } ?? model.defaultAccount(for: backup.provider))
            : nil
        HStack(spacing: 10) {
            Image(systemName: "line.3.horizontal").font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.groupLabel)
                .accessibilityHidden(true)
            ProviderSquare(provider: backup.provider)
            Text(backup.provider.info.shortModelName(backup.model)).font(.system(size: 13.5)).foregroundStyle(Theme.text)
                .lineLimit(1).fixedSize()
            Spacer(minLength: 6)
            Text(account?.displayName ?? String(localized: "CLI Sign-In")).font(.system(size: 12.5)).foregroundStyle(Theme.muted)
                .lineLimit(1).truncationMode(.tail).layoutPriority(1)
            Button {
                model.changeAgentSettings(agent.id) { $0.backupModels.remove(at: index) }
            } label: {
                Image(systemName: "xmark").font(.system(size: 9, weight: .bold))
            }
            .buttonStyle(CBIconButtonStyle(size: 22))
            .opacity(hovering ? 1 : 0)
            .help("Remove")
            .accessibilityLabel("Remove \(backup.provider.info.shortModelName(backup.model))")
        }
        .padding(.leading, 12)
        .padding(.trailing, 6)
        .padding(.vertical, 7)
        .background(dropTarget == index ? Theme.accent.opacity(0.08) : (hovering ? Theme.cardRaised : .clear))
        .overlay(alignment: .top) {
            if dropTarget == index { Rectangle().fill(Theme.accent).frame(height: 2) }
        }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .draggable(String(index)) {
            Text(backup.provider.info.shortModelName(backup.model)).font(.system(size: 13)).padding(6)
        }
        .dropDestination(for: String.self) { items, _ in
            dropTarget = nil
            guard let from = items.first.flatMap(Int.init), from != index else { return false }
            model.changeAgentSettings(agent.id) { agent in
                guard agent.backupModels.indices.contains(from) else { return }
                let item = agent.backupModels.remove(at: from)
                agent.backupModels.insert(item, at: min(index, agent.backupModels.count))
            }
            return true
        } isTargeted: { targeted in
            if targeted { dropTarget = index } else if dropTarget == index { dropTarget = nil }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(index + 1). \(backup.provider.info.shortModelName(backup.model)), \(account?.displayName ?? "")")
    }
}

/// Provider (installed only), model and account for a new backup.
private struct AddBackupForm: View {
    @Environment(AppModel.self) private var model
    let agent: Agent
    let done: () -> Void
    @State private var provider: ProviderID = .claude
    @State private var modelId = ""
    @State private var accountId = ""

    var body: some View {
        let installed = ProviderID.allCases.filter { model.providers[$0]?.installed == true }
        VStack(alignment: .leading, spacing: 8) {
            CBFieldLabel(title: String(localized: "Provider")) {
                CBSelect(label: String(localized: "Provider"), selection: Binding(get: { provider }, set: { value in
                    provider = value
                    modelId = model.providerSettings.defaultModel(value)
                    accountId = ""
                }), options: (installed.isEmpty ? [agent.provider] : installed).map { ($0, $0.info.name) })
            }
            HStack(spacing: 8) {
                CBFieldLabel(title: String(localized: "Model")) {
                    CBSelect(label: String(localized: "Model"), selection: $modelId,
                             options: model.providerSettings.visibleModels(provider).map { ($0.id, provider.info.shortModelName($0.id)) })
                }
                if provider.supportsAccounts {
                    CBFieldLabel(title: String(localized: "Account")) {
                        CBSelect(label: String(localized: "Account"), selection: $accountId,
                                 options: [("", String(localized: "Default"))]
                                    + model.accounts(for: provider).map { ($0.id, $0.displayName) })
                    }
                }
            }
            HStack(spacing: 8) {
                Spacer()
                Button(String(localized: "Cancel"), action: done).buttonStyle(.cb(.ghost, .small))
                Button(String(localized: "Add")) {
                    let backup = BackupModel(provider: provider, model: modelId.isEmpty ? provider.info.defaultModel : modelId,
                                             accountId: accountId.isEmpty ? nil : accountId)
                    model.changeAgentSettings(agent.id) { agent in
                        if !agent.backupModels.contains(backup) { agent.backupModels.append(backup) }
                    }
                    done()
                }
                .buttonStyle(.cb(.primary, .small))
            }
        }
        .padding(12)
        .onAppear {
            let installed = ProviderID.allCases.filter { model.providers[$0]?.installed == true }
            // Default to the other installed provider: a backup on another service survives its limit.
            provider = installed.first { $0 != agent.provider && $0.supportsAccounts } ?? installed.first ?? agent.provider
            modelId = model.providerSettings.defaultModel(provider)
        }
    }
}

// MARK: - Chat Color

struct ChatColorPage: View {
    @Environment(AppModel.self) private var model
    let agent: Agent
    @State private var hex = ""
    @State private var hexError = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HelpText(text: String(localized: "Colors your messages in \(agent.name)'s own chats. Channels keep the usual color."))
            CBCard {
                VStack(alignment: .leading, spacing: 12) {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 7), spacing: 10) {
                        NoneSwatch(selected: agent.chatColor == nil) { set(nil) }
                        ForEach(ChatColor.swatches, id: \.hex) { swatch in
                            let on = agent.chatColor?.caseInsensitiveCompare(swatch.hex) == .orderedSame
                            Button { set(swatch.hex) } label: {
                                Circle().fill(Color(hexString: swatch.hex)).frame(width: 24, height: 24)
                                    .overlay(Circle().strokeBorder(Theme.text, lineWidth: on ? 2 : 0).padding(-4))
                                    .padding(4)
                                    .contentShape(Circle())
                            }
                            .buttonStyle(.plain)
                            .focusEffectDisabled()
                            .help(swatch.name)
                            .accessibilityLabel(swatch.name)
                            .accessibilityAddTraits(on ? .isSelected : [])
                        }
                    }
                    CBDivider()
                    HStack(spacing: 8) {
                        Text("Hex").font(.system(size: 13.5)).foregroundStyle(Theme.text)
                        Spacer()
                        CBTextField(placeholder: "#60A5FA", text: $hex, monospaced: true) { applyHex() }
                            .frame(width: 120)
                            .accessibilityLabel(String(localized: "Hex Color"))
                        Button(String(localized: "Apply"), action: applyHex).buttonStyle(.cb(.secondary, .small))
                    }
                    if hexError {
                        Text("Enter a color like #60A5FA.").font(.system(size: 11.5)).foregroundStyle(Theme.error)
                    }
                }
                .padding(12)
            }
            PageSection(title: String(localized: "Preview"))
            HStack {
                Spacer(minLength: 40)
                let fill = agent.chatColor.map { Color(hexString: $0) } ?? Theme.userBubble
                Text("This is how your messages look.")
                    .font(.system(size: 14))
                    .foregroundStyle(agent.chatColor.map { Color(hexString: ChatColor.textColor(on: $0)) } ?? Theme.text)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                    .background(UnevenRoundedRectangle(topLeadingRadius: Theme.bubbleRadius, bottomLeadingRadius: Theme.bubbleRadius,
                                                       bottomTrailingRadius: Theme.bubbleTailRadius, topTrailingRadius: Theme.bubbleRadius,
                                                       style: .continuous).fill(fill))
            }
            Text("Text switches between dark and light to stay readable.").font(.system(size: 11)).foregroundStyle(Theme.faint)
        }
        .onAppear { hex = agent.chatColor ?? "" }
    }

    private func set(_ value: String?) {
        hexError = false
        hex = value ?? ""
        model.changeAgentSettings(agent.id) { $0.chatColor = value }
    }

    private func applyHex() {
        if hex.trimmingCharacters(in: .whitespaces).isEmpty { set(nil); return }
        guard let value = ChatColor.normalizedHex(hex) else { hexError = true; return }
        set(value)
    }
}

private struct NoneSwatch: View {
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Circle().strokeBorder(Theme.lineStrong, lineWidth: 1.5)
                .overlay(Rectangle().fill(Theme.muted).frame(width: 1.5, height: 26).rotationEffect(.degrees(45)))
                .clipShape(Circle())
                .frame(width: 24, height: 24)
                .overlay(Circle().strokeBorder(Theme.text, lineWidth: selected ? 2 : 0).padding(-4))
                .padding(4)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .help("None")
        .accessibilityLabel("None")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

// MARK: - Permissions

struct PermissionsPage: View {
    @Environment(AppModel.self) private var model
    let agent: Agent

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            CBSegmented(selection: Binding(get: { agent.permission }, set: { value in
                guard var next = model.agent(id: agent.id) else { return }
                next.permission = value
                model.updateAgent(next)
            }), options: [(Permission.standard, Permission.standard.title),
                          (Permission.developer, Permission.developer.title),
                          (Permission.full, Permission.full.title)], compact: true)
            HelpText(text: agent.permission.help)
                .foregroundStyle(agent.permission == .full ? Theme.waiting : Theme.muted)
            if agent.permission == .developer {
                DeveloperRulesList(agent: agent)
            }
            Button(String(localized: "Folders")) { model.inspectorPage = .folders }
                .buttonStyle(CBLinkButtonStyle())
            ComputerUseToggle(agent: agent).padding(.top, 8)
        }
    }
}

/// Agent Settings › Permissions › Computer Use (PRD 7.16): off by default; offered once both macOS
/// permissions are granted, and only for Claude agents (the tool server serves Claude).
private struct ComputerUseToggle: View {
    @Environment(AppModel.self) private var model
    let agent: Agent

    var body: some View {
        let granted = model.computerPermissions.allGranted
        let claude = agent.provider == .claude
        VStack(alignment: .leading, spacing: 8) {
            PageSection(title: String(localized: "Computer Use"))
            CBCard {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Computer Use").font(.system(size: 13.5))
                        Text("See and operate apps on this Mac.").font(.system(size: 12)).foregroundStyle(Theme.muted)
                    }
                    Spacer()
                    Toggle(String(localized: "Computer Use"),
                           isOn: Binding(get: { agent.computerUse }, set: { model.setComputerUse($0, agentId: agent.id) }))
                        .toggleStyle(.cb)
                        .labelsHidden()
                        .disabled(!agent.computerUse && (!granted || !claude))
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
            }
            HelpText(text: helpText(granted: granted, claude: claude))
                .foregroundStyle(Theme.muted)
            if !granted {
                Button(String(localized: "Computer Use Settings")) { model.openSettings(.computerUse) }
                    .buttonStyle(CBLinkButtonStyle())
            }
        }
        .onAppear { model.refreshComputerPermissions() }
    }

    private func helpText(granted: Bool, claude: Bool) -> String {
        if !claude { return String(localized: "Computer Use works with Claude agents only.") }
        if !granted { return String(localized: "Crewbase needs Screen Recording and Accessibility first. Grant them in Settings › This Computer › Computer Use.") }
        return String(localized: "The agent asks in the chat before its first click or keystroke in each run. It never types into password fields.")
    }
}

// MARK: - Folders

struct FoldersPage: View {
    @Environment(AppModel.self) private var model
    let agent: Agent

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HelpText(text: agent.permission == .full
                     ? String(localized: "Full Access: the agent can work anywhere on your Mac. Excluded folders stay off-limits.")
                     : agent.permission == .developer
                     ? String(localized: "Developer: the agent works in its project and these folders. Changes anywhere else ask you first. Excluded folders stay off-limits.")
                     : String(localized: "Standard: the agent reads files and changes them only in these folders. Excluded folders stay off-limits."))
            PageSection(title: String(localized: "Always Included"))
            CBCard {
                FolderRow(title: String(localized: "Workspace"), path: agent.workspaceDir, onRemove: nil)
                CBDivider()
                FolderRow(title: String(localized: "Shared"), path: model.database?.paths.sharedDir.path ?? "\(AppInstance.current.workspaceDisplayPath)/Shared",
                          onRemove: nil)
            }
            PageSection(title: String(localized: "Added"))
            CBCard {
                ForEach(agent.extraFolders, id: \.self) { path in
                    FolderRow(title: nil, path: path) {
                        model.changeAgentSettings(agent.id) { $0.extraFolders.removeAll { $0 == path } }
                    }
                    CBDivider()
                }
                AddRow(title: String(localized: "Add Folder…")) { choose(excluded: false) }
            }
            PageSection(title: String(localized: "Excluded"))
            CBCard {
                ForEach(agent.excludedFolders, id: \.self) { path in
                    FolderRow(title: nil, path: path) {
                        model.changeAgentSettings(agent.id) { $0.excludedFolders.removeAll { $0 == path } }
                    }
                    CBDivider()
                }
                AddRow(title: String(localized: "Exclude Folder…")) { choose(excluded: true) }
            }
            HelpText(text: String(localized: "Excluded folders are listed as off-limits in the agent's instructions. Claude agents are also blocked from reading or changing them."))
        }
    }

    private func choose(excluded: Bool) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.prompt = excluded ? String(localized: "Exclude") : String(localized: "Add")
        panel.message = excluded ? String(localized: "Choose folders \(agent.name) must not open.")
                                 : String(localized: "Choose folders \(agent.name) may use.")
        guard panel.runModal() == .OK else { return }
        let paths = panel.urls.map { FolderAccess.normalized($0.path) }
        model.changeAgentSettings(agent.id) { agent in
            for path in paths {
                if excluded {
                    if !agent.excludedFolders.contains(path) { agent.excludedFolders.append(path) }
                    agent.extraFolders.removeAll { $0 == path }
                } else if !agent.extraFolders.contains(path) {
                    agent.extraFolders.append(path)
                }
            }
        }
    }
}

private struct FolderRow: View {
    let title: String?
    let path: String
    let onRemove: (() -> Void)?
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "folder").font(.system(size: 12)).foregroundStyle(Theme.muted).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title ?? (path as NSString).lastPathComponent).font(.system(size: 13.5)).foregroundStyle(Theme.text)
                    .lineLimit(1)
                Text((path as NSString).abbreviatingWithTildeInPath)
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundStyle(Theme.muted)
                    .lineLimit(2).truncationMode(.middle)
                    .fixedSize(horizontal: false, vertical: true)
                    .help(path)
            }
            Spacer(minLength: 6)
            Button {
                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
            } label: { Image(systemName: "arrow.up.forward.square").font(.system(size: 11)) }
                .buttonStyle(CBIconButtonStyle(size: 22))
                .opacity(hovering ? 1 : 0)
                .help("Reveal in Finder")
                .accessibilityLabel("Reveal in Finder")
            if let onRemove {
                Button(action: onRemove) { Image(systemName: "xmark").font(.system(size: 9, weight: .bold)) }
                    .buttonStyle(CBIconButtonStyle(size: 22))
                    .opacity(hovering ? 1 : 0.55)
                    .help("Remove")
                    .accessibilityLabel("Remove \((path as NSString).lastPathComponent)")
            }
        }
        .padding(.leading, 12)
        .padding(.trailing, 6)
        .padding(.vertical, 8)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
    }
}

// MARK: - Advanced

struct AdvancedPage: View {
    @Environment(AppModel.self) private var model
    let agent: Agent

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            CBCard {
                OptionRow(title: String(localized: "While Working")) {
                    CBSegmented(selection: Binding(get: { agent.whileWorking }, set: { value in
                        model.changeAgentSettings(agent.id) { $0.whileWorking = value }
                    }), options: [(WhileWorking.default, String(localized: "Default")),
                                  (WhileWorking.queue, String(localized: "Queue")),
                                  (WhileWorking.steer, String(localized: "Steer"))], compact: true)
                    .fixedSize()
                }
                Text(whileWorkingHelp).font(.system(size: 12)).foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 12)
                    .padding(.top, -4)
                    .padding(.bottom, 10)
                CBDivider()
                HStack(alignment: .center, spacing: 8) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Working Directory").font(.system(size: 13.5)).foregroundStyle(Theme.text)
                        Text((agent.workspaceDir as NSString).abbreviatingWithTildeInPath)
                            .font(.system(size: 12, design: .monospaced)).foregroundStyle(Theme.muted)
                            .lineLimit(2).truncationMode(.middle)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                            .help(agent.workspaceDir)
                    }
                    Spacer(minLength: 6)
                    Button {
                        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: agent.workspaceDir)])
                    } label: { Image(systemName: "folder") }
                        .buttonStyle(CBIconButtonStyle(size: 28))
                        .help("Reveal in Finder")
                        .accessibilityLabel("Reveal Workspace in Finder")
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
            }
            CBCard {
                OptionRow(title: String(localized: "New Chat"),
                          help: String(localized: "The agent starts fresh and can still look up this chat when it needs to. Its setup stays.")) {
                    Button(String(localized: "Start")) { model.startNewChat(agentId: agent.id) }
                        .buttonStyle(.cb(.secondary, .small))
                }
                CBDivider()
                OptionRow(title: String(localized: "Delete History"),
                          help: String(localized: "The messages of this chat go, and the agent forgets them. Its setup stays.")) {
                    Button(String(localized: "Delete")) { model.mainSheet = .deleteAgentHistory(agent.id) }
                        .buttonStyle(.cb(.danger, .small))
                }
            }
            CBCard {
                ToggleRow(title: String(localized: "Agent Starts New Chats"),
                          help: String(localized: "Let the agent start a new chat when its chat gets long. It saves notes first."),
                          isOn: agent.autoNewChat) { on in
                    model.changeAgentSettings(agent.id) { $0.autoNewChat = on }
                }
                CBDivider()
                ToggleRow(title: String(localized: "Show the Plan before Long Tasks"),
                          help: String(localized: "Before a long task, the agent shows its plan and waits for your go-ahead."),
                          isOn: agent.showPlanFirst) { on in
                    model.changeAgentSettings(agent.id) { $0.showPlanFirst = on }
                }
            }
            PageSection(title: String(localized: "Space"))
            CBSelect(label: String(localized: "Move to Space"),
                     selection: Binding(get: { agent.spaceId ?? "" }, set: { value in
                         let target = value.isEmpty ? nil : value
                         if target != agent.spaceId { model.mainSheet = .moveAgent(agentId: agent.id, toSpace: target) }
                     }),
                     options: model.activeSpaces.map { ($0.id, $0.name) } + [("", String(localized: "Personal"))])
            Text("Moving an agent moves its workspace folder to the space's folder.")
                .font(.system(size: 11)).foregroundStyle(Theme.faint)
        }
    }

    private var whileWorkingHelp: String {
        let resolved = agent.whileWorking.resolved(appDefault: model.whileWorkingDefault)
        let effect = resolved == .steer
            ? String(localized: "Steer: a new message stops the reply and continues with it at once.")
            : String(localized: "Queue: a new message waits and runs after the reply.")
        return agent.whileWorking == .default ? String(localized: "\(effect) (App default, in Settings › Agent Defaults.)") : effect
    }
}

// MARK: - Notify Me

struct NotifyMePage: View {
    @Environment(AppModel.self) private var model
    let agent: Agent

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HelpText(text: String(localized: "Choose when \(agent.name) sends you a desktop notification."))
            CBCard {
                ForEach(Array(NotifyLevel.allCases.enumerated()), id: \.element) { index, level in
                    if index > 0 { CBDivider() }
                    RadioRow(title: level.title, help: help(level), selected: agent.notifyLevel == level) {
                        model.changeAgentSettings(agent.id) { $0.notifyLevel = level }
                    }
                }
            }
            Button(String(localized: "Notification Settings")) { model.openSettings(.general) }
                .buttonStyle(CBLinkButtonStyle())
                .padding(.top, 2)
        }
    }

    private func help(_ level: NotifyLevel) -> String {
        switch level {
        case .all: String(localized: "Every reply you haven't seen, finished and failed tasks, and failed routines.")
        case .needsMe: String(localized: "Replies that end with a question, tasks that reach Needs You, and approvals.")
        case .nothing: String(localized: "No notifications. The same as Mute in the chat list.")
        }
    }
}

private struct RadioRow: View {
    let title: String
    let help: String
    let selected: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(alignment: .top, spacing: 10) {
                Circle()
                    .strokeBorder(selected ? Theme.accent : Theme.groupLabel, lineWidth: selected ? 4.5 : 1.5)
                    .frame(width: 15, height: 15)
                    .padding(.top, 1)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.system(size: 13.5)).foregroundStyle(Theme.text)
                    Text(help).font(.system(size: 12)).foregroundStyle(Theme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(hovering ? Theme.cardRaised : .clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .onHover { hovering = $0 }
        .accessibilityLabel(title)
        .accessibilityHint(help)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }
}
