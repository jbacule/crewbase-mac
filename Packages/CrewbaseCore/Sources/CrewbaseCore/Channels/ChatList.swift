import Foundation
import GRDB

/// Filter group 1 (PRD 7.3.1): what kind of chats show.
public enum ChatKindFilter: String, CaseIterable, Sendable, Codable {
    case all, agents, channels
}

/// Filter group 2: an optional state. Clicking the selected row turns it off.
public enum ChatStateFilter: String, CaseIterable, Sendable, Codable {
    case unread, working
}

/// The two filter groups combine.
public struct ChatListFilter: Sendable, Hashable, Codable {
    public var kind: ChatKindFilter
    public var state: ChatStateFilter?

    public init(kind: ChatKindFilter = .all, state: ChatStateFilter? = nil) {
        self.kind = kind
        self.state = state
    }

    public static let none = ChatListFilter()
    public var isActive: Bool { kind != .all || state != nil }

    /// Picking a state row again turns it off.
    public func toggling(_ state: ChatStateFilter) -> ChatListFilter {
        ChatListFilter(kind: kind, state: self.state == state ? nil : state)
    }
}

/// Sort Chats ›.
public enum ChatListSort: String, CaseIterable, Sendable, Codable {
    /// Rows keep the order they were dragged into, per space section.
    case manual
    case recent
    /// "Unread N" section at the top, then recent activity (the default).
    case unreadGroup
    /// Within each space section, unread first, then recent activity.
    case unreadFirst

    public static let `default` = ChatListSort.unreadGroup
}

/// An agent or a channel as the chat list filters and sorts it.
public struct ChatListEntry: Sendable, Hashable, Identifiable {
    public enum Kind: String, Sendable, Hashable { case agent, channel }

    public var id: String
    public var kind: Kind
    public var name: String
    public var spaceId: String?
    /// The latest message; nil when there is none.
    public var lastActivity: Int64?
    public var createdAt: Int64
    public var unread: Bool
    public var working: Bool
    public var pinned: Bool
    public var hidden: Bool
    public var listOrder: Int?

    public init(id: String, kind: Kind, name: String, spaceId: String? = nil, lastActivity: Int64? = nil,
                createdAt: Int64, unread: Bool = false, working: Bool = false, pinned: Bool = false,
                hidden: Bool = false, listOrder: Int? = nil) {
        self.id = id
        self.kind = kind
        self.name = name
        self.spaceId = spaceId
        self.lastActivity = lastActivity
        self.createdAt = createdAt
        self.unread = unread
        self.working = working
        self.pinned = pinned
        self.hidden = hidden
        self.listOrder = listOrder
    }

    var activity: Int64 { lastActivity ?? createdAt }
}

/// Where each chat shows: pinned tiles on top, the "Unread N" section, the space sections, then the
/// collapsed "Hidden (N)" group.
public struct ChatListLayout: Sendable, Equatable {
    public var pinned: [ChatListEntry] = []
    public var unread: [ChatListEntry] = []
    /// Section key (space id, or nil for Personal) → rows in order.
    public var sections: [String?: [ChatListEntry]] = [:]
    public var hidden: [ChatListEntry] = []

    public func section(_ spaceId: String?) -> [ChatListEntry] { sections[spaceId] ?? [] }
}

public enum ChatList {
    public static func matches(_ entry: ChatListEntry, kind: ChatKindFilter) -> Bool {
        switch kind {
        case .all: true
        case .agents: entry.kind == .agent
        case .channels: entry.kind == .channel
        }
    }

    public static func matches(_ entry: ChatListEntry, state: ChatStateFilter?) -> Bool {
        switch state {
        case nil: true
        case .unread: entry.unread
        case .working: entry.working
        }
    }

    public static func matches(_ entry: ChatListEntry, _ filter: ChatListFilter) -> Bool {
        matches(entry, kind: filter.kind) && matches(entry, state: filter.state)
    }

    /// Each kind row's count combined with the current state, and each state row's count combined with
    /// the current kind.
    public static func counts(_ entries: [ChatListEntry], filter: ChatListFilter)
        -> (kind: [ChatKindFilter: Int], state: [ChatStateFilter: Int]) {
        let kinds = Dictionary(uniqueKeysWithValues: ChatKindFilter.allCases.map { kind in
            (kind, entries.filter { matches($0, kind: kind) && matches($0, state: filter.state) }.count)
        })
        let states = Dictionary(uniqueKeysWithValues: ChatStateFilter.allCases.map { state in
            (state, entries.filter { matches($0, kind: filter.kind) && matches($0, state: state) }.count)
        })
        return (kinds, states)
    }

    private static func byName(_ a: ChatListEntry, _ b: ChatListEntry) -> Bool {
        let order = a.name.localizedStandardCompare(b.name)
        return order == .orderedSame ? a.id < b.id : order == .orderedAscending
    }

    private static func byRecent(_ a: ChatListEntry, _ b: ChatListEntry) -> Bool {
        a.activity == b.activity ? byName(a, b) : a.activity > b.activity
    }

