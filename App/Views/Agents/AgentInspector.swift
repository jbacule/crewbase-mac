import AppKit
import CrewbaseCore
import SwiftUI

/// Agent settings, in a panel on the right of the chat (PRD 7.3.4): Header, Brain, Knows, Does, Rules and
/// Notify Me. Rows with "›" push a sub-page (back arrow, centered title).
struct AgentInspector: View {
    @Environment(AppModel.self) private var model
    let agent: Agent

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                Text(title).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                    .padding(.horizontal, 44)
                    .accessibilityAddTraits(.isHeader)
                HStack(spacing: 6) {
                    if model.inspectorPage != .main {
                        Button {
                            model.inspectorPage = .main
                        } label: {
                            Image(systemName: "chevron.left")
                        }
                        .buttonStyle(CBIconButtonStyle(size: 30))
                        .help("Back")
                        .accessibilityLabel("Back")
                    }
                    Spacer()
                    Button {
                        model.inspectorOpen = false
                    } label: {
                        Image(systemName: "xmark")
                    }
                    .buttonStyle(CBIconButtonStyle(size: 30))
                    .help("Close")
                    .accessibilityLabel("Close Agent Settings")
                }
            }
            .padding(.horizontal, 10)
            .frame(height: 52)
            CBDivider()
            ScrollView {
                Group {
                    switch model.inspectorPage {
                    case .main: InspectorMain(agent: agent)
                    case .profile: InspectorProfile(agent: agent)
                    case .instructions: InspectorInstructions(agent: agent)
                    case .memories: InspectorMemories(agent: agent)
                    case .skills: InspectorSkills(agent: agent)
                    case .backupModels: BackupModelsPage(agent: agent)
                    case .chatColor: ChatColorPage(agent: agent)
                    case .permissions: PermissionsPage(agent: agent)
                    case .folders: FoldersPage(agent: agent)
                    case .advanced: AdvancedPage(agent: agent)
                    case .notifyMe: NotifyMePage(agent: agent)
                    case .code: CodePage(agent: agent)
                    }
                }
                .padding(16)
                .id(agent.id)
            }
        }
        .background(Theme.pane)
    }

    private var title: String {
        switch model.inspectorPage {
        case .main: String(localized: "Agent Settings")
        case .profile: String(localized: "Avatar")
        case .instructions: String(localized: "Instructions")
        case .memories: String(localized: "Memories")
        case .skills: String(localized: "Skills")
        case .backupModels: String(localized: "Backup Models")
        case .chatColor: String(localized: "Chat Color")
        case .permissions: String(localized: "Permissions")
        case .folders: String(localized: "Folders")
        case .advanced: String(localized: "Advanced")
        case .notifyMe: String(localized: "Notify Me")
        case .code: String(localized: "Code")
        }
    }
}

extension ProviderID {
    /// The small provider square on model rows (design board).
    var tint: Color {
        switch self {
        case .claude: Color(hexString: "#D97757")
        case .codex: Color(hexString: "#10A37F")
        case .gemini: Color(hexString: "#60A5FA")
        case .opencode: Theme.muted
        }
    }
}

/// A 14 pt rounded square in the provider's tint.
struct ProviderSquare: View {
    let provider: ProviderID
    var body: some View {
        RoundedRectangle(cornerRadius: 4, style: .continuous).fill(provider.tint).frame(width: 14, height: 14)
            .accessibilityHidden(true)
    }
}

extension NotifyLevel {
    var title: String {
        switch self {
        case .all: String(localized: "All Activity")
        case .needsMe: String(localized: "Needs Me")
        case .nothing: String(localized: "Nothing")
        }
    }
}

// MARK: - Main page

private struct InspectorMain: View {
    @Environment(AppModel.self) private var model
    let agent: Agent
    @State private var memoryCount = 0
    @State private var skillIds: Set<String> = []

