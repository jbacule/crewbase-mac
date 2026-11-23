import CoreGraphics
import Foundation
import GRDB

/// Computer Use (PRD 7.16): tools that let an agent see and operate this Mac. The tool server only
/// queues requests in the database; the app process (which holds the Screen Recording and Accessibility
/// permissions) takes the screenshot or posts the events and writes the result back.
public enum ComputerTool: String, CaseIterable, Sendable {
    case screenshot
    case listApps = "list_apps"
    case openApp = "open_app"
    case click
    case type
    case key
    case scroll

    /// Needs Screen Recording.
    public var needsScreenRecording: Bool { self == .screenshot }
    /// Posts mouse or keyboard events: needs Accessibility.
    public var needsAccessibility: Bool { [.click, .type, .key, .scroll].contains(self) }
    /// Acts on the computer: the run must be allowed first (asked once per run, inline in the chat).
    public var acts: Bool { [.openApp, .click, .type, .key, .scroll].contains(self) }

    public var spec: ToolSpec {
        switch self {
        case .screenshot:
            ToolSpec(name: rawValue,
                     description: "Take a screenshot of the main display, or only one app's windows. Coordinates for click and scroll are pixels in the latest screenshot.",
                     optional: [("app", "An app's name to capture only its windows, e.g. \"TextEdit\".")])
        case .listApps:
            ToolSpec(name: rawValue, description: "List the apps that are running, with the frontmost one marked.")
        case .openApp:
            ToolSpec(name: rawValue, description: "Open an app (or bring it to the front) by its name.",
                     parameters: [("name", "The app's name, e.g. \"TextEdit\".")])
        case .click:
            ToolSpec(name: rawValue, description: "Click at a point given in pixels of the latest screenshot.",
                     parameters: [("x", "Pixels from the left edge of the screenshot."), ("y", "Pixels from the top edge.")],
                     optional: [("button", "left (default), right or double.")], integers: ["x", "y"])
        case .type:
            ToolSpec(name: rawValue, description: "Type text into the focused field. Never used for passwords: password fields are refused.",
                     parameters: [("text", "The text to type.")])
        case .key:
            ToolSpec(name: rawValue, description: "Press a key or shortcut, e.g. \"return\", \"tab\", \"cmd+n\", \"cmd+shift+s\".",
                     parameters: [("combo", "Modifiers and a key joined with +.")])
        case .scroll:
            ToolSpec(name: rawValue, description: "Scroll at a point (screenshot pixels). Positive dy scrolls down, negative up, in lines.",
                     parameters: [("x", "Pixels from the left."), ("y", "Pixels from the top."), ("dy", "Lines to scroll.")],
                     integers: ["x", "y", "dy"])
        }
    }

    public static var specs: [ToolSpec] { allCases.map(\.spec) }
}

public struct ComputerPermissions: Sendable, Equatable {
    public var screenRecording: Bool
    public var accessibility: Bool

    public init(screenRecording: Bool, accessibility: Bool) {
        self.screenRecording = screenRecording
        self.accessibility = accessibility
    }

    public var allGranted: Bool { screenRecording && accessibility }
}

/// Whether this run may act on the computer: asked once per run before its first action.
public enum RunAllow: String, Sendable, Equatable {
    case unasked, pending, allowed, denied
}

/// Gating for every computer-use tool call.
public enum ComputerUseGate {
    public enum Decision: Sendable, Equatable {
        case proceed
        /// Ask in the chat (Allow for This Run / Deny) and wait for the answer.
        case askFirst
        case refuse(String)
    }

    public static let disabledMessage = "Computer Use is off for this agent. The person can turn it on in the agent's settings › Permissions."
    public static let screenRecordingMessage = "Crewbase doesn't have Screen Recording permission, so it can't take screenshots. Ask the person to allow Crewbase in System Settings › Privacy & Security › Screen Recording (Settings › This Computer › Computer Use › Manage), then try again."
    public static let accessibilityMessage = "Crewbase doesn't have Accessibility permission, so it can't click or type. Ask the person to allow Crewbase in System Settings › Privacy & Security › Accessibility (Settings › This Computer › Computer Use › Manage), then try again."
    public static let deniedMessage = "The person denied computer use for this run. Don't try again in this run; ask them what to do instead."
    public static let providerMessage = "Computer Use works with Claude agents only."

