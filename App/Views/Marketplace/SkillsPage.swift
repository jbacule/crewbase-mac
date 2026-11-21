import CrewbaseCore
import SwiftUI

/// Marketplace › Skills: Your Skills, the catalog by category, Create Skill, and import from a GitHub link
/// pasted into the search field.
struct SkillsPage: View {
    @Environment(AppModel.self) private var model
    @State private var search = ""
    @State private var importing = false
    @State private var importError: String?
    @State private var imported: String?

    var body: some View {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        let isLink = SkillImport.looksLikeLink(query)
        let installed = Set(model.skills.map(\.slug))
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                MarketplaceHeader(title: String(localized: "Skills"),
                                  subtitle: String(localized: "Instructions agents follow for one kind of work. Assign them in an agent's settings.")) {
                    Button {
                        model.mainSheet = .editSkill(id: nil)
                    } label: {
                        Label("Create Skill", systemImage: "plus")
                    }
                    .buttonStyle(.cb(.primary, .small))
                }
                CBSearchField(placeholder: String(localized: "Search skills or paste a GitHub link to a SKILL.md"), text: $search)
                    .onChange(of: search) {
                        importError = nil
                        if !search.isEmpty { imported = nil }
                    }
                if isLink { importCard(query) }
                if let imported {
                    Text("Imported \(imported). It's in Your Skills.").font(.system(size: 12.5)).foregroundStyle(Theme.success)
                }

                let mine = model.skills.filter { isLink || matches($0.name, $0.summary, query) }
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        CBSectionLabel(String(localized: "Your Skills"))
                        Spacer()
                        Text("\(model.skills.count) installed").font(.system(size: 12)).foregroundStyle(Theme.muted)
                    }
                    if mine.isEmpty {
                        CBCard {
                            BrandEmptyState(title: model.skills.isEmpty ? String(localized: "No Skills Yet") : String(localized: "No Skills Match"),
                                            message: model.skills.isEmpty
                                                ? String(localized: "Add one from the catalog below, create your own, or paste a GitHub link above.")
                                                : nil,
                                            markSize: 40)
                        }
                    } else {
                        CBCard {
                            ForEach(Array(mine.enumerated()), id: \.element.id) { index, skill in
                                if index > 0 { CBDivider() }
                                InstalledSkillRow(skill: skill, agents: model.skillAgentCounts[skill.id] ?? 0)
                            }
                        }
                    }
                }

                ForEach(SkillCatalog.categories, id: \.self) { category in
                    let entries = SkillCatalog.all.filter { $0.category == category && (isLink || matches($0.name, $0.summary, query)) }
                    if !entries.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            CBSectionLabel(category)
                            CBCard {
                                ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                                    if index > 0 { CBDivider() }
                                    CatalogSkillRow(entry: entry, installed: installed.contains(entry.slug))
                                }
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, 36)
            .padding(.vertical, 26)
            .frame(maxWidth: 980, alignment: .leading)
        }
        #if DEBUG
        .onAppear {
            if let link = model.debugSkillSearch {
                model.debugSkillSearch = nil
                search = link
            }
        }
        #endif
    }

    private func matches(_ name: String, _ summary: String, _ query: String) -> Bool {
        query.isEmpty || name.localizedCaseInsensitiveContains(query) || summary.localizedCaseInsensitiveContains(query)
    }

    @ViewBuilder private func importCard(_ link: String) -> some View {
        let raw = try? SkillImport.rawURL(from: link)
        CBCard {
            HStack(alignment: .center, spacing: 12) {
                Image(systemName: "arrow.down.doc").font(.system(size: 18)).foregroundStyle(Theme.accentText).frame(width: 30)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Import from GitHub").font(.system(size: 14, weight: .semibold))
                    Text(raw?.absoluteString ?? String(localized: "Link to a SKILL.md file or the folder that holds it."))
                        .font(.system(size: 11.5, design: raw == nil ? .default : .monospaced))
                        .foregroundStyle(raw == nil ? Theme.waiting : Theme.muted)
                        .lineLimit(2).truncationMode(.middle)
                }
                Spacer()
                Button(importing ? String(localized: "Importing…") : String(localized: "Import")) { runImport(link) }
                    .buttonStyle(.cb(.primary, .small))
                    .disabled(importing || raw == nil)
            }
            .padding(14)
        }
        if let importError {
            ErrorCard(title: String(localized: "Couldn't Import the Skill"), message: importError)
        }
    }

    private func runImport(_ link: String) {
        importing = true
        importError = nil
        Task {
            do {
                let skill = try await model.importSkill(link: link)
                search = ""
                imported = skill.name
            } catch {
                importError = error.localizedDescription
            }
            importing = false
        }
    }
}

