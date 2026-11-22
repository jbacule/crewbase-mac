import AppKit
import CrewbaseCore
import SwiftUI

struct AgentsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 0) {
            AgentsListView()
                .frame(width: Theme.listWidth)
            Rectangle().fill(Theme.line).frame(width: 1)
            Group {
                if let channel = model.selectedChannel {
                    ChannelChatView(channelId: channel.id)
                } else if let agent = model.selectedAgent {
                    ChatView(agentId: agent.id)
                } else {
                    ContentUnavailableView("No Chat Selected", systemImage: "bubble.left.and.bubble.right",
                                           description: Text("Pick a chat on the left, or create one with +."))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            if model.inspectorOpen, let agent = model.selectedAgent {
                Rectangle().fill(Theme.line).frame(width: 1)
                AgentInspector(agent: agent)
                    .frame(width: 300)
                    .transition(.move(edge: .trailing))
            } else if model.channelInspectorOpen, let channel = model.selectedChannel {
                Rectangle().fill(Theme.line).frame(width: 1)
                ChannelInspector(channelId: channel.id)
                    .frame(width: 300)
                    .transition(.move(edge: .trailing))
            }
        }
        .cbToast(model.toast) { model.dismissToast(expired: $0) }
    }
}

/// Left column: search, the space switcher and the agents (grouped by space in "All"), or search results.
struct AgentsListView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                CBSearchField(placeholder: String(localized: "Search chats"), text: $model.searchText,
                              focusToken: model.searchFocusToken)
                    .onExitCommand { model.searchText = "" }
                ChatFilterButton()
                NewChatMenuButton()
            }
            .padding(.horizontal, 12)
            .frame(height: Theme.headerHeight)
            .padding(.bottom, 4)

            SpaceSwitcher()
                .padding(.horizontal, 12)
                .padding(.bottom, 8)

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    if !model.searchText.trimmingCharacters(in: .whitespaces).isEmpty {
                        if model.searchHits.isEmpty {
                            BrandEmptyState(title: String(localized: "No Chats Match"),
                                            message: String(localized: "Try other words, or clear the search to see every agent."),
                                            markSize: 40) {
                                Button(String(localized: "Clear Search")) { model.searchText = "" }
                                    .buttonStyle(.cb(.secondary, .small))
                            }
                            .padding(.top, 12)
                        } else {
                            ForEach(model.searchHits) { hit in
                                SearchHitRow(hit: hit, selected: hit.thread.id == model.selectedThreadId)
                                    .onTapGesture { model.openThread(hit.thread.id, agentId: hit.thread.agentId) }
                                    .cbKeyboardActivatable(radius: 10) {
                                        model.openThread(hit.thread.id, agentId: hit.thread.agentId)
                                    }
                            }
                        }
                    } else {
                        ChatListContent()
                    }
                }
                .padding(.horizontal, 8)
                .padding(.bottom, 12)
            }
        }
        .background(Theme.pane)
    }
}

// MARK: - Space switcher

private struct SpaceSwitcher: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let filter = model.spaceFilter
        let current = model.space(id: filter.spaceId)
        let count = model.visibleAgents.filter { filter.includes($0.agent) }.count
        CBMenuButton(accessibilityLabel: String(localized: "Space: \(title(filter, current))")) {
            HStack(spacing: 8) {
                if filter == .all {
                    Image(systemName: "square.stack.3d.up").font(.system(size: 11)).foregroundStyle(Theme.muted).frame(width: 16)
                } else {
                    SpaceIcon(space: current, size: 16)
                }
                Text(title(filter, current)).font(.system(size: 13)).foregroundStyle(Theme.text).lineLimit(1)
                Spacer(minLength: 4)
                Text(count == 1 ? String(localized: "1 agent") : String(localized: "\(count) agents"))
                    .font(.system(size: 12)).foregroundStyle(Theme.faint)
                Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold)).foregroundStyle(Theme.muted)
            }
            .padding(.horizontal, 10)
            .frame(height: 32)
            .background(RoundedRectangle(cornerRadius: Theme.fieldRadius, style: .continuous).fill(Theme.card))
            .overlay(RoundedRectangle(cornerRadius: Theme.fieldRadius, style: .continuous).strokeBorder(Theme.line))
            .contentShape(Rectangle())
        } menu: {
            CBMenu(width: 256) {
                CBMenuRow(title: String(localized: "All Spaces"), symbol: "square.stack.3d.up", checked: filter == .all) {
                    model.spaceFilter = .all
                }
                if !model.activeSpaces.isEmpty {
                    CBMenuSeparator()
                    CBMenuGroupLabel(String(localized: "Spaces"))
                    ForEach(model.activeSpaces) { space in
                        CBMenuRow(title: space.name, space: SpaceTile(space), checked: filter == .space(space.id)) {
                            model.spaceFilter = .space(space.id)
                        }
                    }
                }
                CBMenuSeparator()
                CBMenuRow(title: String(localized: "Personal"), space: SpaceTile(nil), checked: filter == .personal) {
                    model.spaceFilter = .personal
                }
                CBMenuSeparator()
                CBMenuRow(title: String(localized: "New Space…"), symbol: "plus") { model.mainSheet = .newSpace }
                CBMenuRow(title: String(localized: "Manage Spaces…"), symbol: "gearshape") {
                    model.openSpaceSettings(filter.spaceId)
                }
            }
        }
    }

    private func title(_ filter: SpaceFilter, _ space: Space?) -> String {
        switch filter {
        case .all: String(localized: "All Spaces")
        case .personal: String(localized: "Personal")
        case .space: space?.name ?? String(localized: "Space")
        }
    }
}

