#if DEBUG
import AppKit
import CrewbaseCore
import Foundation
import ScreenCaptureKit

/// Phase 13 debug launch arguments (This Computer). Every argument that acts on an agent names it;
/// none acts on the selected agent. Settings changed here stay in memory (never saved), so the real
/// dock, island and App Behavior settings are left alone.
///   Setup (before anything else):
///   -debugP13Agent "Name|model=claude:claude-haiku-5-5;computerUse=1;notify=all|needs_me|nothing;dock=1"
///                                          create (or update) a Personal agent by name; it is not selected
///   -debugP13Select "Name"                 show that agent's chat (so another agent's reply arrives unseen)
///   -debugDockSettings "placement=in_window|above_other_apps;display=window|main|all|named:<n>;edge=left|right;
///                       size=0.9;autoHide=1;strip=1;finished=1;attention=1;show=1"   (in memory only)
///   -debugIslandSettings "notch=1;idle=1;additional=1;haptics=0;width=1.2;height=1"    (in memory only)
///   -debugAppBehavior "quit=while_agents_work|always|never;awake=1;battery=0;restore=1" (in memory only)
///   Screens (after the setup, before -debugSnapshot):
///   -debugIsland "working:Name,needsYou:Name,finished:Name,unread:Name,computerUse:Name"  force island items
///   -debugIslandExpanded YES               expand the primary display's island
///   -debugDockWash YES                     hide the dock tab and show the strip's teal wash
///   -debugFinishedCard "Name|text"         show the finished-work card for an agent
///   -debugComputerPrompt "Name"            show the inline allow prompt in that agent's main chat (Deny after
///                                          the snapshot)
///   Live runs:
///   -debugP13Send "Name|text"              send to the agent's main chat; with -debugP13MidSnapshot <png> the
///                                          windows are snapshotted after -debugP13MidDelay seconds (default 4)
///                                          while it runs; waits for the run to end
///   -debugP13Wait 6                        seconds to wait after the run ends (e.g. for the finished card)
///   -debugComputerAnswer allow|deny|none   answer the first allow prompt after -debugComputerAnswerDelay s (3)
///   -debugQuitTest "single,hold"           start -debugQuitRun "Name|text", then inject a single ⌘Q (logs the
///                                          overlay) and a held ⌘Q (quits for real)
///   -debugP13Report /path.json             permissions, island items, dock entries, keep-awake state
extension DebugAutomation {
    static let phase13Keys = ["debugP13Agent", "debugP13Select", "debugDockSettings", "debugIslandSettings",
                              "debugAppBehavior", "debugIsland", "debugIslandExpanded", "debugDockWash",
                              "debugFinishedCard", "debugComputerPrompt", "debugP13Send", "debugQuitTest",
                              "debugP13Report", "debugComputerAnswer", "debugSCKProbe"]

    /// True when the app was launched with any debug automation argument: Restore the Last Workspace
    /// neither restores nor saves then.
    static var isActive: Bool { CommandLine.arguments.contains { $0.hasPrefix("-debug") } }

    private static func p13Agent(named name: String, _ model: AppModel) -> Agent? {
        model.agents.first { $0.agent.name.caseInsensitiveCompare(name) == .orderedSame }?.agent
    }

    private static func pairs(_ raw: String) -> [(String, String)] {
        raw.components(separatedBy: ";").compactMap { item in
            let kv = item.split(separator: "=", maxSplits: 1).map(String.init)
            return kv.count == 2 ? (kv[0], kv[1]) : nil
        }
    }

