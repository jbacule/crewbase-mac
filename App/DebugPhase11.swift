#if DEBUG
import AppKit
import CrewbaseCore
import Foundation

/// Phase 11 debug launch arguments (agent settings):
///   Setup (before -debugSend):
///   -debugAgentSettings "Name|backups=codex:gpt-6-luna,claude:claude-haiku-5-5@<account id>;ask=0;whileWorking=steer;
///                        folders=/a,/b;excluded=/c;chatColor=#60A5FA|none;autoNewChat=1;plan=1;notify=all|needs_me|nothing"
///                                        change a named agent's Phase 11 settings and select it (never a fallback)
///   -debugForceLimit "Name"              that agent's next run fails with a synthetic 5-hour limit
///   -debugInspector backupModels|chatColor|permissions|folders|advanced|notifyMe   (with the older pages)
///   After sending:
///   -debugChooseBackup "Name:1"          pick the Nth button on the latest limit card and wait for the run
///   -debugWhileBusy "Name|first||second" send the first message, wait -debugWhileBusyDelay seconds (default 6),
///                                        send the second while it runs (Queue or Steer), wait until all is done
///   -debugNotifyAgent "Name"             send -debugNotifyText to that agent's main chat while another agent is
///                                        shown, wait for the reply and log what Notify Me posted
///   -debugPhase11Report /tmp/p11.json    write the selected agent's settings, backup state and messages
extension DebugAutomation {
    static let phase11Keys = ["debugAgentSettings", "debugForceLimit", "debugChooseBackup", "debugWhileBusy",
                              "debugNotifyAgent", "debugPhase11Report"]

    static func runPhase11Setup(_ model: AppModel, defaults: UserDefaults) async {
        let pause = { (ms: Int) in try? await Task.sleep(for: .milliseconds(ms)) }
        if let full = defaults.string(forKey: "debugAgentSettings") {
            let split = full.split(separator: "|", maxSplits: 1).map(String.init)
            guard split.count == 2, let id = agentId(named: split[0], model) else {
                log.error("debug: -debugAgentSettings needs \"Name|settings\" with an existing agent")
                return
            }
            let arg = split[1]
            model.selectAgent(id)
            model.changeAgentSettings(id) { agent in
                for item in arg.components(separatedBy: ";") {
                    let kv = item.split(separator: "=", maxSplits: 1).map(String.init)
                    guard kv.count == 2 else { continue }
                    let value = kv[1]
                    switch kv[0] {
                    case "backups":
                        agent.backupModels = value.split(separator: ",").compactMap { spec in
                            let parts = spec.split(separator: "@", maxSplits: 1).map(String.init)
                            let pm = parts[0].split(separator: ":", maxSplits: 1).map(String.init)
                            guard pm.count == 2, let provider = ProviderID(rawValue: pm[0]) else { return nil }
                            return BackupModel(provider: provider, model: pm[1], accountId: parts.count > 1 ? parts[1] : nil)
                        }
                    case "ask": agent.askBeforeSwitching = value == "1"
                    case "whileWorking": agent.whileWorking = WhileWorking(rawValue: value) ?? .default
                    case "folders": agent.extraFolders = value.split(separator: ",").map(String.init)
                    case "excluded": agent.excludedFolders = value.split(separator: ",").map(String.init)
                    case "chatColor": agent.chatColor = value == "none" ? nil : value
                    case "autoNewChat": agent.autoNewChat = value == "1"
                    case "plan": agent.showPlanFirst = value == "1"
                    case "notify": agent.notifyLevel = NotifyLevel(rawValue: value) ?? .all
                    default: break
                    }
                }
            }
            await pause(400)
            if let agent = model.selectedAgent {
                log.info("debug: agent settings \(agent.name, privacy: .public) backups=\(agent.backupModels.map { "\($0.provider.rawValue):\($0.model)" }.joined(separator: ","), privacy: .public) ask=\(agent.askBeforeSwitching) whileWorking=\(agent.whileWorking.rawValue, privacy: .public) folders=\(agent.extraFolders.joined(separator: ","), privacy: .public) excluded=\(agent.excludedFolders.joined(separator: ","), privacy: .public) notify=\(agent.notifyLevel.rawValue, privacy: .public)")
            }
        }
        if let name = defaults.string(forKey: "debugForceLimit"), let id = agentId(named: name, model), let queue = model.queue {
            await queue.forceUsageLimit(agentId: id)
            log.info("debug: next run of \(name, privacy: .public) hits a forced usage limit")
        }
    }

    private static func agentId(named name: String, _ model: AppModel) -> String? {
        model.agents.first { $0.agent.name.caseInsensitiveCompare(name) == .orderedSame }?.id
    }

