import CrewbaseMobileKit
import SwiftUI

/// One row in the chat list: an agent or a channel.
enum ChatRow: Identifiable, Hashable {
    case agent(MAgent)
    case channel(MChannel)

    var id: String {
        switch self {
        case .agent(let a): "a:" + a.id
        case .channel(let c): "c:" + c.id
        }
    }
    var name: String {
        switch self {
        case .agent(let a): a.name
        case .channel(let c): c.name
        }
    }
    var spaceId: String? {
        switch self {
        case .agent(let a): a.spaceId
        case .channel(let c): c.spaceId
        }
    }
    var pinned: Bool {
        switch self {
        case .agent(let a): a.pinned
        case .channel(let c): c.pinned
        }
    }
    var lastAt: Int64 {
        switch self {
        case .agent(let a): a.lastAt ?? 0
        case .channel(let c): c.lastAt ?? 0
        }
    }
}

/// Chats (board M2): grouped by space, with space chips, Needs You and the Mac's status.
struct ChatsListView: View {
    @Environment(MobileStore.self) private var store
    var selected: ChatTarget?
    var onOpen: (ChatTarget) -> Void
    var onNeedsYou: () -> Void
    @State private var search = ""
    @State private var sheet: ListSheet?

    enum ListSheet: String, Identifiable {
        case newChannel, addAgent
        var id: String { rawValue }
    }