    static func runPhase13Setup(_ model: AppModel, defaults: UserDefaults) async {
        let pause = { (ms: Int) in try? await Task.sleep(for: .milliseconds(ms)) }
        if let full = defaults.string(forKey: "debugP13Agent"), let db = model.database {
            for spec in full.components(separatedBy: "||") {
                let split = spec.split(separator: "|", maxSplits: 1).map(String.init)
                guard let name = split.first, !name.isEmpty else { continue }
                var agent = p13Agent(named: name, model)
                if agent == nil {
                    agent = try? db.createAgent(name: name, provider: .claude, model: "claude-haiku-5-5", effort: "low",
                                                avatar: "🧪", color: "#A78BFA", summary: "Temporary Phase 13 test agent.")
                    await pause(500)
                    log.info("debug: p13 created agent \(name, privacy: .public)")
                }
                guard let id = agent?.id else { continue }
                for (key, value) in pairs(split.count > 1 ? split[1] : "") {
                    switch key {
                    case "model":
                        let parts = value.split(separator: ":").map(String.init)
                        if parts.count >= 2, let provider = ProviderID(rawValue: parts[0]) {
                            try? db.updateAgentModel(agentId: id, provider: provider, model: parts[1], effort: "low")
                        }
                    case "computerUse": try? db.setComputerUse(value == "1", agentId: id)
                    case "notify":
                        model.changeAgentSettings(id) { $0.notifyLevel = NotifyLevel(rawValue: value) ?? .all }
                    case "dock": model.setOnDock(.agent(id), value == "1")
                    default: break
                    }
                }
                await pause(400)
                if let agent = model.agent(id: id) {
                    log.info("debug: p13 agent \(agent.name, privacy: .public) provider=\(agent.provider.rawValue, privacy: .public) model=\(agent.model, privacy: .public) computerUse=\(agent.computerUse) notify=\(agent.notifyLevel.rawValue, privacy: .public) onDock=\(model.isOnDock(.agent(id)))")
                }
            }
        }
        if let name = defaults.string(forKey: "debugP13Select"), let agent = p13Agent(named: name, model) {
            model.selectAgent(agent.id)
            model.area = .agents
            await pause(300)
        }
        if let raw = defaults.string(forKey: "debugDockSettings") {
            var next = model.dockSettings
            for (key, value) in pairs(raw) {
                switch key {
                case "placement": next.placement = DockPlacementMode(rawValue: value) ?? next.placement
                case "display": next.display = DockDisplayChoice(storageValue: value)
                case "edge": next.edge = DockEdge(rawValue: value) ?? next.edge
                case "size": next.sizeScale = DockSettings.clampSize(Double(value) ?? 1)
                case "autoHide": next.autoHide = value == "1"
                case "strip": next.showStrip = value == "1"
                case "finished": next.showFinished = value == "1"
                case "attention": next.showAttention = value == "1"
                case "show": next.showDock = value == "1"
                default: break
                }
            }
            model.dockSettings = next
            log.info("debug: dock settings (not saved) placement=\(next.placement.rawValue, privacy: .public) display=\(next.display.storageValue, privacy: .public) size=\(next.sizeScale) autoHide=\(next.autoHide) strip=\(next.showStrip)")
        }
        if let raw = defaults.string(forKey: "debugIslandSettings") {
            var next = model.islandSettings
            for (key, value) in pairs(raw) {
                switch key {
                case "notch": next.showInNotch = value == "1"
                case "idle": next.showIdle = value == "1"
                case "additional": next.additionalDisplays = value == "1"
                case "haptics": next.haptics = value == "1"
                case "width": next.widthScale = IslandSettings.clampScale(Double(value) ?? 1)
                case "height": next.heightScale = IslandSettings.clampScale(Double(value) ?? 1)
                default: break
                }
            }
            model.islandSettings = next
        }
        if let raw = defaults.string(forKey: "debugAppBehavior") {
            var next = model.appBehavior
            for (key, value) in pairs(raw) {
                switch key {
                case "quit": next.quitHold = QuitHoldMode(rawValue: value) ?? next.quitHold
                case "awake": next.keepAwake = value == "1"
                case "battery": next.keepAwakeOnBattery = value == "1"
                case "restore": next.restoreWorkspace = value == "1"
                default: break
                }
            }
            model.appBehavior = next
        }
    }

