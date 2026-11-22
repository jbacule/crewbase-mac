#if DEBUG
import AppKit
import CrewbaseCore
import Foundation
import SwiftUI

/// Phase 12 debug launch arguments (rich messages). Every argument names its agent; none acts on the
/// selected agent.
///   Setup:
///   -debugCreateTestAgent "Name|claude:claude-haiku-5-5[;Name2|codex:gpt-6-luna]"  create Personal agents
///                                        (or reuse ones with that name), without selecting them
///   -debugCreateTestChannel "Channel|AgentA,AgentB"  create a Personal channel with those agents (or reuse it)
///   -debugOpenAgent "Name"               show that agent's main chat
///   -debugRichReply "Name"               add a canned message and rich reply (table, code, math, Mermaid flowchart
///                                        and pie, image, link, checklist, quote, raw HTML) to its main chat, with an
///                                        attached SVG, reactions and a pin. No model runs.
///   -debugPasteImage "Name"              simulate ⌘V of a drawn PNG into that agent's composer
///   -debugSendTo "Name|first||second"    send to that agent's main chat in order, each after the previous run
///   After sending:
///   -debugReact "Name|👍"                react to its latest reply (the note goes to the agent) and wait
///   -debugBranch "Name|follow-up"        Branch from Here on its latest reply, send the follow-up there, wait
///   -debugShareToChannel "Name|Channel|note"  Send to Channel with its latest reply (note optional)
///   -debugSideQuestion "Name|question"   open Side Question (asking when a question is given) and wait
///   -debugPreviewPane "Name"             open the preview pane on its latest attached file
///   -debugViewer "Name:image|mermaid"    open the viewer on the rich reply's image or first diagram
///   -debugPlusMenu "Name"  -debugPinnedMenu "Name"  -debugSkillPicker "Name"   show those for that agent
///   -debugMessageMenu "Name:menu|react|reactPage|channel"  open the action menu on its latest reply
///   -debugPhase12Report /tmp/p12.json    write -debugReportAgents "A,B" threads, messages, reactions, files, pins
extension DebugAutomation {
    static let phase12Keys = ["debugCreateTestAgent", "debugCreateTestChannel", "debugOpenAgent", "debugRichReply",
                              "debugPasteImage", "debugSendTo", "debugReact", "debugBranch", "debugShareToChannel",
                              "debugSideQuestion", "debugPreviewPane", "debugViewer", "debugPlusMenu",
                              "debugPinnedMenu", "debugSkillPicker", "debugMessageMenu", "debugPhase12Report", "debugScroll"]

    private static func namedAgent(_ name: String, _ model: AppModel) -> Agent? {
        model.agents.first { $0.agent.name.caseInsensitiveCompare(name.trimmingCharacters(in: .whitespaces)) == .orderedSame }?.agent
    }

    private static func mainThread(_ agent: Agent, _ model: AppModel) -> ChatThread? {
        (try? model.database?.mainThread(agentId: agent.id)) ?? nil
    }

    private static func latestReply(_ agent: Agent, _ model: AppModel) -> ChatMessage? {
        guard let thread = mainThread(agent, model) else { return nil }
        return ((try? model.database?.messages(threadId: thread.id)) ?? []).last { $0.role == .assistant && !$0.isStreaming }
    }

    private static func waitIdle(_ model: AppModel, _ threadId: String?) async {
        try? await Task.sleep(for: .milliseconds(800))
        while model.isThreadBusy(threadId) { try? await Task.sleep(for: .milliseconds(300)) }
        try? await Task.sleep(for: .milliseconds(600))
    }

    private static func waitForAgents(_ names: [String], _ model: AppModel) async {
        for _ in 0..<30 where names.contains(where: { namedAgent($0, model) == nil }) {
            try? await Task.sleep(for: .milliseconds(200))
        }
    }

