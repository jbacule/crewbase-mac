import CoreGraphics
import Foundation

/// Settings › This Computer › Dynamic Island (PRD 7.16), stored as one JSON value under `IslandSettings.key`.
public struct IslandSettings: Codable, Sendable, Equatable {
    public static let key = "island"
    public static let scaleRange: ClosedRange<Double> = 0.6...1.4

    /// Show the island on the built-in display (in the notch, or as a pill on a Mac without one).
    public var showInNotch: Bool
    /// Show the Crewbase mark and a greeting when nothing is going on; otherwise hide when idle.
    public var showIdle: Bool
    /// A pill at the top of every other display.
    public var additionalDisplays: Bool
    public var haptics: Bool
    public var widthScale: Double
    public var heightScale: Double

    public init(showInNotch: Bool = true, showIdle: Bool = false, additionalDisplays: Bool = false, haptics: Bool = true,
                widthScale: Double = 1, heightScale: Double = 1) {
        self.showInNotch = showInNotch
        self.showIdle = showIdle
        self.additionalDisplays = additionalDisplays
        self.haptics = haptics
        self.widthScale = Self.clampScale(widthScale)
        self.heightScale = Self.clampScale(heightScale)
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        showInNotch = try c.decodeIfPresent(Bool.self, forKey: .showInNotch) ?? true
        showIdle = try c.decodeIfPresent(Bool.self, forKey: .showIdle) ?? false
        additionalDisplays = try c.decodeIfPresent(Bool.self, forKey: .additionalDisplays) ?? false
        haptics = try c.decodeIfPresent(Bool.self, forKey: .haptics) ?? true
        widthScale = Self.clampScale(try c.decodeIfPresent(Double.self, forKey: .widthScale) ?? 1)
        heightScale = Self.clampScale(try c.decodeIfPresent(Double.self, forKey: .heightScale) ?? 1)
    }

    public static func clampScale(_ value: Double) -> Double {
        guard value.isFinite else { return 1 }
        return min(max(value, scaleRange.lowerBound), scaleRange.upperBound)
    }

    public var isDefaultSize: Bool { widthScale == 1 && heightScale == 1 }
}

// MARK: - Items

/// What one island row shows.
public enum IslandItemKind: String, Sendable, Equatable, Comparable {
    /// "<Agent> is using your computer" with Stop.
    case computerUse
    /// A question, an approval or a Needs You task.
    case needsYou
    case working
    /// Finished work, shown for a few seconds.
    case finished
    case unread

    var rank: Int {
        switch self {
        case .computerUse: 0
        case .needsYou: 1
        case .working: 2
        case .finished: 3
        case .unread: 4
        }
    }

    public static func < (lhs: IslandItemKind, rhs: IslandItemKind) -> Bool { lhs.rank < rhs.rank }
}

public struct IslandItem: Sendable, Equatable, Identifiable {
    public var kind: IslandItemKind
    /// The agent (or channel) the item is about.
    public var chatId: String
    public var isChannel: Bool
    public var name: String
    public var avatar: String
    public var color: String
    /// The question, the first line of the result, or empty.
    public var detail: String
    /// When it started (working) or happened (the rest), Unix ms.
    public var at: Int64
    /// The thread to open, when known.
    public var threadId: String?

    public var id: String { "\(kind.rawValue):\(chatId)" }

    public init(kind: IslandItemKind, chatId: String, isChannel: Bool = false, name: String, avatar: String = "",
                color: String = "#2DD4BF", detail: String = "", at: Int64, threadId: String? = nil) {
        self.kind = kind
        self.chatId = chatId
        self.isChannel = isChannel
        self.name = name
        self.avatar = avatar
        self.color = color
        self.detail = detail
        self.at = at
        self.threadId = threadId
    }
}

/// An agent or channel as the island sees it.
public struct IslandChat: Sendable, Equatable {
    public var id: String
    public var isChannel: Bool
    public var name: String
    public var avatar: String
    public var color: String
    public var notifyLevel: NotifyLevel
    public var muted: Bool

    public init(id: String, isChannel: Bool = false, name: String, avatar: String = "", color: String = "#2DD4BF",
                notifyLevel: NotifyLevel = .all, muted: Bool = false) {
        self.id = id
        self.isChannel = isChannel
        self.name = name
        self.avatar = avatar
        self.color = color
        self.notifyLevel = notifyLevel
        self.muted = muted
    }
}