    public static func sorted(_ entries: [ChatListEntry], by sort: ChatListSort) -> [ChatListEntry] {
        entries.sorted { a, b in
            switch sort {
            case .recent, .unreadGroup:
                return byRecent(a, b)
            case .unreadFirst:
                return a.unread == b.unread ? byRecent(a, b) : a.unread
            case .manual:
                switch (a.listOrder, b.listOrder) {
                case let (x?, y?) where x != y: return x < y
                case (.some, nil): return true
                case (nil, .some): return false
                default: return byRecent(a, b)
                }
            }
        }
    }

    public static func layout(_ entries: [ChatListEntry], filter: ChatListFilter, sort: ChatListSort) -> ChatListLayout {
        let visible = entries.filter { matches($0, filter) }
        var layout = ChatListLayout()
        layout.hidden = visible.filter(\.hidden).sorted(by: byName)
        let shown = visible.filter { !$0.hidden }
        layout.pinned = sorted(shown.filter(\.pinned), by: .manual)
        var rest = shown.filter { !$0.pinned }
        if sort == .unreadGroup {
            layout.unread = sorted(rest.filter(\.unread), by: .recent)
            rest = rest.filter { !$0.unread }
        }
        for (key, rows) in Dictionary(grouping: rest, by: \.spaceId) {
            layout.sections[key] = sorted(rows, by: sort)
        }
        return layout
    }

    /// Manual order after dropping `moved` before `target` (or at the end when nil) in `section`.
    public static func reorder(_ section: [String], moving moved: String, before target: String?) -> [String] {
        var ids = section.filter { $0 != moved }
        let index = target.flatMap { ids.firstIndex(of: $0) } ?? ids.endIndex
        ids.insert(moved, at: index)
        return ids
    }
}

// MARK: - Row menu actions

extension AppDatabase {
    /// Duplicate Agent: a new agent "<Name> Copy" in the same space with the same settings, instructions,
    /// skills, memories and workspace files (in its own folder), and no chats.
    @discardableResult
    public func duplicateAgent(id: String) throws -> Agent? {
        guard let source = try agent(id: id) else { return nil }
        var copy = try createAgent(name: "\(source.name) Copy", provider: source.provider, model: source.model,
                                   effort: source.effort, avatar: source.avatar, color: source.color,
                                   title: source.title, summary: source.summary, instructions: source.instructions,
                                   spaceId: source.spaceId)
        copy.accountId = source.accountId
        copy.permission = source.permission
        copy.autoMode = source.autoMode
        copy.pinnedToDock = false
        copy.chatColor = source.chatColor
        copy.backupModels = source.backupModels
        copy.askBeforeSwitching = source.askBeforeSwitching
        copy.whileWorking = source.whileWorking
        copy.extraFolders = source.extraFolders
        copy.excludedFolders = source.excludedFolders
        copy.autoNewChat = source.autoNewChat
        copy.showPlanFirst = source.showPlanFirst
        copy.notifyLevel = source.notifyLevel
        copy.muted = source.muted
        try writer.write { [copy] db in
            try copy.update(db)
            try db.execute(sql: "INSERT INTO agentSkill (agentId, skillId) SELECT ?, skillId FROM agentSkill WHERE agentId = ?",
                           arguments: [copy.id, source.id])
            for memory in try Memory.filter(Column("agentId") == source.id).order(Column("createdAt")).fetchAll(db) {
                try Memory(agentId: copy.id, text: memory.text, savedBy: memory.savedBy, createdAt: memory.createdAt).insert(db)
            }
        }
        // Workspace files come along; a file that can't be copied is skipped.
        let fm = FileManager.default
        let from = URL(fileURLWithPath: source.workspaceDir)
        let target = URL(fileURLWithPath: copy.workspaceDir)
        for item in (try? fm.contentsOfDirectory(at: from, includingPropertiesForKeys: nil)) ?? [] {
            try? fm.copyItem(at: item, to: target.appendingPathComponent(item.lastPathComponent))
        }
        return copy
    }
}

extension AppDatabase {
    /// Saves a Manual order: `ids` (agents and channels of one space section) get positions 0, 1, 2….
    public func setListOrder(_ ids: [String]) throws {
        try writer.write { db in
            for (index, id) in ids.enumerated() {
                try db.execute(sql: "UPDATE agent SET listOrder = ? WHERE id = ?", arguments: [index, id])
                try db.execute(sql: "UPDATE channel SET listOrder = ? WHERE id = ?", arguments: [index, id])
            }
        }
    }
}

/// One of the chat list row menu's switches.
public enum ChatListFlag: String, Sendable, CaseIterable {
    case pinned, muted, hidden, markedUnread
}

extension AppDatabase {
    /// Sets Pin, Mute, Hide or Mark Unread on an agent or a channel.
    public func setChatFlag(_ flag: ChatListFlag, _ value: Bool, id: String, kind: ChatListEntry.Kind) throws {
        let table = kind == .agent ? "agent" : "channel"
        try writer.write { db in
            try db.execute(sql: "UPDATE \(table) SET \(flag.rawValue) = ? WHERE id = ?", arguments: [value, id])
        }
    }
}