    static func runPhase11(_ model: AppModel, defaults: UserDefaults) async {
        let pause = { (ms: Int) in try? await Task.sleep(for: .milliseconds(ms)) }
        let choose = (defaults.string(forKey: "debugChooseBackup") ?? "").split(separator: ":").map(String.init)
        let index = choose.count == 2 ? Int(choose[1]) ?? 0 : 0
        if index > 0, let agentId = agentId(named: choose[0], model), model.selectedAgentId == agentId,
           let threadId = model.selectedThreadId,
           let message = ((try? model.database?.messages(threadId: threadId)) ?? [])
               .last(where: { $0.meta.limit?.choice == nil && $0.meta.limit != nil }),
           let options = message.meta.limit?.options, options.indices.contains(index - 1) {
            model.continueOnBackup(messageId: message.id, threadId: threadId, agentId: agentId, option: options[index - 1])
            log.info("debug: limit card choice \(index) \(options[index - 1].model, privacy: .public)")
            await pause(800)
            while model.isThreadBusy(threadId) { await pause(300) }
            await pause(500)
            logMessages(model, threadId: threadId, last: 3)
        }
        if let full = defaults.string(forKey: "debugWhileBusy"),
           case let split = full.split(separator: "|", maxSplits: 1).map(String.init), split.count == 2,
           let agentId = agentId(named: split[0], model) {
            model.selectAgent(agentId)
            let parts = split[1].components(separatedBy: "||")
            let delay = defaults.double(forKey: "debugWhileBusyDelay")
            model.send(parts[0], agentId: agentId)
            log.info("debug: while-busy first message sent")
            await pause(Int((delay > 0 ? delay : 6) * 1000))
            let threadId = model.selectedThreadId
            log.info("debug: while-busy second message; busy=\(model.isThreadBusy(threadId)) mode=\(model.selectedAgent?.whileWorking.resolved(appDefault: model.whileWorkingDefault).rawValue ?? "-", privacy: .public)")
            if parts.count > 1 { model.send(parts[1], agentId: agentId) }
            await pause(1500)
            while model.isThreadBusy(threadId) || !(model.queuedMessages[threadId ?? ""] ?? []).isEmpty { await pause(300) }
            await pause(800)
            if let threadId { logMessages(model, threadId: threadId, last: 6) }
        }
        if let name = defaults.string(forKey: "debugNotifyAgent"),
           let target = model.agents.first(where: { $0.agent.name.caseInsensitiveCompare(name) == .orderedSame })?.agent {
            // Show another chat, so the reply arrives unseen.
            if let other = model.agents.first(where: { $0.id != target.id })?.id { model.selectAgent(other) }
            await pause(400)
            let text = defaults.string(forKey: "debugNotifyText") ?? "Reply with exactly: Done."
            let main = (try? model.database?.mainThread(agentId: target.id)) ?? nil
            let before = model.notifier?.lastRequest?.id
            let thread = model.send(text, agentId: target.id, threadId: main?.id, onError: { log.error("debug: \($0, privacy: .public)") })
            await pause(800)
            while model.isThreadBusy(thread) { await pause(300) }
            await pause(1200)
            let request = model.notifier?.lastRequest
            let posted = request != nil && request?.id != before
            log.info("debug: notify check agent=\(target.name, privacy: .public) level=\(target.notifyLevel.rawValue, privacy: .public) posted=\(posted) title=\(posted ? request?.title ?? "-" : "-", privacy: .public) body=\(posted ? request?.body ?? "-" : "-", privacy: .public)")
            model.selectAgent(target.id)
        }
        if let path = defaults.string(forKey: "debugPhase11Report") { writePhase11Report(model, to: path) }
    }

    private static func logMessages(_ model: AppModel, threadId: String, last: Int) {
        for row in ((try? model.database?.messages(threadId: threadId)) ?? []).suffix(last) {
            log.info("debug: message role=\(row.role.rawValue, privacy: .public) model=\(row.meta.model ?? "-", privacy: .public) status=\(row.meta.status?.rawValue ?? "-", privacy: .public) switchedTo=\(row.meta.switchedTo ?? "-", privacy: .public) limit=\(row.meta.limit.map { "\($0.windowLabel) choice=\($0.choice ?? "pending") options=\($0.options.map(\.model).joined(separator: ","))" } ?? "-", privacy: .public) error=\(row.meta.error ?? "-", privacy: .public) text=\(row.content.prefix(240), privacy: .public)")
        }
    }

    private static func writePhase11Report(_ model: AppModel, to path: String) {
        guard let agent = model.selectedAgent, let db = model.database else { return }
        let thread = model.selectedThreadId
        let messages = ((try? thread.flatMap { try db.messages(threadId: $0) }) ?? []).suffix(12).map { row -> [String: Any] in
            ["role": row.role.rawValue, "model": row.meta.model ?? "", "status": row.meta.status?.rawValue ?? "",
             "switchedTo": row.meta.switchedTo ?? "", "limit": row.meta.limit?.windowLabel ?? "",
             "limitChoice": row.meta.limit?.choice ?? "", "error": row.meta.error ?? "", "text": String(row.content.prefix(400))]
        }
        let backup = (try? db.activeBackup(agentId: agent.id)) ?? nil
        let report: [String: Any] = [
            "agent": agent.name, "provider": agent.provider.rawValue, "model": agent.model,
            "backups": agent.backupModels.map { "\($0.provider.rawValue):\($0.model)" },
            "askBeforeSwitching": agent.askBeforeSwitching, "whileWorking": agent.whileWorking.rawValue,
            "extraFolders": agent.extraFolders, "excludedFolders": agent.excludedFolders,
            "notifyLevel": agent.notifyLevel.rawValue, "chatColor": agent.chatColor ?? "",
            "activeBackup": backup.map { "\($0.backup.provider.rawValue):\($0.backup.model) until \($0.until)" } ?? "",
            "messages": Array(messages),
        ]
        if let data = try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: URL(fileURLWithPath: path))
            log.info("debug: phase 11 report written to \(path, privacy: .public)")
        }
    }
}
#endif
