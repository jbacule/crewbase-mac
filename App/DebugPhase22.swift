#if DEBUG
import AppKit
import CrewbaseCore
import Foundation

/// Phase 22 debug launch arguments (Send Now for queued messages and pasted images, PRD 7.25):
///   -debugP22Steps "step ;; step ;; …"   run in order, after every other phase:
///     agent:Name                    selects the agent and its main chat
///     newChat                       starts a new chat for it (a fresh session)
///     autoMode:Name|on|off          Auto Mode on a Developer agent
///     clip:png|<file>  clip:tiff|<file>  clip:browser|<file>  clip:multi|<file>,<file>  clip:files|<file>,<file>
///     clip:text|<text>              puts that on the general pasteboard
///     paste                         Edit › Paste in the focused composer: logs whether the menu item is enabled,
///                                   sends `paste:` as ⌘V does, then logs the pending files and the composer text
///     type:<text>                   types at the composer's caret;  submit  presses Return in the composer
///     clearFiles                    drops the agent's pending files
///     send:<text>                   sends (with any pending files) and waits until the run starts
///     queue:<text>                  sends while the chat runs (Queue), logs the queued list
///     now:<text>                    ⌘Return while the chat runs: sends it now
///     sendNow:<index>               Send Now on the queued message at that index (0 first)
///     edit:<index>|<text>           edits a queued message in place
///     waitStep                      waits until the running reply shows a step (a tool call)
///     waitIdle                      waits until the chat is idle and its queue empty (up to 10 minutes)
///     channel:<name>                selects a channel;  channelSend:<text>;  channelSendNow:<index>;  channelWaitIdle
///     log | snap:<png> | wait:<ms>
extension DebugAutomation {
    static let phase22Keys = ["debugP22Steps"]

    @MainActor private final class P22State {
        var agentId: String?
        var channelId: String?
        var threadId: String? = nil
    }

    static func runPhase22(_ model: AppModel, defaults: UserDefaults) async {
        guard let raw = defaults.string(forKey: "debugP22Steps") else { return }
        let state = P22State()
        for step in raw.components(separatedBy: ";;").map({ $0.trimmingCharacters(in: .whitespaces) }) where !step.isEmpty {
            let kv = step.split(separator: ":", maxSplits: 1).map(String.init)
            let arg = kv.count > 1 ? kv[1] : ""
            log.info("debug: p22 step \(step.prefix(160), privacy: .public)")
            await p22Step(kv[0], arg, model: model, state: state)
            try? await Task.sleep(for: .milliseconds(250))
        }
        log.info("debug: p22 done")
    }

