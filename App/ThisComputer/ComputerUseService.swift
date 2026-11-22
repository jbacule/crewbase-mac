import AppKit
import ApplicationServices
import CrewbaseCore
import ScreenCaptureKit

/// Computer Use in the app process (PRD 7.16). The tool server queues each tool call in the database
/// and posts a distributed notification; this service checks the gate (agent toggle, permissions, the
/// once-per-run allow prompt), performs the action with ScreenCaptureKit or CGEvent, and writes the
/// answer back.
@MainActor
final class ComputerUseService {
    /// Clear the island's pill this long after the last action.
    static let activityLinger: TimeInterval = 8

    private unowned let model: AppModel
    private let database: AppDatabase
    private var inFlight = Set<String>()
    private var observer: NSObjectProtocol?
    private var timer: Timer?
    /// The latest screenshot per run: click and scroll coordinates are pixels in it.
    private var geometry: [String: ScreenshotGeometry] = [:]
    private var activityClear: [String: DispatchWorkItem] = [:]
    /// The app each run is working in (opened or screenshotted): input only goes to it.
    private var targetApp: [String: (pid: pid_t, name: String)] = [:]

    init(model: AppModel, database: AppDatabase) {
        self.model = model
        self.database = database
    }

    func start() {
        try? database.pruneComputerRequests()
        observer = DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name(AppDatabase.computerRequestNotification), object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.process() }
        }
        // A backstop for missed notifications, only while an agent with Computer Use is running.
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let busy = Set(self.model.busyThreads.values)
                if self.model.agents.contains(where: { $0.agent.computerUse && busy.contains($0.id) }) { self.process() }
            }
        }
        timer.tolerance = 0.5
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    static func currentPermissions() -> ComputerPermissions {
        ComputerPermissions(screenRecording: CGPreflightScreenCaptureAccess(), accessibility: AXIsProcessTrusted())
    }

    enum PrivacyPane: String {
        case screenRecording = "Privacy_ScreenCapture"
        case accessibility = "Privacy_Accessibility"
    }

    /// Manage: System Settings › Privacy & Security at the pane.
    static func openPrivacyPane(_ pane: PrivacyPane) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane.rawValue)") {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: Queue

    func process() {
        guard let pending = try? database.pendingComputerRequests() else { return }
        for request in pending where !inFlight.contains(request.id) {
            // Dev servers and page previews (PRD 7.18) share the queue.
            if DevTool(rawValue: request.tool) != nil {
                model.devServerManager?.handle(request)
                continue
            }
            guard (try? database.claimComputerRequest(id: request.id)) == true else { continue }
            inFlight.insert(request.id)
            Task { [weak self] in
                guard let self else { return }
                let (ok, text, image) = await self.handle(request)
                try? self.database.finishComputerRequest(id: request.id, ok: ok, result: text, imagePath: image)
                self.inFlight.remove(request.id)
                log.info("Computer use \(request.tool, privacy: .public) ok=\(ok) \(text.prefix(160), privacy: .public)")
            }
        }
    }

    /// The allow prompt's answer (Allow for This Run / Deny, Stop, a timeout).
    func answer(runKey: String, allow: Bool) {
        model.computerLedger.answer(runKey, allow: allow)
        model.computerAllowPrompts[runKey] = nil
        log.info("Computer use for run \(runKey, privacy: .public): \(allow ? "allowed" : "denied", privacy: .public)")
    }

    private func handle(_ request: ComputerRequest) async -> (Bool, String, String?) {
        guard let tool = ComputerTool(rawValue: request.tool) else { return (false, "Unknown tool \(request.tool).", nil) }
        guard let agent = model.agent(id: request.agentId) ?? (try? database.agent(id: request.agentId)) ?? nil else {
            return (false, "Agent not found.", nil)
        }
        let permissions = Self.currentPermissions()
        if model.computerPermissions != permissions { model.computerPermissions = permissions }
        let run = request.runKey
        var decision = ComputerUseGate.decide(tool, agentEnabled: agent.computerUse, provider: agent.provider,
                                              permissions: permissions,
                                              allow: model.computerLedger.state(run, now: Date().timeIntervalSince1970))
        if decision == .askFirst {
            await askAllow(run: run, agent: agent, threadId: request.threadId, tool: tool)
            decision = ComputerUseGate.decide(tool, agentEnabled: agent.computerUse, provider: agent.provider,
                                              permissions: permissions,
                                              allow: model.computerLedger.state(run, now: Date().timeIntervalSince1970))
        }
        switch decision {
        case .refuse(let message): return (false, message, nil)
        case .askFirst: return (false, ComputerUseGate.deniedMessage, nil)
        case .proceed: break
        }
        let front = NSWorkspace.shared.frontmostApplication
        let frontName = Self.frontmostProcessName() ?? front?.localizedName
        if let refusal = ComputerTargetPolicy.refusal(tool, targetPID: targetApp[run]?.pid, targetName: targetApp[run]?.name,
                                                      frontmostPID: front?.processIdentifier, frontmostName: frontName,
                                                      frontmostBundle: front?.bundleIdentifier) {
            return (false, refusal, nil)
        }
        noteActivity(agent: agent, threadId: request.threadId, tool: tool)
        let args = request.argumentValues
        do {
            switch tool {
            case .screenshot: return try await screenshot(app: args["app"], request: request)
            case .listApps: return (true, listApps(), nil)
            case .openApp: return (true, try await openApp(args["name"] ?? "", run: run), nil)
            case .click: return (true, try click(args, run: run), nil)
            case .type: return (true, try type(args["text"] ?? ""), nil)
            case .key: return (true, try key(args["combo"] ?? ""), nil)
            case .scroll: return (true, try scroll(args, run: run), nil)
            }
        } catch {
            return (false, error.localizedDescription, nil)
        }
    }

    /// Shows the inline prompt and waits for an answer, Stop, or the 60-second timeout (Deny).
    private func askAllow(run: String, agent: Agent, threadId: String?, tool: ComputerTool) async {
        let now = Date()
        model.computerLedger.ask(run, now: now.timeIntervalSince1970)
        if model.computerAllowPrompts[run] == nil {
            model.computerAllowPrompts[run] = ComputerAllowPrompt(runKey: run, agentId: agent.id, threadId: threadId,
                                                                  tool: tool.rawValue, askedAt: now)
            log.info("Computer use: asking to allow run \(run, privacy: .public) for \(agent.name, privacy: .public)")
        }
        while model.computerLedger.state(run, now: Date().timeIntervalSince1970) == .pending {
            try? await Task.sleep(for: .milliseconds(200))
        }
        if model.computerAllowPrompts[run] != nil {
            // Timed out: a prompt nobody answered counts as Deny.
            answer(runKey: run, allow: false)
        }
    }

    private func noteActivity(agent: Agent, threadId: String?, tool: ComputerTool) {
        model.computerActivity[agent.id] = ComputerActivity(agentId: agent.id, threadId: threadId, lastAction: tool.rawValue,
                                                            at: nowMillis())
        activityClear[agent.id]?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, let activity = self.model.computerActivity[agent.id],
                      nowMillis() - activity.at >= Int64(Self.activityLinger * 1000) - 100 else { return }
                self.model.computerActivity[agent.id] = nil
            }
        }
        activityClear[agent.id] = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.activityLinger, execute: work)
    }

    // MARK: Tools

    struct Refusal: LocalizedError {
        let errorDescription: String?
        init(_ text: String) { errorDescription = text }
    }

    private func screenshot(app: String?, request: ComputerRequest) async throws -> (Bool, String, String?) {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let ownBundle = Bundle.main.bundleIdentifier
        let name = app?.trimmingCharacters(in: .whitespaces) ?? ""
        let target = name.isEmpty ? nil
            : content.applications.first(where: { $0.applicationName.caseInsensitiveCompare(name) == .orderedSame })
                ?? content.applications.first(where: { $0.applicationName.localizedCaseInsensitiveContains(name) })
        if !name.isEmpty, target == nil {
            throw Refusal("\(name) isn't running or has no windows on screen. Use list_apps or open_app first.")
        }
        let filter: SCContentFilter
        var captureRect: CGRect
        let scale: CGFloat
        /// Part of the display to capture (display-local points): one app's windows, not the whole screen.
        var sourceRect: CGRect?
        var label = "the main display"
        let displayID = CGMainDisplayID()
        if let display = content.displays.first(where: { $0.displayID == displayID }) ?? content.displays.first {
            if let target {
                filter = SCContentFilter(display: display, including: [target], exceptingWindows: [])
                label = target.applicationName
            } else {
                // Crewbase's own windows (the island, the dock, chats) stay out of the picture.
                let own = content.applications.filter { $0.bundleIdentifier == ownBundle }
                filter = SCContentFilter(display: display, excludingApplications: own, exceptingWindows: [])
            }
            captureRect = CGDisplayBounds(display.displayID)
            scale = Self.backingScale(displayID: display.displayID)
            if let target {
                let frames = content.windows.filter {
                    $0.owningApplication?.processID == target.processID && $0.windowLayer == 0 && $0.isOnScreen
                }.map(\.frame)
                if let rect = ScreenshotGeometry.appRect(windows: frames, display: captureRect) {
                    sourceRect = rect.offsetBy(dx: -captureRect.minX, dy: -captureRect.minY)
                    captureRect = rect
                }
            }
        } else if let target, let window = content.windows
            .filter({ $0.owningApplication?.processID == target.processID && $0.windowLayer == 0 && $0.isOnScreen
                && $0.frame.width > 40 && $0.frame.height > 40 })
            .max(by: { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }) {
            // macOS lists no displays (Screen Recording limited to windows): capture the app's main window.
            filter = SCContentFilter(desktopIndependentWindow: window)
            captureRect = window.frame
            label = "\(target.applicationName)'s window"
            scale = Self.backingScale(displayID: displayID)
        } else {
            throw Refusal("macOS didn't let Crewbase capture the display. Pass app (e.g. \"TextEdit\") to capture one app's window, or ask the person to check Screen Recording for Crewbase.")
        }
        let size = ScreenshotGeometry.imageSize(points: captureRect.size, scale: scale)
        let config = SCStreamConfiguration()
        config.width = Int(size.width)
        config.height = Int(size.height)
        config.showsCursor = true
        if let sourceRect { config.sourceRect = sourceRect }
        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        let rep = NSBitmapImageRep(cgImage: image)
        guard let data = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.75]) else {
            throw Refusal("Couldn't encode the screenshot.")
        }
        let dir = database.paths.supportDir.appendingPathComponent("tmp/computer", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let file = dir.appendingPathComponent("\(request.id).jpg")
        try data.write(to: file, options: .atomic)
        let pixel = CGSize(width: image.width, height: image.height)
        geometry[request.runKey] = ScreenshotGeometry(captureRect: captureRect, imageSize: pixel)
        if let target { targetApp[request.runKey] = (target.processID, target.applicationName) }
        return (true, "Screenshot of \(label), \(Int(pixel.width))×\(Int(pixel.height)) pixels. Click and scroll take pixel coordinates in this image.", file.path)
    }

    private static func backingScale(displayID: CGDirectDisplayID) -> CGFloat {
        NSScreen.screens.first {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == displayID
        }?.backingScaleFactor ?? 2
    }

    private func listApps() -> String {
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let apps = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }
            .compactMap { app -> String? in
                guard let name = app.localizedName else { return nil }
                return app.processIdentifier == front ? "\(name) (frontmost)" : name
            }
        return apps.isEmpty ? "No apps are running." : "Running apps:\n" + apps.map { "- \($0)" }.joined(separator: "\n")
    }

    private func openApp(_ raw: String, run: String) async throws -> String {
        let name = raw.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ".app", with: "")
        guard !name.isEmpty else { throw Refusal("Give the app's name.") }
        let running = NSWorkspace.shared.runningApplications.first {
            $0.localizedName?.caseInsensitiveCompare(name) == .orderedSame && $0.activationPolicy == .regular
        }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let folders = ["/Applications", "/System/Applications", "/System/Applications/Utilities", "\(home)/Applications"]
        guard let url = running?.bundleURL ?? folders.lazy.map({ URL(fileURLWithPath: "\($0)/\(name).app") })
            .first(where: { FileManager.default.fileExists(atPath: $0.path) }) else {
            throw Refusal("Couldn't find an app named \(name).")
        }
        guard url.path != Bundle.main.bundlePath else { throw Refusal("Computer Use doesn't operate Crewbase itself.") }
        // Opening through Launch Services brings a running app forward too (activate() alone may be ignored).
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        let app = try await NSWorkspace.shared.openApplication(at: url, configuration: configuration)
        let label = app.localizedName ?? name
        targetApp[run] = (app.processIdentifier, label)
        for _ in 0..<15 where NSWorkspace.shared.frontmostApplication?.processIdentifier != app.processIdentifier {
            try? await Task.sleep(for: .milliseconds(100))
        }
        if NSWorkspace.shared.frontmostApplication?.processIdentifier != app.processIdentifier {
            let front = NSWorkspace.shared.frontmostApplication?.localizedName ?? Self.frontmostProcessName() ?? "another app"
            return "Opened \(label), but \(front) is still in front. Input waits until \(label) is in front."
        }
        return "\(label) is in front."
    }

    /// The frontmost process's name when it isn't a regular app (e.g. loginwindow on a locked screen).
    static func frontmostProcessName() -> String? {
        guard let session = CGSessionCopyCurrentDictionary() as? [String: Any] else { return nil }
        if (session["CGSSessionScreenIsLocked"] as? Bool) == true || (session["kCGSSessionOnConsoleKey"] as? Bool) == false {
            return "loginwindow"
        }
        return nil
    }

    /// Crewbase never operates its own windows (its prompts, settings or the island). Only the window on
    /// top at the point counts: a Crewbase window behind the app being operated doesn't block it.
    private func ensureNotOwnWindow(at point: CGPoint) throws {
        if Self.topWindowOwner(at: point) == ProcessInfo.processInfo.processIdentifier {
            throw Refusal("That point is on a Crewbase window. Computer Use doesn't operate Crewbase itself.")
        }
    }

    /// The process owning the frontmost visible window at a global (top-left origin) point.
    static func topWindowOwner(at point: CGPoint) -> pid_t? {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] else { return nil }
        for window in list {
            guard let bounds = window[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: bounds as CFDictionary), rect.contains(point) else { continue }
            // Fully transparent windows (hover zones, empty panels) don't take the click.
            if let alpha = window[kCGWindowAlpha as String] as? Double, alpha < 0.05 { continue }
            return (window[kCGWindowOwnerPID as String] as? Int).map { pid_t($0) }
        }
        return nil
    }

    private func ensureNotCrewbaseFrontmost() throws {
        if NSWorkspace.shared.frontmostApplication?.processIdentifier == ProcessInfo.processInfo.processIdentifier {
            throw Refusal("Crewbase is the frontmost app. Bring the app you're working in to the front first (open_app).")
        }
    }

    private func point(_ args: [String: String], run: String) throws -> CGPoint {
        guard let geometry = geometry[run] else { throw Refusal("Take a screenshot first; coordinates are pixels in it.") }
        guard let x = Double(args["x"] ?? ""), let y = Double(args["y"] ?? "") else { throw Refusal("Give x and y in pixels.") }
        guard let point = geometry.screenPoint(x: x, y: y) else {
            throw Refusal("(\(Int(x)), \(Int(y))) is outside the latest screenshot (\(Int(geometry.imageSize.width))×\(Int(geometry.imageSize.height))).")
        }
        return point
    }

    private func click(_ args: [String: String], run: String) throws -> String {
        let at = try point(args, run: run)
        try ensureNotOwnWindow(at: at)
        let button = (args["button"] ?? "left").lowercased()
        let source = CGEventSource(stateID: .hidSystemState)
        let right = button == "right"
        let down: CGEventType = right ? .rightMouseDown : .leftMouseDown
        let up: CGEventType = right ? .rightMouseUp : .leftMouseUp
        let mouseButton: CGMouseButton = right ? .right : .left
        CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: at, mouseButton: mouseButton)?
            .post(tap: .cghidEventTap)
        let clicks = button == "double" ? 2 : 1
        for count in 1...clicks {
            for type in [down, up] {
                let event = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: at, mouseButton: mouseButton)
                event?.setIntegerValueField(.mouseEventClickState, value: Int64(count))
                event?.post(tap: .cghidEventTap)
            }
        }
        return "Clicked\(clicks == 2 ? " twice" : "") at (\(args["x"] ?? ""), \(args["y"] ?? ""))."
    }

    /// The focused element's AX role and subrole.
    private func focusedRole() -> (role: String?, subrole: String?) {
        let system = AXUIElementCreateSystemWide()
        var focused: CFTypeRef?
        guard AXUIElementCopyAttributeValue(system, kAXFocusedUIElementAttribute as CFString, &focused) == .success,
              let element = focused, CFGetTypeID(element) == AXUIElementGetTypeID() else { return (nil, nil) }
        // Checked by type id above.
        let ax = unsafeDowncast(element, to: AXUIElement.self)
        var role: CFTypeRef?, subrole: CFTypeRef?
        AXUIElementCopyAttributeValue(ax, kAXRoleAttribute as CFString, &role)
        AXUIElementCopyAttributeValue(ax, kAXSubroleAttribute as CFString, &subrole)
        return (role as? String, subrole as? String)
    }

    private func ensureNotSecure(_ tool: ComputerTool) throws {
        let focus = focusedRole()
        if SecureFieldPolicy.refuses(tool, role: focus.role, subrole: focus.subrole) {
            throw Refusal(SecureFieldPolicy.refusal)
        }
    }

    private func type(_ text: String) throws -> String {
        guard !text.isEmpty else { throw Refusal("Give the text to type.") }
        try ensureNotCrewbaseFrontmost()
        try ensureNotSecure(.type)
        let source = CGEventSource(stateID: .hidSystemState)
        // One key event per character: many apps (SwiftUI text fields among them) drop the rest of a
        // multi-character event.
        for character in text {
            let units = Array(String(character).utf16)
            for down in [true, false] {
                let event = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: down)
                event?.flags = []
                units.withUnsafeBufferPointer { buffer in
                    event?.keyboardSetUnicodeString(stringLength: buffer.count, unicodeString: buffer.baseAddress)
                }
                event?.post(tap: .cghidEventTap)
            }
            usleep(8_000)
        }
        return "Typed \(text.count) characters."
    }

    private func key(_ raw: String) throws -> String {
        guard let combo = KeyCombo.parse(raw) else { throw Refusal("Couldn't read the key combo \"\(raw)\". Use e.g. return, tab, cmd+n.") }
        try ensureNotCrewbaseFrontmost()
        try ensureNotSecure(.key)
        let source = CGEventSource(stateID: .hidSystemState)
        for down in [true, false] {
            let event = CGEvent(keyboardEventSource: source, virtualKey: combo.keyCode, keyDown: down)
            event?.flags = combo.flags
            event?.post(tap: .cghidEventTap)
        }
        return "Pressed \(raw)."
    }

    private func scroll(_ args: [String: String], run: String) throws -> String {
        let at = try point(args, run: run)
        try ensureNotOwnWindow(at: at)
        guard let dy = Int32(args["dy"] ?? "") else { throw Refusal("Give dy in lines.") }
        let source = CGEventSource(stateID: .hidSystemState)
        CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: at, mouseButton: .left)?
            .post(tap: .cghidEventTap)
        CGEvent(scrollWheelEvent2Source: source, units: .line, wheelCount: 1, wheel1: -dy, wheel2: 0, wheel3: 0)?
            .post(tap: .cghidEventTap)
        return "Scrolled \(dy > 0 ? "down" : "up") \(abs(dy)) lines."
    }
}
