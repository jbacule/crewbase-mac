#if DEBUG
import AppKit
import CrewbaseCore
import Foundation
import SwiftUI

/// Phase 14 debug launch arguments (the agent dock check, PRD 7.17). Every step names its agent or
/// channel; none acts on the selected agent. Dock settings changed here stay in memory (never saved).
///   -debugP14DockItems "agent:Name,channel:Name"   put chats on the dock (the dock list is saved; the
///                                                  temporary chats leave it when they are deleted)
///   -debugP14Steps "step ;; step ;; …"             run dock steps in order, after every other phase:
///     open:Name[|main] | channel:Name | picker | pick:Name | collapse | toggle | hide | hoverIn | hoverOut
///     settings:placement=in_window,edge=left,size=0.6,autoHide=1,strip=1,show=0,display=all,finished=1,attention=1
///     wait:<ms> | snap:<png> (every window) | full:<png> (the open chat at panel width, full height)
///     chooseFiles | pasteImage:<png> | type:<text> | key:return|cmdReturn|esc   (sent to the quick chat's own text view, in process)
///     send:<text> (Return, waits for the reply) | sendNoWait:<text> | busy:<first>||<second> (the second
///     while the first runs) | backup:<n> (the latest limit card's nth option, waits)
///     openInCrewbase | viewer | closeMain | miniMain | showMain | card:Name|text | attention:Name
///     move:agent:Name=<index> | idle:<seconds> | previews:Name,Name | log
extension DebugAutomation {
    static let phase14Keys = ["debugP14DockItems", "debugP14Steps"]

    private static func p14Agent(_ name: String, _ model: AppModel) -> Agent? {
        model.agents.first { $0.agent.name.caseInsensitiveCompare(name) == .orderedSame }?.agent
    }

    private static func p14Channel(_ name: String, _ model: AppModel) -> ChannelSummary? {
        model.channels.first { $0.channel.name.caseInsensitiveCompare(name) == .orderedSame }
    }

    private static func p14Ref(_ spec: String, _ model: AppModel) -> DockItemRef? {
        let kv = spec.split(separator: ":", maxSplits: 1).map(String.init)
        guard kv.count == 2 else { return nil }
        switch kv[0] {
        case "agent": return p14Agent(kv[1], model).map { .agent($0.id) }
        case "channel": return p14Channel(kv[1], model).map { .channel($0.id) }
        default: return nil
        }
    }

    static func runPhase14(_ model: AppModel, defaults: UserDefaults) async {
        if let raw = defaults.string(forKey: "debugP14DockItems") {
            for spec in raw.split(separator: ",").map(String.init) {
                if let ref = p14Ref(spec, model) {
                    model.setOnDock(ref, true)
                    log.info("debug: p14 on dock \(spec, privacy: .public)")
                }
            }
            try? await Task.sleep(for: .milliseconds(600))
        }
        guard let raw = defaults.string(forKey: "debugP14Steps"), let dock = model.dock else { return }
        for step in raw.components(separatedBy: ";;").map({ $0.trimmingCharacters(in: .whitespaces) }) where !step.isEmpty {
            let kv = step.split(separator: ":", maxSplits: 1).map(String.init)
            let arg = kv.count > 1 ? kv[1] : ""
            log.info("debug: p14 step \(step.prefix(120), privacy: .public)")
            await runStep(kv[0], arg, dock: dock, model: model)
            try? await Task.sleep(for: .milliseconds(250))
        }
    }

