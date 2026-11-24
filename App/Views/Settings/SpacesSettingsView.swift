import AppKit
import CrewbaseCore
import SwiftUI

/// Settings › Spaces: one space's settings (PRD 7.13).
struct SpacesSettingsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let space = model.space(id: model.settingsSpaceId) ?? model.spaces.first {
            ScrollView {
                SpaceSettingsPage(space: space)
                    .padding(.horizontal, 28)
                    .padding(.vertical, 22)
                    .id(space.id)
            }
        } else {
            BrandEmptyState(title: String(localized: "No Spaces Yet"),
                            message: String(localized: "A space groups related agents with their brief, shared memories, default accounts and folder."),
                            markSize: 52) {
                Button(String(localized: "New Space")) { model.settingsSheet = .newSpace }
                    .buttonStyle(.cbPrimary)
            }
            .frame(maxWidth: 420, maxHeight: .infinity)
        }
    }
}

private struct SpaceSettingsPage: View {
    @Environment(AppModel.self) private var model
    let space: Space
    @State private var name = ""
    @State private var brief = ""
    @State private var saveTask: Task<Void, Never>?

    var body: some View {
        let agentCount = model.agents(inSpace: space.id).count
        VStack(alignment: .leading, spacing: 20) {
            HStack(alignment: .center, spacing: 14) {
                SpaceIcon(space: space, size: 48)
                VStack(alignment: .leading, spacing: 4) {
                    TextField("", text: $name, prompt: Text("Space Name").foregroundStyle(Theme.faint))
                        .textFieldStyle(.plain)
                        .font(.system(size: 20, weight: .semibold))
                        .focusEffectDisabled()
                        .onSubmit(save)
                        .accessibilityLabel("Space Name")
                    Text([agentCount == 1 ? String(localized: "1 agent") : String(localized: "\(agentCount) agents"),
                          space.archived ? String(localized: "Archived") : nil].compactMap { $0 }.joined(separator: " · "))
                        .font(.system(size: 12.5)).foregroundStyle(Theme.muted)
                }
                Spacer()
                CBSwatchPicker(selection: Binding(get: { space.color }, set: { color in
                    var next = space
                    next.color = color
                    model.updateSpace(next)
                }), colors: Space.swatches)
            }

            HStack(alignment: .top, spacing: 22) {
                VStack(alignment: .leading, spacing: 18) {
                    VStack(alignment: .leading, spacing: 6) {
                        CBSectionLabel(String(localized: "Space Brief"))
                        CBTextEditor(placeholder: String(localized: "What this space is about: the people, rules and tone. Markdown is fine."),
                                     text: $brief, minHeight: 150, maxHeight: 260)
                        Text("Every agent in this space reads this before its own instructions.")
                            .font(.system(size: 12)).foregroundStyle(Theme.faint)
                    }
                    SharedMemoriesSection(space: space)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                VStack(alignment: .leading, spacing: 18) {
                    DefaultAccountsSection(space: space)
                    SpaceAppConnectionsSection(space: space)
                    VStack(alignment: .leading, spacing: 6) {
                        CBSectionLabel(String(localized: "Folder"))
                        CBCard {
                            VStack(alignment: .leading, spacing: 10) {
                                Text(verbatim: "\(AppInstance.current.workspaceDisplayPath)/\(space.slug)/")
                                    .font(.system(size: 12.5, design: .monospaced)).foregroundStyle(Theme.text)
                                    .lineLimit(2).textSelection(.enabled)
                                Button(String(localized: "Reveal in Finder")) {
                                    let dir = model.database?.paths.spaceDir(slug: space.slug)
                                    if let dir {
                                        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                                        NSWorkspace.shared.activateFileViewerSelecting([dir])
                                    }
                                }
                                .buttonStyle(.cb(.secondary, .small))
                            }
                            .padding(12)
                        }
                    }
                    HStack(spacing: 8) {
                        Button(space.archived ? String(localized: "Unarchive Space") : String(localized: "Archive Space")) {
                            model.setSpaceArchived(!space.archived, space)
                        }
                        .buttonStyle(.cb(.ghost, .small))
                        .help("Archived spaces and their agents are hidden from lists.")
                        Button(String(localized: "Delete Space…")) { model.settingsSheet = .deleteSpace(space) }
                            .buttonStyle(.cb(.danger, .small))
                    }
                    Text(space.archived
                         ? String(localized: "This space and its agents are hidden from lists.")
                         : String(localized: "Archiving hides the space and its agents from lists. Delete works once the space is empty."))
                        .font(.system(size: 11.5)).foregroundStyle(Theme.faint)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(width: 300, alignment: .leading)
            }
        }
        .onAppear {
            name = space.name
            brief = space.brief
        }
        .onChange(of: brief) { scheduleSave() }
        .onChange(of: name) { scheduleSave() }
        .onDisappear(perform: save)
    }

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task {
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled else { return }
            save()
        }
    }

    private func save() {
        guard let current = model.space(id: space.id) else { return }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard current.brief != brief || (current.name != trimmed && !trimmed.isEmpty) else { return }
        var next = current
        next.brief = brief
        if !trimmed.isEmpty { next.name = trimmed }
        model.updateSpace(next)
    }
}

private struct SharedMemoriesSection: View {
    @Environment(AppModel.self) private var model
    let space: Space
    @State private var memories: [Memory] = []
    @State private var draft = ""
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                CBSectionLabel(String(localized: "Shared Memories"))
                Spacer()
                Text("\(memories.count) saved").font(.system(size: 12)).foregroundStyle(Theme.muted)
            }
            HStack(spacing: 6) {
                CBTextField(placeholder: String(localized: "Add a fact about \(space.name)"), text: $draft, onSubmit: add)
                Button(String(localized: "Add"), action: add)
                    .buttonStyle(.cb(.secondary, .small))
                    .disabled(draft.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            if let error { Text(error).font(.system(size: 11.5)).foregroundStyle(Theme.error) }
            if memories.isEmpty {
                CBCard {
                    BrandEmptyState(title: String(localized: "No Shared Memories"),
                                    message: String(localized: "Agents in this space save facts about \(space.name) here, and every agent in the space reads them."),
                                    markSize: 40)
                        .padding(.horizontal, 16)
                }
            } else {
                CBCard {
                    ForEach(Array(memories.enumerated()), id: \.element.id) { index, memory in
                        if index > 0 { CBDivider() }
                        MemoryRow(memory: memory) { model.deleteMemory(memory) }
                    }
                }
            }
        }
        .task(id: space.id) {
            guard let db = model.database else { return }
            do { for try await list in db.observeSpaceMemories(spaceId: space.id) { memories = list } } catch {}
        }
    }