    var body: some View {
        let files = model.libraryFiles.filter { $0.agentId == agent.id }.count
        VStack(alignment: .leading, spacing: 0) {
            ProfileHeader(agent: agent)

            CBSectionLabel(String(localized: "Brain"), narrow: true).padding(.top, 16).padding(.bottom, 7)
            CBCard {
                ModelRow(agent: agent)
                CBDivider()
                InspectorRow(title: String(localized: "Backup Models"), value: backupValue) {
                    model.inspectorPage = .backupModels
                }
                CBDivider()
                InspectorRow(title: String(localized: "Chat Color"), value: ChatColor.name(agent.chatColor),
                             swatch: agent.chatColor) {
                    model.inspectorPage = .chatColor
                }
            }

            CBSectionLabel(String(localized: "Knows"), narrow: true).padding(.top, 16).padding(.bottom, 7)
            CBCard {
                InspectorRow(title: String(localized: "Instructions"),
                             value: agent.instructions.isEmpty ? String(localized: "Add") : "") {
                    model.inspectorPage = .instructions
                }
                CBDivider()
                InspectorRow(title: String(localized: "Memories"), value: String(localized: "\(memoryCount) saved")) {
                    model.inspectorPage = .memories
                }
                CBDivider()
                InspectorRow(title: String(localized: "Skills"), value: String(localized: "\(skillIds.count) assigned")) {
                    model.inspectorPage = .skills
                }
                CBDivider()
                InspectorRow(title: String(localized: "Files"),
                             value: files == 1 ? String(localized: "1 file") : String(localized: "\(files) files")) {
                    model.openLibrary(agentId: agent.id)
                }
            }

            CBSectionLabel(String(localized: "Does"), narrow: true).padding(.top, 16).padding(.bottom, 7)
            CBCard {
                InspectorRow(title: String(localized: "Routines"),
                             value: String(localized: "\(model.routineCount(agentId: agent.id)) active")) {
                    model.openSchedule(agentId: agent.id)
                }
                CBDivider()
                InspectorRow(title: String(localized: "Usage"), value: "") {
                    model.openUsage(agentId: agent.id)
                }
                CBDivider()
                InspectorRow(title: String(localized: "Apps"), value: String(localized: "All Agents")) {
                    model.openMarketplace(.apps)
                }
            }

            CBSectionLabel(String(localized: "Code"), narrow: true).padding(.top, 16).padding(.bottom, 7)
            CBCard {
                InspectorRow(title: String(localized: "Project"),
                             value: agent.projectPath.map { URL(fileURLWithPath: $0).lastPathComponent } ?? String(localized: "None")) {
                    model.inspectorPage = .code
                }
                if agent.projectPath != nil {
                    CBDivider()
                    InspectorRow(title: String(localized: "New Chats Start In"),
                                 value: agent.worktreeByDefault ? String(localized: "New Worktree") : String(localized: "Checkout")) {
                        model.inspectorPage = .code
                    }
                }
            }

            CBSectionLabel(String(localized: "Rules"), narrow: true).padding(.top, 16).padding(.bottom, 7)
            CBCard {
                InspectorRow(title: String(localized: "Permissions"), value: agent.permission.title) {
                    model.inspectorPage = .permissions
                }
                CBDivider()
                InspectorRow(title: String(localized: "Folders"), value: foldersValue) {
                    model.inspectorPage = .folders
                }
                CBDivider()
                InspectorRow(title: String(localized: "Advanced"), value: "") {
                    model.inspectorPage = .advanced
                }
                CBDivider()
                InspectorRow(title: String(localized: "Notify Me"), value: agent.notifyLevel.title) {
                    model.inspectorPage = .notifyMe
                }
                CBDivider()
                HStack {
                    Text("Suggest Next Prompt").font(.system(size: 13.5))
                    Spacer()
                    CBSelect(label: String(localized: "Suggest Next Prompt"),
                             selection: Binding(get: { model.nextPromptSettings.mode(agentId: agent.id) },
                                                set: { model.setSuggestNextPrompt($0, agentId: agent.id) }),
                             options: NextPromptMode.allCases.map { ($0, nextPromptTitle($0)) },
                             width: 120)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .help(String(localized: "After a reply, show one suggested next prompt in the composer. Default follows Settings › General."))
            }

            CBCard {
                HStack {
                    Text("Show on the Agent Dock").font(.system(size: 13.5))
                    Spacer()
                    Toggle(String(localized: "Show on the Agent Dock"), isOn: Binding(get: { model.isOnDock(.agent(agent.id)) },
                                                                                set: { model.setOnDock(.agent(agent.id), $0) }))
                    .toggleStyle(.cb)
                    .labelsHidden()
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
            }
            .padding(.top, 16)

            Button(String(localized: "Delete Agent…")) { model.mainSheet = .deleteAgent(agent.id) }
                .buttonStyle(.cb(.danger, .small))
                .padding(.top, 14)
        }
        .task(id: agent.id) { await observe() }
        .task(id: agent.id) { await observeSkills() }
        .onAppear {
            model.refreshLibrary()
        }
    }

    private func nextPromptTitle(_ mode: NextPromptMode) -> String {
        switch mode {
        case .default:
            model.nextPromptSettings.enabled ? String(localized: "Default (On)") : String(localized: "Default (Off)")
        case .on: String(localized: "On")
        case .off: String(localized: "Off")
        }
    }

    private var backupValue: String {
        guard !agent.backupModels.isEmpty else { return String(localized: "None") }
        return agent.askBeforeSwitching ? String(localized: "Ask First") : String(localized: "Switch Automatically")
    }

    private var foldersValue: String {
        let added = agent.extraFolders.count, excluded = agent.excludedFolders.count
        if added == 0, excluded == 0 { return String(localized: "Workspace and Shared") }
        var parts: [String] = []
        if added > 0 { parts.append(String(localized: "\(added) added")) }
        if excluded > 0 { parts.append(String(localized: "\(excluded) excluded")) }
        return parts.joined(separator: " · ")
    }

    private func observe() async {
        guard let db = model.database else { return }
        do {
            for try await list in db.observeMemories(agentId: agent.id) { memoryCount = list.count }
        } catch {}
    }

    private func observeSkills() async {
        guard let db = model.database else { return }
        do {
            for try await ids in db.observeAssignedSkillIds(agentId: agent.id) { skillIds = ids }
        } catch {}
    }
}

/// Avatar (with an edit badge), Name, Title and Description. Text changes save after a short pause.
private struct ProfileHeader: View {
    @Environment(AppModel.self) private var model
    let agent: Agent
    @State private var draft: Agent?
    @State private var saveTask: Task<Void, Never>?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button {
                model.inspectorPage = .profile
            } label: {
                AgentAvatar(name: agent.name, color: agent.color, size: 56)
                    .overlay(alignment: .bottomTrailing) {
                        Image(systemName: "pencil")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(Theme.text)
                            .frame(width: 20, height: 20)
                            .background(Circle().fill(Theme.cardRaised))
                            .overlay(Circle().strokeBorder(Theme.pane, lineWidth: 2))
                            .offset(x: 5, y: 5)
                    }
                    .contentShape(Rectangle())
            }
            .buttonStyle(CBPlainFocusStyle(radius: 16))
            .focusEffectDisabled()
            .help("Edit Avatar")
            .accessibilityLabel("Edit Avatar")
            .frame(maxWidth: .infinity)
            .padding(.top, 2)
            .padding(.bottom, 4)
            CBFieldLabel(title: String(localized: "Name")) {
                CBTextField(placeholder: String(localized: "Name"), text: binding(\.name))
            }
            CBFieldLabel(title: String(localized: "Title")) {
                CBTextField(placeholder: String(localized: "Describe what your agent does"), text: binding(\.title))
            }
            CBFieldLabel(title: String(localized: "Description")) {
                CBTextEditor(placeholder: String(localized: "A sentence or two about this agent"),
                             text: binding(\.summary), minHeight: 58, maxHeight: 120)
            }
        }
        .onChange(of: agent.id) { draft = nil }
        .onDisappear { flush() }
    }

