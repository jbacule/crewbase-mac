import AppKit
import CrewbaseCore
import SwiftUI

/// Agent settings, in a panel on the right of the chat (PRD 7.3). Sub-pages slide in for the profile,
/// instructions, memories and skills.
struct AgentInspector: View {
    @Environment(AppModel.self) private var model
    let agent: Agent

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                if model.inspectorPage != .main {
                    Button {
                        model.inspectorPage = .main
                    } label: {
                        Image(systemName: "chevron.left")
                    }
                    .buttonStyle(CBIconButtonStyle(size: 28))
                    .accessibilityLabel("Back")
                }
                Text(title).font(.system(size: 14, weight: .semibold)).accessibilityAddTraits(.isHeader)
                Spacer()
                Button {
                    model.inspectorOpen = false
                } label: {
                    Image(systemName: "xmark")
                }
                .buttonStyle(CBIconButtonStyle(size: 28))
                .help("Close")
                .accessibilityLabel("Close Agent Settings")
            }
            .padding(.leading, model.inspectorPage == .main ? 16 : 8)
            .padding(.trailing, 10)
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
        case .profile: String(localized: "Profile")
        case .instructions: String(localized: "Instructions")
        case .memories: String(localized: "Memories")
        case .skills: String(localized: "Skills")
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
        VStack(alignment: .leading, spacing: 12) {
            Button {
                model.inspectorPage = .profile
            } label: {
                HStack(spacing: 12) {
                    AgentAvatar(emoji: agent.avatar, color: agent.color, size: 52, spaceColor: model.spaceColor(for: agent))
                    VStack(alignment: .leading, spacing: 3) {
                        Text(agent.name).font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.text)
                        Text(agent.title.isEmpty ? String(localized: "Add a title and summary") : agent.title)
                            .font(.system(size: 12.5)).foregroundStyle(Theme.muted).lineLimit(2)
                    }
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold)).foregroundStyle(Theme.faint)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .focusEffectDisabled()
            .accessibilityLabel("Edit Profile, \(agent.name)")

            CBSectionLabel(String(localized: "Brain"), narrow: true).padding(.top, 6)
            BrainGrid(agent: agent)

            CBSectionLabel(String(localized: "Knows"), narrow: true).padding(.top, 6)
            CBCard {
                InspectorRow(title: String(localized: "Instructions"),
                             value: agent.instructions.isEmpty ? String(localized: "Add") : String(localized: "Edit")) {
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
                CBDivider()
                InspectorRow(title: String(localized: "Routines"),
                             value: String(localized: "\(model.routineCount(agentId: agent.id)) active")) {
                    model.openSchedule(agentId: agent.id)
                }
            }

            CBSectionLabel(String(localized: "Rules"), narrow: true).padding(.top, 6)
            CBCard {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Permissions").font(.system(size: 13))
                    CBSegmented(selection: Binding(get: { agent.permission }, set: { value in
                        var next = agent
                        next.permission = value
                        model.updateAgent(next)
                    }), options: [(Permission.standard, String(localized: "Standard")),
                                  (Permission.full, String(localized: "Full Access"))])
                    Text(agent.permission == .full
                         ? String(localized: "Full Access lets this agent run any command and change any file on your Mac without asking. Use it only for agents you trust.")
                         : String(localized: "The agent can read files, search the web and edit files in its workspace. Other actions are blocked."))
                        .font(.system(size: 11.5))
                        .foregroundStyle(agent.permission == .full ? Theme.waiting : Theme.faint)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(12)
                CBDivider()
                HStack {
                    Text("Pin to Dock").font(.system(size: 13))
                    Spacer()
                    Toggle(String(localized: "Pin to Dock"), isOn: Binding(get: { agent.pinnedToDock }, set: { value in
                        var next = agent
                        next.pinnedToDock = value
                        model.updateAgent(next)
                    }))
                    .toggleStyle(.cb)
                    .labelsHidden()
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
            }

            CBSectionLabel(String(localized: "Space"), narrow: true).padding(.top, 6)
            CBSelect(label: String(localized: "Move to Space"),
                     selection: Binding(get: { agent.spaceId ?? "" }, set: { value in
                         let target = value.isEmpty ? nil : value
                         if target != agent.spaceId { model.mainSheet = .moveAgent(agentId: agent.id, toSpace: target) }
                     }),
                     options: model.activeSpaces.map { ($0.id, $0.name) } + [("", String(localized: "Personal"))])
            Text("Moving an agent moves its workspace folder to the space's folder.")
                .font(.system(size: 11)).foregroundStyle(Theme.faint)

            Button(String(localized: "Delete Agent…")) { model.mainSheet = .deleteAgent(agent.id) }
                .buttonStyle(.cb(.danger, .small))
                .padding(.top, 10)
        }
        .task(id: agent.id) { await observe() }
        .task(id: agent.id) { await observeSkills() }
        .onAppear {
            model.refreshLibrary()
        }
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

/// Provider (installed only), account, model and effort in a 2 × 2 grid.
private struct BrainGrid: View {
    @Environment(AppModel.self) private var model
    let agent: Agent

    var body: some View {
        let info = agent.provider.info
        let installed = ProviderID.allCases.filter { model.providers[$0]?.installed == true || $0 == agent.provider }
        let columns = [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)]
        LazyVGrid(columns: columns, alignment: .leading, spacing: 10) {
            CBFieldLabel(title: String(localized: "Provider")) {
                CBSelect(label: String(localized: "Provider"),
                         selection: Binding(get: { agent.provider }, set: { provider in
                             model.setModel(agentId: agent.id, provider: provider,
                                            model: model.providerSettings.defaultModel(provider), effort: agent.effort)
                         }),
                         options: installed.map { ($0, $0.info.name) })
            }
            CBFieldLabel(title: String(localized: "Account")) {
                if agent.provider.supportsAccounts {
                    let fallback = model.fallbackAccount(for: agent)
                    CBSelect(label: String(localized: "Account"),
                             selection: Binding(get: { agent.accountId ?? "" }, set: { id in
                                 model.setAgentAccount(agentId: agent.id, accountId: id.isEmpty ? nil : id)
                             }),
                             options: [("", String(localized: "Default (\(fallback?.displayName ?? "None"))"))]
                                + model.accounts(for: agent.provider).map { ($0.id, $0.displayName) })
                } else {
                    Text("CLI sign-in").font(.system(size: 13)).foregroundStyle(Theme.muted)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .modifier(CBFieldChrome(focused: false))
                }
            }
            CBFieldLabel(title: String(localized: "Model")) {
                CBSelect(label: String(localized: "Model"),
                         selection: Binding(get: { agent.model }, set: { value in
                             model.setModel(agentId: agent.id, provider: agent.provider, model: value, effort: agent.effort)
                         }),
                         options: model.providerSettings.visibleModels(agent.provider, keeping: agent.model)
                            .map { ($0.id, $0.name.replacingOccurrences(of: "Claude ", with: "")) })
            }
            CBFieldLabel(title: String(localized: "Effort")) {
                if info.efforts.isEmpty {
                    Text("CLI Default").font(.system(size: 13)).foregroundStyle(Theme.muted)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .modifier(CBFieldChrome(focused: false))
                } else {
                    CBSelect(label: String(localized: "Effort"),
                             selection: Binding(get: { agent.effort ?? "" }, set: { value in
                                 model.setModel(agentId: agent.id, provider: agent.provider, model: agent.model, effort: value)
                             }),
                             options: info.efforts.map { ($0, $0.capitalized) })
                }
            }
        }
    }
}