    static func runPhase13(_ model: AppModel, defaults: UserDefaults) async {
        let pause = { (ms: Int) in try? await Task.sleep(for: .milliseconds(ms)) }
        if let raw = defaults.string(forKey: "debugIsland") {
            var items: [IslandItem] = []
            let now = nowMillis()
            for (offset, spec) in raw.split(separator: ",").enumerated() {
                let kv = spec.split(separator: ":", maxSplits: 1).map(String.init)
                guard kv.count == 2, let agent = p13Agent(named: kv[1], model) else { continue }
                let kind: IslandItemKind = switch kv[0] {
                case "needsYou": .needsYou
                case "finished": .finished
                case "unread": .unread
                case "computerUse": .computerUse
                default: .working
                }
                let detail = switch kind {
                case .needsYou: "Which draft should I send?"
                case .finished: "The weekly report is ready"
                case .unread: "Here are three options"
                default: ""
                }
                items.append(IslandItem(kind: kind, chatId: agent.id, name: agent.name, avatar: agent.avatar, color: agent.color,
                                        detail: detail, at: now - Int64(offset + 1) * 90_000))
            }
            model.debugIslandItems = items.sorted { $0.kind < $1.kind }
            log.info("debug: island items forced \(items.map { "\($0.kind.rawValue):\($0.name)" }.joined(separator: ","), privacy: .public)")
        }
        if defaults.bool(forKey: "debugIslandExpanded") {
            model.debugIslandExpanded = true
            await pause(600)
        }
        if let full = defaults.string(forKey: "debugFinishedCard") {
            let split = full.split(separator: "|", maxSplits: 1).map(String.init)
            if let agent = p13Agent(named: split[0], model) {
                let thread = (try? model.database?.mainThread(agentId: agent.id))??.id ?? ""
                model.dock?.showFinished(FinishedWork(messageId: newID(), chatId: agent.id, isChannel: false, threadId: thread,
                                                      text: split.count > 1 ? split[1] : "Done.", at: nowMillis()))
                log.info("debug: finished card for \(agent.name, privacy: .public)")
            }
        }
        if defaults.bool(forKey: "debugDockWash") {
            model.debugDockWash = true
            model.dock?.debugHide()
            await pause(800)
            log.info("debug: dock wash strip=\(String(describing: model.dock?.strip), privacy: .public) hidden=\(model.dock?.isHidden == true) windows=\(model.dock?.debugWindows.map { NSStringFromRect($0.frame) }.joined(separator: " ") ?? "-", privacy: .public)")
        }
        if let name = defaults.string(forKey: "debugComputerPrompt"), let agent = p13Agent(named: name, model),
           let db = model.database {
            // A synthetic prompt on the agent's latest reply, as a running tool call would show it.
            let thread = (try? db.mainThread(agentId: agent.id)) ?? nil
            let message = thread.flatMap { try? db.messages(threadId: $0.id).last(where: { $0.role == .assistant }) }
            if let message {
                model.selectAgent(agent.id)
                model.computerAllowPrompts[message.id] = ComputerAllowPrompt(runKey: message.id, agentId: agent.id,
                                                                             threadId: thread?.id, tool: "click", askedAt: Date())
                log.info("debug: allow prompt shown on \(message.id, privacy: .public)")
            } else {
                log.error("debug: -debugComputerPrompt needs a reply in \(name, privacy: .public)'s main chat")
            }
        }
        if let answer = defaults.string(forKey: "debugComputerAnswer"), answer != "none" {
            let delay = defaults.double(forKey: "debugComputerAnswerDelay")
            Task { @MainActor in
                for _ in 0..<600 {
                    if let prompt = model.computerAllowPrompts.values.first {
                        try? await Task.sleep(for: .seconds(delay > 0 ? delay : 3))
                        if let path = defaults.string(forKey: "debugP13PromptSnapshot") { writeSnapshots(to: path) }
                        model.computerUse?.answer(runKey: prompt.runKey, allow: answer == "allow")
                        log.info("debug: allow prompt answered \(answer, privacy: .public)")
                        return
                    }
                    try? await Task.sleep(for: .milliseconds(200))
                }
            }
        }
        if let full = defaults.string(forKey: "debugP13Send") {
            await sendAndWatch(full, model: model, defaults: defaults)
        }
        if let tests = defaults.string(forKey: "debugQuitTest") {
            await quitTest(tests.split(separator: ",").map(String.init), model: model, defaults: defaults)
        }
        if defaults.bool(forKey: "debugSCKProbe") {
            do {
                let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
                log.info("debug: sck displays=\(content.displays.count) windows=\(content.windows.count) apps=\(content.applications.count) preflight=\(CGPreflightScreenCaptureAccess())")
            } catch {
                log.error("debug: sck error \(String(describing: error), privacy: .public)")
            }
            let current = try? await SCShareableContent.current
            log.info("debug: sck current displays=\(current?.displays.count ?? -1)")
        }
        if let path = defaults.string(forKey: "debugP13Report") { writePhase13Report(model, to: path) }
    }