    static func runPhase12Setup(_ model: AppModel, defaults: UserDefaults) async {
        guard let db = model.database else { return }
        if let arg = defaults.string(forKey: "debugCreateTestAgent") {
            for spec in arg.components(separatedBy: ";") {
                let parts = spec.components(separatedBy: "|")
                guard let name = parts.first?.trimmingCharacters(in: .whitespaces), !name.isEmpty else { continue }
                if namedAgent(name, model) != nil {
                    log.info("debug: test agent \(name, privacy: .public) already exists")
                    continue
                }
                let pm = parts.count > 1 ? parts[1].split(separator: ":", maxSplits: 1).map(String.init) : []
                let provider = pm.first.flatMap(ProviderID.init(rawValue:)) ?? .claude
                let modelId = pm.count > 1 ? pm[1] : provider.info.defaultModel
                do {
                    let agent = try db.createAgent(name: name, provider: provider, model: modelId, effort: "low",
                                                   avatar: provider == .claude ? "🧪" : "🧫", color: "#60A5FA",
                                                   summary: "Temporary Phase 12 test agent.", spaceId: nil)
                    log.info("debug: created test agent \(name, privacy: .public) \(provider.rawValue, privacy: .public):\(modelId, privacy: .public) at \(agent.workspaceDir, privacy: .public)")
                } catch {
                    log.error("debug: test agent \(name, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
                }
            }
            try? await Task.sleep(for: .milliseconds(600))
        }
        if let arg = defaults.string(forKey: "debugCreateTestChannel") {
            let parts = arg.components(separatedBy: "|")
            if parts.count == 2 {
                let names = parts[1].split(separator: ",").map(String.init)
                await waitForAgents(names, model)
                let ids = names.compactMap { namedAgent($0, model)?.id }
                if model.channels.contains(where: { $0.channel.name == parts[0] }) {
                    log.info("debug: test channel exists")
                } else if ids.count == names.count, let channel = try? db.createChannel(name: parts[0], spaceId: nil, memberIds: ids) {
                    log.info("debug: created test channel \(channel.name, privacy: .public)")
                }
                try? await Task.sleep(for: .milliseconds(500))
            }
        }
        if let name = defaults.string(forKey: "debugRichReply") {
            await waitForAgents([name], model)
            if let agent = namedAgent(name, model) { addRichReply(agent, model) }
        }
        if let name = defaults.string(forKey: "debugOpenAgent") {
            await waitForAgents([name], model)
            if let agent = namedAgent(name, model) {
                model.openThread(nil, agentId: agent.id)
                try? await Task.sleep(for: .milliseconds(500))
            }
        }
        if let name = defaults.string(forKey: "debugPasteImage") {
            await waitForAgents([name], model)
            if let agent = namedAgent(name, model), let png = drawnTestImage() {
                let url = model.pasteImage(png, agentId: agent.id)
                log.info("debug: pasted image \(url?.path ?? "-", privacy: .public) size=\(png.count)")
            }
        }
        if let arg = defaults.string(forKey: "debugSendTo") {
            let split = arg.split(separator: "|", maxSplits: 1).map(String.init)
            await waitForAgents([split[0]], model)
            if split.count == 2, let agent = namedAgent(split[0], model) {
                for (index, text) in split[1].components(separatedBy: "||").enumerated() where !text.isEmpty {
                    let thread = model.send(text, agentId: agent.id, threadId: mainThread(agent, model)?.id,
                                            onError: { log.error("debug: send failed \($0, privacy: .public)") })
                    log.info("debug: sent \(index + 1) to \(agent.name, privacy: .public)")
                    await waitIdle(model, thread)
                    logThread(model, thread, last: 2)
                }
            }
        }
    }

    static func runPhase12(_ model: AppModel, defaults: UserDefaults) async {
        func pair(_ key: String) -> (Agent, String)? {
            guard let arg = defaults.string(forKey: key) else { return nil }
            let split = arg.split(separator: "|", maxSplits: 1).map(String.init)
            guard let agent = namedAgent(split[0], model) else {
                log.error("debug: \(key, privacy: .public) names no agent")
                return nil
            }
            return (agent, split.count > 1 ? split[1] : "")
        }
        if let (agent, emoji) = pair("debugReact"), let reply = latestReply(agent, model) {
            model.openThread(nil, agentId: agent.id)
            model.react(emoji.isEmpty ? "👍" : emoji, to: reply, agentId: agent.id)
            log.info("debug: reacted \(emoji, privacy: .public) to \(reply.id, privacy: .public)")
            await waitIdle(model, reply.threadId)
            logThread(model, reply.threadId, last: 3)
        }
        if let (agent, followUp) = pair("debugBranch"), let reply = latestReply(agent, model) {
            model.branch(from: reply, agentId: agent.id)
            try? await Task.sleep(for: .milliseconds(500))
            let branch = model.selectedThreadByAgent[agent.id]
            log.info("debug: branched \(branch ?? "-", privacy: .public) seed=\(((try? model.database?.thread(id: branch ?? "")) ?? nil)?.seedTranscript?.count ?? 0)")
            if !followUp.isEmpty, let branch {
                _ = model.send(followUp, agentId: agent.id, threadId: branch, onError: { log.error("debug: \($0, privacy: .public)") })
                await waitIdle(model, branch)
                logThread(model, branch, last: 3)
            }
        }
        if let (agent, rest) = pair("debugShareToChannel"), let reply = latestReply(agent, model) {
            let parts = rest.split(separator: "|", maxSplits: 1).map(String.init)
            if let channel = model.channels.first(where: { $0.channel.name == parts.first }) {
                model.share(reply, fromAgent: agent.id, toChannel: channel.id, note: parts.count > 1 ? parts[1] : "")
                try? await Task.sleep(for: .milliseconds(800))
                for row in ((try? model.database?.channelMessages(channelId: channel.id)) ?? []).suffix(3) {
                    log.info("debug: channel message role=\(row.role.rawValue, privacy: .public) reason=\(row.meta.reason?.rawValue ?? "-", privacy: .public) text=\(row.content.prefix(200), privacy: .public)")
                }
                model.openThread(nil, agentId: agent.id)
            }
        }
        if let (agent, question) = pair("debugSideQuestion"), let main = mainThread(agent, model) {
            model.openThread(nil, agentId: agent.id)
            model.openSidePane(.sideQuestion, agentId: agent.id)
            let before = ((try? model.database?.messages(threadId: main.id)) ?? []).count
            if !question.isEmpty {
                try? await Task.sleep(for: .milliseconds(400))
                model.askSideQuestion(question, agentId: agent.id, chatThreadId: main.id)
                try? await Task.sleep(for: .milliseconds(500))
                let side = model.sideThreads[main.id]
                await waitIdle(model, side)
                logThread(model, side, last: 2)
            }
            let after = ((try? model.database?.messages(threadId: main.id)) ?? []).count
            log.info("debug: side question main chat messages before=\(before) after=\(after)")
        }
        if let (agent, _) = pair("debugPreviewPane"), let main = mainThread(agent, model) {
            model.openThread(nil, agentId: agent.id)
            let extras = (try? model.database?.threadExtras(threadId: main.id)) ?? ThreadExtras()
            let messages = (try? model.database?.messages(threadId: main.id)) ?? []
            if let file = messages.reversed().compactMap({ extras.attachments[$0.id]?.last }).first {
                model.openSidePane(.file(path: file.path), agentId: agent.id)
                log.info("debug: preview pane on \(file.path, privacy: .public)")
            }
        }
        if let arg = defaults.string(forKey: "debugViewer") {
            let parts = arg.split(separator: ":").map(String.init)
            if let agent = namedAgent(parts[0], model), let reply = latestReply(agent, model) {
                model.openThread(nil, agentId: agent.id)
                let segments = RichMarkdown.segments(reply.content)
                if parts.count > 1, parts[1] == "mermaid",
                   case .mermaid(let code)? = segments.first(where: { if case .mermaid = $0 { true } else { false } }) {
                    model.mainSheet = .viewer(.mermaid(code: code))
                } else if case let .image(source, _)? = segments.first(where: { if case .image = $0 { true } else { false } }) {
                    model.mainSheet = .viewer(.image(source: source, workspace: agent.workspaceDir))
                }
            }
        }
        for key in ["debugPlusMenu", "debugPinnedMenu", "debugSkillPicker"] {
            guard let name = defaults.string(forKey: key), let agent = namedAgent(name, model) else { continue }
            model.openThread(nil, agentId: agent.id)
            switch key {
            case "debugPlusMenu": model.debugPlusMenu = true
            case "debugPinnedMenu": model.debugPinnedMenu = true
            default: model.debugSkillPicker = true
            }
        }
        if let arg = defaults.string(forKey: "debugMessageMenu") {
            let parts = arg.split(separator: ":").map(String.init)
            if let agent = namedAgent(parts[0], model), let reply = latestReply(agent, model) {
                model.openThread(nil, agentId: agent.id)
                try? await Task.sleep(for: .milliseconds(500))
                model.debugMessageMenu = "\(reply.id)|\(parts.count > 1 ? parts[1] : "menu")"
            }
        }
        // -debugScroll "Name:top|center|bottom": scroll the latest reply to that anchor (for snapshots).
        if let arg = defaults.string(forKey: "debugScroll") {
            let parts = arg.split(separator: ":").map(String.init)
            if let agent = namedAgent(parts[0], model), let reply = latestReply(agent, model) {
                model.openThread(nil, agentId: agent.id)
                // Late images and diagrams grow the chat; scroll once they're in.
                try? await Task.sleep(for: .seconds(5))
                let anchors: [String: UnitPoint] = ["top": .top, "center": .center, "bottom": .bottom]
                model.scrollAnchor = anchors[parts.count > 1 ? parts[1] : "top"] ?? .top
                model.scrollTarget = (reply.id, (model.scrollTarget?.token ?? 0) + 1)
                log.info("debug: scroll target \(reply.id, privacy: .public)")
            } else {
                log.error("debug: -debugScroll found no reply")
            }
        }
        if let path = defaults.string(forKey: "debugPhase12Report") { writePhase12Report(model, defaults: defaults, to: path) }
    }

    // MARK: Canned rich reply

    static let richUserText = """
        Show me **everything** the chat can draw — a table, `code`, math, diagrams, an image and a link.
        """

    static let richReplyText = #"""
        Here's a quick tour of three planets.

        | Planet | Diameter (km) | Moons |
        |---|---:|---:|
        | Earth | 12,742 | 1 |
        | Mars | 6,779 | 2 |
        | Jupiter | 139,820 | 95 |

        ```swift
        struct Planet {
            let name: String
            let moons: Int
        }
        print("Mars") // the red one
        ```

        Mass and energy are linked by $E = mc^2$, and on its own line:

        $$\int_0^1 x^2\,dx = \frac{1}{3}$$

        ```mermaid
        flowchart LR
          A[Question] --> B{Known?}
          B -->|yes| C[Answer]
          B -->|no| D[Search]
          D --> C
        ```

        ```mermaid
        pie title Moons by planet
          "Earth" : 1
          "Mars" : 2
          "Jupiter" : 95
        ```

        - [x] Table and code
        - [ ] Rings

        > Mars has the tallest volcano in the solar system.

        Raw HTML stays text: <b>not bold</b>

        ![Mars](https://upload.wikimedia.org/wikipedia/commons/thumb/0/02/OSIRIS_Mars_true_color.jpg/330px-OSIRIS_Mars_true_color.jpg)

        [Mars on Wikipedia](https://en.wikipedia.org/wiki/Mars)
        """#

    static let moonsSVG = """
        <svg xmlns="http://www.w3.org/2000/svg" width="320" height="180" viewBox="0 0 320 180">
          <rect width="320" height="180" rx="14" fill="#14171A"/>
          <circle cx="70" cy="90" r="34" fill="#2DD4BF"/>
          <circle cx="160" cy="90" r="22" fill="#F87171"/>
          <circle cx="250" cy="90" r="46" fill="#FBBF24"/>
          <text x="160" y="164" font-family="Helvetica" font-size="14" fill="#E8EAED" text-anchor="middle">Earth · Mars · Jupiter</text>
        </svg>
        """

    private static func addRichReply(_ agent: Agent, _ model: AppModel) {
        guard let db = model.database else { return }
        do {
            let thread = try mainThread(agent, model) ?? db.createThread(agentId: agent.id)
            let user = try db.addUserMessage(threadId: thread.id, text: richUserText)
            let reply = ChatMessage(threadId: thread.id, role: .assistant, content: richReplyText,
                                    meta: MessageMeta(steps: [Step(name: "Write", detail: "moons.svg"),
                                                              Step(name: "attach_file", detail: "moons.svg"),
                                                              Step(name: "react", detail: "❤️")],
                                                      model: agent.model, provider: agent.provider, status: .done,
                                                      durationMs: 4200),
                                    createdAt: user.createdAt + 4200)
            try db.writer.write { try reply.insert($0) }
            let svg = URL(fileURLWithPath: agent.workspaceDir).appendingPathComponent("moons.svg")
            try moonsSVG.write(to: svg, atomically: true, encoding: .utf8)
            try db.addAttachment(MessageAttachment(messageId: reply.id, path: svg.path, size: Int64(moonsSVG.utf8.count)))
            try db.addReaction(messageId: reply.id, emoji: "👍", actor: .user)
            try db.addReaction(messageId: user.id, emoji: "❤️", actor: .agent)
            try db.togglePin(messageId: reply.id)
            model.refreshMainThread(agent.id)
            log.info("debug: rich reply added to \(agent.name, privacy: .public) thread=\(thread.id, privacy: .public)")
        } catch {
            log.error("debug: rich reply failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// A test picture with clear features to describe: teal background, a red circle, a yellow
    /// square and the text "CB 42".
    static func drawnTestImage() -> Data? {
        let size = NSSize(width: 360, height: 220)
        let image = NSImage(size: size, flipped: false) { rect in
            NSColor(srgbRed: 0.18, green: 0.83, blue: 0.75, alpha: 1).setFill()
            rect.fill()
            NSColor.systemRed.setFill()
            NSBezierPath(ovalIn: NSRect(x: 30, y: 50, width: 120, height: 120)).fill()
            NSColor.systemYellow.setFill()
            NSBezierPath(rect: NSRect(x: 200, y: 60, width: 110, height: 110)).fill()
            let text = NSAttributedString(string: "CB 42", attributes: [
                .font: NSFont.boldSystemFont(ofSize: 30), .foregroundColor: NSColor.black])
            text.draw(at: NSPoint(x: 135, y: 10))
            return true
        }
        return image.pngData()
    }

    // MARK: Logs and report

    private static func logThread(_ model: AppModel, _ threadId: String?, last: Int) {
        guard let threadId else { return }
        for row in ((try? model.database?.messages(threadId: threadId)) ?? []).suffix(last) {
            log.info("debug: p12 message role=\(row.role.rawValue, privacy: .public) kind=\(row.meta.kind?.rawValue ?? "-", privacy: .public) model=\(row.meta.model ?? "-", privacy: .public) error=\(row.meta.error ?? "-", privacy: .public) text=\(row.content.prefix(400), privacy: .public)")
        }
    }

    private static func writePhase12Report(_ model: AppModel, defaults: UserDefaults, to path: String) {
        guard let db = model.database else { return }
        let names = (defaults.string(forKey: "debugReportAgents") ?? "").split(separator: ",").map(String.init)
        var agents: [[String: Any]] = []
        for name in names {
            guard let agent = namedAgent(name, model) else { continue }
            let threads = (try? db.allThreads(agentId: agent.id)) ?? []
            let rows = threads.map { thread -> [String: Any] in
                let extras = (try? db.threadExtras(threadId: thread.id)) ?? ThreadExtras()
                let messages = ((try? db.messages(threadId: thread.id)) ?? []).map { m -> [String: Any] in
                    ["id": m.id, "role": m.role.rawValue, "kind": m.meta.kind?.rawValue ?? "",
                     "attachments": m.meta.attachments ?? [], "replyTo": m.meta.replyTo?.excerpt ?? "",
                     "reactions": extras.summary(for: m.id).map { "\($0.emoji)\($0.mine ? "u" : "")\($0.byAgent ? "a" : "")" },
                     "files": (extras.attachments[m.id] ?? []).map(\.path), "pinned": extras.isPinned(m.id),
                     "error": m.meta.error ?? "", "text": String(m.content.prefix(600))]
                }
                return ["id": thread.id, "title": thread.title, "source": thread.source.rawValue,
                        "session": thread.sessionId ?? "", "seed": thread.seedTranscript?.count ?? 0, "messages": messages]
            }
            agents.append(["name": agent.name, "provider": agent.provider.rawValue, "model": agent.model,
                           "workspace": agent.workspaceDir, "threads": rows])
        }
        if let data = try? JSONSerialization.data(withJSONObject: ["agents": agents], options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: URL(fileURLWithPath: path))
            log.info("debug: phase 12 report written to \(path, privacy: .public)")
        }
    }
}
#endif