    private func binding(_ key: WritableKeyPath<Agent, String>) -> Binding<String> {
        Binding(get: { (draft ?? agent)[keyPath: key] }, set: { value in
            var next = draft ?? agent
            next[keyPath: key] = value
            draft = next
            saveTask?.cancel()
            saveTask = Task {
                try? await Task.sleep(for: .milliseconds(400))
                guard !Task.isCancelled else { return }
                flush()
            }
        })
    }

    private func flush() {
        guard let draft, let current = model.agent(id: draft.id) else { return }
        var saved = current
        saved.name = draft.name
        saved.title = draft.title
        saved.summary = draft.summary
        guard saved != current else { return }
        model.updateAgent(saved)
    }
}

/// Brain › Model: provider square, "Sonnet 5.5 · Medium · account"; opens the model menu.
private struct ModelRow: View {
    @Environment(AppModel.self) private var model
    let agent: Agent
    @State private var hovering = false

    var body: some View {
        let info = agent.provider.info
        let parts = [info.shortModelName(agent.model), agent.effort?.capitalized,
                     agent.accountId != nil ? model.account(for: agent)?.displayName : nil].compactMap { $0 }
        CBMenuButton(accessibilityLabel: String(localized: "Model, \(parts.joined(separator: ", "))")) {
            HStack(spacing: 10) {
                ProviderSquare(provider: agent.provider)
                Text("Model").font(.system(size: 13.5)).foregroundStyle(Theme.text).lineLimit(1).fixedSize()
                Spacer(minLength: 8)
                Text(parts.joined(separator: " · ")).font(.system(size: 12.5)).foregroundStyle(Theme.muted)
                    .lineLimit(1).truncationMode(.tail)
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(Theme.groupLabel)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(hovering ? Theme.cardRaised : .clear)
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
        } menu: {
            ModelMenuContent(agent: agent, providers: model.providers)
        }
    }
}

/// A row that pushes a sub-page: title, value and "›". Values never wrap.
struct InspectorRow: View {
    let title: String
    let value: String
    /// A color dot before the value (Chat Color).
    var swatch: String?
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Text(title).font(.system(size: 13.5)).foregroundStyle(Theme.text).lineLimit(1).fixedSize()
                Spacer(minLength: 10)
                if let swatch {
                    Circle().fill(Color(hexString: swatch)).frame(width: 14, height: 14)
                }
                if !value.isEmpty {
                    Text(value).font(.system(size: 12.5)).foregroundStyle(Theme.muted)
                        .lineLimit(1).truncationMode(.tail).minimumScaleFactor(0.9)
                }
                Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold)).foregroundStyle(Theme.groupLabel)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(hovering ? Theme.cardRaised : .clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .onHover { hovering = $0 }
        .accessibilityLabel(value.isEmpty ? title : "\(title), \(value)")
    }
}

