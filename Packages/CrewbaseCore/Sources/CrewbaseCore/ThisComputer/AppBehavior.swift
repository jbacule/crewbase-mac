import Foundation

/// Settings › This Computer › App Behavior › Hold ⌘Q to Quit (PRD 7.16).
public enum QuitHoldMode: String, Codable, Sendable, CaseIterable {
    /// Hold (or double-press) only while a run is going.
    case whileAgentsWork = "while_agents_work"
    case always
    /// One ⌘Q quits and stops every run.
    case never

    public static let `default` = QuitHoldMode.whileAgentsWork

    public var title: String {
        switch self {
        case .whileAgentsWork: "While Agents Work"
        case .always: "Always"
        case .never: "Never"
        }
    }
}

/// App Behavior settings, stored as one JSON value under `AppBehaviorSettings.key`.
public struct AppBehaviorSettings: Codable, Sendable, Equatable {
    public static let key = "appBehavior"

    /// Reopen the last area, agent or channel and pop-out chat windows on launch.
    public var restoreWorkspace: Bool
    public var quitHold: QuitHoldMode
    /// Hold an idle-sleep assertion while on power and a routine is due within a day or a run is active.
    public var keepAwake: Bool
    /// Also hold it on battery power (only when `keepAwake` is on).
    public var keepAwakeOnBattery: Bool

    public init(restoreWorkspace: Bool = true, quitHold: QuitHoldMode = .default, keepAwake: Bool = true,
                keepAwakeOnBattery: Bool = false) {
        self.restoreWorkspace = restoreWorkspace
        self.quitHold = quitHold
        self.keepAwake = keepAwake
        self.keepAwakeOnBattery = keepAwakeOnBattery
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        restoreWorkspace = try c.decodeIfPresent(Bool.self, forKey: .restoreWorkspace) ?? true
        quitHold = (try? c.decodeIfPresent(QuitHoldMode.self, forKey: .quitHold)) ?? .default
        keepAwake = try c.decodeIfPresent(Bool.self, forKey: .keepAwake) ?? true
        keepAwakeOnBattery = try c.decodeIfPresent(Bool.self, forKey: .keepAwakeOnBattery) ?? false
    }
}

// MARK: - Hold ⌘Q to Quit

/// The decision logic behind Hold ⌘Q to Quit: a ⌘Q press either quits at once, or shows the
/// "Hold ⌘Q to Quit" overlay and quits when the key is still held after `holdDuration`, or when a
/// second press comes within `doublePressWindow`. Times are seconds on any monotonic clock.
public struct HoldToQuit: Sendable, Equatable {
    public static let holdDuration: TimeInterval = 1.0
    public static let doublePressWindow: TimeInterval = 1.5

    public enum Action: Sendable, Equatable {
        /// Quit now.
        case quit
        /// Show the overlay and check again at `checkAt` whether the key is still held.
        case showOverlay(checkAt: TimeInterval)
        /// Nothing to do (a key repeat before the hold time, a release, a stale timer).
        case none
    }

    /// When the current press started; nil while the key is up.
    public private(set) var pressStart: TimeInterval?
    /// When the last press that showed the overlay started, for the double press.
    public private(set) var lastPress: TimeInterval?

    public init() {}

    /// Whether ⌘Q needs a hold (or double press) right now.
    public static func requiresHold(mode: QuitHoldMode, runsActive: Bool) -> Bool {
        switch mode {
        case .always: true
        case .never: false
        case .whileAgentsWork: runsActive
        }
    }

    /// ⌘Q went down. `isRepeat` is the key's auto-repeat while held.
    public mutating func keyDown(at time: TimeInterval, isRepeat: Bool, mode: QuitHoldMode, runsActive: Bool) -> Action {
        guard Self.requiresHold(mode: mode, runsActive: runsActive) else {
            reset()
            return .quit
        }
        if isRepeat {
            guard let start = pressStart else {
                // A repeat whose first press we never saw: treat it as a new press.
                pressStart = time
                lastPress = time
                return .showOverlay(checkAt: time + Self.holdDuration)
            }
            if time - start >= Self.holdDuration {
                reset()
                return .quit
            }
            return .none
        }
        if let last = lastPress, time - last <= Self.doublePressWindow {
            reset()
            return .quit
        }
        pressStart = time
        lastPress = time
        return .showOverlay(checkAt: time + Self.holdDuration)
    }

