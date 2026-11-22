import CrewbaseCore
import SwiftUI

/// Channel Settings, in a panel on the right of the channel (PRD 7.3.3).
struct ChannelInspector: View {
    @Environment(AppModel.self) private var model
    let channelId: String

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                if model.channelInspectorPage != .main {
                    Button { model.channelInspectorPage = .main } label: { Image(systemName: "chevron.left") }
                        .buttonStyle(CBIconButtonStyle(size: 28))
                        .accessibilityLabel("Back")
                }
                Text(title).font(.system(size: 14, weight: .semibold)).accessibilityAddTraits(.isHeader)
                Spacer()
                Button { model.channelInspectorOpen = false } label: { Image(systemName: "xmark") }
                    .buttonStyle(CBIconButtonStyle(size: 28))
                    .help("Close")
                    .accessibilityLabel("Close Channel Settings")
            }
            .padding(.leading, model.channelInspectorPage == .main ? 16 : 8)
            .padding(.trailing, 10)
            .frame(height: 52)
            CBDivider()
            ScrollView {
                Group {
                    if let summary = model.channel(id: channelId) {
                        switch model.channelInspectorPage {
                        case .main: ChannelSettingsMain(summary: summary)
                        case .memories: ChannelMemoriesPage(channel: summary.channel)
                        case .addMember: AddChannelMemberPage(summary: summary)
                        }
                    }
                }
                .padding(16)
                .id(channelId)
            }
        }
        .background(Theme.pane)
    }

    private var title: String {
        switch model.channelInspectorPage {
        case .main: String(localized: "Channel Settings")
        case .memories: String(localized: "Memories")
        case .addMember: String(localized: "Add Member")
        }
    }
}

private struct ChannelSettingsMain: View {
    @Environment(AppModel.self) private var model
    let summary: ChannelSummary
    @State private var draft: Channel?
    @State private var saveTask: Task<Void, Never>?
    @State private var memoryCount = 0

    var body: some View {
        let value = draft ?? summary.channel
        VStack(alignment: .leading, spacing: 12) {
            ChannelAvatarStack(members: summary.members, size: 52)
                .frame(maxWidth: .infinity)
                .padding(.bottom, 4)
            CBFieldLabel(title: String(localized: "Name")) {
                CBTextField(placeholder: String(localized: "Channel name"), text: binding(\.name))
            }
            CBFieldLabel(title: String(localized: "Title")) {
                CBTextField(placeholder: String(localized: "Describe what this channel does"), text: binding(\.title))
            }
            CBFieldLabel(title: String(localized: "Instructions")) {
                CBTextEditor(placeholder: String(localized: "What will this channel work on?"), text: binding(\.instructions),
                             minHeight: 70, maxHeight: 200)
            }
            Text("Every member reads these in the channel.").font(.system(size: 11)).foregroundStyle(Theme.faint)
            CBFieldLabel(title: String(localized: "Space")) {
                CBSelect(label: String(localized: "Space"),
                         selection: Binding(get: { value.spaceId ?? "" }, set: { key in
                             var next = value
                             next.spaceId = key.isEmpty ? nil : key
                             save(next, now: true)
                         }),
                         options: model.activeSpaces.map { ($0.id, $0.name) } + [("", String(localized: "Personal"))])
            }

            CBCard {
                HStack(alignment: .top, spacing: 10) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Keep Memories in This Channel").font(.system(size: 13))
                        Text("Agents save what they learn here as channel memories. Their other chats don't see them.")
                            .font(.system(size: 11.5)).foregroundStyle(Theme.faint)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 6)
                    Toggle(String(localized: "Keep Memories in This Channel"),
                           isOn: Binding(get: { value.keepMemories }, set: { on in
                               var next = value
                               next.keepMemories = on
                               save(next, now: true)
                           }))
                        .toggleStyle(.cb)
                        .labelsHidden()
                }
                .padding(12)
                CBDivider()
                SettingsLinkRow(title: String(localized: "Memories"), value: String(localized: "\(memoryCount) saved")) {
                    model.channelInspectorPage = .memories
                }
            }