// MARK: - Grouped sections

/// A collapsible group of chats (agents and channels) under a space header (or Personal). Dropping an
/// agent on the header moves it here after a confirmation.
struct SpaceSection: View {
    @Environment(AppModel.self) private var model
    let key: String
    let space: Space?
    let entries: [ChatListEntry]
    @State private var targeted = false
    @State private var hovering = false

    var body: some View {
        let collapsed = model.collapsedSections.contains(key)
        let name = space?.name ?? String(localized: "Personal")
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 7) {
                Button {
                    Theme.animate {
                        if collapsed { model.collapsedSections.remove(key) } else { model.collapsedSections.insert(key) }
                    }
                } label: {
                    HStack(spacing: 7) {
                        Image(systemName: "chevron.down")
                            .font(.system(size: 8, weight: .bold))
                            .rotationEffect(.degrees(collapsed ? -90 : 0))
                            .foregroundStyle(Theme.muted)
                            .frame(width: 10)
                        SpaceIcon(space: space, size: 16)
                        Text(name)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(Theme.text.opacity(0.85))
                            .lineLimit(1)
                        Text("\(entries.count)").font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.faint)
                        Spacer(minLength: 4)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(CBPlainFocusStyle(radius: 6))
                .focusEffectDisabled()
                .accessibilityLabel("\(name), \(entries.count) chats")
                .accessibilityValue(collapsed ? "Collapsed" : "Expanded")

                CBMenuButton(accessibilityLabel: String(localized: "\(name) Options")) {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Theme.faint)
                        .frame(width: 22, height: 18)
                        .opacity(hovering || targeted ? 1 : 0.7)
                        .contentShape(Rectangle())
                } menu: {
                    CBMenu(width: 220) {
                        CBMenuRow(title: space == nil ? String(localized: "New Personal Agent")
                                  : String(localized: "New Agent in Space"), symbol: "plus") {
                            _ = model.createAgent(inSpace: .some(space?.id))
                        }
                        CBMenuRow(title: String(localized: "New Channel"), symbol: "number") {
                            model.mainSheet = .newChannel(spaceId: space?.id)
                        }
                        if let space {
                            CBMenuRow(title: String(localized: "Space Settings"), symbol: "gearshape") {
                                model.openSpaceSettings(space.id)
                            }
                            CBMenuRow(title: String(localized: "Show Only This Space"), symbol: "line.3.horizontal.decrease") {
                                model.spaceFilter = .space(space.id)
                            }
                        } else {
                            CBMenuRow(title: String(localized: "Show Only Personal"), symbol: "line.3.horizontal.decrease") {
                                model.spaceFilter = .personal
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, 8)
            .padding(.top, 10)
            .padding(.bottom, 4)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(targeted ? Theme.accent.opacity(0.12) : .clear))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(targeted ? Theme.accent.opacity(0.6) : .clear))
            .onHover { hovering = $0 }
            .dropDestination(for: String.self) { items, _ in
                model.draggingChatId = nil
                guard let payload = items.first else { return false }
                if let id = AgentDrag.agentId(payload), let agent = model.agent(id: id) {
                    guard agent.spaceId != space?.id else {
                        model.moveChat(id, before: nil, inSection: space?.id)
                        return true
                    }
                    model.mainSheet = .moveAgent(agentId: id, toSpace: space?.id)
                    return true
                }
                if let id = AgentDrag.channelId(payload), var channel = model.channel(id: id)?.channel {
                    channel.spaceId = space?.id
                    model.updateChannel(channel)
                    return true
                }
                return false
            } isTargeted: { targeted = $0 }

            if !collapsed {
                if entries.isEmpty {
                    Text(space == nil ? String(localized: "No personal chats.") : String(localized: "No chats yet. Drag one here."))
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.faint)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                }
                ForEach(entries) { ChatRow(entry: $0, sectionSpaceId: space?.id) }
            }
        }
    }
}