    private func add() {
        error = model.addMemory(spaceId: space.id, text: draft)
        if error == nil { draft = "" }
    }
}

private struct DefaultAccountsSection: View {
    @Environment(AppModel.self) private var model
    let space: Space

    var body: some View {
        let providers = ProviderID.allCases.filter { $0.supportsAccounts && !model.accounts(for: $0).isEmpty }
        VStack(alignment: .leading, spacing: 6) {
            CBSectionLabel(String(localized: "Default Accounts"))
            CBCard {
                ForEach(Array(providers.enumerated()), id: \.element) { index, provider in
                    if index > 0 { CBDivider() }
                    HStack(spacing: 10) {
                        ProviderMark(provider: provider, size: 22, active: true)
                        Text(provider.info.name).font(.system(size: 13)).fixedSize()
                        Spacer(minLength: 6)
                        let fallback = model.defaultAccount(for: provider)
                        CBSelect(label: String(localized: "\(provider.info.name) Account"),
                                 selection: Binding(get: { space.defaultAccountId(for: provider) ?? "" }, set: { id in
                                     model.setSpaceDefaultAccount(space, provider: provider, accountId: id.isEmpty ? nil : id)
                                 }),
                                 options: [("", String(localized: "Default · \(fallback?.displayName ?? "None")"))]
                                    + model.accounts(for: provider).map { ($0.id, $0.displayName) },
                                 width: 160)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                }
            }
            Text("Agents in this space set to Default use these. An agent's own account choice wins.")
                .font(.system(size: 12)).foregroundStyle(Theme.faint)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// App Connections (PRD 7.13): the space's own connections, what falls back to Global, and the per-app
/// "Only Use This Space's Connection" switches.
private struct SpaceAppConnectionsSection: View {
    @Environment(AppModel.self) private var model
    let space: Space

    var body: some View {
        let fallbackOff = Set(space.globalFallbackOff)
        let withGlobal = AppID.allCases.filter { model.connection($0, spaceId: nil) != nil }
        VStack(alignment: .leading, spacing: 6) {
            CBSectionLabel(String(localized: "App Connections"))
            CBCard {
                ForEach(Array(AppID.allCases.enumerated()), id: \.element) { index, app in
                    if index > 0 { CBDivider() }
                    row(app, fallbackOff: fallbackOff)
                }
                if !withGlobal.isEmpty {
                    CBDivider()
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Only Use This Space's Connection").font(.system(size: 13, weight: .medium))
                        Text("On: agents here never use your Global connection for that app.")
                            .font(.system(size: 11.5)).foregroundStyle(Theme.faint)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.horizontal, 12)
                    .padding(.top, 10)
                    ForEach(withGlobal) { app in
                        HStack(spacing: 8) {
                            Text(app.info.name).font(.system(size: 12.5))
                            Spacer()
                            Toggle(isOn: Binding(get: { fallbackOff.contains(app.rawValue) },
                                                 set: { model.setGlobalFallback(off: $0, app: app, space: space) })) {
                                EmptyView()
                            }
                            .toggleStyle(.cb)
                            .accessibilityLabel("Only Use \(space.name)'s \(app.info.name) Connection")
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 3)
                    }
                    Spacer().frame(height: 8)
                }
            }
            Text("Green rows are connected for \(space.name) only. Agents here use those first, then your Global connections.")
                .font(.system(size: 12)).foregroundStyle(Theme.faint)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func accounts(_ connections: [AppConnection]) -> String? {
        let names = connections.compactMap(\.account).filter { !$0.isEmpty }
        return names.isEmpty ? nil : names.joined(separator: ", ")
    }

    @ViewBuilder private func row(_ app: AppID, fallbackOff: Set<String>) -> some View {
        let own = model.connections(app, spaceId: space.id)
        let global = model.connections(app, spaceId: nil)
        let usesGlobal = own.isEmpty && !global.isEmpty && !fallbackOff.contains(app.rawValue)
        HStack(spacing: 10) {
            AppMark(app: app, size: 26)
            VStack(alignment: .leading, spacing: 1) {
                Text(app.info.name).font(.system(size: 13))
                Group {
                    if !own.isEmpty {
                        Text(accounts(own) ?? String(localized: "This space")).foregroundStyle(Theme.accentText)
                            .help("Connected for \(space.name) only")
                    } else if usesGlobal {
                        Text("Global · \(accounts(global) ?? "")").foregroundStyle(Theme.muted)
                    } else {
                        Text("Not connected").foregroundStyle(Theme.faint)
                    }
                }
                .font(.system(size: 11.5)).lineLimit(1)
            }
            Spacer(minLength: 6)
            if app.allowsSeveralAccounts, !own.isEmpty {
                // The Connect sheet lists the space's accounts, each with its own Disconnect.
                Button(String(localized: "Manage Accounts")) { model.settingsSheet = .connectApp(app, spaceId: space.id) }
                    .buttonStyle(.cb(.ghost, .small))
                    .accessibilityLabel("Manage \(app.info.name) Accounts for \(space.name)")
            } else if let only = own.first {
                Button(String(localized: "Disconnect")) { model.settingsSheet = .disconnectApp(only) }
                    .buttonStyle(.cb(.ghost, .small))
                    .accessibilityLabel("Disconnect \(app.info.name) for \(space.name)")
            } else {
                Button(String(localized: "+ Connect")) { model.settingsSheet = .connectApp(app, spaceId: space.id) }
                    .buttonStyle(.cb(.secondary, .small))
                    .accessibilityLabel("Connect \(app.info.name) for \(space.name)")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }
}

/// Delete Space: only when empty; otherwise offers to move its agents to Personal first.
struct DeleteSpaceSheet: View {
    @Environment(AppModel.self) private var model
    let space: Space
    @State private var error: String?

    var body: some View {
        let count = model.agents(inSpace: space.id).count
        CBSheetPanel(title: String(localized: "Delete Space"), width: 460, close: { model.settingsSheet = nil }) {
            Text("Delete \(space.name)?").font(.system(size: 14, weight: .medium))
            Text(count == 0
                 ? String(localized: "Its brief and shared memories are deleted. Its empty folder is removed.")
                 : String(localized: "\(space.name) still has \(count) agent(s). Move them to Personal first; their folders move to \(AppInstance.current.workspaceDisplayPath)/Personal/ and their chats stay."))
                .font(.system(size: 12.5)).foregroundStyle(Theme.muted)
                .fixedSize(horizontal: false, vertical: true)
            if let error { Text(error).font(.system(size: 12)).foregroundStyle(Theme.error) }
        } footer: {
            Button("Cancel") { model.settingsSheet = nil }.buttonStyle(.cbGhost)
            Button(count == 0 ? String(localized: "Delete Space") : String(localized: "Move Agents and Delete")) {
                error = model.deleteSpace(space, moveAgentsToPersonal: count > 0)
                if error == nil { model.settingsSheet = nil }
            }
            .buttonStyle(.cbDanger)
        }
    }
}