            CBCard {
                ActionRow(title: String(localized: "New Conversation"),
                          help: String(localized: "The members forget the earlier messages. The channel setup stays."),
                          button: String(localized: "Start"), destructive: false) {
                    try? model.database?.startNewChannelConversation(channelId: summary.id)
                }
                CBDivider()
                ActionRow(title: String(localized: "Delete History"),
                          help: String(localized: "The messages go, and the members forget them. The channel setup stays."),
                          button: String(localized: "Delete"), destructive: true) {
                    model.mainSheet = .deleteChannelHistory(summary.id)
                }
            }

            CBSectionLabel(String(localized: "Members"), narrow: true).padding(.top, 6)
            CBCard {
                ForEach(Array(summary.members.enumerated()), id: \.element.id) { index, agent in
                    if index > 0 { CBDivider() }
                    MemberRow(summary: summary, agent: agent)
                }
                CBDivider()
                Button {
                    model.channelInspectorPage = .addMember
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "plus").font(.system(size: 11, weight: .semibold))
                        Text("Add Member").font(.system(size: 13))
                        Spacer()
                    }
                    .foregroundStyle(summary.members.count >= Channel.memberRange.upperBound ? Theme.faint : Theme.accentText)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .focusEffectDisabled()
                .disabled(summary.members.count >= Channel.memberRange.upperBound)
            }
            if let error = model.channelError {
                Text(error).font(.system(size: 11.5)).foregroundStyle(Theme.error)
            }

            Button(String(localized: "Delete Channel…")) { model.mainSheet = .deleteChannel(summary.id) }
                .buttonStyle(.cb(.danger, .small))
                .padding(.top, 10)
        }
        .onChange(of: summary.channel) { if saveTask == nil { draft = nil } }
        .onDisappear { flush() }
        .task(id: summary.id) {
            guard let db = model.database else { return }
            do { for try await list in db.observeChannelMemories(channelId: summary.id) { memoryCount = list.count } } catch {}
        }
    }

    private func binding(_ key: WritableKeyPath<Channel, String>) -> Binding<String> {
        Binding(get: { (draft ?? summary.channel)[keyPath: key] }, set: { text in
            var next = draft ?? summary.channel
            next[keyPath: key] = text
            save(next, now: false)
        })
    }

    private func save(_ next: Channel, now: Bool) {
        draft = next
        saveTask?.cancel()
        if now {
            saveTask = nil
            flush()
            return
        }
        saveTask = Task {
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            saveTask = nil
            flush()
        }
    }

    private func flush() {
        guard let draft, draft != summary.channel, !draft.name.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        model.updateChannel(draft)
    }
}

private struct SettingsLinkRow: View {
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

private struct ActionRow: View {
    let title: String
    let help: String
    let button: String
    let destructive: Bool
    let action: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 13))
                Text(help).font(.system(size: 11.5)).foregroundStyle(Theme.faint).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 6)
            Button(button, action: action).buttonStyle(.cb(destructive ? .danger : .secondary, .small))
        }
        .padding(12)
    }
}

/// A member: avatar and name, the lead's crown (click to make another member the lead), remove on hover.
private struct MemberRow: View {
    @Environment(AppModel.self) private var model
    let summary: ChannelSummary
    let agent: Agent
    @State private var hovering = false

