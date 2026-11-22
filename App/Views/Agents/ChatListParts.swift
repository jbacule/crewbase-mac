import AppKit
import CrewbaseCore
import SwiftUI

// MARK: - Header buttons

/// The funnel between the search field and "+": the filter popover with two groups and Sort Chats ›.
struct ChatFilterButton: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        let active = model.chatFilter.isActive
        Button {
            model.filterPopoverOpen.toggle()
        } label: {
            Image(systemName: "line.3.horizontal.decrease")
                .font(.system(size: 13, weight: .semibold))
                .overlay(alignment: .topTrailing) {
                    if active {
                        Circle().fill(Theme.accent).frame(width: 6, height: 6)
                            .overlay(Circle().strokeBorder(Theme.pane, lineWidth: 1.5).padding(-1.5))
                            .offset(x: 5, y: -4)
                    }
                }
        }
        .buttonStyle(CBIconButtonStyle(size: 32, on: model.filterPopoverOpen))
        .cbPopover(isPresented: $model.filterPopoverOpen) { ChatFilterMenu() }
        .help("Filter Chats")
        .accessibilityLabel("Filter Chats")
        .accessibilityValue(active ? "Filtered" : "All Chats")
    }
}

private struct ChatFilterMenu: View {
    @Environment(AppModel.self) private var model
    @State private var sortOpen = false

    var body: some View {
        let filter = model.chatFilter
        let counts = ChatList.counts(model.chatEntries, filter: filter)
        CBMenu(width: 268) {
            ForEach(ChatKindFilter.allCases, id: \.self) { kind in
                FilterRadioRow(title: kind.title, count: counts.kind[kind] ?? 0, selected: filter.kind == kind) {
                    model.chatFilter = ChatListFilter(kind: kind, state: filter.state)
                }
            }
            CBMenuSeparator()
            ForEach(ChatStateFilter.allCases, id: \.self) { state in
                FilterRadioRow(title: state.title, count: counts.state[state] ?? 0, selected: filter.state == state) {
                    model.chatFilter = filter.toggling(state)
                }
            }
            CBMenuSeparator()
            Button {
                sortOpen.toggle()
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "arrow.up.arrow.down").frame(width: 16).foregroundStyle(Theme.muted)
                    Text("Sort Chats").font(.system(size: 13)).foregroundStyle(Theme.text).lineLimit(1).fixedSize()
                    Spacer(minLength: 8)
                    Text(model.chatSort.title).font(.system(size: 12)).foregroundStyle(Theme.faint)
                        .lineLimit(1).truncationMode(.tail).minimumScaleFactor(0.85)
                    Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold)).foregroundStyle(Theme.faint)
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 7)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(sortOpen ? Theme.cardRaised : .clear))
                .contentShape(Rectangle())
            }
            .buttonStyle(CBPlainFocusStyle(radius: 7))
            .focusEffectDisabled()
            .cbPopover(isPresented: $sortOpen, edge: .trailing) { ChatSortMenu() }
            .accessibilityLabel("Sort Chats, \(model.chatSort.title)")
            if filter.isActive {
                CBMenuSeparator()
                CBMenuRow(title: String(localized: "Clear Filters"), symbol: "xmark") { model.chatFilter = .none }
            }
        }
    }
}

/// The sort choices, opened from Sort Chats ›. Picking one closes both menus.
private struct ChatSortMenu: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        CBMenu(width: 230) {
            ForEach(ChatListSort.allCases, id: \.self) { sort in
                CBMenuRow(title: sort.title, checked: model.chatSort == sort) {
                    model.chatSort = sort
                    model.filterPopoverOpen = false
                }
            }
        }
    }
}

/// A filter row: radio, title and count. It stays open so the two groups can be combined.
private struct FilterRadioRow: View {
    let title: String
    let count: Int
    let selected: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Circle()
                    .strokeBorder(selected ? Theme.accent : Theme.groupLabel, lineWidth: selected ? 4.5 : 1.5)
                    .frame(width: 15, height: 15)
                Text(title).font(.system(size: 13)).foregroundStyle(Theme.text).lineLimit(1).minimumScaleFactor(0.85)
                Spacer(minLength: 8)
                Text("\(count)").font(.system(size: 12)).foregroundStyle(Theme.faint).lineLimit(1).fixedSize()
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 7)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(hovering ? Theme.cardRaised : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(CBPlainFocusStyle(radius: 7))
        .focusEffectDisabled()
        .onHover { hovering = $0 }
        .accessibilityLabel("\(title), \(count)")
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }
}