// MARK: - Avatar

private struct InspectorProfile: View {
    @Environment(AppModel.self) private var model
    let agent: Agent

    static let colors = ["#2DD4BF", "#60A5FA", "#A78BFA", "#F472B6", "#FB923C", "#FBBF24", "#34D399", "#F87171"]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                AgentAvatar(agent: agent, size: 52)
                Text("The icon shows the first letter of the name in the agent's color.")
                    .font(.system(size: 12)).foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            CBFieldLabel(title: String(localized: "Color")) {
                CBSwatchPicker(selection: Binding(get: { agent.color }, set: { c in update { $0.color = c } }),
                               colors: Self.colors, size: 16)
            }
            Text("Changes save automatically.").font(.system(size: 11)).foregroundStyle(Theme.faint)
        }
    }

    private func update(_ change: (inout Agent) -> Void) {
        guard var next = model.agent(id: agent.id) else { return }
        change(&next)
        model.updateAgent(next)
    }
}

// MARK: - Instructions

private struct InspectorInstructions: View {
    @Environment(AppModel.self) private var model
    let agent: Agent
    @State private var text = ""
    @State private var saveTask: Task<Void, Never>?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Tell \(agent.name) how to work: its job, tone and rules. It reads these at the start of every run.")
                .font(.system(size: 12)).foregroundStyle(Theme.muted)
                .fixedSize(horizontal: false, vertical: true)
            CBTextEditor(placeholder: String(localized: "e.g. Keep answers under 200 words. Always cite sources."),
                         text: $text, minHeight: 220, maxHeight: 460)
            Text("Changes save automatically.").font(.system(size: 11)).foregroundStyle(Theme.faint)
        }
        .onAppear { text = agent.instructions }
        .onChange(of: text) {
            saveTask?.cancel()
            saveTask = Task {
                try? await Task.sleep(for: .milliseconds(400))
                guard !Task.isCancelled else { return }
                save()
            }
        }
        .onDisappear { save() }
    }

    private func save() {
        guard text != agent.instructions, let current = model.agents.first(where: { $0.id == agent.id })?.agent else { return }
        var next = current
        next.instructions = text
        model.updateAgent(next)
    }
}