    /// Sends to a named agent's main chat, snapshots mid-run, and waits for the end.
    private static func sendAndWatch(_ full: String, model: AppModel, defaults: UserDefaults) async {
        let split = full.split(separator: "|", maxSplits: 1).map(String.init)
        guard split.count == 2, let agent = p13Agent(named: split[0], model) else {
            log.error("debug: -debugP13Send needs \"Name|text\" with an existing agent")
            return
        }
        let main = (try? model.database?.mainThread(agentId: agent.id)) ?? nil
        guard let thread = model.send(split[1], agentId: agent.id, threadId: main?.id,
                                      onError: { log.error("debug: send failed \($0, privacy: .public)") }) else { return }
        log.info("debug: p13 sent to \(agent.name, privacy: .public) thread=\(thread, privacy: .public)")
        let delay = defaults.double(forKey: "debugP13MidDelay")
        try? await Task.sleep(for: .seconds(delay > 0 ? delay : 4))
        logIsland(model, label: "mid-run")
        log.info("debug: keep awake held=\(model.keepAwake?.held == true) reason=\(model.keepAwakeReason?.rawValue ?? "-", privacy: .public)")
        if let path = defaults.string(forKey: "debugP13MidSnapshot") {
            if NSApp.isHidden { NSApp.unhide(nil) }
            writeSnapshots(to: path)
        }
        while model.isThreadBusy(thread) { try? await Task.sleep(for: .milliseconds(250)) }
        try? await Task.sleep(for: .milliseconds(900))
        logIsland(model, label: "after run")
        let reply = ((try? model.database?.messages(threadId: thread)) ?? []).last { $0.role == .assistant }
        log.info("debug: p13 reply status=\(reply?.meta.status?.rawValue ?? "-", privacy: .public) steps=\(reply?.meta.steps?.map(\.name).joined(separator: ",") ?? "-", privacy: .public) text=\(reply?.content.prefix(300) ?? "-", privacy: .public)")
        log.info("debug: dock strip=\(String(describing: model.dock?.strip), privacy: .public) agentAsks=\(model.agentAsks) card=\(model.dock?.finishedCard?.chatId == agent.id) entries=\((model.dockEntries.pinned + model.dockEntries.extra).map(\.name).joined(separator: ","), privacy: .public)")
        if let path = defaults.string(forKey: "debugP13AfterSnapshot") {
            if NSApp.isHidden { NSApp.unhide(nil) }
            try? await Task.sleep(for: .milliseconds(600))
            writeSnapshots(to: path)
        }
        let wait = defaults.double(forKey: "debugP13Wait")
        if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
    }

    private static func logIsland(_ model: AppModel, label: String) {
        let items = model.islandItems
        log.info("debug: island \(label, privacy: .public) items=\(items.map { "\($0.kind.rawValue):\($0.name):\($0.detail.prefix(60))" }.joined(separator: " | "), privacy: .public) windows=\(model.island?.debugWindows.map { NSStringFromRect($0.frame) }.joined(separator: " ") ?? "-", privacy: .public)")
    }