private struct SourceBadge: View {
    let source: SkillSource

    var body: some View {
        switch source {
        case .marketplace: CBBadge(text: String(localized: "Catalog"))
        case .custom: CBBadge(text: String(localized: "Custom"), tone: .accent)
        case .github: CBBadge(text: String(localized: "GitHub"), tone: .success)
        }
    }
}

private struct InstalledSkillRow: View {
    @Environment(AppModel.self) private var model
    let skill: Skill
    let agents: Int
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 12) {
            Button {
                model.mainSheet = .editSkill(id: skill.id)
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "sparkles").font(.system(size: 14)).foregroundStyle(Theme.accentText).frame(width: 22)
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 7) {
                            Text(skill.name).font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.text)
                            SourceBadge(source: skill.source)
                        }
                        Text(skill.summary.isEmpty ? String(localized: "No description") : skill.summary)
                            .font(.system(size: 12.5)).foregroundStyle(Theme.muted).lineLimit(1)
                    }
                    Spacer(minLength: 8)
                    Text(agents == 1 ? String(localized: "1 agent") : String(localized: "\(agents) agents"))
                        .font(.system(size: 12)).foregroundStyle(Theme.faint)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .focusEffectDisabled()
            .accessibilityLabel("\(skill.name), \(agents) agents")
            .accessibilityHint("Opens the skill to view or edit")
            Button {
                model.mainSheet = .deleteSkill(skill.id)
            } label: {
                Image(systemName: "trash")
            }
            .buttonStyle(CBIconButtonStyle(size: 28))
            .opacity(hovering ? 1 : 0.55)
            .accessibilityLabel("Delete \(skill.name)")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(hovering ? Theme.cardRaised.opacity(0.5) : .clear)
        .onHover { hovering = $0 }
    }
}

private struct CatalogSkillRow: View {
    @Environment(AppModel.self) private var model
    let entry: CatalogSkill
    let installed: Bool

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(entry.name).font(.system(size: 14, weight: .semibold))
                Text(entry.summary).font(.system(size: 12.5)).foregroundStyle(Theme.muted).lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 10)
            if installed { CBBadge(text: String(localized: "Added"), tone: .success) }
            Button(installed ? String(localized: "Assign") : String(localized: "Add")) {
                model.mainSheet = .addSkill(slug: entry.slug)
            }
            .buttonStyle(.cb(installed ? .ghost : .secondary, .small))
            .accessibilityLabel(installed ? "Assign \(entry.name)" : "Add \(entry.name)")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }
}

// MARK: - Sheets

/// Installs a catalog skill and optionally assigns it to an agent.
struct AddSkillSheet: View {
    @Environment(AppModel.self) private var model
    let slug: String
    @State private var agentId = ""
    @State private var error: String?

    var body: some View {
        let entry = SkillCatalog.entry(slug: slug)
        let installed = model.skills.contains { $0.slug == slug }
        CBSheetPanel(title: installed ? String(localized: "Assign \(entry?.name ?? slug)") : String(localized: "Add \(entry?.name ?? slug)"),
                     width: 520, close: { model.mainSheet = nil }) {
            if let entry {
                Text(entry.summary).font(.system(size: 13)).foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
                ScrollView {
                    Text(entry.body).font(.system(size: 12, design: .monospaced)).foregroundStyle(Theme.text)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                        .padding(12)
                }
                .frame(height: 180)
                .background(RoundedRectangle(cornerRadius: Theme.fieldRadius).fill(Theme.card))
                .overlay(RoundedRectangle(cornerRadius: Theme.fieldRadius).strokeBorder(Theme.line))
            }
            CBFieldLabel(title: String(localized: "Assign To")) {
                CBSelect(label: String(localized: "Assign To"), selection: $agentId,
                         options: [("", installed ? String(localized: "Choose an agent") : String(localized: "Don't assign yet"))]
                            + model.visibleAgents.map { ($0.id, $0.agent.name) })
            }
            if let error { Text(error).font(.system(size: 12)).foregroundStyle(Theme.error) }
        } footer: {
            Button("Cancel") { model.mainSheet = nil }.buttonStyle(.cbGhost)
            Button(installed ? String(localized: "Assign Skill") : String(localized: "Add Skill")) {
                error = model.installSkill(slug: slug, assignTo: agentId.isEmpty ? nil : agentId)
                if error == nil { model.mainSheet = nil }
            }
            .buttonStyle(.cbPrimary)
            .disabled(installed && agentId.isEmpty)
            .keyboardShortcut(.defaultAction)
        }
        .onAppear {
            // Assigning an installed skill starts on the selected agent; a new one starts unassigned.
            if installed, let id = model.selectedAgentId, model.visibleAgents.contains(where: { $0.id == id }) { agentId = id }
        }
    }
}

