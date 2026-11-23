import Foundation

/// Shortcuts that work from any app (Settings › Keyboard Shortcuts). Toggle Dock keeps its key in the dock
/// settings; the others are stored here and start unset.
public enum GlobalShortcutAction: String, Codable, CaseIterable, Sendable {
    case toggleDock, quickAsk, openCrewbase, newCodingChat, stopAllRuns
    /// Opens the dock's quick chat on the last agent and starts dictating (PRD 7.21).
    case dictate
}

public struct GlobalShortcuts: Codable, Sendable, Equatable {
    public static let key = "globalShortcuts"
    /// Action raw value → its shortcut. Toggle Dock isn't stored here.
    public var bindings: [String: HotKeySpec]

    public init(bindings: [String: HotKeySpec] = [:]) {
        self.bindings = bindings
    }

    public subscript(action: GlobalShortcutAction) -> HotKeySpec? {
        get { bindings[action.rawValue] }
        set { bindings[action.rawValue] = newValue }
    }
}

/// A shortcut inside Crewbase, listed read-only and checked against global shortcuts.
public struct AppShortcut: Sendable, Hashable {
    public var title: String
    public var keys: [HotKeySpec]
    /// Shown instead of the keys when they aren't one combination ("⌘1 – ⌘7").
    public var label: String?
    public var group: String

    public init(_ title: String, _ keys: [HotKeySpec], label: String? = nil, group: String = "Crewbase") {
        self.title = title
        self.keys = keys
        self.label = label
        self.group = group
    }

    public var display: String { label ?? keys.map(\.display).joined(separator: "  ") }

    static func cmd(_ code: UInt32, _ key: String, shift: Bool = false, option: Bool = false) -> HotKeySpec {
        HotKeySpec(keyCode: code, key: key, command: true, option: option, shift: shift)
    }

    /// Crewbase's own shortcuts (menus and views), as the Keyboard Shortcuts sheet lists them.
    public static let inApp: [AppShortcut] = [
        AppShortcut("New Thread Tab", [cmd(45, "N"), cmd(17, "T")]),
        AppShortcut("Close Tab", [cmd(13, "W")]),
        AppShortcut("Next or Previous Tab", [HotKeySpec(keyCode: 48, key: "Tab", control: true),
                                             HotKeySpec(keyCode: 48, key: "Tab", control: true, shift: true)]),
        AppShortcut("New Agent", [cmd(45, "N", shift: true)]),
        AppShortcut("Switch Areas", [18, 19, 20, 21, 23, 22, 26].enumerated().map { cmd($1, "\($0 + 1)") }, label: "⌘1 – ⌘7"),
        AppShortcut("Search Chats", [cmd(3, "F")]),
        AppShortcut("Next or Previous Agent", [cmd(125, "↓", option: true), cmd(126, "↑", option: true)]),
        AppShortcut("Settings", [cmd(43, ",")]),
        AppShortcut("Keyboard Shortcuts", [cmd(44, "/")]),
        AppShortcut("Stop Run", [cmd(47, ".")]),
        AppShortcut("Send", [HotKeySpec(keyCode: 36, key: "Return")]),
        AppShortcut("New Line", [HotKeySpec(keyCode: 36, key: "Return", shift: true)]),
        AppShortcut("Run as a Background Task", [cmd(36, "Return")], group: "Composer"),
        AppShortcut("Run Workflow", [cmd(15, "R")], group: "Workflow Canvas"),
        AppShortcut("Fit Canvas", [cmd(29, "0")], group: "Workflow Canvas"),
        AppShortcut("Zoom In or Out", [cmd(24, "+"), cmd(27, "−")], group: "Workflow Canvas"),
    ]
}

/// Why a global shortcut may not behave (PRD 7.19).
public enum ShortcutConflicts {
    /// Another global shortcut with the same keys.
    public static func duplicate(_ spec: HotKeySpec, for action: GlobalShortcutAction,
                                 in bound: [GlobalShortcutAction: HotKeySpec]) -> GlobalShortcutAction? {
        bound.first { $0.key != action && same($0.value, spec) }?.key
    }

    /// A Crewbase shortcut the global one would take over while Crewbase is in front.
    public static func inApp(_ spec: HotKeySpec) -> AppShortcut? {
        AppShortcut.inApp.first { $0.keys.contains { same($0, spec) } }
    }

    /// ⌘ or ⇧⌘ with a letter, digit or punctuation: most apps use these themselves (⌘C, ⇧⌘N…), and a
    /// global shortcut would take it over in every app.
    public static func takesOverAppKeys(_ spec: HotKeySpec) -> Bool {
        spec.command && !spec.option && !spec.control && spec.key.count == 1
    }

    static func same(_ a: HotKeySpec, _ b: HotKeySpec) -> Bool {
        a.keyCode == b.keyCode && a.command == b.command && a.option == b.option && a.control == b.control
            && a.shift == b.shift
    }
}