enum AgentDrag {
    static let prefix = "crewbase-agent:"
    static let channelPrefix = "crewbase-channel:"
    static func payload(_ id: String) -> String { prefix + id }
    static func channelPayload(_ id: String) -> String { channelPrefix + id }
    static func payload(_ entry: ChatListEntry) -> String {
        entry.kind == .agent ? payload(entry.id) : channelPayload(entry.id)
    }
    static func agentId(_ payload: String) -> String? {
        payload.hasPrefix(prefix) ? String(payload.dropFirst(prefix.count)) : nil
    }
    static func channelId(_ payload: String) -> String? {
        payload.hasPrefix(channelPrefix) ? String(payload.dropFirst(channelPrefix.count)) : nil
    }
    static func chatId(_ payload: String) -> String? { agentId(payload) ?? channelId(payload) }
}

private struct EmptySpaceHint: View {
    @Environment(AppModel.self) private var model
    let spaceId: String?

    var body: some View {
        BrandEmptyState(title: spaceId == nil ? String(localized: "No Personal Agents")
                            : String(localized: "No Agents in This Space"),
                        message: String(localized: "Create one, or drag an agent here from All Spaces."), markSize: 44) {
            Button(String(localized: "New Agent")) { _ = model.createAgent() }
                .buttonStyle(.cb(.secondary, .small))
        }
    }
}

// MARK: - Rows

struct AgentRow: View {
    let summary: AgentSummary
    let selected: Bool
    let working: Bool
    var unread = false
    var windowOpen = false
    let spaceColor: String?
    let showMenu: Bool
    let openMenu: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 10) {
            AgentAvatar(name: summary.agent.name, color: summary.agent.color, size: 34, spaceColor: spaceColor)
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text(summary.agent.name)
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)
                    if windowOpen {
                        Image(systemName: "macwindow").font(.system(size: 10)).foregroundStyle(Theme.faint)
                            .accessibilityLabel("Open in a window")
                    }
                    Spacer(minLength: 4)
                    if showMenu {
                        Button(action: openMenu) {
                            Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold))
                        }
                        .buttonStyle(CBIconButtonStyle(size: 20))
                        .accessibilityLabel("\(summary.agent.name) Options")
                    } else if let at = summary.lastAt, !working {
                        Text(RelativeTime.string(fromMillis: at))
                            .font(.system(size: 11))
                            .foregroundStyle(Theme.faint)
                    }
                }
                .frame(height: 20)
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
            if unread {
                Circle().fill(Theme.accent).frame(width: 8, height: 8).accessibilityLabel("Unread")
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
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
            AgentAvatar(name: hit.agentName, color: hit.agentColor, size: 28)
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

/// Catches right-clicks over a view (and lets every other click through) so rows can open the app's own
/// menu instead of the system context menu.
struct RightClickCatcher: NSViewRepresentable {
    let action: () -> Void

    func makeNSView(context: Context) -> CatcherView {
        let view = CatcherView()
        view.action = action
        return view
    }

    func updateNSView(_ view: CatcherView, context: Context) {
        view.action = action
    }

    final class CatcherView: NSView {
        var action: (() -> Void)?

        override func hitTest(_ point: NSPoint) -> NSView? {
            guard let event = NSApp.currentEvent, event.type == .rightMouseDown else { return nil }
            return super.hitTest(point)
        }

        override func rightMouseDown(with event: NSEvent) {
            action?()
        }
    }
}