extension ChatKindFilter {
    var title: String {
        switch self {
        case .all: String(localized: "All Chats")
        case .agents: String(localized: "Agents")
        case .channels: String(localized: "Channels")
        }
    }
}

extension ChatStateFilter {
    var title: String {
        switch self {
        case .unread: String(localized: "Unread")
        case .working: String(localized: "Working")
        }
    }
}

extension ChatListSort {
    var title: String {
        switch self {
        case .manual: String(localized: "Manual")
        case .recent: String(localized: "Recent Activity")
        case .unreadGroup: String(localized: "Unread in a Group")
        case .unreadFirst: String(localized: "Unread First in Spaces")
        }
    }
}

/// "+": New Space, New Channel, New Agent.
struct NewChatMenuButton: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        Button {
            model.newMenuOpen.toggle()
        } label: {
            Image(systemName: "plus").font(.system(size: 13, weight: .semibold))
        }
        .buttonStyle(CBIconButtonStyle(size: 32, on: model.newMenuOpen))
        .cbPopover(isPresented: $model.newMenuOpen) {
            CBMenu(width: 200) {
                CBMenuRow(title: String(localized: "New Space"), symbol: "square.stack.3d.up") { model.mainSheet = .newSpace }
                CBMenuRow(title: String(localized: "New Channel"), symbol: "number") {
                    model.mainSheet = .newChannel(spaceId: model.spaceFilter.spaceId)
                }
                CBMenuRow(title: String(localized: "New Agent"), symbol: "person.crop.circle.badge.plus") {
                    _ = model.createAgent()
                }
                CBMenuRow(title: String(localized: "New Coding Agent"), symbol: "hammer") {
                    if let entry = AgentCatalog.entry(key: "builder") { _ = model.addCatalogAgent(entry) }
                }
                CBMenuRow(title: String(localized: "Agent Templates…"), symbol: "square.grid.2x2") {
                    model.openMarketplace(.agents)
                }
            }
        }
        .help("New")
        .accessibilityLabel("New")
    }
}

// MARK: - List content

/// Pinned tiles, the Unread section, the space sections (or one space's rows), and Hidden.
struct ChatListContent: View {
    @Environment(AppModel.self) private var model
    @State private var pinTargeted = false

    var body: some View {
        let layout = model.chatLayout
        VStack(alignment: .leading, spacing: 2) {
            if model.draggingChatId != nil {
                PinDropZone(targeted: pinTargeted)
                    .dropDestination(for: String.self) { items, _ in
                        model.draggingChatId = nil
                        guard let id = items.first.flatMap(AgentDrag.chatId),
                              let entry = model.chatEntries.first(where: { $0.id == id }) else { return false }
                        model.setFlag(.pinned, true, entry: entry)
                        return true
                    } isTargeted: { pinTargeted = $0 }
            }
            if !layout.pinned.isEmpty { PinnedTiles(entries: layout.pinned) }
            if model.agents.isEmpty, model.channels.isEmpty, model.activeSpaces.isEmpty {
                BrandEmptyState(title: String(localized: "No Agents Yet"),
                                message: String(localized: "Create an agent to start chatting with Claude Code or Codex."),
                                markSize: 48) {
                    Button(String(localized: "New Agent")) { _ = model.createAgent() }
                        .buttonStyle(.cb(.primary, .small))
                }
                .padding(.top, 12)
            } else if model.chatFilter.isActive, model.chatEntries.allSatisfy({ !ChatList.matches($0, model.chatFilter) }) {
                BrandEmptyState(title: String(localized: "No Chats Match"),
                                message: String(localized: "No chats match this filter."), markSize: 40) {
                    Button(String(localized: "Clear Filters")) { model.chatFilter = .none }
                        .buttonStyle(.cb(.secondary, .small))
                }
                .padding(.top, 12)
            }
            if !layout.unread.isEmpty {
                ListGroupHeader(title: String(localized: "Unread"), count: layout.unread.count)
                ForEach(layout.unread) { ChatRow(entry: $0, sectionSpaceId: $0.spaceId) }
            }
            if model.spaceFilter == .all {
                ForEach(model.activeSpaces) { space in
                    SpaceSection(key: space.id, space: space, entries: layout.section(space.id))
                }
                SpaceSection(key: "personal", space: nil, entries: layout.section(nil))
            } else {
                let rows = layout.section(model.spaceFilter.spaceId)
                if rows.isEmpty, layout.unread.isEmpty, layout.pinned.isEmpty, !model.chatFilter.isActive {
                    BrandEmptyState(title: model.spaceFilter.spaceId == nil ? String(localized: "No Personal Chats")
                                        : String(localized: "No Chats in This Space"),
                                    message: String(localized: "Create an agent or a channel, or drag an agent here from All Spaces."),
                                    markSize: 44) {
                        Button(String(localized: "New Agent")) { _ = model.createAgent() }
                            .buttonStyle(.cb(.secondary, .small))
                    }
                }
                ForEach(rows) { ChatRow(entry: $0, sectionSpaceId: model.spaceFilter.spaceId) }
            }
            if !layout.hidden.isEmpty { HiddenGroup(entries: layout.hidden) }
        }
    }
}