    public static func decide(_ tool: ComputerTool, agentEnabled: Bool, provider: ProviderID,
                              permissions: ComputerPermissions, allow: RunAllow) -> Decision {
        guard provider == .claude else { return .refuse(providerMessage) }
        guard agentEnabled else { return .refuse(disabledMessage) }
        if tool.needsScreenRecording, !permissions.screenRecording { return .refuse(screenRecordingMessage) }
        if tool.needsAccessibility, !permissions.accessibility { return .refuse(accessibilityMessage) }
        guard tool.acts else { return .proceed }
        switch allow {
        case .allowed: return .proceed
        case .denied: return .refuse(deniedMessage)
        case .unasked, .pending: return .askFirst
        }
    }
}

/// Per-run allow answers, keyed by the run's reply message. A prompt nobody answers within
/// `timeout` counts as Deny.
public struct ComputerAllowLedger: Sendable, Equatable {
    public static let timeout: TimeInterval = 60

    private var asked: [String: TimeInterval] = [:]
    private var answers: [String: Bool] = [:]

    public init() {}

    public func state(_ run: String, now: TimeInterval) -> RunAllow {
        if let answer = answers[run] { return answer ? .allowed : .denied }
        guard let at = asked[run] else { return .unasked }
        return now - at >= Self.timeout ? .denied : .pending
    }

    /// Records that the prompt is showing (once; later calls keep the first time).
    public mutating func ask(_ run: String, now: TimeInterval) {
        if asked[run] == nil, answers[run] == nil { asked[run] = now }
    }

    public mutating func answer(_ run: String, allow: Bool) {
        answers[run] = allow
        asked[run] = nil
    }

    /// Runs whose prompt is still waiting for an answer.
    public func pending(now: TimeInterval) -> [String] {
        asked.filter { now - $0.value < Self.timeout }.map(\.key).sorted()
    }

    public mutating func forget(_ run: String) {
        asked[run] = nil
        answers[run] = nil
    }
}

/// Never type into password fields: the focused element's AX role or subrole says it's secure.
public enum SecureFieldPolicy {
    public static let secureSubrole = "AXSecureTextField"
    public static let refusal = "The focused field is a password field. Crewbase never types into password fields; ask the person to enter it themselves."

    public static func isSecure(role: String?, subrole: String?) -> Bool {
        subrole == secureSubrole || role == secureSubrole
    }

    /// Typing and key presses are refused while a secure field has focus.
    public static func refuses(_ tool: ComputerTool, role: String?, subrole: String?) -> Bool {
        (tool == .type || tool == .key) && isSecure(role: role, subrole: subrole)
    }
}

// MARK: - Screenshot geometry

/// How a screenshot maps to the screen: `captureRect` in global display points (top-left origin, like
/// CGEvent), shown as an image of `imageSize` pixels.
public struct ScreenshotGeometry: Codable, Sendable, Equatable {
    /// The long side screenshots are scaled down to, so images stay a sensible size for the model.
    public static let maxLongSide: CGFloat = 1440

    public var captureRect: CGRect
    public var imageSize: CGSize

    public init(captureRect: CGRect, imageSize: CGSize) {
        self.captureRect = captureRect
        self.imageSize = imageSize
    }

    /// The area to capture for one app: its windows with a little margin, kept on the display. Nil when
    /// it has no windows there (capture the whole display then). All rects are global, top-left origin.
    public static func appRect(windows: [CGRect], display: CGRect, padding: CGFloat = 12) -> CGRect? {
        let onDisplay = windows.filter { $0.intersects(display) && $0.width > 40 && $0.height > 40 }
        guard let first = onDisplay.first else { return nil }
        let union = onDisplay.dropFirst().reduce(first) { $0.union($1) }
        let rect = union.insetBy(dx: -padding, dy: -padding).intersection(display)
        return rect.isNull || rect.isEmpty ? nil : rect.integral
    }

