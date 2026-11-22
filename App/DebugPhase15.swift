#if DEBUG
import AppKit
import CrewbaseCore
import Foundation

/// Phase 15 debug launch arguments (coding agents, PRD 7.18):
///   -debugP15Steps "step ;; step ;; …"   run coding steps in order, after every other phase:
///     agent:Name|<repo path>|<copy file>,<copy file>   a Developer agent from the Builder template with that project
///     answer:none|allow|always|deny     how Allow cards are answered while waiting (default none: wait for a person)
///     coding:Name|worktree|<task>       New Coding Chat (worktree or checkout), sends the task, waits for the run
///     send:<text>                       sends in the current coding chat and waits
///     log | snap:<png> | wait:<ms> | open:Name
extension DebugAutomation {
    static let phase15Keys = ["debugP15Steps"]

    @MainActor private final class P15State {
        var answer = "none"
        var threadId: String?
        var agentId: String?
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
        case "log":
            p15Log(model: model, state: state)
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

    @MainActor private static func p15Log(model: AppModel, state: P15State) {
        guard let threadId = state.threadId, let thread = try? model.database?.thread(id: threadId) else { return }
        log.info("debug: p15 thread title=\(thread.title, privacy: .public) workDir=\(thread.workDir ?? "-", privacy: .public) branch=\(thread.branch ?? "-", privacy: .public) worktree=\(thread.worktreePath ?? "-", privacy: .public) pr=\(thread.prURL ?? "-", privacy: .public)")
        for message in (try? model.database?.messages(threadId: threadId)) ?? [] {
            let steps = message.meta.steps?.map { "\($0.name)(\($0.detail.prefix(60)))" }.joined(separator: " | ") ?? ""
            log.info("debug: p15 msg \(message.role.rawValue, privacy: .public) status=\(message.meta.status?.rawValue ?? "-", privacy: .public) steps=\(steps.prefix(900), privacy: .public)")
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