private struct ListGroupHeader: View {
    let title: String
    let count: Int

    var body: some View {
        HStack(spacing: 7) {
            Text(title).font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.text.opacity(0.85))
            Text("\(count)").font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.faint)
            Spacer()
        }
        .padding(.horizontal, 8)
        .padding(.top, 10)
        .padding(.bottom, 4)
        .accessibilityAddTraits(.isHeader)
    }
}

private struct PinDropZone: View {
    let targeted: Bool

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "pin").font(.system(size: 11, weight: .semibold))
            Text("Drag Here to Pin").font(.system(size: 12, weight: .medium))
        }
        .foregroundStyle(targeted ? Theme.accentText : Theme.muted)
        .frame(maxWidth: .infinity)
        .frame(height: 40)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous)
            .fill(targeted ? Theme.accent.opacity(0.1) : .clear))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
            .strokeBorder(targeted ? Theme.accent : Theme.lineStrong, style: StrokeStyle(lineWidth: 1, dash: [5, 4])))
        .padding(.vertical, 6)
    }
}

/// Pinned chats as large avatar tiles with the name under them.
private struct PinnedTiles: View {
    @Environment(AppModel.self) private var model
    let entries: [ChatListEntry]

    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 4), spacing: 6) {
            ForEach(entries) { PinnedTile(entry: $0) }
        }
        .padding(.vertical, 6)
    }
}

private struct PinnedTile: View {
    @Environment(AppModel.self) private var model
    let entry: ChatListEntry
    @State private var hovering = false
    @State private var menuOpen = false

    var body: some View {
        let selected = entry.id == model.selectedAgentId || entry.id == model.selectedChannelId
        VStack(spacing: 5) {
            ChatAvatar(entry: entry, size: 44)
                .overlay(alignment: .topTrailing) {
                    if entry.unread {
                        Circle().fill(Theme.accent).frame(width: 9, height: 9)
                            .overlay(Circle().strokeBorder(Theme.pane, lineWidth: 2).padding(-2))
                            .offset(x: 3, y: -3)
                    }
                }
            Text(entry.name).font(.system(size: 11)).foregroundStyle(Theme.text).lineLimit(1).truncationMode(.tail)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 7)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous)
            .fill(selected ? Theme.cardRaised : (hovering ? Theme.card : .clear)))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture { model.selectChat(entry) }
        .cbKeyboardActivatable(radius: 10) { model.selectChat(entry) }
        .overlay(RightClickCatcher { menuOpen = true })
        .cbPopover(isPresented: $menuOpen) { ChatRowMenu(entry: entry) }
        .chatDraggable(entry, model: model)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(entry.name), pinned")
        .accessibilityAddTraits(.isButton)
    }
}

/// The collapsed "Hidden (N)" group at the bottom of the list.
private struct HiddenGroup: View {
    @Environment(AppModel.self) private var model
    let entries: [ChatListEntry]

