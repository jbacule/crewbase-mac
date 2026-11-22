#if DEBUG
import AppKit
import CrewbaseCore
import Foundation
import GRDB

/// Phase 15 debug launch arguments (coding agents, PRD 7.18):
///   -debugP15Steps "step ;; step ;; …"   run coding steps in order, after every other phase:
///     agent:Name|<repo path>|<copy file>,<copy file>   a Developer agent from the Builder template with that project
///     answer:none|allow|always|deny     how Allow cards are answered while waiting (default none: wait for a person)
///     coding:Name|worktree|<task>       New Coding Chat (worktree or checkout), sends the task, waits for the run
///     send:<text>                       sends in the current coding chat and waits
///     log | snap:<png> | wait:<ms> | open:Name
///     plan                              logs each running thread's live plan and the coding bar's step
extension DebugAutomation {
    static let phase15Keys = ["debugP15Steps"]

    @MainActor private final class P15State {
        var answer = "none"
        var threadId: String?
        var agentId: String?
        /// Coding chats started with codingNoWait, in order.
        var started: [String] = []
    }

    static func runPhase15(_ model: AppModel, defaults: UserDefaults) async {
        guard let raw = defaults.string(forKey: "debugP15Steps") else { return }
        let state = P15State()
        for step in raw.components(separatedBy: ";;").map({ $0.trimmingCharacters(in: .whitespaces) }) where !step.isEmpty {
            let kv = step.split(separator: ":", maxSplits: 1).map(String.init)
            let arg = kv.count > 1 ? kv[1] : ""
            log.info("debug: p15 step \(step.prefix(160), privacy: .public)")
            await p15Step(kv[0], arg, model: model, state: state)
            try? await Task.sleep(for: .milliseconds(250))
        }
    }

    private static func p15Agent(_ name: String, _ model: AppModel) -> Agent? {
        model.agents.first { $0.agent.name.caseInsensitiveCompare(name) == .orderedSame }?.agent
    }