    // swiftlint:disable:next cyclomatic_complexity function_body_length
    private static func runStep(_ name: String, _ arg: String, dock: DockController, model: AppModel) async {
        let pause = { (ms: Int) in try? await Task.sleep(for: .milliseconds(ms)) }
        switch name {
        case "open":
            // "Name" opens the latest chat; "Name|main" the agent's main chat.
            let parts = arg.split(separator: "|").map(String.init)
            if let agent = p14Agent(parts[0], model) {
                let main = parts.count > 1 ? (try? model.database?.mainThread(agentId: agent.id))??.id : nil
                dock.open(agentId: agent.id, threadId: main)
            }
            await pause(900)
        case "channel":
            if let channel = p14Channel(arg, model) { dock.openChannel(channel.id) }
            await pause(900)
        case "picker":
            dock.openPicker()
            await pause(700)
        case "pick":
            if let agent = p14Agent(arg, model) { dock.startNewChat(agentId: agent.id) }
            await pause(500)
        case "collapse":
            dock.collapse()
            await pause(500)
        case "toggle":
            dock.toggle()
            await pause(900)
        case "hide":
            dock.debugHide()
            await pause(600)
        case "hoverIn", "hoverOut":
            dock.debugHover(name == "hoverIn")
            await pause(name == "hoverIn" ? 400 : 1100)
        case "settings":
            var next = model.dockSettings
            for item in arg.split(separator: ",") {
                let pair = item.split(separator: "=", maxSplits: 1).map(String.init)
                guard pair.count == 2 else { continue }
                switch pair[0] {
                case "placement": next.placement = DockPlacementMode(rawValue: pair[1]) ?? next.placement
                case "display": next.display = DockDisplayChoice(storageValue: pair[1])
                case "edge": next.edge = DockEdge(rawValue: pair[1]) ?? next.edge
                case "size": next.sizeScale = DockSettings.clampSize(Double(pair[1]) ?? 1)
                case "autoHide": next.autoHide = pair[1] == "1"
                case "strip": next.showStrip = pair[1] == "1"
                case "finished": next.showFinished = pair[1] == "1"
                case "attention": next.showAttention = pair[1] == "1"
                case "show": next.showDock = pair[1] == "1"
                case "position": next.position = DockLayout.clamp(Double(pair[1]) ?? 0.5)
                default: break
                }
            }
            // In memory only: the person's saved dock settings stay as they are.
            model.dockSettings = next
            await pause(700)
        case "wait":
            await pause(Int(arg) ?? 1000)
        case "snap":
            if NSApp.isHidden { NSApp.unhide(nil) }
            await pause(1200)
            writeSnapshots(to: arg)
        case "snapTab":
            // The tab alone (snap skips windows narrower than 40 pt, like the 60% tab and the strip).
            if let tab = dock.debugTabWindow { writeWindowSnapshot(tab, to: arg) }
        case "full":
            await writeFullChat(dock: dock, model: model, to: arg)
        case "chooseFiles":
            // The paperclip's file picker from the quick chat (it blocks until closed).
            if let agentId = dock.agentId { model.chooseAttachments(agentId: agentId) }
        case "pasteImage":
            // A PNG on disk, pasted into the quick chat like ⌘V with an image on the clipboard.
            if let agentId = dock.agentId, let png = try? Data(contentsOf: URL(fileURLWithPath: arg)) {
                _ = model.pasteImage(png, agentId: agentId)
            }
            await pause(400)
        case "type":
            if let text = dockTextView(dock) {
                text.insertText(arg, replacementRange: text.selectedRange())
            }
            await pause(300)
            log.info("debug: p14 draft=\(dock.draft, privacy: .public)")
        case "state":
            // What the dock dots and the island show.
            let tasks = model.needsYouTasks.map { "\($0.agentId.prefix(6))/\($0.threadId?.prefix(6) ?? "-")" }
            log.info("debug: p14 state [\(arg, privacy: .public)] needsYouTasks=\(tasks.joined(separator: ","), privacy: .public) unseen=\(model.unseenReplies.count) island=\(model.islandItems.map { "\($0.kind)" }.joined(separator: ","), privacy: .public) expanded=\(dock.isExpanded) hidden=\(dock.isHidden) strip=\(String(describing: dock.strip), privacy: .public) asks=\(model.agentAsks) dockThread=\(dock.threadId?.prefix(6) ?? "-", privacy: .public) busy=\(model.busyThreads.count)")
        case "views":
            // Every view and child window in the quick chat panel whose class isn't SwiftUI's own.
            func walk(_ v: NSView, _ depth: Int) {
                let name = String(describing: type(of: v))
                if !name.hasPrefix("_") || name.contains("Insertion") || name.contains("Indicator") {
                    log.info("debug: p14 view \(String(repeating: " ", count: depth), privacy: .public)\(name, privacy: .public) \(NSStringFromRect(v.convert(v.bounds, to: nil)), privacy: .public) hidden=\(v.isHidden)")
                }
                for sub in v.subviews { walk(sub, depth + 1) }
            }
            if let panel = dock.debugChatPanel, let root = panel.contentView?.superview ?? panel.contentView { walk(root, 0) }
            for child in dock.debugChatPanel?.childWindows ?? [] {
                log.info("debug: p14 child window \(String(describing: type(of: child)), privacy: .public) \(NSStringFromRect(child.frame), privacy: .public)")
                if let root = child.contentView { walk(root, 1) }
            }
        case "taskLog":
            // After ⌘Return: the pending files, then the newest task's thread once its run ends.
            let pending = dock.agentId.flatMap { model.pendingAttachments[$0] }?.count ?? 0
            log.info("debug: p14 task pending=\(pending) tasks=\(model.tasks.count) running=\(model.taskByThread.count)")
            for _ in 0..<600 where !model.taskByThread.isEmpty { await pause(200) }
            if let thread = model.tasks.first?.threadId {
                for message in ((try? model.database?.messages(threadId: thread)) ?? []) {
                    log.info("debug: p14 task msg \(message.role.rawValue, privacy: .public) files=\(message.meta.attachments?.count ?? 0) status=\(message.meta.status?.rawValue ?? "-", privacy: .public) text=\(message.content.prefix(160), privacy: .public)")
                }
            }
        case "key":
            pressKey(arg, dock: dock)
            await pause(600)
        case "send", "sendNoWait":
            let before = Set(model.busyThreads.keys)
            dock.draft = arg
            dock.send(arg)
            dock.draft = ""
            if name == "send" { await waitForRuns(model, startedAfter: before) }
        case "busy":
            let parts = arg.components(separatedBy: "||")
            let before = Set(model.busyThreads.keys)
            dock.send(parts[0])
            for _ in 0..<60 where !model.isThreadBusy(dock.threadId) { await pause(100) }
            await pause(2500)
            let mode = dock.agentId.flatMap { model.agent(id: $0) }?.whileWorking.resolved(appDefault: model.whileWorkingDefault)
            log.info("debug: p14 busy second send busy=\(model.isThreadBusy(dock.threadId)) mode=\(mode?.rawValue ?? "-", privacy: .public)")
            if parts.count > 1 { dock.send(parts[1]) }
            await pause(400)
            log.info("debug: p14 queued=\(dock.threadId.flatMap { model.queuedMessages[$0] }?.count ?? 0)")
            if NSApp.isHidden { NSApp.unhide(nil) }
            await waitForRuns(model, startedAfter: before)
            logThread(dock, model)
        case "backup":
            guard let threadId = dock.threadId, let agentId = dock.agentId,
                  let message = ((try? model.database?.messages(threadId: threadId)) ?? [])
                    .last(where: { $0.meta.limit != nil && $0.meta.limit?.choice == nil }),
                  let options = message.meta.limit?.options, let index = Int(arg), options.indices.contains(index - 1) else {
                log.error("debug: p14 no limit card to answer")
                return
            }
            let before = Set(model.busyThreads.keys)
            model.continueOnBackup(messageId: message.id, threadId: threadId, agentId: agentId, option: options[index - 1])
            log.info("debug: p14 limit card choice \(options[index - 1].model, privacy: .public)")
            await pause(600)
            await waitForRuns(model, startedAfter: before)
            logThread(dock, model)
        case "openInCrewbase":
            dock.openInCrewbase()
            await pause(1200)
            log.info("debug: p14 openInCrewbase expanded=\(dock.isExpanded) mainVisible=\(model.mainWindow?.isVisible == true) area=\(String(describing: model.area), privacy: .public) agent=\(model.selectedAgent?.name ?? "-", privacy: .public) channel=\(model.selectedChannelId.flatMap { model.channel(id: $0)?.channel.name } ?? "-", privacy: .public) thread=\(model.selectedThreadId ?? "-", privacy: .public) dockThread=\(dock.threadId ?? "-", privacy: .public)")
        case "viewer":
            model.openViewer(.mermaid(code: "graph TD; A-->B"))
            await pause(1200)
            log.info("debug: p14 viewer expanded=\(dock.isExpanded) mainVisible=\(model.mainWindow?.isVisible == true) sheet=\(model.mainSheet != nil)")
            model.mainSheet = nil
        case "closeMain":
            model.mainWindow?.performClose(nil)
            await pause(900)
        case "miniMain":
            model.mainWindow?.miniaturize(nil)
            await pause(1500)
        case "showMain":
            model.showMainWindow()
            await pause(1500)
        case "card":
            let parts = arg.split(separator: "|", maxSplits: 1).map(String.init)
            if let agent = p14Agent(parts[0], model) {
                let thread = (try? model.database?.mainThread(agentId: agent.id))??.id ?? ""
                dock.showFinished(FinishedWork(messageId: newID(), chatId: agent.id, isChannel: false, threadId: thread,
                                               text: parts.count > 1 ? parts[1] : "Done.", at: nowMillis()))
            } else if let channel = p14Channel(parts[0], model) {
                dock.showFinished(FinishedWork(messageId: newID(), chatId: channel.id, isChannel: true, threadId: "",
                                               text: parts.count > 1 ? parts[1] : "Done.", at: nowMillis()))
            }
            await pause(600)
        case "attention":
            if let agent = p14Agent(arg, model) { model.unseenReplies[agent.id] = nowMillis() }
            await pause(600)
        case "move":
            let kv = arg.split(separator: "=").map(String.init)
            if kv.count == 2, let ref = p14Ref(kv[0], model), let index = Int(kv[1]) {
                model.moveDockItem(ref, to: index)
            }
            await pause(500)
            log.info("debug: p14 dock list=\(model.onDockEntries.map(\.name).joined(separator: ","), privacy: .public) stored=\(model.dockItems.count)")
        case "idle":
            let seconds = Double(arg) ?? 5
            let layouts = dock.layoutCount, ticks = dock.pointerTicks
            let windowLayouts = dock.windowLayouts, trackedLayouts = dock.trackedLayouts, screenLayouts = dock.screenLayouts
            let cpuStart = ProcessInfo.processInfo.systemUptime
            let usageStart = cpuTime()
            try? await Task.sleep(for: .seconds(seconds))
            let cpu = (cpuTime() - usageStart) / (ProcessInfo.processInfo.systemUptime - cpuStart) * 100
            log.info("debug: p14 idle \(seconds, format: .fixed(precision: 0))s layouts=\(dock.layoutCount - layouts) (window \(dock.windowLayouts - windowLayouts), observed \(dock.trackedLayouts - trackedLayouts), screens \(dock.screenLayouts - screenLayouts)) pointerTicks=\(dock.pointerTicks - ticks) timer=\(dock.pointerTimerRunning) cpu=\(cpu, format: .fixed(precision: 2))%")
        case "previews":
            for name in arg.split(separator: ",").map(String.init) {
                if let summary = model.agents.first(where: { $0.agent.name == name }) {
                    log.info("debug: p14 preview \(name, privacy: .public): \(summary.lastMessage ?? "-", privacy: .public)")
                } else if let channel = p14Channel(name, model) {
                    log.info("debug: p14 preview \(name, privacy: .public): \(channel.lastMessage ?? "-", privacy: .public)")
                }
            }
        case "log":
            logDock(dock, model)
        default:
            log.error("debug: p14 unknown step \(name, privacy: .public)")
        }
    }