// MARK: - Memories

private struct InspectorMemories: View {
    @Environment(AppModel.self) private var model
    let agent: Agent
    @State private var memories: [Memory] = []
    @State private var shared: [Memory] = []
    @State private var draft = ""
    @State private var error: String?

    var body: some View {
        let limit = model.database?.memoryLimit() ?? MemoryLimit.defaultValue
        VStack(alignment: .leading, spacing: 10) {
            Text("Facts \(agent.name) keeps about you. It saves them itself when you ask it to remember something.")
                .font(.system(size: 12)).foregroundStyle(Theme.muted)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 6) {
                CBTextField(placeholder: String(localized: "Add a memory"), text: $draft, onSubmit: add)
                Button(String(localized: "Add"), action: add)
                    .buttonStyle(.cb(.secondary, .small))
                    .disabled(draft.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            if let error { Text(error).font(.system(size: 11.5)).foregroundStyle(Theme.error) }
            HStack {
                CBSectionLabel(String(localized: "Saved"), narrow: true)
                Spacer()
                Text("\(memories.count) of \(limit)").font(.system(size: 11)).foregroundStyle(Theme.faint)
            }
            if memories.isEmpty {
                BrandEmptyState(title: String(localized: "No Memories Yet"),
                                message: String(localized: "Add a fact above, or tell the agent to remember something in chat."),
                                markSize: 40)
            } else {
                CBCard {
                    ForEach(Array(memories.enumerated()), id: \.element.id) { index, memory in
                        if index > 0 { CBDivider() }
                        MemoryRow(memory: memory) { model.deleteMemory(memory) }
                    }
                }
            }
            if let space = model.space(for: agent) {
                HStack {
                    CBSectionLabel(String(localized: "Shared with \(space.name)"), narrow: true)
                    Spacer()
                    Button(String(localized: "Edit")) { model.openSpaceSettings(space.id) }
                        .buttonStyle(CBLinkButtonStyle())
                }
                .padding(.top, 8)
                if shared.isEmpty {
                    Text("Nothing shared yet.").font(.system(size: 12.5)).foregroundStyle(Theme.faint)
                } else {
                    CBCard {
                        ForEach(Array(shared.enumerated()), id: \.element.id) { index, memory in
                            if index > 0 { CBDivider() }
                            MemoryRow(memory: memory, onDelete: nil)
                        }
                    }
                }
            }
        }
        .task(id: agent.id) {
            guard let db = model.database else { return }
            do { for try await list in db.observeMemories(agentId: agent.id) { memories = list } } catch {}
        }
        .task(id: agent.spaceId) {
            guard let db = model.database, let spaceId = agent.spaceId else { shared = []; return }
            do { for try await list in db.observeSpaceMemories(spaceId: spaceId) { shared = list } } catch {}
        }
    }

    private func add() {
        error = model.addMemory(agentId: agent.id, text: draft)
        if error == nil { draft = "" }
    }
}

struct MemoryRow: View {
    let memory: Memory
    let onDelete: (() -> Void)?
    @State private var hovering = false

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(memory.text).font(.system(size: 12.5)).foregroundStyle(Theme.text)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                Text([memory.savedBy ?? String(localized: "You"), RelativeTime.string(fromMillis: memory.createdAt)]
                    .joined(separator: " · "))
                    .font(.system(size: 11)).foregroundStyle(Theme.faint)
            }
            Spacer(minLength: 4)
            if let onDelete {
                Button(action: onDelete) { Image(systemName: "xmark").font(.system(size: 10, weight: .semibold)) }
                    .buttonStyle(CBIconButtonStyle(size: 22))
                    .opacity(hovering ? 1 : 0.55)
                    .help("Delete Memory")
                    .accessibilityLabel("Delete Memory")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .onHover { hovering = $0 }
    }
}