    /// The pixel size of a screenshot of `points` at `scale` (backing scale), fitted to `maxLongSide`.
    public static func imageSize(points: CGSize, scale: CGFloat, maxLongSide: CGFloat = maxLongSide) -> CGSize {
        let px = CGSize(width: points.width * scale, height: points.height * scale)
        let long = max(px.width, px.height)
        guard long > maxLongSide, long > 0 else { return CGSize(width: px.width.rounded(), height: px.height.rounded()) }
        let f = maxLongSide / long
        return CGSize(width: (px.width * f).rounded(), height: (px.height * f).rounded())
    }

    /// A point in screenshot pixels as a global display point, or nil when it's outside the image.
    public func screenPoint(x: Double, y: Double) -> CGPoint? {
        guard imageSize.width > 0, imageSize.height > 0, x >= 0, y >= 0,
              x <= Double(imageSize.width), y <= Double(imageSize.height) else { return nil }
        return CGPoint(x: captureRect.minX + CGFloat(x) * captureRect.width / imageSize.width,
                       y: captureRect.minY + CGFloat(y) * captureRect.height / imageSize.height)
    }
}

// MARK: - Key combos

/// "cmd+shift+s" → a virtual key code plus modifier flags.
public struct KeyCombo: Sendable, Equatable {
    public var keyCode: UInt16
    public var command: Bool
    public var shift: Bool
    public var option: Bool
    public var control: Bool

    public init(keyCode: UInt16, command: Bool = false, shift: Bool = false, option: Bool = false, control: Bool = false) {
        self.keyCode = keyCode
        self.command = command
        self.shift = shift
        self.option = option
        self.control = control
    }

    public var flags: CGEventFlags {
        var f: CGEventFlags = []
        if command { f.insert(.maskCommand) }
        if shift { f.insert(.maskShift) }
        if option { f.insert(.maskAlternate) }
        if control { f.insert(.maskControl) }
        return f
    }

    /// ANSI virtual key codes (Carbon `kVK_*`).
    static let keys: [String: UInt16] = {
        var map: [String: UInt16] = [
            "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9, "b": 11, "q": 12,
            "w": 13, "e": 14, "r": 15, "y": 16, "t": 17, "1": 18, "2": 19, "3": 20, "4": 21, "6": 22, "5": 23,
            "=": 24, "9": 25, "7": 26, "-": 27, "8": 28, "0": 29, "]": 30, "o": 31, "u": 32, "[": 33, "i": 34,
            "p": 35, "l": 37, "j": 38, "'": 39, "k": 40, ";": 41, "\\": 42, ",": 43, "/": 44, "n": 45, "m": 46,
            ".": 47, "`": 50,
            "return": 36, "enter": 36, "tab": 48, "space": 49, "delete": 51, "backspace": 51, "escape": 53, "esc": 53,
            "forwarddelete": 117, "home": 115, "end": 119, "pageup": 116, "pagedown": 121,
            "left": 123, "right": 124, "down": 125, "up": 126,
        ]
        let f: [UInt16] = [122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111]
        for (i, code) in f.enumerated() { map["f\(i + 1)"] = code }
        return map
    }()

    public static func parse(_ raw: String) -> KeyCombo? {
        let parts = raw.lowercased().replacingOccurrences(of: " ", with: "")
            .split(separator: "+", omittingEmptySubsequences: false).map(String.init)
        guard let keyName = parts.last, !keyName.isEmpty else {
            // "cmd++" means the "=" key's shifted "+"; not supported.
            return nil
        }
        var combo = KeyCombo(keyCode: 0)
        for modifier in parts.dropLast() {
            switch modifier {
            case "cmd", "command", "⌘", "meta", "super": combo.command = true
            case "shift", "⇧": combo.shift = true
            case "opt", "option", "alt", "⌥": combo.option = true
            case "ctrl", "control", "⌃": combo.control = true
            default: return nil
            }
        }
        guard let code = keys[keyName] else { return nil }
        combo.keyCode = code
        return combo
    }
}

// MARK: - The request queue between the tool server and the app

public enum ComputerRequestStatus: String, Codable, Sendable {
    case pending, running, done, error
}