    /// The process's CPU time in seconds (user + system).
    private static func cpuTime() -> Double {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        return Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec)
            + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1_000_000
    }

    private static func waitForRuns(_ model: AppModel, startedAfter before: Set<String>) async {
        for _ in 0..<40 where Set(model.busyThreads.keys).subtracting(before).isEmpty && model.channelSending.isEmpty {
            try? await Task.sleep(for: .milliseconds(100))
        }
        let start = Date()
        while (!Set(model.busyThreads.keys).subtracting(before).isEmpty || !model.channelSending.isEmpty),
              Date().timeIntervalSince(start) < 180 {
            try? await Task.sleep(for: .milliseconds(250))
        }
        try? await Task.sleep(for: .milliseconds(700))
    }

    private static func logThread(_ dock: DockController, _ model: AppModel) {
        guard let threadId = dock.threadId else { return }
        for message in ((try? model.database?.messages(threadId: threadId)) ?? []).suffix(5) {
            log.info("debug: p14 msg \(message.role.rawValue, privacy: .public) status=\(message.meta.status?.rawValue ?? "-", privacy: .public) model=\(message.meta.model ?? "-", privacy: .public) limit=\(message.meta.limit != nil) choice=\(message.meta.limit?.choice ?? "-", privacy: .public) text=\(message.content.prefix(140), privacy: .public)")
        }
    }

    static func logDock(_ dock: DockController, _ model: AppModel) {
        let rect = { (r: CGRect?) in r.map { NSStringFromRect($0) } ?? "-" }
        let main = model.mainWindow
        log.info("debug: p14 dock expanded=\(dock.isExpanded) picking=\(dock.picking) agent=\(dock.agentId.flatMap { model.agent(id: $0)?.name } ?? "-", privacy: .public) channel=\(dock.channelId.flatMap { model.channel(id: $0)?.channel.name } ?? "-", privacy: .public) thread=\(dock.threadId ?? "-", privacy: .public) hidden=\(dock.isHidden) strip=\(String(describing: dock.strip), privacy: .public) stripOnly=\(dock.stripOnly) tab=\(rect(dock.debugTabFrame), privacy: .public) chat=\(rect(dock.debugChatFrame), privacy: .public) card=\(rect(dock.debugCardFrame), privacy: .public) timer=\(dock.pointerTimerRunning) layouts=\(dock.layoutCount)")
        log.info("debug: p14 dock entries=\(model.dockEntries.pinned.map(\.name).joined(separator: ","), privacy: .public) extra=\(model.dockEntries.extra.map(\.name).joined(separator: ","), privacy: .public) settings placement=\(model.dockSettings.placement.rawValue, privacy: .public) edge=\(model.dockSettings.edge.rawValue, privacy: .public) size=\(model.dockSettings.sizeScale) autoHide=\(model.dockSettings.autoHide) show=\(model.dockSettings.showDock) display=\(model.dockSettings.display.storageValue, privacy: .public)")
        log.info("debug: p14 dock draft=\(dock.draft, privacy: .public) notice=\(dock.notice ?? "-", privacy: .public) error=\(dock.error ?? "-", privacy: .public) main=\(main.map { "\(NSStringFromRect($0.frame)) visible=\($0.isVisible) mini=\($0.isMiniaturized)" } ?? "none", privacy: .public) hotkey=\(model.hotKey?.isRegistered == true) hotkeyState=\(model.hotKeyState.registered) key=\(String(describing: NSApp.keyWindow.map { type(of: $0) }), privacy: .public) chatFirstResponder=\(String(describing: dock.debugChatPanel?.firstResponder.map { type(of: $0) }), privacy: .public) screens=\(NSScreen.screens.map { NSStringFromRect($0.visibleFrame) }.joined(separator: " "), privacy: .public)")
    }

    /// The quick chat's composer text view.
    private static func dockTextView(_ dock: DockController) -> FocusTextView? {
        func find(_ view: NSView?) -> FocusTextView? {
            guard let view else { return nil }
            if let text = view as? FocusTextView { return text }
            for sub in view.subviews { if let hit = find(sub) { return hit } }
            return nil
        }
        return find(dock.debugChatPanel?.contentView)
    }

    /// Return, ⌘Return or Esc, delivered to the quick chat's own text view (never to another app).
    private static func pressKey(_ key: String, dock: DockController) {
        guard let text = dockTextView(dock) else {
            log.error("debug: p14 no composer text view")
            return
        }
        switch key {
        case "esc":
            text.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        case "return":
            text.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        case "cmdReturn":
            if let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
                                            timestamp: ProcessInfo.processInfo.systemUptime,
                                            windowNumber: dock.debugChatPanel?.windowNumber ?? 0, context: nil,
                                            characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false,
                                            keyCode: 36) {
                text.keyDown(with: event)
            }
        default:
            break
        }
        log.info("debug: p14 key \(key, privacy: .public) expanded=\(dock.isExpanded) draft=\(dock.draft, privacy: .public) notice=\(dock.notice ?? "-", privacy: .public)")
    }

    /// The open chat drawn at the quick-chat panel's width and full height, to check rich content fits.
    private static func writeFullChat(dock: DockController, model: AppModel, to path: String) async {
        let width = DockController.panelSize.width
        let height: CGFloat = 3200
        let content: AnyView
        if let channelId = dock.channelId, let summary = model.channel(id: channelId) {
            let messages = (try? model.database?.channelMessages(channelId: channelId)) ?? []
            content = AnyView(ChannelMessagesList(summary: summary, messages: messages))
        } else if let agentId = dock.agentId, let agent = model.agent(id: agentId), let threadId = dock.threadId {
            let messages = (try? model.database?.messages(threadId: threadId)) ?? []
            let extras = (try? model.database?.threadExtras(threadId: threadId)) ?? ThreadExtras()
            content = AnyView(MessagesList(agent: agent, messages: messages, extras: extras))
        } else {
            log.error("debug: p14 full snapshot needs an open chat")
            return
        }
        let view = content
            .frame(width: width, height: height)
            .background(Theme.pane)
            .environment(\.compactChat, true)
            .environment(model)
            .preferredColorScheme(.dark)
        let host = NSHostingView(rootView: view)
        host.frame = NSRect(x: 0, y: 0, width: width, height: height)
        let window = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: width, height: height),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = host
        window.orderFrontRegardless()
        try? await Task.sleep(for: .seconds(4))
        writeWindowSnapshot(window, to: path)
        window.orderOut(nil)
        window.contentView = nil
    }
}
#endif