/// Something that happened to a chat: a run, a question, a finished reply.
public struct IslandSignal: Sendable, Equatable {
    public var chatId: String
    public var text: String
    public var at: Int64
    public var threadId: String?

    public init(chatId: String, text: String = "", at: Int64, threadId: String? = nil) {
        self.chatId = chatId
        self.text = text
        self.at = at
        self.threadId = threadId
    }
}

/// Builds the island's items from the app's agent states (PRD 7.16).
public enum IslandItems {
    /// Finished work shows this long.
    public static let finishedDuration: Int64 = 8_000

    public struct Input: Sendable, Equatable {
        public var chats: [IslandChat]
        public var working: [IslandSignal]
        public var needsYou: [IslandSignal]
        public var finished: [IslandSignal]
        public var unread: [IslandSignal]
        public var usingComputer: [IslandSignal]
        public var now: Int64

        public init(chats: [IslandChat], working: [IslandSignal] = [], needsYou: [IslandSignal] = [],
                    finished: [IslandSignal] = [], unread: [IslandSignal] = [], usingComputer: [IslandSignal] = [],
                    now: Int64 = nowMillis()) {
            self.chats = chats
            self.working = working
            self.needsYou = needsYou
            self.finished = finished
            self.unread = unread
            self.usingComputer = usingComputer
            self.now = now
        }
    }

    /// Whether a chat's Notify Me level lets an item of `kind` show. Mute and Nothing hide everything but
    /// the computer-use pill (a safeguard); Needs Me hides finished work and unread replies.
    public static func allows(_ chat: IslandChat, _ kind: IslandItemKind) -> Bool {
        if kind == .computerUse { return true }
        if chat.muted || chat.notifyLevel == .nothing { return false }
        if chat.notifyLevel == .needsMe { return kind == .needsYou || kind == .working }
        return true
    }

    /// One item per chat, its most pressing one, ordered computer use, needs you, working, finished,
    /// unread; newest first within a kind (working: longest-running first).
    public static func derive(_ input: Input) -> [IslandItem] {
        let chats = Dictionary(input.chats.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var best: [String: IslandItem] = [:]
        func offer(_ signals: [IslandSignal], _ kind: IslandItemKind) {
            for signal in signals {
                guard let chat = chats[signal.chatId], allows(chat, kind) else { continue }
                if kind == .finished, input.now - signal.at > finishedDuration || signal.at > input.now + 1000 { continue }
                let item = IslandItem(kind: kind, chatId: chat.id, isChannel: chat.isChannel, name: chat.name,
                                      avatar: chat.avatar, color: chat.color, detail: FirstLine.of(signal.text),
                                      at: signal.at, threadId: signal.threadId)
                if let current = best[chat.id] {
                    if kind < current.kind || (kind == current.kind && newer(item, than: current)) { best[chat.id] = item }
                } else {
                    best[chat.id] = item
                }
            }
        }
        offer(input.usingComputer, .computerUse)
        offer(input.needsYou, .needsYou)
        offer(input.working, .working)
        offer(input.finished, .finished)
        offer(input.unread, .unread)
        return best.values.sorted { a, b in
            if a.kind != b.kind { return a.kind < b.kind }
            if a.at != b.at { return a.kind == .working ? a.at < b.at : a.at > b.at }
            return a.name < b.name
        }
    }

    private static func newer(_ a: IslandItem, than b: IslandItem) -> Bool {
        a.kind == .working ? a.at < b.at : a.at > b.at
    }
}

/// The first line of a reply, as plain text, for the island and the dock's finished-work card.
public enum FirstLine {
    public static func of(_ text: String, limit: Int = 90) -> String {
        let lines = text.split(whereSeparator: \.isNewline).map { line -> String in
            var s = line.trimmingCharacters(in: .whitespaces)
            // Headings, list bullets and quotes.
            while let first = s.first, "#>-*+".contains(first) { s = String(s.dropFirst()).trimmingCharacters(in: .whitespaces) }
            if s.hasPrefix("```") { return "" }
            for mark in ["**", "__", "`"] { s = s.replacingOccurrences(of: mark, with: "") }
            return s
        }
        guard let line = lines.first(where: { !$0.isEmpty }) else { return "" }
        return line.count > limit ? String(line.prefix(limit - 1)) + "…" : line
    }
}

// MARK: - Geometry

/// A display as the island sees it, in AppKit screen coordinates (origin bottom-left).
public struct IslandScreen: Sendable, Equatable {
    public var id: String
    public var frame: CGRect
    public var visibleFrame: CGRect
    /// `NSScreen.safeAreaInsets.top`: the notch's height, 0 without a notch.
    public var safeAreaTop: CGFloat
    /// `auxiliaryTopLeftArea` / `auxiliaryTopRightArea`: the menu bar on either side of the notch.
    public var auxiliaryLeft: CGRect?
    public var auxiliaryRight: CGRect?
    /// The built-in display (or the menu bar's display on a Mac without one).
    public var isPrimary: Bool

