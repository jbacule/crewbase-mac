import CoreGraphics
import Foundation

/// The screen edge the dock hugs.
public enum DockEdge: String, Codable, Sendable, CaseIterable {
    case left, right
}

/// A global shortcut: a virtual key code plus modifiers, with the key's name as it was recorded.
public struct HotKeySpec: Codable, Sendable, Hashable {
    /// kVK_Space.
    public static let spaceKeyCode: UInt32 = 49
    /// ⌥⌘Space, also macOS's default "Show Finder search window" shortcut.
    public static let `default` = HotKeySpec(keyCode: spaceKeyCode, key: "Space", command: true, option: true)

    public var keyCode: UInt32
    /// The key's display name ("Space", "K", "F5").
    public var key: String
    public var command: Bool
    public var option: Bool
    public var control: Bool
    public var shift: Bool

    public init(keyCode: UInt32, key: String, command: Bool = false, option: Bool = false, control: Bool = false,
                shift: Bool = false) {
        self.keyCode = keyCode
        self.key = key
        self.command = command
        self.option = option
        self.control = control
        self.shift = shift
    }

    /// Modifier symbols in the order macOS menus show them (⌃⌥⇧⌘), then the key.
    public var display: String {
        var out = ""
        if control { out += "⌃" }
        if option { out += "⌥" }
        if shift { out += "⇧" }
        if command { out += "⌘" }
        return out + key
    }

    /// A global shortcut needs ⌘, ⌥ or ⌃; Shift alone would swallow ordinary typing.
    public var isValid: Bool { (command || option || control) && !key.isEmpty }
}

/// Settings › Dock, stored as one JSON value under `DockSettings.key`.
public struct DockSettings: Codable, Sendable, Equatable {
    public static let key = "dock"
    /// The tab shows at most this many pinned agents.
    public static let maxPinned = 6
    public static let defaultHotKey = HotKeySpec.default.display

    public var showDock: Bool
    /// The tab slides off the edge, leaving a thin strip, until the pointer reaches it.
    public var autoHide: Bool
    public var edge: DockEdge
    /// Pinned agent ids in the order the person arranged them. Ids that are no longer pinned are ignored.
    public var order: [String]
    /// Where the tab sits along the edge: 0 at the bottom of the usable screen area, 1 at the top.
    public var position: Double
    /// The shortcut that toggles the dock from any app.
    public var hotKey: HotKeySpec
    // Settings › This Computer › Agent Dock (PRD 7.16, Phase 13)
    /// Above Other Apps (a floating panel) or In the Crewbase Window.
    public var placement: DockPlacementMode
    public var display: DockDisplayChoice
    /// Dock Size, 60–120%.
    public var sizeScale: Double
    /// Show a Strip at the Edge: the hidden dock leaves a thin strip (with a teal wash when an agent asks).
    public var showStrip: Bool
    /// Show Finished Work: a card beside the dock for a few seconds when an agent finishes.
    public var showFinished: Bool
    /// Show Agents with New Messages: chats not on the dock join it while they have news.
    public var showAttention: Bool

    public static let sizeRange: ClosedRange<Double> = 0.6...1.2

    public init(showDock: Bool = true, autoHide: Bool = true, edge: DockEdge = .right, order: [String] = [],
                position: Double = 0.5, hotKey: HotKeySpec = .default, placement: DockPlacementMode = .aboveOtherApps,
                display: DockDisplayChoice = .withWindow, sizeScale: Double = 1, showStrip: Bool = true,
                showFinished: Bool = true, showAttention: Bool = true) {
        self.showDock = showDock
        self.autoHide = autoHide
        self.edge = edge
        self.order = order
        self.position = DockLayout.clamp(position)
        self.hotKey = hotKey
        self.placement = placement
        self.display = display
        self.sizeScale = Self.clampSize(sizeScale)
        self.showStrip = showStrip
        self.showFinished = showFinished
        self.showAttention = showAttention
    }

    public static func clampSize(_ value: Double) -> Double {
        guard value.isFinite else { return 1 }
        return min(max(value, sizeRange.lowerBound), sizeRange.upperBound)
    }

    // Missing keys fall back to defaults, so older stored values keep decoding.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        showDock = try c.decodeIfPresent(Bool.self, forKey: .showDock) ?? true
        autoHide = try c.decodeIfPresent(Bool.self, forKey: .autoHide) ?? true
        edge = (try? c.decodeIfPresent(DockEdge.self, forKey: .edge)) ?? .right
        order = try c.decodeIfPresent([String].self, forKey: .order) ?? []
        position = DockLayout.clamp(try c.decodeIfPresent(Double.self, forKey: .position) ?? 0.5)
        hotKey = (try? c.decodeIfPresent(HotKeySpec.self, forKey: .hotKey)).flatMap { $0 }.flatMap { $0.isValid ? $0 : nil }
            ?? .default
        placement = (try? c.decodeIfPresent(DockPlacementMode.self, forKey: .placement)).flatMap { $0 } ?? .aboveOtherApps
        display = (try? c.decodeIfPresent(DockDisplayChoice.self, forKey: .display)).flatMap { $0 } ?? .withWindow
        sizeScale = Self.clampSize(try c.decodeIfPresent(Double.self, forKey: .sizeScale) ?? 1)
        showStrip = try c.decodeIfPresent(Bool.self, forKey: .showStrip) ?? true
        showFinished = try c.decodeIfPresent(Bool.self, forKey: .showFinished) ?? true
        showAttention = try c.decodeIfPresent(Bool.self, forKey: .showAttention) ?? true
    }
}

