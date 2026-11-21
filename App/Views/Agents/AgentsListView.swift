import CrewbaseCore
import SwiftUI

struct AgentsView: View {
    var body: some View {
        HStack(spacing: 0) {
            AgentsListView()
                .frame(width: Theme.listWidth)
            Rectangle().fill(Theme.line).frame(width: 1)
            ChatView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

/// Left column: search and the list of agents (or search results).
struct AgentsListView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        VStack(spacing: 0) {
            HStack {
                Text("Agents")
                    .font(.system(size: 15, weight: .semibold))
                Spacer()
                Button {
                    model.createAgent()
                } label: {
                    Image(systemName: "plus").font(.system(size: 13, weight: .semibold))
                }
                .buttonStyle(CBIconButtonStyle(size: 30, bordered: true))
                .help("New Agent")
                .accessibilityLabel("New Agent")
            }
            .padding(.horizontal, 14)
            .padding(.top, 14)
            .frame(height: 52, alignment: .bottom)

            CBSearchField(placeholder: String(localized: "Search chats"), text: $model.searchText,
                          focusToken: model.searchFocusToken)
                .onExitCommand { model.searchText = "" }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)

            ScrollView {
                LazyVStack(spacing: 2) {
                    if model.searchText.trimmingCharacters(in: .whitespaces).isEmpty {
                        ForEach(model.agents) { summary in
                            AgentRow(summary: summary,
                                     selected: summary.id == model.selectedAgentId,
                                     working: model.isAgentBusy(summary.id))
                                .onTapGesture { model.selectAgent(summary.id) }
                        }
                    } else if model.searchHits.isEmpty {
                        Text("No chats match.")
                            .foregroundStyle(Theme.muted)
                            .font(.callout)
                            .padding(.top, 24)
                    } else {
                        ForEach(model.searchHits) { hit in
                            SearchHitRow(hit: hit, selected: hit.thread.id == model.selectedThreadId)
                                .onTapGesture { model.openThread(hit.thread.id, agentId: hit.thread.agentId) }
                        }
                    }
                }
                .padding(.horizontal, 8)
                .padding(.bottom, 12)
            }
        }
        .background(Theme.pane)
    }
}

private struct AgentRow: View {
    let summary: AgentSummary
    let selected: Bool
    let working: Bool
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 10) {
            AgentAvatar(emoji: summary.agent.avatar, color: summary.agent.color, size: 36)
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text(summary.agent.name)
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    if let at = summary.lastAt, !working {
                        Text(RelativeTime.string(fromMillis: at))
                            .font(.system(size: 11))
                            .foregroundStyle(Theme.faint)
                    }
                }
                if working {
                    HStack(spacing: 5) {
                        Circle().fill(Theme.working).frame(width: 6, height: 6)
                        Text("Working…")
                            .foregroundStyle(Theme.working)
                    }
                    .font(.system(size: 12))
                } else {
                    Text(summary.lastMessage ?? (summary.agent.summary.isEmpty ? String(localized: "No messages yet") : summary.agent.summary))
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.muted)
                        .lineLimit(1)
                }
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(selected ? Theme.cardRaised : (hovering ? Theme.card : .clear))
        )
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }
}

private struct SearchHitRow: View {
    let hit: SearchHit
    let selected: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            AgentAvatar(emoji: hit.agentAvatar, color: hit.agentColor, size: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(hit.thread.title)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                Text(hit.agentName + " · " + RelativeTime.string(fromMillis: hit.thread.updatedAt))
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.faint)
                if let snippet = hit.snippet {
                    Text(snippet)
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.muted)
                        .lineLimit(2)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 10).fill(selected ? Theme.cardRaised : .clear))
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }
}