public struct ComputerRequest: Codable, Sendable, Equatable, Identifiable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "computerRequest"

    public var id: String
    public var agentId: String
    public var threadId: String?
    /// The run's reply message: the per-run allow answer is keyed by it.
    public var messageId: String?
    public var tool: String
    /// JSON object of string arguments.
    public var arguments: String
    public var status: ComputerRequestStatus
    public var result: String?
    /// A JPEG the app wrote for `screenshot`; the tool server reads and deletes it.
    public var imagePath: String?
    public var createdAt: Int64
    public var updatedAt: Int64

    public init(id: String = newID(), agentId: String, threadId: String?, messageId: String?, tool: String,
                arguments: [String: String], status: ComputerRequestStatus = .pending, createdAt: Int64 = nowMillis()) {
        self.id = id
        self.agentId = agentId
        self.threadId = threadId
        self.messageId = messageId
        self.tool = tool
        let data = (try? JSONEncoder().encode(arguments)) ?? Data("{}".utf8)
        self.arguments = String(decoding: data, as: UTF8.self)
        self.status = status
        self.createdAt = createdAt
        self.updatedAt = createdAt
    }

    public var argumentValues: [String: String] {
        (try? JSONDecoder().decode([String: String].self, from: Data(arguments.utf8))) ?? [:]
    }

    /// The run key for the allow ledger.
    public var runKey: String { messageId ?? threadId ?? agentId }
}

extension AppDatabase {
    /// Tells the app a request is waiting (the tool server runs in another process, so database
    /// observation in the app doesn't see its writes).
    public static let computerRequestNotification = AppEnvironment.current.namespaced("app.crewbase.mac.computer-request")
    /// Requests older than this are abandoned (the run or the app went away).
    public static let computerRequestTTL: Int64 = 120_000

    public func enqueueComputerRequest(_ request: ComputerRequest) throws {
        try writer.write { db in try request.insert(db) }
    }

    public func pendingComputerRequests(now: Int64 = nowMillis()) throws -> [ComputerRequest] {
        try writer.read { db in
            try ComputerRequest.filter(Column("status") == ComputerRequestStatus.pending.rawValue
                                       && Column("createdAt") > now - Self.computerRequestTTL)
                .order(Column("createdAt")).fetchAll(db)
        }
    }

    public func computerRequest(id: String) throws -> ComputerRequest? {
        try writer.read { try ComputerRequest.fetchOne($0, key: id) }
    }

    /// Claims a pending request for the app; false when another claim (or a finish) won.
    public func claimComputerRequest(id: String) throws -> Bool {
        try writer.write { db in
            try db.execute(sql: "UPDATE computerRequest SET status = 'running', updatedAt = ? WHERE id = ? AND status = 'pending'",
                           arguments: [nowMillis(), id])
            return db.changesCount > 0
        }
    }

    public func finishComputerRequest(id: String, ok: Bool, result: String, imagePath: String? = nil) throws {
        try writer.write { db in
            try db.execute(sql: "UPDATE computerRequest SET status = ?, result = ?, imagePath = ?, updatedAt = ? WHERE id = ?",
                           arguments: [(ok ? ComputerRequestStatus.done : .error).rawValue, result, imagePath, nowMillis(), id])
        }
    }

    /// Drops finished and abandoned requests.
    public func pruneComputerRequests(now: Int64 = nowMillis()) throws {
        try writer.write { db in
            try db.execute(sql: "DELETE FROM computerRequest WHERE status IN ('done', 'error') OR createdAt < ?",
                           arguments: [now - Self.computerRequestTTL])
        }
    }

    public func setComputerUse(_ on: Bool, agentId: String) throws {
        try writer.write { db in
            try db.execute(sql: "UPDATE agent SET computerUse = ?, updatedAt = ? WHERE id = ?",
                           arguments: [on, nowMillis(), agentId])
        }
    }
}

// MARK: - Tool server side

