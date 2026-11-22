import CoreGraphics
import Foundation
import GRDB

/// Agent Dock › Position (PRD 7.16).
public enum DockPlacementMode: String, Codable, Sendable, CaseIterable {
    /// A floating panel on the screen edge, over every app and Space.
    case aboveOtherApps = "above_other_apps"
    /// A strip inside the main window's edge, shown only while the window is open.
    case inWindow = "in_window"
}

/// Agent Dock › Display.
public enum DockDisplayChoice: Codable, Sendable, Hashable {
    case withWindow
    case main
    /// Follows the pointer to whichever display it is on.
    case all
    /// A display by its name (`NSScreen.localizedName`).
    case named(String)

    public var storageValue: String {
        switch self {
        case .withWindow: "window"
        case .main: "main"
        case .all: "all"
        case .named(let name): "named:" + name
        }
    }

    public init(storageValue raw: String) {
        switch raw {
        case "main": self = .main
        case "all": self = .all
        case let value where value.hasPrefix("named:") && value.count > 6: self = .named(String(value.dropFirst(6)))
        default: self = .withWindow
        }
    }

    public init(from decoder: Decoder) throws {
        self.init(storageValue: try decoder.singleValueContainer().decode(String.self))
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(storageValue)
    }
}

/// A display as the dock sees it.
public struct DockScreen: Sendable, Equatable {
    public var name: String
    /// The usable area (below the menu bar, beside the Dock), AppKit coordinates.
    public var visibleFrame: CGRect

    public init(name: String, visibleFrame: CGRect) {
        self.name = name
        self.visibleFrame = visibleFrame
    }
}

/// Where the dock goes (PRD 7.16 › Agent Dock › Position and Display).
public enum DockPlacement {
    /// The display (index into `screens`) the dock uses. `screens[0]` is the menu bar's display.
    /// A named display that isn't connected falls back to the window's display, then the main one.
    public static func screenIndex(for choice: DockDisplayChoice, screens: [DockScreen], windowScreen: Int?,
                                   pointerScreen: Int?) -> Int? {
        guard !screens.isEmpty else { return nil }
        let valid = { (index: Int?) -> Int? in index.flatMap { screens.indices.contains($0) ? $0 : nil } }
        switch choice {
        case .main: return 0
        case .all: return valid(pointerScreen) ?? 0
        case .withWindow: return valid(windowScreen) ?? 0
        case .named(let name):
            if let index = screens.firstIndex(where: { $0.name == name }) { return index }
            return valid(windowScreen) ?? 0
        }
    }

    /// The area the tab hugs: the chosen display's usable area, or (In the Crewbase Window) the main
    /// window's content below its title strip. Nil hides the dock (in-window mode with the window closed).
    public static func container(placement: DockPlacementMode, screen: CGRect?, windowContent: CGRect?) -> CGRect? {
        switch placement {
        case .aboveOtherApps: screen
        case .inWindow: windowContent.flatMap { $0.width > 80 && $0.height > 80 ? $0 : nil }
        }
    }

    /// The strip a hidden tab leaves at the edge: none, plain, or with the teal wash while an agent asks.
    public enum Strip: Sendable, Equatable {
        case none, plain, wash
    }

    public static func strip(showStrip: Bool, hidden: Bool, agentAsks: Bool) -> Strip {
        guard hidden, showStrip else { return .none }
        return agentAsks ? .wash : .plain
    }

    /// The once-a-second check that moves the dock to the pointer's display runs only when it can matter:
    /// a floating dock on All Displays that is shown and collapsed (PRD 7.17).
    public static func needsPointerTimer(placement: DockPlacementMode, display: DockDisplayChoice, showDock: Bool,
                                         expanded: Bool) -> Bool {
        placement == .aboveOtherApps && display == .all && showDock && !expanded
    }

    /// Where opening a chat from the dock (the hotkey, the island, a finished card) goes.
    public enum OpenTarget: Sendable, Equatable {
        /// The quick-chat panel beside the tab.
        case quickChat
        /// In the Crewbase Window with the window closed or minimized: the chat opens in the main window,
        /// since the dock can't show without it.
        case mainWindow
    }

    public static func openTarget(placement: DockPlacementMode, windowOpen: Bool) -> OpenTarget {
        placement == .inWindow && !windowOpen ? .mainWindow : .quickChat
    }
}

// MARK: - Agents on the Dock

public enum DockItemKind: String, Codable, Sendable {
    case agent, channel
}

/// An agent or channel on the dock.
public struct DockItemRef: Codable, Sendable, Hashable {
    public var kind: DockItemKind
    public var id: String