    public init(id: String, frame: CGRect, visibleFrame: CGRect, safeAreaTop: CGFloat = 0, auxiliaryLeft: CGRect? = nil,
                auxiliaryRight: CGRect? = nil, isPrimary: Bool = false) {
        self.id = id
        self.frame = frame
        self.visibleFrame = visibleFrame
        self.safeAreaTop = safeAreaTop
        self.auxiliaryLeft = auxiliaryLeft
        self.auxiliaryRight = auxiliaryRight
        self.isPrimary = isPrimary
    }

    public var hasNotch: Bool { IslandGeometry.notchRect(self) != nil }
}

public enum IslandGeometry {
    /// Room on each side of the notch for the avatar and the status.
    public static let wing: CGFloat = 64
    /// The pill on a display without a notch.
    public static let pillSize = CGSize(width: 220, height: 30)
    public static let pillTopGap: CGFloat = 6
    public static let expandedWidth: CGFloat = 384
    public static let rowHeight: CGFloat = 30
    public static let maxRows = 6

    /// The notch's frame: between the two auxiliary areas, as tall as the top safe area.
    public static func notchRect(_ screen: IslandScreen) -> CGRect? {
        guard screen.safeAreaTop > 0, let left = screen.auxiliaryLeft, let right = screen.auxiliaryRight,
              right.minX > left.maxX else { return nil }
        return CGRect(x: left.maxX, y: screen.frame.maxY - screen.safeAreaTop, width: right.minX - left.maxX,
                      height: screen.safeAreaTop)
    }

    /// The collapsed island: centered on the notch and flush with the top of the screen, or a pill under
    /// the menu bar. Width and height scale 60–140%, never smaller than the notch.
    public static func collapsedFrame(_ screen: IslandScreen, widthScale: Double, heightScale: Double) -> CGRect {
        let w = CGFloat(IslandSettings.clampScale(widthScale)), h = CGFloat(IslandSettings.clampScale(heightScale))
        if let notch = notchRect(screen) {
            let width = max(notch.width + 8, (notch.width + wing * 2) * w)
            let height = max(notch.height, notch.height * h)
            return CGRect(x: notch.midX - width / 2, y: screen.frame.maxY - height, width: width, height: height)
        }
        let width = pillSize.width * w, height = pillSize.height * h
        let top = screen.visibleFrame.maxY - pillTopGap
        return CGRect(x: screen.frame.midX - width / 2, y: top - height, width: width, height: height)
    }

    /// The expanded island: the collapsed top band, then one row per item (up to `maxRows`).
    public static func expandedFrame(_ screen: IslandScreen, rows: Int, widthScale: Double, heightScale: Double) -> CGRect {
        let collapsed = collapsedFrame(screen, widthScale: widthScale, heightScale: heightScale)
        let w = CGFloat(IslandSettings.clampScale(widthScale))
        let width = max(collapsed.width, expandedWidth * w)
        let count = CGFloat(min(max(rows, 1), maxRows))
        let height = collapsed.height + 8 + count * rowHeight + 10
        return CGRect(x: collapsed.midX - width / 2, y: collapsed.maxY - height, width: width, height: height)
    }

    /// The displays that get an island: the primary one with Show Status in the MacBook Notch on, the
    /// others with Show on Additional Displays on.
    public static func screens(_ screens: [IslandScreen], settings: IslandSettings) -> [IslandScreen] {
        let primaryId = screens.first(where: \.isPrimary)?.id ?? screens.first?.id
        return screens.filter { screen in
            screen.id == primaryId ? settings.showInNotch : settings.additionalDisplays
        }
    }
}
