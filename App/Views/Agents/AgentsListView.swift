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
            ChatView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            if model.inspectorOpen, let agent = model.selectedAgent {
                Rectangle().fill(Theme.line).frame(width: 1)
                AgentInspector(agent: agent)
                    .frame(width: 300)
                    .transition(.move(edge: .trailing))
            }
        }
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
                Button {
                    _ = model.createAgent()
                } label: {
                    Image(systemName: "plus").font(.system(size: 13, weight: .semibold))
                }
                .buttonStyle(CBIconButtonStyle(size: 32))
                .help("New Agent")
                .accessibilityLabel("New Agent")
            }
            // The window's buttons sit on this row, over the rail's right edge: start the field clear of them.
            .padding(.leading, 20)
            .padding(.trailing, 12)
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
                    } else if model.spaceFilter == .all {
                        if model.agents.isEmpty, model.activeSpaces.isEmpty {
                            BrandEmptyState(title: String(localized: "No Agents Yet"),
                                            message: String(localized: "Create an agent to start chatting with Claude Code or Codex."),
                                            markSize: 48) {
                                Button(String(localized: "New Agent")) { _ = model.createAgent() }
                                    .buttonStyle(.cb(.primary, .small))
                            }
                            .padding(.top, 12)
                        }
                        ForEach(model.activeSpaces) { space in
                            SpaceSection(key: space.id, space: space, agents: model.agents(inSpace: space.id))
                        }
                        SpaceSection(key: "personal", space: nil, agents: model.agents(inSpace: nil))
                    } else {
                        let list = model.visibleAgents.filter { model.spaceFilter.includes($0.agent) }
                        if list.isEmpty {
                            EmptySpaceHint(spaceId: model.spaceFilter.spaceId)
                        }
                        ForEach(list) { AgentListRow(summary: $0) }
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
                Circle().fill(current.map { Color(hexString: $0.color) } ?? Theme.muted).frame(width: 8, height: 8)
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
                    CBMenuGroupLabel(String(localized: "Client Spaces"))
                    ForEach(model.activeSpaces) { space in
                        CBMenuRow(title: space.name, symbol: space.icon, checked: filter == .space(space.id)) {
                            model.spaceFilter = .space(space.id)
                        }
                    }
                }
                CBMenuSeparator()
                CBMenuRow(title: String(localized: "Personal"), symbol: "person", checked: filter == .personal) {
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

/// A collapsible group of agents under a space header (or Personal). Dropping an agent on the header
/// moves it here after a confirmation.
private struct SpaceSection: View {
    @Environment(AppModel.self) private var model
    let key: String
    let space: Space?
    let agents: [AgentSummary]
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
                        SpaceIcon(icon: space?.icon ?? "person", color: space?.color ?? "#9AA3AD", size: 16)
                        Text(name)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(Theme.text.opacity(0.85))
                            .lineLimit(1)
                        Text("\(agents.count)").font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.faint)
                        Spacer(minLength: 4)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(CBPlainFocusStyle(radius: 6))
                .focusEffectDisabled()
                .accessibilityLabel("\(name), \(agents.count) agents")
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
                guard let id = items.compactMap(AgentDrag.agentId).first,
                      let agent = model.agents.first(where: { $0.id == id })?.agent,
                      agent.spaceId != space?.id else { return false }
                model.mainSheet = .moveAgent(agentId: id, toSpace: space?.id)
                return true
            } isTargeted: { targeted = $0 }

            if !collapsed {
                if agents.isEmpty {
                    Text(space == nil ? String(localized: "No personal agents.") : String(localized: "No agents yet. Drag one here."))
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.faint)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                }
                ForEach(agents) { AgentListRow(summary: $0) }
            }
        }
    }
}

enum AgentDrag {
    static let prefix = "crewbase-agent:"
    static func payload(_ id: String) -> String { prefix + id }
    static func agentId(_ payload: String) -> String? {
        payload.hasPrefix(prefix) ? String(payload.dropFirst(prefix.count)) : nil
    }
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

/// An agent row with selection, drag to another space, and a ••• / right-click menu.
struct AgentListRow: View {
    @Environment(AppModel.self) private var model
    let summary: AgentSummary
    @State private var hovering = false
    @State private var menuOpen = false

    var body: some View {
        let agent = summary.agent
        AgentRow(summary: summary, selected: summary.id == model.selectedAgentId,
                 working: model.isAgentBusy(summary.id), spaceColor: model.spaceColor(for: agent),
                 showMenu: hovering || menuOpen) {
            menuOpen.toggle()
        }
        .onTapGesture { model.selectAgent(summary.id) }
        .cbKeyboardActivatable(radius: 10) { model.selectAgent(summary.id) }
        .onHover { hovering = $0 }
        .overlay(RightClickCatcher { menuOpen = true })
        .cbPopover(isPresented: $menuOpen) {
            AgentRowMenu(agent: agent)
        }
        .draggable(AgentDrag.payload(agent.id)) {
            HStack(spacing: 8) {
                AgentAvatar(emoji: agent.avatar, color: agent.color, size: 26)
                Text(agent.name).font(.system(size: 13, weight: .semibold))
            }
            .padding(8)
            .background(RoundedRectangle(cornerRadius: 9).fill(Theme.cardRaised))
        }
    }
}

private struct AgentRowMenu: View {
    @Environment(AppModel.self) private var model
    let agent: Agent

    var body: some View {
        CBMenu(width: 230) {
            CBMenuRow(title: String(localized: "Agent Settings"), symbol: "slider.horizontal.3") {
                model.selectAgent(agent.id)
                model.inspectorPage = .main
                model.inspectorOpen = true
            }
            CBMenuRow(title: String(localized: "Reveal Workspace in Finder"), symbol: "folder") {
                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: agent.workspaceDir)])
            }
            CBMenuSeparator()
            CBMenuGroupLabel(String(localized: "Move to Space"))
            ForEach(model.activeSpaces) { space in
                CBMenuRow(title: space.name, symbol: space.icon, checked: agent.spaceId == space.id) {
                    if agent.spaceId != space.id { model.mainSheet = .moveAgent(agentId: agent.id, toSpace: space.id) }
                }
            }
            CBMenuRow(title: String(localized: "Personal"), symbol: "person", checked: agent.spaceId == nil) {
                if agent.spaceId != nil { model.mainSheet = .moveAgent(agentId: agent.id, toSpace: nil) }
            }
            CBMenuSeparator()
            CBMenuRow(title: String(localized: "Delete Agent…"), symbol: "trash", destructive: true) {
                model.mainSheet = .deleteAgent(agent.id)
            }
        }
    }
}

private struct AgentRow: View {
    let summary: AgentSummary
    let selected: Bool
    let working: Bool
    let spaceColor: String?
    let showMenu: Bool
    let openMenu: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 10) {
            AgentAvatar(emoji: summary.agent.avatar, color: summary.agent.color, size: 34, spaceColor: spaceColor)
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text(summary.agent.name)
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    if showMenu {
                        Button(action: openMenu) {
                            Image(systemName: "ellipsis").font(.system(size: 11, weight: .semibold))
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