    // swiftlint:disable:next cyclomatic_complexity function_body_length
    @MainActor private static func p15Step(_ name: String, _ arg: String, model: AppModel, state: P15State) async {
        let parts = arg.components(separatedBy: "|")
        switch name {
        case "agent":
            var agent = p15Agent(parts[0], model)
            if agent == nil, let entry = AgentCatalog.entry(key: "builder") {
                var renamed = entry
                renamed.name = parts[0]
                agent = model.addCatalogAgent(renamed)
            }
            guard let agent else { return log.error("debug: p15 no agent") }
            let path = parts.count > 1 ? parts[1] : ""
            model.setProject(Worktree.repoRoot(path) ?? path, agentId: agent.id)
            try? await Task.sleep(for: .milliseconds(600))
            let copy = parts.count > 2 ? parts[2].split(separator: ",").map(String.init) : []
            model.changeAgentSettings(agent.id) { $0.worktreeCopyFiles = copy }
            try? await Task.sleep(for: .milliseconds(500))
            let saved = model.agent(id: agent.id)
            state.agentId = agent.id
            log.info("debug: p15 agent \(agent.name, privacy: .public) permission=\(saved?.permission.rawValue ?? "-", privacy: .public) project=\(saved?.projectPath ?? "-", privacy: .public) copy=\(saved?.worktreeCopyFiles.joined(separator: ",") ?? "-", privacy: .public)")
        case "answer":
            state.answer = arg
        case "open":
            if let agent = p15Agent(arg, model) { model.selectAgent(agent.id) }
        case "coding":
            guard let agent = p15Agent(parts[0], model), let project = agent.projectPath else {
                return log.error("debug: p15 coding: no agent with a project")
            }
            let worktree = parts.count > 1 ? parts[1] == "worktree" : agent.worktreeByDefault
            let task = parts.count > 2 ? parts[2...].joined(separator: "|") : "Say hello."
            let base = Worktree.currentBranch(project) ?? "main"
            let request = CodingChatRequest(agentId: agent.id, projectPath: project, useWorktree: worktree,
                                            branch: Worktree.branchName(for: task, existing: Set(Worktree.branches(project))),
                                            baseBranch: base, title: task, copyFiles: agent.worktreeCopyFiles)
            model.selectAgent(agent.id)
            switch await model.startCodingChat(request, task: task) {
            case let .success(id): state.threadId = id
            case let .failure(failure): return log.error("debug: p15 coding failed: \(failure.message, privacy: .public)")
            }
            state.agentId = agent.id
            log.info("debug: p15 coding thread=\(state.threadId ?? "-", privacy: .public)")
            await p15Wait(model: model, state: state)
        case "send":
            guard let agentId = state.agentId, let threadId = state.threadId else { return }
            model.send(arg, agentId: agentId, threadId: threadId) { log.error("debug: p15 send error \($0, privacy: .public)") }
            await p15Wait(model: model, state: state)
        case "channel":
            let names = parts.count > 1 ? parts[1].split(separator: ",").map { String($0).trimmingCharacters(in: .whitespaces) } : []
            if model.channels.contains(where: { $0.channel.name == parts[0] }) { return }
            let ids = names.compactMap { p15Agent($0, model)?.id }
            if let error = model.createChannel(name: parts[0], spaceId: nil, memberIds: ids) {
                log.error("debug: p15 channel error \(error, privacy: .public)")
            }
            try? await Task.sleep(for: .milliseconds(600))
        case "channelSend":
            guard let channel = model.channels.first(where: { $0.channel.name == parts[0] }) else { return }
            let text = parts.count > 1 ? parts[1...].joined(separator: "|") : ""
            model.selectChannel(channel.id)
            model.sendToChannel(text, channelId: channel.id)
            // Wait until nothing in the channel or its handoffs has run for 20 seconds.
            var idleSince = Date()
            var answered = Set<String>()
            let deadline = Date().addingTimeInterval(30 * 60)
            while Date() < deadline {
                for request in model.commandPrompts where !answered.contains(request.id) {
                    log.info("debug: p15 prompt tool=\(request.toolName, privacy: .public) summary=\(request.summary.prefix(200), privacy: .public) answer=\(state.answer, privacy: .public)")
                    guard state.answer != "none" else { continue }
                    answered.insert(request.id)
                    model.commandApproval?.answer(request.id, allow: state.answer != "deny", always: state.answer == "always")
                }
                if !model.busyThreads.isEmpty || model.isChannelBusy(channel.id) { idleSince = Date() }
                if Date().timeIntervalSince(idleSince) > 20 { break }
                try? await Task.sleep(for: .milliseconds(400))
            }
            for message in (try? model.database?.channelMessages(channelId: channel.id)) ?? [] {
                log.info("debug: p15 channel \(message.role.rawValue, privacy: .public) \(message.meta.agentName ?? "-", privacy: .public) coding=\(message.meta.codingThreadId ?? "-", privacy: .public) round=\(message.meta.handoffRound ?? 0) text=\(message.content.prefix(500), privacy: .public)")
                if let id = message.meta.codingThreadId { state.threadId = id }
            }
        case "plainAgent":
            // A Standard agent with no project (to convert, or as a channel member that doesn't code).
            if p15Agent(parts[0], model) == nil { _ = model.createAgent(name: parts[0]) }
            try? await Task.sleep(for: .milliseconds(600))
            log.info("debug: p15 plain agent \(parts[0], privacy: .public) permission=\(p15Agent(parts[0], model)?.permission.rawValue ?? "-", privacy: .public)")
        case "setProject":
            guard let agent = p15Agent(parts[0], model) else { return }
            model.setProject(parts.count > 1 && !parts[1].isEmpty ? parts[1] : nil, agentId: agent.id)
            try? await Task.sleep(for: .milliseconds(600))
            let saved = model.agent(id: agent.id)
            log.info("debug: p15 setProject \(agent.name, privacy: .public) permission=\(saved?.permission.rawValue ?? "-", privacy: .public) project=\(saved?.projectPath ?? "-", privacy: .public)")
        case "permission":
            guard var agent = p15Agent(parts[0], model), parts.count > 1, let value = Permission(rawValue: parts[1]) else { return }
            agent.permission = value
            model.updateAgent(agent)
            try? await Task.sleep(for: .milliseconds(500))
        case "worktreeDefault":
            guard let agent = p15Agent(parts[0], model) else { return }
            model.changeAgentSettings(agent.id) { $0.worktreeByDefault = parts.count > 1 && parts[1] == "1" }
            try? await Task.sleep(for: .milliseconds(400))
        case "provider":
            // provider:Name|codex|model
            guard let agent = p15Agent(parts[0], model), parts.count > 1, let provider = ProviderID(rawValue: parts[1]) else { return }
            model.setModel(agentId: agent.id, provider: provider, model: parts.count > 2 ? parts[2] : provider.info.defaultModel, effort: nil)
            try? await Task.sleep(for: .milliseconds(500))
        case "codingNoWait":
            guard let agent = p15Agent(parts[0], model), let project = agent.projectPath else { return }
            let worktree = parts.count > 1 ? parts[1] == "worktree" : agent.worktreeByDefault
            let task = parts.count > 2 ? parts[2...].joined(separator: "|") : "Say hello."
            let request = CodingChatRequest(agentId: agent.id, projectPath: project, useWorktree: worktree,
                                            branch: Worktree.branchName(for: task, existing: Set(Worktree.branches(project))),
                                            baseBranch: Worktree.currentBranch(project) ?? "main", title: task,
                                            copyFiles: agent.worktreeCopyFiles)
            if case let .success(id) = await model.startCodingChat(request, task: task) {
                state.started.append(id)
                state.threadId = id
                state.agentId = agent.id
                log.info("debug: p15 started \(id, privacy: .public)")
            }
        case "waitAll":
            await p15WaitAll(model: model, state: state)
        case "waitPrompt":
            // Waits (answering nothing) until an Allow card shows, then logs what Needs You, the island and the dock show.
            for _ in 0..<1800 where model.commandPrompts.isEmpty { try? await Task.sleep(for: .milliseconds(300)) }
            try? await Task.sleep(for: .milliseconds(1500))
            p15State(model: model, label: arg)
        case "state":
            p15State(model: model, label: arg)
        case "stop":
            guard let threadId = state.threadId else { return }
            model.stop(threadId: threadId)
            for _ in 0..<100 where model.isThreadBusy(threadId) { try? await Task.sleep(for: .milliseconds(200)) }
            let rows = (try? model.database?.commandRequests(threadId: threadId)) ?? []
            log.info("debug: p15 stopped busy=\(model.isThreadBusy(threadId)) requests=\(rows.map { $0.status.rawValue }.joined(separator: ","), privacy: .public) prompts=\(model.commandPrompts.count)")
        case "mainSend":
            // In the agent's main chat (the project's checkout).
            guard let agent = p15Agent(parts[0], model) else { return }
            model.selectAgent(agent.id)
            model.refreshMainThread(agent.id)
            let text = parts.count > 1 ? parts[1...].joined(separator: "|") : "hi"
            if let thread = model.send(text, agentId: agent.id, threadId: model.mainThreadByAgent[agent.id], onError: { _ in }) {
                state.threadId = thread
                state.agentId = agent.id
                await p15Wait(model: model, state: state)
            }
        case "removeRule":
            guard let agent = p15Agent(parts[0], model), parts.count > 1 else { return }
            model.changeAgentSettings(agent.id) { $0.allowedCommands.removeAll { $0 == parts[1] } }
            try? await Task.sleep(for: .milliseconds(500))
            log.info("debug: p15 rules now \(model.agent(id: agent.id)?.allowedCommands.joined(separator: ",") ?? "-", privacy: .public)")
        case "sendQueued":
            // While the chat runs: Queue keeps it until the reply is done.
            guard let agentId = state.agentId, let threadId = state.threadId else { return }
            for _ in 0..<100 where !model.isThreadBusy(threadId) { try? await Task.sleep(for: .milliseconds(200)) }
            try? await Task.sleep(for: .seconds(4))
            model.send(arg, agentId: agentId, threadId: threadId) { log.error("debug: p15 send error \($0, privacy: .public)") }
            log.info("debug: p15 queued=\(model.queuedMessages[threadId]?.count ?? 0) busy=\(model.isThreadBusy(threadId))")
        case "perms":
            model.refreshComputerPermissions()
            log.info("debug: p15 perms screen=\(model.computerPermissions.screenRecording) accessibility=\(model.computerPermissions.accessibility) bundle=\(Bundle.main.bundlePath, privacy: .public)")
        case "computerUse":
            guard let agent = p15Agent(arg, model) else { return }
            model.setComputerUse(true, agentId: agent.id)
            try? await Task.sleep(for: .milliseconds(500))
            log.info("debug: p15 computerUse \(model.agent(id: agent.id)?.computerUse == true)")
        case "shortcut":
            // shortcut:openCrewbase|opt+shift+cmd+o   (empty spec clears it)
            guard let action = GlobalShortcutAction(rawValue: parts[0]) else { return }
            let spec = parts.count > 1 ? KeyCombo.parse(parts[1]).map { combo in
                HotKeySpec(keyCode: UInt32(combo.keyCode), key: parts[1].split(separator: "+").last.map { $0.uppercased() } ?? "",
                           command: combo.command, option: combo.option, control: combo.control, shift: combo.shift)
            } : nil
            let ok = model.setGlobalShortcut(action, spec)
            let state = action == .toggleDock ? model.hotKeyState : model.globalShortcutStates[action]
            log.info("debug: p15 shortcut \(action.rawValue, privacy: .public) \(spec?.display ?? "none", privacy: .public) ok=\(ok) failure=\(state?.failure ?? "-", privacy: .public) warning=\(spec.flatMap(AppModel.shortcutWarning) ?? "-", privacy: .public)")
        case "press":
            // Posts the key combination as real key events (the global hotkey receives it).
            guard let combo = KeyCombo.parse(arg) else { return }
            let source = CGEventSource(stateID: .hidSystemState)
            for down in [true, false] {
                let event = CGEvent(keyboardEventSource: source, virtualKey: combo.keyCode, keyDown: down)
                event?.flags = combo.flags
                event?.post(tap: .cghidEventTap)
            }
            try? await Task.sleep(for: .milliseconds(1200))
            log.info("debug: p15 pressed \(arg, privacy: .public) dock=\(model.dock?.isExpanded == true) dockAgent=\(model.dock?.agentId.flatMap { model.agent(id: $0)?.name } ?? "-", privacy: .public) mainVisible=\(model.mainWindow?.isVisible == true) active=\(NSApp.isActive) sheet=\(model.mainSheet.map { "\($0.id)" } ?? "-", privacy: .public) area=\(String(describing: model.area), privacy: .public) busy=\(model.busyThreads.count)")
        case "hideMain":
            model.mainWindow?.orderOut(nil)
            NSApp.hide(nil)
            try? await Task.sleep(for: .milliseconds(800))
        case "settingsPage":
            model.openSettings(.keyboardShortcuts)
            try? await Task.sleep(for: .milliseconds(1000))
        case "thread":
            // thread:<id prefix>: makes that chat the current one.
            if let agentId = state.agentId ?? p15Agent("Sandbox Builder", model)?.id,
               let thread = ((try? model.database?.codingThreads(agentId: agentId)) ?? []).first(where: { $0.id.hasPrefix(arg) }) {
                state.threadId = thread.id
                state.agentId = thread.agentId
            }
        case "openThread":
            if let agentId = state.agentId, let threadId = state.threadId { model.openThread(threadId, agentId: agentId) }
            try? await Task.sleep(for: .milliseconds(800))
        case "inspector":
            // inspector:Name|code|permissions
            guard let agent = p15Agent(parts[0], model) else { return }
            model.area = .agents
            model.selectAgent(agent.id)
            model.inspectorPage = parts.count > 1 && parts[1] == "permissions" ? .permissions : (parts.count > 1 && parts[1] == "main" ? .main : .code)
            model.inspectorOpen = true
            try? await Task.sleep(for: .milliseconds(800))
        case "closeInspector":
            model.inspectorOpen = false
        case "sheet":
            guard let agent = p15Agent(arg, model) else { return }
            model.mainSheet = .newCodingChat(agentId: agent.id)
            try? await Task.sleep(for: .milliseconds(900))
        case "closeSheet":
            model.mainSheet = nil
        case "removeWorktree":
            guard let threadId = state.threadId else { return }
            let before = try? model.database?.thread(id: threadId)
            model.removeWorktree(threadId: threadId, deleteBranch: arg == "branch")
            let after = try? model.database?.thread(id: threadId)
            log.info("debug: p15 removeWorktree before=\(before?.worktreePath ?? "-", privacy: .public) exists=\(FileManager.default.fileExists(atPath: before?.worktreePath ?? "/nope")) after=\(after?.worktreePath ?? "-", privacy: .public) workDir=\(after?.workDir ?? "-", privacy: .public) error=\(model.sendError ?? "-", privacy: .public)")
        case "merge":
            // The changes card's Merge: squash-merge the chat's PR.
            guard let threadId = state.threadId, let thread = try? model.database?.thread(id: threadId), let dir = thread.workDir else { return }
            let summary = await Task.detached { CodingSummary.load(thread) }.value
            log.info("debug: p15 summary pr=\(summary.pr.map { "#\($0.number) \($0.state) \($0.checks)" } ?? "-", privacy: .public) files=\(summary.files) +\(summary.added) -\(summary.removed) commits=\(summary.commits.count) uncommitted=\(summary.uncommitted)")
            guard arg == "yes", let pr = summary.pr else { return }
            let branch = thread.branch
            let result = await Task.detached { CodingSummary.merge(pr: pr.number, branch: branch, dir: dir) }.value
            log.info("debug: p15 merge ok=\(result.ok) \(result.output.prefix(300), privacy: .public)")
        case "dock":
            guard let agent = p15Agent(arg, model), let dock = model.dock else { return }
            dock.open(agentId: agent.id, threadId: state.threadId)
            try? await Task.sleep(for: .milliseconds(1200))
        case "dockClose":
            model.dock?.collapse()
        case "log":
            p15Log(model: model, state: state)
        case "plan":
            for (threadId, plan) in model.livePlans {
                let items = plan.map { "\($0.status.rawValue):\($0.label(working: true))" }.joined(separator: " | ")
                log.info("debug: p15 plan thread=\(threadId.prefix(8), privacy: .public) step=\(model.currentPlanStep(threadId: threadId) ?? "-", privacy: .public) items=\(items, privacy: .public)")
            }
            if model.livePlans.isEmpty { log.info("debug: p15 plan none busy=\(model.busyThreads.count)") }
        case "snap":
            if NSApp.isHidden { NSApp.unhide(nil) }
            try? await Task.sleep(for: .milliseconds(1200))
            writeSnapshots(to: arg)
        case "wait":
            try? await Task.sleep(for: .milliseconds(Int(arg) ?? 1000))
        default:
            log.error("debug: p15 unknown step \(name, privacy: .public)")
        }
    }

    /// Waits for the coding chat's run to end, answering Allow cards as `state.answer` says.
    @MainActor private static func p15Wait(model: AppModel, state: P15State) async {
        guard let threadId = state.threadId else { return }
        for _ in 0..<100 where !model.isThreadBusy(threadId) { try? await Task.sleep(for: .milliseconds(100)) }
        var answered = Set<String>()
        let deadline = Date().addingTimeInterval(20 * 60)
        while model.isThreadBusy(threadId), Date() < deadline {
            for request in model.commandPrompts(threadId: threadId) where !answered.contains(request.id) {
                log.info("debug: p15 prompt tool=\(request.toolName, privacy: .public) rule=\(request.rule ?? "-", privacy: .public) summary=\(request.summary.prefix(200), privacy: .public) answer=\(state.answer, privacy: .public)")
                guard state.answer != "none" else { continue }
                answered.insert(request.id)
                try? await Task.sleep(for: .milliseconds(1500))
                model.commandApproval?.answer(request.id, allow: state.answer != "deny", always: state.answer == "always")
            }
            try? await Task.sleep(for: .milliseconds(300))
        }
        log.info("debug: p15 run ended busy=\(model.isThreadBusy(threadId))")
    }

    /// Waits for every coding chat started with codingNoWait (and any other run) to end, answering cards.
    @MainActor private static func p15WaitAll(model: AppModel, state: P15State) async {
        try? await Task.sleep(for: .seconds(2))
        var answered = Set<String>()
        var idleSince = Date()
        let deadline = Date().addingTimeInterval(30 * 60)
        while Date() < deadline {
            for request in model.commandPrompts where !answered.contains(request.id) {
                log.info("debug: p15 prompt thread=\(request.threadId?.prefix(8) ?? "-", privacy: .public) summary=\(request.summary.prefix(200), privacy: .public) answer=\(state.answer, privacy: .public)")
                guard state.answer != "none" else { continue }
                answered.insert(request.id)
                model.commandApproval?.answer(request.id, allow: state.answer != "deny", always: state.answer == "always")
            }
            for prompt in model.computerAllowPrompts.values where !answered.contains(prompt.runKey) {
                answered.insert(prompt.runKey)
                log.info("debug: p15 computer allow prompt tool=\(prompt.tool, privacy: .public) answer=\(state.answer, privacy: .public)")
                model.computerUse?.answer(runKey: prompt.runKey, allow: state.answer != "deny")
            }
            if !model.busyThreads.isEmpty { idleSince = Date() }
            if Date().timeIntervalSince(idleSince) > 15 { break }
            try? await Task.sleep(for: .milliseconds(400))
        }
        for id in state.started {
            let thread = try? model.database?.thread(id: id)
            let last = (try? model.database?.messages(threadId: id))?.last { $0.role == .assistant }
            log.info("debug: p15 chat \(id.prefix(8), privacy: .public) branch=\(thread?.branch ?? "-", privacy: .public) dir=\(thread?.workDir ?? "-", privacy: .public) server=\(model.devServers[id]?.url ?? "-", privacy: .public) status=\(last?.meta.status?.rawValue ?? "-", privacy: .public) text=\(last?.content.suffix(600) ?? "", privacy: .public)")
        }
    }

    @MainActor private static func p15State(model: AppModel, label: String) {
        let island = model.islandItems.map { "\($0.kind)" }.joined(separator: ",")
        let dockAttention = model.dockAttention.count
        log.info("debug: p15 state [\(label, privacy: .public)] prompts=\(model.commandPrompts.map { $0.summary.prefix(60) }.joined(separator: " / "), privacy: .public) needsYou=\(model.needsYouCount) island=\(island, privacy: .public) dockAttention=\(dockAttention) lastNotification=\(model.notifier?.lastRequest?.title ?? "-", privacy: .public)")
    }

    @MainActor private static func p15Log(model: AppModel, state: P15State) {
        guard let threadId = state.threadId, let thread = try? model.database?.thread(id: threadId) else { return }
        log.info("debug: p15 thread title=\(thread.title, privacy: .public) workDir=\(thread.workDir ?? "-", privacy: .public) branch=\(thread.branch ?? "-", privacy: .public) worktree=\(thread.worktreePath ?? "-", privacy: .public) pr=\(thread.prURL ?? "-", privacy: .public)")
        for message in (try? model.database?.messages(threadId: threadId)) ?? [] {
            let steps = message.meta.steps?.map { "\($0.name)(\($0.detail.prefix(60)))" }.joined(separator: " | ") ?? ""
            log.info("debug: p15 msg \(message.role.rawValue, privacy: .public) status=\(message.meta.status?.rawValue ?? "-", privacy: .public) steps=\(steps.prefix(900), privacy: .public)")
            if let plan = message.meta.plan {
                log.info("debug: p15 msg plan=\(plan.map { "\($0.status.rawValue):\($0.text)" }.joined(separator: " | "), privacy: .public)")
            }
            log.info("debug: p15 text \(message.content.suffix(700), privacy: .public)")
        }
        if let dir = thread.workDir {
            let status = (try? Worktree.git(["status", "--short", "--branch"], cwd: dir)) ?? "-"
            let commits = (try? Worktree.git(["log", "--oneline", "-5"], cwd: dir)) ?? "-"
            log.info("debug: p15 git status \(status, privacy: .public)")
            log.info("debug: p15 git log \(commits, privacy: .public)")
        }
        if let agent = state.agentId.flatMap({ model.agent(id: $0) }) {
            log.info("debug: p15 allowed=\(agent.allowedCommands.joined(separator: ","), privacy: .public)")
        }
    }
}
#endif