    var body: some View {
        @Bindable var model = model
        VStack(alignment: .leading, spacing: 2) {
            Button {
                Theme.animate { model.hiddenSectionOpen.toggle() }
            } label: {
                HStack(spacing: 7) {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 8, weight: .bold))
                        .rotationEffect(.degrees(model.hiddenSectionOpen ? 0 : -90))
                        .foregroundStyle(Theme.muted)
                        .frame(width: 10)
                    Text("Hidden (\(entries.count))").font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.muted)
                    Spacer()
                }
                .padding(.horizontal, 8)
                .padding(.top, 14)
                .padding(.bottom, 4)
                .contentShape(Rectangle())
            }
            .buttonStyle(CBPlainFocusStyle(radius: 6))
            .focusEffectDisabled()
            .accessibilityValue(model.hiddenSectionOpen ? "Expanded" : "Collapsed")
            if model.hiddenSectionOpen {
                ForEach(entries) { ChatRow(entry: $0, sectionSpaceId: $0.spaceId).opacity(0.7) }
            }
        }
    }
}

// MARK: - Rows

/// An agent or channel row: selection, drag (move to another space, Manual order, pin) and the row menu
/// (right-click or the hover ▾).
struct ChatRow: View {
    @Environment(AppModel.self) private var model
    let entry: ChatListEntry
    let sectionSpaceId: String?
    @State private var hovering = false
    @State private var menuOpen = false
    @State private var threadMenuOpen = false
    @State private var dropTargeted = false

    var body: some View {
        Group {
            switch entry.kind {
            case .agent:
                if let summary = model.agents.first(where: { $0.id == entry.id }) {
                    // The hover ▾ lists the agent's threads; right-click opens the row menu.
                    AgentRow(summary: summary, selected: entry.id == model.selectedAgentId, working: entry.working,
                             unread: entry.unread, windowOpen: model.openChatWindows.contains(.agent(entry.id)),
                             spaceColor: model.spaceColor(for: summary.agent),
                             showMenu: hovering || threadMenuOpen) { threadMenuOpen.toggle() }
                        .cbPopover(isPresented: $threadMenuOpen) { AgentThreadsMenu(agentId: entry.id) }
                }
            case .channel:
                if let summary = model.channel(id: entry.id) {
                    ChannelRow(summary: summary, entry: entry, selected: entry.id == model.selectedChannelId,
                               showMenu: hovering || menuOpen) { menuOpen.toggle() }
                }
            }
        }
        .overlay(alignment: .top) {
            if dropTargeted { Rectangle().fill(Theme.accent).frame(height: 2).offset(y: -1) }
        }
        .onTapGesture { model.selectChat(entry) }
        .cbKeyboardActivatable(radius: 10) { model.selectChat(entry) }
        .onHover { hovering = $0 }
        .overlay(RightClickCatcher { menuOpen = true })
        .cbPopover(isPresented: $menuOpen) { ChatRowMenu(entry: entry) }
        #if DEBUG
        .task(id: model.debugRowMenuId) { if model.debugRowMenuId == entry.id { menuOpen = true } }
        #endif
        .chatDraggable(entry, model: model)
        .dropDestination(for: String.self) { items, _ in
            model.draggingChatId = nil
            guard let id = items.first.flatMap(AgentDrag.chatId), id != entry.id else { return false }
            model.moveChat(id, before: entry.id, inSection: entry.spaceId)
            return true
        } isTargeted: { dropTargeted = $0 }
    }
}

extension View {
    /// Drags a chat row: to a space header (move), onto another row (Manual order) or onto Drag Here to Pin.
    func chatDraggable(_ entry: ChatListEntry, model: AppModel) -> some View {
        onDrag {
            model.draggingChatId = entry.id
            // No callback reports a drag that ends outside a drop zone; clear once the mouse is up.
            Task { @MainActor in
                while NSEvent.pressedMouseButtons != 0 { try? await Task.sleep(for: .milliseconds(200)) }
                try? await Task.sleep(for: .milliseconds(300))
                if model.draggingChatId == entry.id { model.draggingChatId = nil }
            }
            return NSItemProvider(object: AgentDrag.payload(entry) as NSString)
        }
    }
}

/// A chat's avatar: the agent's, or two overlapping member avatars for a channel.
struct ChatAvatar: View {
    @Environment(AppModel.self) private var model
    let entry: ChatListEntry
    var size: CGFloat = 34

