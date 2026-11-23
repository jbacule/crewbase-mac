#if DEBUG
import AppKit
import CrewbaseCore
import Foundation

/// Phase 21 debug launch arguments (Next Prompt Suggestion, PRD 7.24).
///   -debugP21Steps "step ;; step ;; …"
///     agent:Name|claude:claude-haiku-5-5   makes a Standard agent with that provider and model if missing,
///                                          and opens its main chat
///     open:Name                  opens the agent's main chat
///     send:Name|<text>           sends to the agent's main chat and waits for the reply
///     channel:Name|<text>        sends to a channel and waits for its replies
///     waitSuggestion:Name[|ms]   waits (default 15 s) for the agent's main chat (or a channel's) suggestion
///     fake:Name|<text>           shows a suggestion in the agent's main chat without any AI call
///     tab | esc                  Tab or Esc in the focused composer (through the text view's own commands)
///     type:<text>                types into the focused composer
///     clear                      empties the focused composer
///     global:on|off              Settings › General › Suggest Next Prompt
///     mode:Name|default|on|off   the agent's own Suggest Next Prompt
///     dock:Name                  opens the agent in the dock's quick chat
///     log:Name                   logs the composer's text, the suggestion and the reply's saved one
///     snap:<png> | wait:<ms>
extension DebugAutomation {
    static let phase21Keys = ["debugP21Steps"]

    static func runPhase21(_ model: AppModel, defaults: UserDefaults) async {
        guard let raw = defaults.string(forKey: "debugP21Steps") else { return }
        try? await Task.sleep(for: .milliseconds(1500))
        for step in raw.components(separatedBy: ";;").map({ $0.trimmingCharacters(in: .whitespaces) }) where !step.isEmpty {
            let kv = step.split(separator: ":", maxSplits: 1).map(String.init)
            log.info("debug: p21 step \(step.prefix(160), privacy: .public)")
            await p21Step(kv[0], kv.count > 1 ? kv[1] : "", model: model)
            try? await Task.sleep(for: .milliseconds(250))
        }
        log.info("debug: p21 done")
    }

    private static func p21Agent(_ name: String, _ model: AppModel) -> Agent? {
        model.agents.first { $0.agent.name.caseInsensitiveCompare(name) == .orderedSame }?.agent
    }

    private static func p21Channel(_ name: String, _ model: AppModel) -> ChannelSummary? {
        model.channels.first { $0.channel.name.caseInsensitiveCompare(name) == .orderedSame }
    }

    /// The composer key of an agent's main chat, or a channel's.
    private static func p21Key(_ name: String, _ model: AppModel) -> String? {
        if let agent = p21Agent(name, model) {
            model.refreshMainThread(agent.id)
            return model.mainThreadByAgent[agent.id].map(NextPromptKey.thread)
        }
        return p21Channel(name, model).map { NextPromptKey.channel($0.id) }
    }

    private static var focusedTextView: NSTextView? {
        (NSApp.keyWindow?.firstResponder as? NSTextView) ?? (NSApp.windows.compactMap { $0.firstResponder as? NSTextView }.first)
    }