    var body: some View {
        @Bindable var store = store
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                header
                searchField
                chips
                if !store.macOnline { offlineBanner }
                if store.macOnline, !store.needsYou.isEmpty { needsYouBanner }
                ForEach(sections, id: \.key) { section in
                    Text(section.title).font(.system(size: 12, weight: .medium)).tracking(0.6)
                        .textCase(.uppercase).foregroundStyle(Theme.faint)
                        .padding(.horizontal, 20).padding(.top, 14).padding(.bottom, 4)
                        .accessibilityAddTraits(.isHeader)
                    ForEach(section.rows) { row in rowView(row) }
                }
                if sections.isEmpty, store.snapshot != nil {
                    Text(search.isEmpty ? String(localized: "No chats in this space yet.") : String(localized: "No chats match."))
                        .font(.system(size: 14)).foregroundStyle(Theme.muted).padding(20)
                }
            }
            .padding(.bottom, 20)
        }
        .scrollDismissesKeyboard(.immediately)
        .background(Theme.bg)
        .refreshable { store.reconnect() }
        .sheet(item: $sheet) { which in
            switch which {
            case .newChannel: NewChannelSheet()
            case .addAgent: AddAgentSheet()
            }
        }
    }

    private var header: some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 6) {
                MacPill()
                Text("Chats").font(.system(size: 32, weight: .bold)).accessibilityAddTraits(.isHeader)
            }
            Spacer()
            Menu {
                Button(String(localized: "New Channel"), systemImage: "number") { sheet = .newChannel }
                Button(String(localized: "Add Agent"), systemImage: "person.badge.plus") { sheet = .addAgent }
            } label: {
                Image(systemName: "plus").font(.system(size: 17, weight: .semibold)).foregroundStyle(Theme.text)
                    .frame(width: 38, height: 38).background(Theme.card, in: Circle())
            }
            .accessibilityLabel(String(localized: "New"))
            .disabled(!store.canSend)
            .opacity(store.canSend ? 1 : 0.4)
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(Theme.faint)
            TextField(String(localized: "Search"), text: $search).foregroundStyle(Theme.text)
                .textInputAutocapitalization(.never)
        }
        .font(.system(size: 15))
        .padding(.horizontal, 12).frame(height: 36)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 10))
        .padding(.horizontal, 16).padding(.top, 10)
    }

    private var chips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                chip(String(localized: "All"), id: nil, color: nil)
                ForEach(store.snapshot?.spaces.sorted { $0.sortOrder < $1.sortOrder } ?? []) { space in
                    chip(space.name, id: space.id, color: space.color)
                }
                chip(String(localized: "Personal"), id: "personal", color: "#9AA3AD")
            }
            .padding(.horizontal, 16)
        }
        .padding(.top, 12)
    }

    private func chip(_ title: String, id: String?, color: String?) -> some View {
        let on = store.spaceFilter == id
        return Button {
            store.spaceFilter = id
        } label: {
            HStack(spacing: 6) {
                if let color { LetterTile(name: title, color: color, size: 18) }
                Text(title).font(.system(size: 13.5, weight: on ? .semibold : .regular))
            }
            .foregroundStyle(on ? Theme.text : Theme.muted)
            .padding(.horizontal, 11).frame(height: 32)
            .background(on ? Theme.card : .clear, in: Capsule())
            .overlay(Capsule().stroke(on ? Theme.border : Theme.line))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private var offlineBanner: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(store.link == .connecting ? String(localized: "Connecting to your Mac…") : String(localized: "Your Mac is offline"))
                .font(.system(size: 14.5, weight: .semibold))
            if store.link != .connecting {
                Text(offlineText).font(.system(size: 12.5)).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
                Button(String(localized: "Try Again")) { store.reconnect() }
                    .font(.system(size: 13.5, weight: .medium)).foregroundStyle(Theme.accentText).padding(.top, 2)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Theme.border))
        .padding(.horizontal, 16).padding(.top, 12)
    }

    private var offlineText: String {
        let synced = store.lastSyncedAt.map { $0.formatted(date: .omitted, time: .shortened) }
        if let synced {
            return String(localized: "It’s asleep or Crewbase is closed. You can read chats from \(synced). Messages can be sent once it’s back.")
        }
        return String(localized: "It’s asleep or Crewbase is closed. Messages can be sent once it’s back.")
    }

    private var needsYouBanner: some View {
        Button(action: onNeedsYou) {
            HStack(spacing: 8) {
                StatusDot(color: Theme.accent, size: 7)
                Text("Needs You").font(.system(size: 14, weight: .semibold))
                Text("· \(store.needsYou.count)").font(.system(size: 14)).foregroundStyle(Theme.soft)
                Spacer()
                Image(systemName: "chevron.right").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.accentText)
            }
            .foregroundStyle(Theme.text)
            .padding(12)
            .background(Theme.accent.opacity(0.1), in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(Theme.accent.opacity(0.35)))
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 16).padding(.top, 12)
    }

    // MARK: Rows

    private struct Section {
        var key: String
        var title: String
        var rows: [ChatRow]
    }

    private var sections: [Section] {
        guard let snapshot = store.snapshot else { return [] }
        var rows: [ChatRow] = snapshot.agents.map { .agent($0) } + snapshot.channels.map { .channel($0) }
        if let filter = store.spaceFilter {
            rows = rows.filter { ($0.spaceId ?? "personal") == filter }
        }
        let q = search.trimmingCharacters(in: .whitespaces).lowercased()
        if !q.isEmpty { rows = rows.filter { $0.name.lowercased().contains(q) } }
        let sorted = rows.sorted { ($0.pinned ? 1 : 0, $0.lastAt) > ($1.pinned ? 1 : 0, $1.lastAt) }
        var out: [Section] = []
        for space in snapshot.spaces.sorted(by: { $0.sortOrder < $1.sortOrder }) {
            let inSpace = sorted.filter { $0.spaceId == space.id }
            if !inSpace.isEmpty { out.append(Section(key: space.id, title: space.name, rows: inSpace)) }
        }
        let personal = sorted.filter { row in row.spaceId == nil || !snapshot.spaces.contains { $0.id == row.spaceId } }
        if !personal.isEmpty { out.append(Section(key: "personal", title: String(localized: "Personal"), rows: personal)) }
        return out
    }

    @ViewBuilder
    private func rowView(_ row: ChatRow) -> some View {
        switch row {
        case .agent(let a):
            let target = ChatTarget.agent(agentId: a.id, threadId: a.mainThreadId)
            Button { onOpen(target) } label: {
                rowBody(tile: AnyView(LetterTile(name: a.name, color: a.color)), name: a.name,
                        subtitle: a.status.label ?? a.lastMessage ?? a.title,
                        subtitleColor: a.status == .working ? Theme.working : a.status == .needsYou ? Theme.accentText : Theme.muted,
                        time: a.lastAt, unread: a.unread, muted: a.muted, pinned: a.pinned,
                        selected: selected?.agentId == a.id)
            }
            .buttonStyle(.plain)
            .contextMenu { agentMenu(a) }
        case .channel(let c):
            let members = c.memberIds.compactMap { store.agent($0) }
            Button { onOpen(.channel(c.id)) } label: {
                rowBody(tile: AnyView(ChannelTile(members: members)), name: "# " + c.name,
                        subtitle: c.busy ? String(localized: "Working…") : c.lastMessage ?? c.title,
                        subtitleColor: c.busy ? Theme.working : Theme.muted, time: c.lastAt, unread: c.unread,
                        muted: c.muted, pinned: c.pinned, selected: selected == .channel(c.id))
            }
            .buttonStyle(.plain)
            .contextMenu { channelMenu(c) }
        }
    }

    private func rowBody(tile: AnyView, name: String, subtitle: String, subtitleColor: Color, time: Int64?, unread: Bool,
                         muted: Bool, pinned: Bool, selected: Bool) -> some View {
        HStack(spacing: 12) {
            tile
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Text(name).font(.system(size: 15.5, weight: .semibold)).foregroundStyle(Theme.text).lineLimit(1)
                    if pinned { Image(systemName: "pin.fill").font(.system(size: 10)).foregroundStyle(Theme.faint) }
                    if muted { Image(systemName: "bell.slash").font(.system(size: 10)).foregroundStyle(Theme.faint) }
                    Spacer(minLength: 4)
                    if let time { Text(time.shortTime).font(.system(size: 12)).foregroundStyle(Theme.faint) }
                }
                HStack {
                    Text(subtitle).font(.system(size: 13)).foregroundStyle(subtitleColor).lineLimit(1)
                    Spacer(minLength: 4)
                    if unread { StatusDot(color: Theme.accent).accessibilityLabel(String(localized: "Unread")) }
                }
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 9)
        .background(selected ? Theme.card : .clear, in: RoundedRectangle(cornerRadius: 12))
        .padding(.horizontal, 6)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private func agentMenu(_ a: MAgent) -> some View {
        Button(a.pinned ? String(localized: "Unpin") : String(localized: "Pin"), systemImage: a.pinned ? "pin.slash" : "pin") {
            store.command(.setFlag(id: a.id, isChannel: false, flag: .pinned, value: !a.pinned))
        }
        Button(a.unread ? String(localized: "Mark as Read") : String(localized: "Mark as Unread"), systemImage: "circle.badge") {
            store.command(.setFlag(id: a.id, isChannel: false, flag: .markedUnread, value: !a.unread))
        }
        Button(a.muted ? String(localized: "Unmute") : String(localized: "Mute"), systemImage: a.muted ? "bell" : "bell.slash") {
            store.command(.setFlag(id: a.id, isChannel: false, flag: .muted, value: !a.muted))
        }
        Menu(String(localized: "Move to Space"), systemImage: "arrow.right.square") {
            ForEach(store.snapshot?.spaces ?? []) { space in
                Button(space.name) { store.command(.moveAgent(agentId: a.id, spaceId: space.id)) }
                    .disabled(a.spaceId == space.id)
            }
            Button(String(localized: "Personal")) { store.command(.moveAgent(agentId: a.id, spaceId: nil)) }
                .disabled(a.spaceId == nil)
        }
    }

    @ViewBuilder
    private func channelMenu(_ c: MChannel) -> some View {
        Button(c.pinned ? String(localized: "Unpin") : String(localized: "Pin"), systemImage: c.pinned ? "pin.slash" : "pin") {
            store.command(.setFlag(id: c.id, isChannel: true, flag: .pinned, value: !c.pinned))
        }
        Button(c.unread ? String(localized: "Mark as Read") : String(localized: "Mark as Unread"), systemImage: "circle.badge") {
            store.command(.setFlag(id: c.id, isChannel: true, flag: .markedUnread, value: !c.unread))
        }
        Button(c.muted ? String(localized: "Unmute") : String(localized: "Mute"), systemImage: c.muted ? "bell" : "bell.slash") {
            store.command(.setFlag(id: c.id, isChannel: true, flag: .muted, value: !c.muted))
        }
    }
}