// MARK: - Skills

private struct InspectorSkills: View {
    @Environment(AppModel.self) private var model
    let agent: Agent
    @State private var assigned: Set<String> = []

    var body: some View {
        let installedSlugs = Set(model.skills.map(\.slug))
        let catalog = SkillCatalog.all.filter { !installedSlugs.contains($0.slug) }
        VStack(alignment: .leading, spacing: 10) {
            Text(agent.provider.info.nativeSkills
                 ? String(localized: "Assigned skills are written to the agent's workspace before each run.")
                 : String(localized: "Assigned skills are added to the agent's instructions before each run."))
                .font(.system(size: 12)).foregroundStyle(Theme.muted)
                .fixedSize(horizontal: false, vertical: true)
            if !model.skills.isEmpty {
                CBSectionLabel(String(localized: "Your Skills"), narrow: true).padding(.top, 4)
                CBCard {
                    ForEach(Array(model.skills.enumerated()), id: \.element.id) { index, skill in
                        if index > 0 { CBDivider() }
                        SkillRow(name: skill.name, summary: skill.summary, on: assigned.contains(skill.id)) { on in
                            model.setSkill(slug: skill.slug, assigned: on, agentId: agent.id)
                        }
                    }
                }
            }
            ForEach(SkillCatalog.categories, id: \.self) { category in
                let entries = catalog.filter { $0.category == category }
                if !entries.isEmpty {
                    CBSectionLabel(category, narrow: true).padding(.top, 6)
                    CBCard {
                        ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                            if index > 0 { CBDivider() }
                            SkillRow(name: entry.name, summary: entry.summary, on: false) { on in
                                model.setSkill(slug: entry.slug, assigned: on, agentId: agent.id)
                            }
                        }
                    }
                }
            }
            Button(String(localized: "Browse Skills")) { model.openMarketplace(.skills) }
                .buttonStyle(CBLinkButtonStyle())
                .padding(.top, 6)
        }
        .task(id: agent.id) {
            guard let db = model.database else { return }
            do { for try await ids in db.observeAssignedSkillIds(agentId: agent.id) { assigned = ids } } catch {}
        }
    }
}

private struct SkillRow: View {
    let name: String
    let summary: String
    let on: Bool
    let set: (Bool) -> Void

    var body: some View {
        Toggle(isOn: Binding(get: { on }, set: { set($0) })) {
            VStack(alignment: .leading, spacing: 2) {
                Text(name).font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.text)
                Text(summary).font(.system(size: 11.5)).foregroundStyle(Theme.muted).lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .toggleStyle(.cbCheckbox)
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .accessibilityLabel(name)
    }
}