/// Frame math for the screen-edge dock, in AppKit screen coordinates (origin bottom-left).
public enum DockLayout {
    /// Space between the tab and the quick-chat panel.
    public static let panelGap: CGFloat = 8
    /// Space kept between the panel and the top or bottom of the usable screen area.
    public static let screenInset: CGFloat = 8

    public static func clamp(_ position: Double) -> Double {
        guard position.isFinite else { return 0.5 }
        return min(max(position, 0), 1)
    }

    /// The tab's frame: flush with `edge` of `screen` (the usable area), its center placed at `position`
    /// of the travel left once the tab's own height is taken out.
    public static func tabFrame(size: CGSize, in screen: CGRect, edge: DockEdge, position: Double) -> CGRect {
        let height = min(size.height, screen.height)
        let travel = max(screen.height - height, 0)
        let y = screen.minY + travel * CGFloat(clamp(position))
        let x = edge == .right ? screen.maxX - size.width : screen.minX
        return CGRect(x: x, y: y, width: size.width, height: height)
    }

    /// The position that puts a tab of `height` with its bottom at `originY` (what a drag produces),
    /// clamped to the screen.
    public static func position(forOriginY originY: CGFloat, height: CGFloat, in screen: CGRect) -> Double {
        let travel = screen.height - height
        guard travel > 0 else { return 0.5 }
        return clamp(Double((originY - screen.minY) / travel))
    }

    /// The tab's new bottom while dragging: where it started plus how far the pointer moved, kept on screen.
    public static func draggedOriginY(start: CGFloat, pointerStart: CGFloat, pointerNow: CGFloat, height: CGFloat,
                                      in screen: CGRect) -> CGFloat {
        let proposed = start + (pointerNow - pointerStart)
        return min(max(proposed, screen.minY), max(screen.maxY - height, screen.minY))
    }

    /// The quick-chat panel's frame: beside the tab on the screen's inner side, vertically centered on the
    /// tab and kept inside the screen.
    public static func panelFrame(size: CGSize, beside tab: CGRect, in screen: CGRect, edge: DockEdge,
                                  gap: CGFloat = panelGap) -> CGRect {
        let height = min(size.height, screen.height - screenInset * 2)
        let x = edge == .right ? tab.minX - gap - size.width : tab.maxX + gap
        var y = tab.midY - height / 2
        y = min(max(y, screen.minY + screenInset), screen.maxY - screenInset - height)
        return CGRect(x: x, y: y, width: size.width, height: height)
    }

    /// How much of an auto-hidden tab stays on screen: the pointer reaches it by touching the edge.
    public static let hiddenStrip: CGFloat = 5

    /// The avatar size and side padding the tab is drawn with at 100%.
    public static let avatarSize: CGFloat = 40
    public static let tabSidePadding: CGFloat = 8

    /// The full tab's width at Dock Size `scale`, with `innerInset` of clear space on its inner side. Used to
    /// place the panels while an in-window tab draws only its strip.
    public static func tabWidth(scale: Double, innerInset: CGFloat) -> CGFloat {
        let s = CGFloat(DockSettings.clampSize(scale))
        return (avatarSize + tabSidePadding * 2) * s + innerInset
    }

    /// An auto-hidden tab: `frame` pushed past the screen edge so only its inner `strip` points stay on
    /// screen. `innerInset` is clear space on the tab's inner side, kept off screen as well.
    public static func hiddenTabFrame(_ frame: CGRect, edge: DockEdge, strip: CGFloat = hiddenStrip,
                                      innerInset: CGFloat = 0) -> CGRect {
        let shift = max(frame.width - innerInset - strip, 0)
        return frame.offsetBy(dx: edge == .right ? shift : -shift, dy: 0)
    }

    /// Where the panel starts its slide: pushed toward the edge it slides out from.
    public static func slideStart(for frame: CGRect, edge: DockEdge, distance: CGFloat = 24) -> CGRect {
        frame.offsetBy(dx: edge == .right ? distance : -distance, dy: 0)
    }

    /// The screen (by index) whose frame contains `point`, else the first one.
    public static func screenIndex(containing point: CGPoint, frames: [CGRect]) -> Int? {
        if let index = frames.firstIndex(where: { $0.contains(point) }) { return index }
        // Points on the top or right boundary are outside `contains`; take the nearest screen instead.
        let distances = frames.map { frame -> CGFloat in
            let dx = max(frame.minX - point.x, 0, point.x - frame.maxX)
            let dy = max(frame.minY - point.y, 0, point.y - frame.maxY)
            return dx * dx + dy * dy
        }
        return distances.indices.min { distances[$0] < distances[$1] }
    }
}

/// The order of pinned agents in the dock.
public enum DockOrder {
    /// Pinned agent ids: those in `order` first (in that order), then the rest in their given order.
    public static func ordered(pinned: [String], order: [String]) -> [String] {
        let set = Set(pinned)
        var seen = Set<String>()
        var result: [String] = []
        for id in order where set.contains(id) && !seen.contains(id) {
            result.append(id)
            seen.insert(id)
        }
        for id in pinned where !seen.contains(id) {
            result.append(id)
            seen.insert(id)
        }
        return result
    }

    /// The ids the tab shows.
    public static func visible(pinned: [String], order: [String]) -> [String] {
        Array(ordered(pinned: pinned, order: order).prefix(DockSettings.maxPinned))
    }

    /// Moves `id` so it lands at `index` (clamped). Unknown ids leave the list unchanged.
    public static func move(_ id: String, to index: Int, in ids: [String]) -> [String] {
        guard let from = ids.firstIndex(of: id) else { return ids }
        var result = ids
        result.remove(at: from)
        let target = min(max(index, 0), result.count)
        result.insert(id, at: target)
        return result
    }
}