    // swiftlint:disable:next cyclomatic_complexity function_body_length
    @MainActor private static func p22Step(_ name: String, _ arg: String, model: AppModel, state: P22State) async {
        let parts = arg.components(separatedBy: "|")
        let thread = { state.agentId.flatMap { model.threadId(for: $0) } }
        let onError: @MainActor (String) -> Void = { log.error("debug: p22 send error \($0, privacy: .public)") }
        switch name {
        case "agent":
            guard let agent = model.agents.first(where: { $0.agent.name.caseInsensitiveCompare(arg) == .orderedSame })?.agent else {
                return log.error("debug: p22 no agent \(arg, privacy: .public)")
            }
            model.area = .agents
            model.selectAgent(agent.id)
            state.agentId = agent.id
            state.channelId = nil
            try? await Task.sleep(for: .milliseconds(800))
            log.info("debug: p22 agent \(agent.name, privacy: .public) provider=\(agent.provider.rawValue, privacy: .public) thread=\(thread() ?? "-", privacy: .public)")
        case "autoMode":
            // autoMode:Name|on|off — Auto Mode on a Developer agent (PRD 7.18).
            guard let agent = model.agents.first(where: { $0.agent.name == parts[0] })?.agent else { return }
            model.changeAgentSettings(agent.id) { $0.autoMode = parts.count > 1 && parts[1] == "on" }
            try? await Task.sleep(for: .milliseconds(400))
            log.info("debug: p22 autoMode \(agent.name, privacy: .public)=\(model.agent(id: agent.id)?.autoMode == true)")
        case "newChat":
            guard let agentId = state.agentId else { return }
            model.startNewChat(agentId: agentId)
            try? await Task.sleep(for: .milliseconds(800))
        case "clip":
            p22Clip(parts)
        case "paste":
            p22Paste(model: model, state: state)
        case "type", "submit":
            guard let window = model.mainWindow, let view = p22Composer(in: window.contentView) else { return }
            window.makeFirstResponder(view)
            if name == "type" {
                view.insertText(arg, replacementRange: view.selectedRange())
            } else {
                // Return in the composer, as a person presses it.
                view.doCommand(by: #selector(NSResponder.insertNewline(_:)))
                try? await Task.sleep(for: .milliseconds(800))
            }
            log.info("debug: p22 composer text=\(view.string.prefix(160), privacy: .public)")
        case "clearFiles":
            if let agentId = state.agentId { model.pendingAttachments[agentId] = nil }
        case "send":
            guard let agentId = state.agentId else { return }
            let target = model.send(arg, agentId: agentId, threadId: thread(), onError: onError)
            for _ in 0..<100 where !model.isThreadBusy(target) { try? await Task.sleep(for: .milliseconds(100)) }
            log.info("debug: p22 sent busy=\(model.isThreadBusy(target)) thread=\(target ?? "-", privacy: .public)")
        case "queue", "now":
            guard let agentId = state.agentId, let threadId = thread() else { return }
            model.send(arg, agentId: agentId, threadId: threadId, now: name == "now", onError: onError)
            try? await Task.sleep(for: .milliseconds(300))
            p22LogQueue(model.queuedMessages[threadId] ?? [], busy: model.isThreadBusy(threadId))
        case "sendNow":
            guard let threadId = thread(), let list = model.queuedMessages[threadId], let i = Int(arg), list.indices.contains(i) else {
                return log.error("debug: p22 sendNow: no queued message \(arg, privacy: .public)")
            }
            model.sendQueuedNow(threadId: threadId, id: list[i].id)
            try? await Task.sleep(for: .milliseconds(500))
            p22LogQueue(model.queuedMessages[threadId] ?? [], busy: model.isThreadBusy(threadId))
        case "edit":
            guard let threadId = thread(), let list = model.queuedMessages[threadId], let i = Int(parts[0]),
                  list.indices.contains(i) else { return }
            model.editQueued(threadId: threadId, id: list[i].id, text: parts.dropFirst().joined(separator: "|"))
            p22LogQueue(model.queuedMessages[threadId] ?? [], busy: model.isThreadBusy(threadId))
        case "waitStep":
            guard let threadId = thread() else { return }
            for _ in 0..<1200 {
                let steps = model.live.values.map(\.steps.count).max() ?? 0
                if steps > 0, model.isThreadBusy(threadId) { break }
                try? await Task.sleep(for: .milliseconds(100))
            }
            log.info("debug: p22 step seen busy=\(model.isThreadBusy(threadId))")
        case "waitIdle":
            guard let threadId = thread() else { return }
            let deadline = Date().addingTimeInterval(600)
            while Date() < deadline, model.isThreadBusy(threadId) || !(model.queuedMessages[threadId] ?? []).isEmpty {
                try? await Task.sleep(for: .milliseconds(300))
            }
            log.info("debug: p22 idle busy=\(model.isThreadBusy(threadId)) queued=\(model.queuedMessages[threadId]?.count ?? 0)")
        case "channel":
            guard let channel = model.channels.first(where: { $0.channel.name == arg }) else {
                return log.error("debug: p22 no channel \(arg, privacy: .public)")
            }
            model.area = .agents
            model.selectChannel(channel.id)
            state.channelId = channel.id
            try? await Task.sleep(for: .milliseconds(800))
        case "channelSend":
            guard let channelId = state.channelId else { return }
            model.sendToChannel(arg, channelId: channelId)
            try? await Task.sleep(for: .milliseconds(300))
            p22LogQueue(model.queuedChannelMessages[channelId] ?? [], busy: model.isChannelBusy(channelId))
        case "channelSendNow":
            guard let channelId = state.channelId, let list = model.queuedChannelMessages[channelId], let i = Int(arg),
                  list.indices.contains(i) else { return }
            log.info("debug: p22 channel working=\(model.workingMembers(channelId: channelId).compactMap { model.agent(id: $0)?.name }.joined(separator: ","), privacy: .public)")
            model.sendChannelQueuedNow(channelId: channelId, id: list[i].id)
            try? await Task.sleep(for: .milliseconds(800))
            p22LogQueue(model.queuedChannelMessages[channelId] ?? [], busy: model.isChannelBusy(channelId))
        case "channelWaitStep":
            guard let channelId = state.channelId else { return }
            for _ in 0..<1200 {
                if !model.workingMembers(channelId: channelId).isEmpty, (model.live.values.map(\.steps.count).max() ?? 0) > 0 { break }
                try? await Task.sleep(for: .milliseconds(100))
            }
        case "channelWaitIdle":
            guard let channelId = state.channelId else { return }
            let deadline = Date().addingTimeInterval(600)
            while Date() < deadline, model.isChannelBusy(channelId) || !(model.queuedChannelMessages[channelId] ?? []).isEmpty {
                try? await Task.sleep(for: .milliseconds(300))
            }
            let rows = (try? model.database?.channelMessages(channelId: channelId)) ?? []
            for row in rows.suffix(6) {
                log.info("debug: p22 channel \(row.role.rawValue, privacy: .public) \(row.meta.agentName ?? "", privacy: .public): \(row.content.prefix(160).replacingOccurrences(of: "\n", with: " "), privacy: .public)")
            }
        case "log":
            guard let threadId = thread() else { return }
            for message in ((try? model.database?.messages(threadId: threadId)) ?? []).suffix(8) {
                let files = message.meta.attachments?.joined(separator: ",") ?? ""
                log.info("debug: p22 msg \(message.role.rawValue, privacy: .public) status=\(message.meta.status?.rawValue ?? "-", privacy: .public) steps=\(message.meta.steps?.count ?? 0) files=\(files, privacy: .public) \(message.content.prefix(200).replacingOccurrences(of: "\n", with: " "), privacy: .public)")
            }
            p22LogQueue(model.queuedMessages[threadId] ?? [], busy: model.isThreadBusy(threadId))
        case "snap":
            if NSApp.isHidden { NSApp.unhide(nil) }
            try? await Task.sleep(for: .milliseconds(1200))
            writeSnapshots(to: arg)
        case "wait":
            try? await Task.sleep(for: .milliseconds(Int(arg) ?? 1000))
        default:
            log.error("debug: p22 unknown step \(name, privacy: .public)")
        }
    }

    @MainActor private static func p22LogQueue(_ list: [QueuedMessage], busy: Bool) {
        let rows = list.map { "\($0.sending ? "sending" : "queued"):\($0.text.prefix(40))" }.joined(separator: " | ")
        log.info("debug: p22 queue busy=\(busy) count=\(list.count) [\(rows, privacy: .public)]")
    }

    /// Writes test content to the general pasteboard, as the apps it stands for do.
    @MainActor private static func p22Clip(_ parts: [String]) {
        let pb = NSPasteboard.general
        let files = parts.count > 1 ? parts[1].split(separator: ",").map { String($0) } : []
        func png(_ path: String) -> Data? { NSImage(contentsOfFile: path)?.pngData() }
        pb.clearContents()
        switch parts[0] {
        case "png": if let data = files.first.flatMap(png) { pb.setData(data, forType: .png) }
        case "tiff": if let data = files.first.flatMap({ NSImage(contentsOfFile: $0)?.tiffRepresentation }) { pb.setData(data, forType: .tiff) }
        case "browser":
            pb.declareTypes([.png, .html, .string], owner: nil)
            if let data = files.first.flatMap(png) { pb.setData(data, forType: .png) }
            pb.setString("<img src=\"https://example.com/picture.png\">", forType: .html)
            pb.setString("https://example.com/picture.png", forType: .string)
        case "multi":
            pb.writeObjects(files.compactMap { path -> NSPasteboardItem? in
                guard let data = png(path) else { return nil }
                let item = NSPasteboardItem()
                item.setData(data, forType: .png)
                return item
            })
        case "files": pb.writeObjects(files.map { URL(fileURLWithPath: $0) as NSURL })
        case "text": pb.setString(parts.dropFirst().joined(separator: "|"), forType: .string)
        default: log.error("debug: p22 unknown clip \(parts[0], privacy: .public)")
        }
        log.info("debug: p22 clip types=\((pb.types ?? []).map(\.rawValue).joined(separator: ","), privacy: .public) items=\(pb.pasteboardItems?.count ?? 0)")
    }

    /// Edit › Paste as the menu does it: the item is validated first (a disabled Paste is what ⌘V hit
    /// before Phase 22), then `paste:` goes to the composer.
    @MainActor private static func p22Paste(model: AppModel, state: P22State) {
        let window = model.mainWindow ?? NSApp.windows.first { $0.isVisible && $0.canBecomeKey }
        guard let window, let view = p22Composer(in: window.contentView) else {
            return log.error("debug: p22 paste: no composer")
        }
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(view)
        let item = NSMenuItem(title: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        let enabled = view.validateUserInterfaceItem(item)
        let before = state.agentId.flatMap { model.pendingAttachments[$0]?.count } ?? 0
        if enabled { NSApp.sendAction(#selector(NSText.paste(_:)), to: view, from: item) }
        let files = state.agentId.flatMap { model.pendingAttachments[$0] } ?? []
        log.info("debug: p22 paste enabled=\(enabled) files=\(before)->\(files.count) names=\(files.map(\.lastPathComponent).joined(separator: ","), privacy: .public) text=\(view.string.prefix(80), privacy: .public)")
    }

    @MainActor private static func p22Composer(in view: NSView?) -> FocusTextView? {
        guard let view else { return nil }
        if let text = view as? FocusTextView { return text }
        for sub in view.subviews { if let found = p22Composer(in: sub) { return found } }
        return nil
    }
}
#endif