    @MainActor private static func p21Step(_ name: String, _ arg: String, model: AppModel) async {
        let parts = arg.components(separatedBy: "|")
        switch name {
        case "agent":
            if p21Agent(parts[0], model) == nil, let db = model.database {
                let pm = parts.count > 1 ? parts[1].split(separator: ":", maxSplits: 1).map(String.init) : []
                let provider = pm.first.flatMap(ProviderID.init(rawValue:)) ?? .claude
                let modelId = pm.count > 1 ? pm[1] : provider.info.defaultModel
                _ = try? db.createAgent(name: parts[0], provider: provider, model: modelId, effort: "low",
                                        avatar: "💡", color: "#60A5FA", summary: "Phase 21 test agent.", spaceId: nil)
                for _ in 0..<40 where p21Agent(parts[0], model) == nil { try? await Task.sleep(for: .milliseconds(100)) }
            }
            fallthrough
        case "open":
            guard let agent = p21Agent(parts[0], model) else { return }
            model.showMainWindow()
            NSApp.activate()
            model.settingsOpen = false
            model.area = .agents
            model.selectAgent(agent.id)
            model.openThread(nil, agentId: agent.id)
            model.inspectorOpen = false
            try? await Task.sleep(for: .milliseconds(900))
        case "send":
            guard let agent = p21Agent(parts[0], model) else { return }
            model.refreshMainThread(agent.id)
            let text = parts.count > 1 ? parts[1...].joined(separator: "|") : ""
            guard let thread = model.send(text, agentId: agent.id, threadId: model.mainThreadByAgent[agent.id],
                                          onError: { log.error("debug: p21 send error \($0, privacy: .public)") }) else { return }
            let started = Date()
            try? await Task.sleep(for: .milliseconds(300))
            for _ in 0..<2400 where model.isThreadBusy(thread) { try? await Task.sleep(for: .milliseconds(100)) }
            let reply = (try? model.database?.messages(threadId: thread))?.last
            log.info("debug: p21 reply after \(Int(Date().timeIntervalSince(started) * 1000)) ms status=\(reply?.meta.status?.rawValue ?? "-", privacy: .public) text=\(reply?.content.prefix(200) ?? "", privacy: .public)")
        case "channel":
            guard let summary = p21Channel(parts[0], model) else { return }
            model.selectedChannelId = summary.id
            model.sendToChannel(parts.count > 1 ? parts[1...].joined(separator: "|") : "", channelId: summary.id)
            try? await Task.sleep(for: .milliseconds(500))
            for _ in 0..<2400 where model.isChannelBusy(summary.id) { try? await Task.sleep(for: .milliseconds(100)) }
            log.info("debug: p21 channel replied")
        case "waitSuggestion":
            guard let key = p21Key(parts[0], model) else { return }
            let limit = Int(parts.count > 1 ? parts[1] : "") ?? 15_000
            let started = Date()
            for _ in 0..<(limit / 100) where model.nextPrompt(for: key) == nil { try? await Task.sleep(for: .milliseconds(100)) }
            log.info("debug: p21 suggestion after \(Int(Date().timeIntervalSince(started) * 1000)) ms: \(model.nextPrompt(for: key) ?? "<none>", privacy: .public)")
        case "fake":
            guard let key = p21Key(parts[0], model) else { return }
            model.nextPrompts[key] = NextPromptState(messageId: "debug", text: parts.count > 1 ? parts[1...].joined(separator: "|") : "Run the tests again")
        case "tab":
            guard let view = focusedTextView else { return log.error("debug: p21 no focused composer") }
            view.doCommand(by: #selector(NSResponder.insertTab(_:)))
        case "esc":
            guard let view = focusedTextView else { return log.error("debug: p21 no focused composer") }
            view.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        case "type":
            guard let view = focusedTextView else { return log.error("debug: p21 no focused composer") }
            view.insertText(arg, replacementRange: view.selectedRange())
        case "clear":
            guard let view = focusedTextView else { return }
            view.selectAll(nil)
            view.deleteBackward(nil)
        case "global":
            model.setSuggestNextPrompt(arg != "off")
        case "mode":
            guard let agent = p21Agent(parts[0], model), parts.count > 1,
                  let mode = NextPromptMode(rawValue: parts[1]) else { return }
            model.setSuggestNextPrompt(mode, agentId: agent.id)
        case "dock":
            guard let agent = p21Agent(arg, model) else { return }
            model.dock?.open(agentId: agent.id)
            try? await Task.sleep(for: .milliseconds(900))
        case "log":
            let key = p21Key(arg, model)
            let reply = key.flatMap { k -> ChatMessage? in
                guard k.hasPrefix("t:") else { return nil }
                return (try? model.database?.messages(threadId: String(k.dropFirst(2))))?.last
            }
            log.info("debug: p21 state key=\(key ?? "-", privacy: .public) suggestion=\(key.flatMap(model.nextPrompt(for:)) ?? "<none>", privacy: .public) saved=\(reply?.meta.suggestion ?? "<none>", privacy: .public) composer=\(focusedTextView?.string ?? "<no focus>", privacy: .public) global=\(model.nextPromptSettings.enabled)")
        case "snap":
            if NSApp.isHidden { NSApp.unhide(nil) }
            try? await Task.sleep(for: .milliseconds(800))
            writeSnapshots(to: arg)
        case "wait":
            try? await Task.sleep(for: .milliseconds(Int(arg) ?? 1000))
        default:
            log.error("debug: p21 unknown step \(name, privacy: .public)")
        }
    }
}
#endif