    var body: some View {
        switch entry.kind {
        case .agent:
            if let agent = model.agent(id: entry.id) {
                AgentAvatar(name: agent.name, color: agent.color, size: size, spaceColor: model.spaceColor(for: agent))
            }
        case .channel:
            ChannelAvatarStack(members: model.channel(id: entry.id)?.members ?? [], size: size)
        }
    }
}

/// Two overlapping member avatars in a square of `size`.
struct ChannelAvatarStack: View {
    let members: [Agent]
    var size: CGFloat = 34

    var body: some View {
        let front = size * 0.7
        let back = size * 0.6
        ZStack(alignment: .topLeading) {
            if let first = members.first {
                AgentAvatar(name: first.name, color: first.color, size: front)
            } else {
                RoundedRectangle(cornerRadius: front * 0.28).fill(Theme.cardRaised).frame(width: front, height: front)
            }
            if members.count > 1 {
                AgentAvatar(name: members[1].name, color: members[1].color, size: back)
                    .background(RoundedRectangle(cornerRadius: back * 0.28 + 2, style: .continuous).fill(Theme.pane).padding(-2))
                    .offset(x: size - back, y: size - back)
            }
        }
        .frame(width: size, height: size, alignment: .topLeading)
        .accessibilityHidden(true)
    }
}

private struct ChannelRow: View {
    @Environment(AppModel.self) private var model
    let summary: ChannelSummary
    let entry: ChatListEntry
    let selected: Bool
    let showMenu: Bool
    let openMenu: () -> Void
    @State private var hovering = false

    var body: some View {
        let working = model.workingMembers(channelId: summary.id)
        HStack(spacing: 10) {
            ChannelAvatarStack(members: summary.members, size: 34)
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text(summary.channel.name).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                    if model.openChatWindows.contains(.channel(summary.id)) {
                        Image(systemName: "macwindow").font(.system(size: 10)).foregroundStyle(Theme.faint)
                            .accessibilityLabel("Open in a window")
                    }
                    Spacer(minLength: 4)
                    if showMenu {
                        Button(action: openMenu) {
                            Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold))
                        }
                        .buttonStyle(CBIconButtonStyle(size: 20))
                        .accessibilityLabel("\(summary.channel.name) Options")
                    } else if let at = summary.lastAt, working.isEmpty {
                        Text(RelativeTime.string(fromMillis: at)).font(.system(size: 11)).foregroundStyle(Theme.faint)
                    }
                }
                .frame(height: 20)
                if !working.isEmpty || model.channelSending.contains(summary.id) {
                    HStack(spacing: 5) {
                        Circle().fill(Theme.working).frame(width: 6, height: 6)
                        Text("Working…").foregroundStyle(Theme.working)
                    }
                    .font(.system(size: 12))
                } else {
                    Text(summary.lastMessage ?? (summary.members.count < Channel.memberRange.lowerBound
                                                 ? String(localized: "Add a member to keep going")
                                                 : String(localized: "\(summary.members.count) members")))
                        .font(.system(size: 12)).foregroundStyle(Theme.muted).lineLimit(1)
                }
            }
            if entry.unread {
                Circle().fill(Theme.accent).frame(width: 8, height: 8).accessibilityLabel("Unread")
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous)
            .fill(selected ? Theme.cardRaised : (hovering ? Theme.card : .clear)))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Channel \(summary.channel.name), \(summary.members.count) members")
        .accessibilityAddTraits(.isButton)
    }
}

// MARK: - Row menu

/// The row menu for an agent or a channel, in the design system's menu (not the system context menu).
struct ChatRowMenu: View {
    @Environment(AppModel.self) private var model
    let entry: ChatListEntry