/// Create Skill, or view and edit an installed one.
struct SkillEditorSheet: View {
    @Environment(AppModel.self) private var model
    let skillId: String?
    @State private var name = ""
    @State private var summary = ""
    @State private var bodyText = ""
    @State private var error: String?

    var body: some View {
        let skill = skillId.flatMap { id in model.skills.first { $0.id == id } }
        let agents = skill.map { model.skillAgentCounts[$0.id] ?? 0 } ?? 0
        CBSheetPanel(title: skill == nil ? String(localized: "Create Skill") : String(localized: "Edit Skill"), width: 600,
                     close: { model.mainSheet = nil }) {
            if let skill {
                HStack(spacing: 8) {
                    SourceBadge(source: skill.source)
                    Text(agents == 1 ? String(localized: "Used by 1 agent") : String(localized: "Used by \(agents) agents"))
                        .font(.system(size: 12)).foregroundStyle(Theme.muted)
                    Text("·").foregroundStyle(Theme.faint)
                    Text(".claude/skills/\(skill.slug)/SKILL.md").font(.system(size: 11.5, design: .monospaced)).foregroundStyle(Theme.faint)
                }
            }
            CBFieldLabel(title: String(localized: "Name")) {
                CBTextField(placeholder: String(localized: "e.g. Weekly Report"), text: $name)
            }
            CBFieldLabel(title: String(localized: "Description")) {
                CBTextField(placeholder: String(localized: "One line: when the agent should use it"), text: $summary)
            }
            CBFieldLabel(title: String(localized: "Instructions (Markdown)")) {
                CBTextEditor(placeholder: String(localized: "# Weekly Report\n\n1. Gather what shipped this week…"),
                             text: $bodyText, minHeight: 220, maxHeight: 320, monospaced: true)
            }
            if let error { Text(error).font(.system(size: 12)).foregroundStyle(Theme.error) }
        } footer: {
            if let skill {
                Button("Delete Skill…") { model.mainSheet = .deleteSkill(skill.id) }.buttonStyle(.cb(.danger, .small))
                Spacer()
            }
            Button("Cancel") { model.mainSheet = nil }.buttonStyle(.cbGhost)
            Button(skill == nil ? String(localized: "Create Skill") : String(localized: "Save Changes")) { save(skill) }
                .buttonStyle(.cbPrimary)
                .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
                .keyboardShortcut(.defaultAction)
        }
        .onAppear {
            if let skill {
                name = skill.name
                summary = skill.summary
                bodyText = skill.body
            }
        }
    }

    private func save(_ skill: Skill?) {
        if let skill {
            error = model.updateSkill(id: skill.id, name: name, summary: summary, body: bodyText)
        } else {
            switch model.createSkill(name: name, summary: summary, body: bodyText) {
            case .success: error = nil
            case .failure(let e): error = e.localizedDescription
            }
        }
        if error == nil { model.mainSheet = nil }
    }
}

struct DeleteSkillSheet: View {
    @Environment(AppModel.self) private var model
    let skillId: String

    var body: some View {
        let skill = model.skills.first { $0.id == skillId }
        let agents = model.skillAgentCounts[skillId] ?? 0
        CBSheetPanel(title: String(localized: "Delete Skill"), width: 440, close: { model.mainSheet = nil }) {
            Text("Delete \(skill?.name ?? String(localized: "this skill"))?").font(.system(size: 14, weight: .medium))
            Text(agents == 0
                 ? String(localized: "It's removed from Your Skills.")
                 : String(localized: "It's removed from Your Skills and from the \(agents) agent(s) using it, starting with their next run."))
                .font(.system(size: 12.5)).foregroundStyle(Theme.muted)
                .fixedSize(horizontal: false, vertical: true)
        } footer: {
            Button("Cancel") { model.mainSheet = nil }.buttonStyle(.cbGhost)
            Button("Delete Skill") {
                model.deleteSkill(id: skillId)
                model.mainSheet = nil
            }
            .buttonStyle(.cbDanger)
        }
    }
}