    public init(_ kind: DockItemKind, _ id: String) {
        self.kind = kind
        self.id = id
    }

    public static func agent(_ id: String) -> DockItemRef { DockItemRef(.agent, id) }
    public static func channel(_ id: String) -> DockItemRef { DockItemRef(.channel, id) }
}

/// What the tab shows: the chats on the dock (first six), then, with Show Agents with New Messages on,
/// chats not on it that have an unread reply or wait for the person.
public enum DockRoster {
    public static let maxExtra = 3

    public static func visible(onDock: [DockItemRef], attention: [DockItemRef], showAttention: Bool,
                               maxPinned: Int = DockSettings.maxPinned) -> (pinned: [DockItemRef], extra: [DockItemRef]) {
        var seen = Set<DockItemRef>()
        let pinned = Array(onDock.filter { seen.insert($0).inserted }.prefix(maxPinned))
        guard showAttention else { return (pinned, []) }
        // Only the chats the tab shows are left out: one past the first six ("Not Shown") still joins
        // while it has news (PRD 7.17).
        let shown = Set(pinned)
        var extraSeen = Set<DockItemRef>()
        let extra = attention.filter { !shown.contains($0) && extraSeen.insert($0).inserted }.prefix(maxExtra)
        return (pinned, Array(extra))
    }

    /// Moves `item` to `index` of the list the person sees (`visible`: the stored list without hidden or
    /// deleted chats), keeping hidden entries where they are in the stored list (PRD 7.17).
    public static func move(_ item: DockItemRef, toVisibleIndex index: Int, in items: [DockItemRef],
                            visible: [DockItemRef]) -> [DockItemRef] {
        guard let from = visible.firstIndex(of: item), items.contains(item) else { return items }
        let target = min(max(index, 0), visible.count - 1)
        guard target != from else { return items }
        var shown = visible
        shown.remove(at: from)
        shown.insert(item, at: target)
        // Refill the visible slots of the stored list in the new order; hidden entries keep their slots.
        let visibleSet = Set(visible)
        var next = shown.makeIterator()
        return items.map { visibleSet.contains($0) ? (next.next() ?? $0) : $0 }
    }

    /// Moves `item` to `index` (clamped); unknown items leave the list unchanged.
    public static func move(_ item: DockItemRef, to index: Int, in items: [DockItemRef]) -> [DockItemRef] {
        guard let from = items.firstIndex(of: item) else { return items }
        var result = items
        result.remove(at: from)
        result.insert(item, at: min(max(index, 0), result.count))
        return result
    }
}

extension AppDatabase {
    /// The chats on the dock, in order.
    public func dockItems() throws -> [DockItemRef] {
        try writer.read { db in
            try Row.fetchAll(db, sql: "SELECT kind, itemId FROM dockItem ORDER BY position, rowid").compactMap { row in
                guard let kind = DockItemKind(rawValue: row["kind"]) else { return nil }
                return DockItemRef(kind, row["itemId"])
            }
        }
    }

    public func observeDockItems() -> AsyncThrowingStream<[DockItemRef], Error> {
        observeValue { db in
            try Row.fetchAll(db, sql: "SELECT kind, itemId FROM dockItem ORDER BY position, rowid").compactMap { row in
                DockItemKind(rawValue: row["kind"]).map { DockItemRef($0, row["itemId"]) }
            }
        }
    }

    /// Replaces the dock list. Agents' `pinnedToDock` follows, for older builds sharing the database.
    public func setDockItems(_ items: [DockItemRef]) throws {
        try writer.write { db in
            try db.execute(sql: "DELETE FROM dockItem")
            var seen = Set<DockItemRef>()
            for (index, item) in items.enumerated() where seen.insert(item).inserted {
                try db.execute(sql: "INSERT INTO dockItem (kind, itemId, position) VALUES (?, ?, ?)",
                               arguments: [item.kind.rawValue, item.id, index])
            }
            let agentIds = items.filter { $0.kind == .agent }.map(\.id)
            try db.execute(sql: "UPDATE agent SET pinnedToDock = 0 WHERE pinnedToDock = 1")
            for id in agentIds {
                try db.execute(sql: "UPDATE agent SET pinnedToDock = 1 WHERE id = ?", arguments: [id])
            }
        }
    }

    /// Adds `item` at the end of the dock list, or removes it.
    public func setOnDock(_ item: DockItemRef, _ on: Bool) throws {
        var items = try dockItems()
        if on {
            guard !items.contains(item) else { return }
            items.append(item)
        } else {
            items.removeAll { $0 == item }
        }
        try setDockItems(items)
    }
}