    var body: some View {
        let isLead = summary.leadId == agent.id
        let canRemove = summary.members.count > Channel.memberRange.lowerBound
        HStack(spacing: 9) {
            AgentAvatar(emoji: agent.avatar, color: agent.color, size: 26, spaceColor: model.spaceColor(for: agent))
            VStack(alignment: .leading, spacing: 1) {
                Text(agent.name).font(.system(size: 13, weight: .medium)).lineLimit(1)
                if isLead { Text("Channel Lead").font(.system(size: 11)).foregroundStyle(Theme.faint) }
            }
            Spacer(minLength: 4)
            Button {
                if !isLead { try? model.database?.setChannelLead(channelId: summary.id, agentId: agent.id) }
            } label: {
                Image(systemName: isLead ? "crown.fill" : "crown")
                    .font(.system(size: 11))
                    .foregroundStyle(isLead ? Theme.working : Theme.faint)
                    .opacity(isLead || hovering ? 1 : 0)
            }
            .buttonStyle(CBIconButtonStyle(size: 24))
            .help(isLead ? String(localized: "\(agent.name) leads this channel")
                  : String(localized: "Make \(agent.name) the Channel Lead"))
            .accessibilityLabel(isLead ? "Channel Lead" : "Make \(agent.name) the Channel Lead")
            if hovering {
                Button { model.removeChannelMember(summary.id, agentId: agent.id) } label: {
                    Image(systemName: "minus.circle").font(.system(size: 12))
                }
                .buttonStyle(CBIconButtonStyle(size: 24))
                .disabled(!canRemove)
                .help(canRemove ? String(localized: "Remove \(agent.name)") : String(localized: "A channel needs at least 2 members"))
                .accessibilityLabel("Remove \(agent.name)")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
    }
}

private struct ChannelMemoriesPage: View {
    @Environment(AppModel.self) private var model
    let channel: Channel
    @State private var memories: [Memory] = []
    @State private var draft = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Facts kept in \(channel.name). Only this channel's runs read them.")
                .font(.system(size: 12)).foregroundStyle(Theme.muted)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 6) {
                CBTextField(placeholder: String(localized: "Add a memory"), text: $draft, onSubmit: add)
                Button(String(localized: "Add"), action: add)
                    .buttonStyle(.cb(.secondary, .small))
                    .disabled(draft.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            if memories.isEmpty {
                BrandEmptyState(title: String(localized: "No Memories Yet"),
                                message: channel.keepMemories
                                    ? String(localized: "Members save what they learn here.")
                                    : String(localized: "Turn on Keep Memories in This Channel, or add one above."),
                                markSize: 40)
            } else {
                CBCard {
                    ForEach(Array(memories.enumerated()), id: \.element.id) { index, memory in
                        if index > 0 { CBDivider() }
                        MemoryRow(memory: memory) { model.deleteMemory(memory) }
                    }
                }
            }
        }
        .task(id: channel.id) {
            guard let db = model.database else { return }
            do { for try await list in db.observeChannelMemories(channelId: channel.id) { memories = list } } catch {}
        }
    }

    private func add() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        _ = try? model.database?.addMemory(channelId: channel.id, text: text)
        draft = ""
    }
}

private struct AddChannelMemberPage: View {
    @Environment(AppModel.self) private var model
    let summary: ChannelSummary
    @State private var query = ""

    var body: some View {
        let memberIds = Set(summary.members.map(\.id))
        let candidates = model.visibleAgents.map(\.agent).filter { !memberIds.contains($0.id) }
            .filter { query.isEmpty || $0.name.localizedCaseInsensitiveContains(query) }
        let full = summary.members.count >= Channel.memberRange.upperBound
        VStack(alignment: .leading, spacing: 10) {
            CBSearchField(placeholder: String(localized: "Search agents"), text: $query)
            if full {
                Text("A channel has at most 8 members.").font(.system(size: 12)).foregroundStyle(Theme.faint)
            }
            if candidates.isEmpty {
                Text("Every agent is already a member.").font(.system(size: 12.5)).foregroundStyle(Theme.faint)
            } else {
                CBCard {
                    ForEach(Array(candidates.enumerated()), id: \.element.id) { index, agent in
                        if index > 0 { CBDivider() }
                        Button {
                            model.addChannelMember(summary.id, agentId: agent.id)
                        } label: {
                            HStack(spacing: 9) {
                                AgentAvatar(emoji: agent.avatar, color: agent.color, size: 26,
                                            spaceColor: model.spaceColor(for: agent))
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(agent.name).font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.text)
                                    if !agent.summary.isEmpty {
                                        Text(agent.summary).font(.system(size: 11.5)).foregroundStyle(Theme.muted).lineLimit(1)
                                    }
                                }
                                Spacer()
                                Image(systemName: "plus").font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.accentText)
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .focusEffectDisabled()
                        .disabled(full)
                        .accessibilityLabel("Add \(agent.name)")
                    }
                }
            }
        }
    }
}