/// The computer-use tools in the tool server: registered only for agents with Computer Use on. Each
/// call is queued for the app and waits for its answer.
public struct ComputerTools: Sendable {
    public let database: AppDatabase
    public let agentId: String
    public let threadId: String?
    public let messageId: String?
    /// How long a call waits for the app: the allow prompt's 60 seconds plus the action itself.
    public var timeout: TimeInterval = ComputerAllowLedger.timeout + 20
    public var pollInterval: TimeInterval = 0.15

    public init(database: AppDatabase, agentId: String, threadId: String?, messageId: String?) {
        self.database = database
        self.agentId = agentId
        self.threadId = threadId
        self.messageId = messageId
    }

    public static func handles(_ name: String) -> Bool { ComputerTool(rawValue: name) != nil }

    public func tools() -> [ToolSpec] {
        guard let agent = try? database.agent(id: agentId), agent.computerUse, agent.provider == .claude else { return [] }
        return ComputerTool.specs
    }

    public func call(_ name: String, arguments: [String: String],
                     notify: @Sendable () -> Void = ComputerTools.postNotification) async -> ToolReply {
        guard let tool = ComputerTool(rawValue: name) else { return ToolReply("Unknown tool: \(name)", isError: true) }
        guard let agent = try? database.agent(id: agentId), agent.computerUse else {
            return ToolReply(ComputerUseGate.disabledMessage, isError: true)
        }
        let request = ComputerRequest(agentId: agentId, threadId: threadId, messageId: messageId, tool: tool.rawValue,
                                      arguments: arguments)
        do {
            try database.enqueueComputerRequest(request)
        } catch {
            return ToolReply("Couldn't reach Crewbase: \(error.localizedDescription)", isError: true)
        }
        notify()
        let deadline = Date().addingTimeInterval(timeout)
        var nudged = Date()
        while Date() < deadline {
            try? await Task.sleep(for: .seconds(pollInterval))
            guard let row = try? database.computerRequest(id: request.id) else { continue }
            switch row.status {
            case .done, .error:
                var reply = ToolReply(row.result ?? "", isError: row.status == .error)
                if let path = row.imagePath, let data = FileManager.default.contents(atPath: path) {
                    reply.imageBase64 = data.base64EncodedString()
                    reply.imageMimeType = "image/jpeg"
                    try? FileManager.default.removeItem(atPath: path)
                }
                _ = try? await database.writer.write { db in try ComputerRequest.deleteOne(db, key: request.id) }
                return reply
            case .pending:
                // The app may have missed the first notification.
                if Date().timeIntervalSince(nudged) > 2 {
                    notify()
                    nudged = Date()
                }
            case .running:
                break
            }
        }
        try? database.finishComputerRequest(id: request.id, ok: false, result: "timed out")
        return ToolReply("Crewbase didn't answer in time. It may be closed, or nobody answered the allow prompt.", isError: true)
    }

    @Sendable public static func postNotification() {
        DistributedNotificationCenter.default().postNotificationName(
            Notification.Name(AppDatabase.computerRequestNotification), object: nil, userInfo: nil, deliverImmediately: true)
    }
}

/// Input only goes to the app the run is working in (the one it opened or screenshotted), and never
/// while the screen is locked.
public enum ComputerTargetPolicy {
    public static let lockedMessage = "The screen is locked, so Crewbase can't operate apps right now. Ask the person to unlock the Mac."
    public static let noTargetMessage = "Call open_app (or screenshot with app) first, so Crewbase knows which app you're working in."

    /// Nil when the action may go ahead, else why not.
    public static func refusal(_ tool: ComputerTool, targetPID: Int32?, targetName: String?, frontmostPID: Int32?,
                               frontmostName: String?, frontmostBundle: String?) -> String? {
        guard tool.needsAccessibility else { return nil }
        if frontmostBundle == nil, frontmostName == "loginwindow" || frontmostPID == nil { return lockedMessage }
        if frontmostName == "loginwindow" { return lockedMessage }
        guard let targetPID else { return (tool == .type || tool == .key) ? noTargetMessage : nil }
        if frontmostPID != targetPID {
            return "\(frontmostName ?? "Another app") is in front, not \(targetName ?? "the app you opened"). Call open_app first."
        }
        return nil
    }
}
