import CrewbaseCore
import SwiftUI

/// New Channel: name, space, and 2 to 8 agents. The first agent ticked leads the channel.
struct NewChannelSheet: View {
    @Environment(AppModel.self) private var model
    @State private var name = ""
    @State private var spaceKey: String
    @State private var query = ""
    /// Ticked agents in the order they were picked.
    @State private var picked: [String] = []
    @State private var error: String?

    init(spaceId: String?) {
        _spaceKey = State(initialValue: spaceId ?? "")
    }

    private var canCreate: Bool {
        !name.trimmingCharacters(in: .whitespaces).isEmpty && Channel.memberRange.contains(picked.count)
    }

    var body: some View {
        let agents = model.visibleAgents.map(\.agent).filter { agent in
            let q = query.trimmingCharacters(in: .whitespaces)
            return q.isEmpty || agent.name.localizedCaseInsensitiveContains(q) || agent.summary.localizedCaseInsensitiveContains(q)
        }
        // Agents of the chosen space first.
        .sorted { a, b in
            let target = spaceKey.isEmpty ? nil : spaceKey
            if (a.spaceId == target) != (b.spaceId == target) { return a.spaceId == target }
            return a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
        CBSheetPanel(title: String(localized: "New Channel"), width: 500, close: { model.mainSheet = nil }) {
            CBFieldLabel(title: String(localized: "Channel Name")) {
                CBTextField(placeholder: String(localized: "Ex: Project Falcon"), text: $name) { create() }
            }
            CBFieldLabel(title: String(localized: "Space")) {
                CBSelect(label: String(localized: "Space"), selection: $spaceKey,
                         options: model.activeSpaces.map { ($0.id, $0.name) } + [("", String(localized: "Personal"))])
            }
            CBFieldLabel(title: String(localized: "Add Agents")) {
                CBSearchField(placeholder: String(localized: "Search agents"), text: $query)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if agents.isEmpty {
                        Text("No agents match.").font(.system(size: 12.5)).foregroundStyle(Theme.faint).padding(12)
                    }
                    ForEach(agents) { agent in
                        let on = picked.contains(agent.id)
                        Toggle(isOn: Binding(get: { on }, set: { value in
                            if value {
                                if picked.count < Channel.memberRange.upperBound { picked.append(agent.id) }
                            } else {
                                picked.removeAll { $0 == agent.id }
                            }
                        })) {
                            HStack(spacing: 9) {
                                AgentAvatar(emoji: agent.avatar, color: agent.color, size: 26,
                                            spaceColor: model.spaceColor(for: agent))
                                Text(agent.name).font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.text)
                                    .lineLimit(1).fixedSize()
                                Text(agent.summary.isEmpty ? agent.title : agent.summary)
                                    .font(.system(size: 12.5)).foregroundStyle(Theme.muted).lineLimit(1)
                                Spacer(minLength: 4)
                                if picked.first == agent.id {
                                    Text("Lead").font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.accentText)
                                }
                            }
                            .padding(.vertical, 6)
                        }
                        .toggleStyle(.cbCheckbox)
                        .disabled(!on && picked.count >= Channel.memberRange.upperBound)
                        .padding(.horizontal, 10)
                        .accessibilityLabel(agent.name)
                    }
                }
            }
            .frame(height: 240)
            .background(RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous).fill(Theme.card))
            .overlay(RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous).strokeBorder(Theme.line))
            Text(picked.count < 2 ? String(localized: "Pick 2 to 8 agents. The first one you pick leads the channel.")
                 : String(localized: "\(picked.count) agents. The lead answers messages that name no one, or hands them on."))
                .font(.system(size: 11.5)).foregroundStyle(Theme.faint)
            if let error { Text(error).font(.system(size: 12)).foregroundStyle(Theme.error) }
        } footer: {
            Button(String(localized: "Create"), action: create)
                .buttonStyle(.cbPrimary)
                .disabled(!canCreate)
                .keyboardShortcut(.defaultAction)
        }
    }

    private func create() {
        guard canCreate else { return }
        error = model.createChannel(name: name, spaceId: spaceKey.isEmpty ? nil : spaceKey, memberIds: picked)
        if error == nil { model.mainSheet = nil }
    }
}