private struct InspectorRow: View {
    let title: String
    let value: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack {
                Text(title).font(.system(size: 13)).foregroundStyle(Theme.text)
                Spacer()
                Text(value).font(.system(size: 12.5)).foregroundStyle(Theme.muted)
                Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold)).foregroundStyle(Theme.faint)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(hovering ? Theme.cardRaised : .clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .onHover { hovering = $0 }
        .accessibilityLabel("\(title), \(value)")
    }
}

// MARK: - Profile

private struct InspectorProfile: View {
    @Environment(AppModel.self) private var model
    let agent: Agent
    @State private var draft: Agent?
    @State private var saveTask: Task<Void, Never>?

    static let emojis = ["🤖", "✨", "🔭", "🧪", "🗺️", "☀️", "🚀", "💬", "✏️", "📊", "🧭", "🛠️", "📚", "🎯", "🧠", "🦉"]
    static let colors = ["#2DD4BF", "#60A5FA", "#A78BFA", "#F472B6", "#FB923C", "#FBBF24", "#34D399", "#F87171"]

    var body: some View {
        let value = draft ?? agent
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                AgentAvatar(emoji: value.avatar, color: value.color, size: 52)
                CBFieldLabel(title: String(localized: "Avatar")) {
                    CBTextField(placeholder: String(localized: "Emoji"), text: binding(\.avatar, limit: 2))
                        .frame(width: 70)
                }
            }
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(28), spacing: 6), count: 8), spacing: 6) {
                ForEach(Self.emojis, id: \.self) { emoji in
                    Button {
                        update { $0.avatar = emoji }
                    } label: {
                        Text(emoji).font(.system(size: 15)).frame(width: 28, height: 28)
                            .background(RoundedRectangle(cornerRadius: 7)
                                .fill(value.avatar == emoji ? Theme.cardRaised : .clear))
                    }
                    .buttonStyle(.plain)
                    .focusEffectDisabled()
                    .accessibilityLabel("Avatar \(emoji)")
                }
            }
            CBFieldLabel(title: String(localized: "Color")) {
                CBSwatchPicker(selection: Binding(get: { value.color }, set: { c in update { $0.color = c } }),
                               colors: Self.colors, size: 16)
            }
            CBFieldLabel(title: String(localized: "Name")) {
                CBTextField(placeholder: String(localized: "Name"), text: binding(\.name))
            }
            CBFieldLabel(title: String(localized: "Title")) {
                CBTextField(placeholder: String(localized: "What this agent does"), text: binding(\.title))
            }
            CBFieldLabel(title: String(localized: "Summary")) {
                CBTextEditor(placeholder: String(localized: "A sentence or two about this agent"),
                             text: binding(\.summary), minHeight: 70)
            }
            Text("Changes save automatically.").font(.system(size: 11)).foregroundStyle(Theme.faint)
        }
        .onAppear { draft = agent }
        .onDisappear { flush() }
    }

    private func binding(_ key: WritableKeyPath<Agent, String>, limit: Int? = nil) -> Binding<String> {
        Binding(get: { (draft ?? agent)[keyPath: key] }, set: { value in
            update { agent in
                if let limit {
                    agent[keyPath: key] = String(value.prefix(limit))
                } else {
                    agent[keyPath: key] = value
                }
            }
        })
    }

    private func update(_ change: (inout Agent) -> Void) {
        var next = draft ?? agent
        change(&next)
        draft = next
        saveTask?.cancel()
        saveTask = Task {
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            flush()
        }
    }

    private func flush() {
        guard let draft, draft != agent else { return }
        var saved = draft
        // Provider, model and account changes made elsewhere meanwhile win.
        saved.provider = agent.provider
        saved.model = agent.model
        saved.effort = agent.effort
        saved.accountId = agent.accountId
        model.updateAgent(saved)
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