    /// Q or ⌘ was released: the hold is over, but a second press may still come.
    public mutating func keyUp() {
        pressStart = nil
    }

    /// The hold timer fired: quit when the same press is still held long enough.
    public mutating func check(at time: TimeInterval, stillHeld: Bool) -> Action {
        guard let start = pressStart else { return .none }
        guard stillHeld else {
            pressStart = nil
            return .none
        }
        if time - start >= Self.holdDuration - 0.001 {
            reset()
            return .quit
        }
        return .none
    }

    public mutating func reset() {
        pressStart = nil
        lastPress = nil
    }
}

// MARK: - Keep This Computer Awake

public enum PowerSource: String, Sendable, Equatable {
    case ac, battery, unknown
}

/// When to hold the idle-sleep assertion (PRD 7.16): Keep This Computer Awake is on, the Mac is on power
/// (or Also on Battery is on), and a run is active or a routine is due within the next 24 hours.
public enum KeepAwakePolicy {
    public static let routineHorizon: Int64 = 24 * 60 * 60 * 1000

    public struct Input: Sendable, Equatable {
        public var enabled: Bool
        public var alsoOnBattery: Bool
        public var power: PowerSource
        /// Unix ms of the next active routine run, if any.
        public var nextRoutineAt: Int64?
        public var runActive: Bool
        public var now: Int64

        public init(enabled: Bool, alsoOnBattery: Bool, power: PowerSource, nextRoutineAt: Int64?, runActive: Bool,
                    now: Int64 = nowMillis()) {
            self.enabled = enabled
            self.alsoOnBattery = alsoOnBattery
            self.power = power
            self.nextRoutineAt = nextRoutineAt
            self.runActive = runActive
            self.now = now
        }
    }

    public enum Reason: String, Sendable, Equatable {
        case run, routine
    }

    /// Why the assertion should be held, or nil when it shouldn't.
    public static func reason(_ input: Input) -> Reason? {
        guard input.enabled else { return nil }
        // Unknown power (a desktop Mac reports AC; a failed read) counts as power.
        guard input.power != .battery || input.alsoOnBattery else { return nil }
        if input.runActive { return .run }
        // A routine that is overdue (missed while asleep) runs on the next tick, so it counts too.
        if let next = input.nextRoutineAt, next - input.now <= routineHorizon { return .routine }
        return nil
    }

    public static func shouldHold(_ input: Input) -> Bool { reason(input) != nil }
}

// MARK: - Restore the Last Workspace

/// What the main window showed when the app last ran: restored on launch with Restore the Last
/// Workspace on.
public struct WorkspaceSnapshot: Codable, Sendable, Equatable {
    public static let key = "lastWorkspace"

    public var area: String
    public var agentId: String?
    public var channelId: String?
    /// Pop-out chat windows: "agent:<id>" or "channel:<id>".
    public var chatWindows: [String]

    public init(area: String = "agents", agentId: String? = nil, channelId: String? = nil, chatWindows: [String] = []) {
        self.area = area
        self.agentId = agentId
        self.channelId = channelId
        self.chatWindows = chatWindows
    }

    /// The snapshot with chats that no longer exist dropped.
    public func pruned(agentIds: Set<String>, channelIds: Set<String>) -> WorkspaceSnapshot {
        var next = self
        if let id = agentId, !agentIds.contains(id) { next.agentId = nil }
        if let id = channelId, !channelIds.contains(id) { next.channelId = nil }
        next.chatWindows = chatWindows.filter { key in
            let parts = key.split(separator: ":", maxSplits: 1).map(String.init)
            guard parts.count == 2 else { return false }
            return parts[0] == "agent" ? agentIds.contains(parts[1]) : parts[0] == "channel" && channelIds.contains(parts[1])
        }
        return next
    }
}