    /// Injects ⌘Q into the app's own event stream (never another app's) and logs what Hold ⌘Q did.
    private static func quitTest(_ steps: [String], model: AppModel, defaults: UserDefaults) async {
        guard let quit = model.quitController else { return }
        if let full = defaults.string(forKey: "debugQuitRun") {
            let split = full.split(separator: "|", maxSplits: 1).map(String.init)
            if split.count == 2, let agent = p13Agent(named: split[0], model) {
                let main = (try? model.database?.mainThread(agentId: agent.id)) ?? nil
                _ = model.send(split[1], agentId: agent.id, threadId: main?.id, onError: { log.error("debug: \($0, privacy: .public)") })
                for _ in 0..<40 where !model.runsActive { try? await Task.sleep(for: .milliseconds(100)) }
            }
        }
        func post(_ type: NSEvent.EventType, repeat isRepeat: Bool = false) {
            guard let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: .command,
                                               timestamp: ProcessInfo.processInfo.systemUptime,
                                               windowNumber: model.mainWindow?.windowNumber ?? 0, context: nil,
                                               characters: "q", charactersIgnoringModifiers: "q", isARepeat: isRepeat,
                                               keyCode: QuitController.qKeyCode) else { return }
            NSApp.postEvent(event, atStart: false)
        }
        for step in steps {
            switch step {
            case "single":
                quit.debugHeld = false
                post(.keyDown)
                try? await Task.sleep(for: .milliseconds(120))
                post(.keyUp)
                try? await Task.sleep(for: .milliseconds(300))
                log.info("debug: quit test single: runsActive=\(model.runsActive) overlay=\(quit.overlayVisible) mode=\(model.appBehavior.quitHold.rawValue, privacy: .public) stillRunning=true")
                if let path = defaults.string(forKey: "debugQuitSnapshot"), let window = quit.debugOverlayWindow {
                    writeWindowSnapshot(window, to: path)
                }
                // Past the double-press window, so the next press starts over.
                try? await Task.sleep(for: .seconds(HoldToQuit.doublePressWindow + 0.8))
                log.info("debug: quit test single: after the window overlay=\(quit.overlayVisible) app still running")
            case "hold":
                quit.debugHeld = true
                log.info("debug: quit test hold: runsActive=\(model.runsActive), holding ⌘Q")
                post(.keyDown)
                try? await Task.sleep(for: .milliseconds(500))
                post(.keyDown, repeat: true)
                try? await Task.sleep(for: .seconds(2))
                log.error("debug: quit test hold: still running after the hold")
            default:
                break
            }
        }
    }

    static func writeWindowSnapshot(_ window: NSWindow, to path: String) {
        guard let view = window.contentView?.superview ?? window.contentView,
              let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        if let data = rep.representation(using: .png, properties: [:]) {
            try? data.write(to: URL(fileURLWithPath: path))
            log.info("debug: snapshot written \(path, privacy: .public) (\(NSStringFromRect(window.frame), privacy: .public))")
        }
    }

    private static func writePhase13Report(_ model: AppModel, to path: String) {
        let report: [String: Any] = [
            "screenRecording": model.computerPermissions.screenRecording,
            "accessibility": model.computerPermissions.accessibility,
            "islandItems": model.islandItems.map { "\($0.kind.rawValue):\($0.name)" },
            "dockPinned": model.dockEntries.pinned.map(\.name),
            "dockExtra": model.dockEntries.extra.map(\.name),
            "dockItemCount": model.dockItems.count,
            "keepAwakeHeld": model.keepAwake?.held == true,
            "keepAwakeReason": model.keepAwakeReason?.rawValue ?? "",
            "power": KeepAwakeController.currentPowerSource().rawValue,
            "quitHold": model.appBehavior.quitHold.rawValue,
            "mainWindow": model.mainWindow.map { NSStringFromRect($0.frame) } ?? "",
            "dockWindows": model.dock?.debugWindows.map { "\(NSStringFromRect($0.frame)) level=\($0.level.rawValue) child=\($0.parent != nil)" } ?? [],
            "islandWindows": model.island?.debugWindows.map { NSStringFromRect($0.frame) } ?? [],
            "screens": NSScreen.screens.map { "\($0.localizedName) safeTop=\($0.safeAreaInsets.top) notch=\(IslandController.islandScreen($0).hasNotch)" },
        ]
        if let data = try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: URL(fileURLWithPath: path))
            log.info("debug: phase 13 report written to \(path, privacy: .public)")
        }
    }
}
#endif