    var body: some View {
        let agent = entry.kind == .agent ? model.agent(id: entry.id) : nil
        let channel = entry.kind == .channel ? model.channel(id: entry.id)?.channel : nil
        let pinned = agent?.pinned ?? channel?.pinned ?? false
        let muted = agent?.muted ?? channel?.muted ?? false
        let hidden = agent?.hidden ?? channel?.hidden ?? false
        let spaceId = agent?.spaceId ?? channel?.spaceId
        CBMenu(width: 236) {
            CBMenuRow(title: pinned ? String(localized: "Unpin") : String(localized: "Pin"),
                      symbol: pinned ? "pin.slash" : "pin") {
                model.setFlag(.pinned, !pinned, entry: entry)
            }
            CBMenuRow(title: entry.unread ? String(localized: "Mark Read") : String(localized: "Mark Unread"),
                      symbol: entry.unread ? "envelope.open" : "envelope.badge") {
                model.setFlag(.markedUnread, !entry.unread, entry: entry)
            }
            CBMenuRow(title: entry.kind == .agent
                      ? (muted ? String(localized: "Unmute Agent") : String(localized: "Mute Agent"))
                      : (muted ? String(localized: "Unmute Channel") : String(localized: "Mute Channel")),
                      symbol: muted ? "bell" : "bell.slash") {
                model.setFlag(.muted, !muted, entry: entry)
            }
            if entry.kind == .agent {
                CBMenuRow(title: String(localized: "New Thread"), symbol: "plus.bubble") { model.newThread(agentId: entry.id) }
            }
            CBMenuRow(title: String(localized: "Open in New Window"), symbol: "macwindow.badge.plus") {
                model.openInNewWindow(entry.kind == .agent ? .agent(entry.id) : .channel(entry.id))
            }
            CBMenuSeparator()
            CBMenuGroupLabel(String(localized: "Move To"))
            ForEach(model.activeSpaces) { space in
                CBMenuRow(title: space.name, space: SpaceTile(space), checked: spaceId == space.id) {
                    move(to: space.id, current: spaceId)
                }
            }
            CBMenuRow(title: String(localized: "Personal"), space: SpaceTile(nil), checked: spaceId == nil) {
                move(to: nil, current: spaceId)
            }
            CBMenuSeparator()
            if entry.kind == .agent {
                CBMenuRow(title: String(localized: "Edit Agent"), symbol: "slider.horizontal.3") {
                    model.selectAgent(entry.id)
                    model.inspectorPage = .main
                    model.inspectorOpen = true
                }
                CBMenuRow(title: String(localized: "Duplicate Agent"), symbol: "plus.square.on.square") {
                    model.duplicateAgent(entry.id)
                }
            } else {
                CBMenuRow(title: String(localized: "Channel Settings"), symbol: "slider.horizontal.3") {
                    model.selectChannel(entry.id)
                    model.channelInspectorPage = .main
                    model.channelInspectorOpen = true
                }
            }
            CBMenuRow(title: hidden ? (entry.kind == .agent ? String(localized: "Show Agent") : String(localized: "Show Channel"))
                      : (entry.kind == .agent ? String(localized: "Hide Agent") : String(localized: "Hide Channel")),
                      symbol: hidden ? "eye" : "eye.slash") {
                model.setFlag(.hidden, !hidden, entry: entry)
            }
            CBMenuSeparator()
            CBMenuRow(title: entry.kind == .agent ? String(localized: "Delete Agent…") : String(localized: "Delete Channel…"),
                      symbol: "trash", destructive: true) {
                model.mainSheet = entry.kind == .agent ? .deleteAgent(entry.id) : .deleteChannel(entry.id)
            }
        }
    }

    private func move(to target: String?, current: String?) {
        guard target != current else { return }
        switch entry.kind {
        case .agent:
            model.mainSheet = .moveAgent(agentId: entry.id, toSpace: target)
        case .channel:
            if var channel = model.channel(id: entry.id)?.channel {
                channel.spaceId = target
                model.updateChannel(channel)
            }
        }
    }
}

/// The hover ▾ on an agent row: New Thread, then the agent's side threads with their times.
private struct AgentThreadsMenu: View {
    @Environment(AppModel.self) private var model
    let agentId: String

    var body: some View {
        let main = (try? model.database?.mainThread(agentId: agentId))??.id
        let side = ((try? model.database?.threads(agentId: agentId)) ?? []).filter { $0.id != main }
        CBMenu(width: 300) {
            CBMenuRow(title: String(localized: "New Thread"), symbol: "plus") { model.newThread(agentId: agentId) }
            if !side.isEmpty {
                CBMenuSeparator()
                ScrollView {
                    VStack(spacing: 1) {
                        ForEach(side) { thread in
                            CBMenuRow(title: thread.title, subtitle: ThreadTime.string(thread.updatedAt)) {
                                model.openThread(thread.id, agentId: agentId)
                            }
                        }
                    }
                }
                .frame(maxHeight: 320)
                .fixedSize(horizontal: false, vertical: side.count < 8)
            }
        }
    }
}
