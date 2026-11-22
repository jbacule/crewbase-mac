#if DEBUG
import AppKit
import CrewbaseCore
import Foundation

/// Phase 10 debug launch arguments (channels, thread tabs, chat list):
///   Setup (before -debugSend):
///   -debugDeleteChannels "A,B"           delete channels by name (cleanup)
///   -debugNewAgents "Pip=claude:claude-haiku-5-5:low,Juno=codex:gpt-6-luna:low"
///                                        create (or reuse) agents in the shown space with that model
///   -debugCreateChannel "Name|A,B"       create (or reuse) a channel with those members (first = lead) and show it
///   -debugSelectChannel "Name"           show a channel
///   -debugChatFlag "Name:pinned=1,markedUnread=1"  set row flags (pinned, muted, hidden, markedUnread)
///   -debugNewTab YES                     open a draft "New Thread" tab on the selected agent
///   -debugOpenTab "title words"          open the selected agent's thread with that title as a tab
///   After sending:
///   -debugChannelSend "a||reply:b"       send to the shown channel in order, waiting for every reply;
///                                        "reply:" replies to the latest agent message
///   -debugCloseTab current               close the shown tab (⌘W); -debugCycleTab next|prev (⌃Tab)
///   -debugChatFilter agents|channels|all[+unread|+working]   -debugChatSort manual|recent|unreadGroup|unreadFirst
///   -debugFilterPopover YES | -debugNewMenu YES | -debugRowMenu "Name"   open the filter popover, "+" or a row menu
///   -debugChannelSheet new|settings|memories|addMember   open New Channel or a Channel Settings page
///   -debugOpenWindow agent:Name|channel:Name   Open in New Window
///   -debugChannelDraft "@"               start the channel composer with this text (shows @ suggestions)
///   -debugChannelReply YES               reply to the channel's latest agent message (shows the Reply bar)
///   -debugPhase10Report /tmp/p10.json    write the shown channel's messages, the agent's tabs and last reply steps
extension DebugAutomation {
    static let phase10Keys = ["debugDeleteChannels", "debugNewAgents", "debugCreateChannel", "debugSelectChannel",
                              "debugChatFlag", "debugNewTab", "debugOpenTab", "debugChannelSend", "debugCloseTab",
                              "debugCycleTab", "debugChatFilter", "debugChatSort", "debugFilterPopover", "debugNewMenu",
                              "debugRowMenu", "debugChannelSheet", "debugOpenWindow", "debugPhase10Report",
                              "debugChannelDraft", "debugChannelReply"]

    private static func named(_ name: String, _ model: AppModel) -> ChatListEntry? {
        model.chatEntries.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }
            ?? model.agents.first { $0.agent.name.caseInsensitiveCompare(name) == .orderedSame }.map {
                ChatListEntry(id: $0.id, kind: .agent, name: $0.agent.name, createdAt: $0.agent.createdAt)
            }
    }

    private static func channelNamed(_ name: String, _ model: AppModel) -> ChannelSummary? {
        model.channels.first { $0.channel.name.caseInsensitiveCompare(name) == .orderedSame }
    }

    static func runPhase10Setup(_ model: AppModel, defaults: UserDefaults) async {
        let pause = { (ms: Int) in try? await Task.sleep(for: .milliseconds(ms)) }
        for name in (defaults.string(forKey: "debugDeleteChannels") ?? "").split(separator: ",") {
            if let channel = channelNamed(String(name), model) {
                model.deleteChannel(channel.id)
                log.info("debug: deleted channel \(name, privacy: .public)")
                await pause(300)
            }
        }
        for spec in (defaults.string(forKey: "debugNewAgents") ?? "").split(separator: ",") {
            let parts = spec.split(separator: "=", maxSplits: 1).map(String.init)
            guard parts.count == 2 else { continue }
            let modelParts = parts[1].split(separator: ":").map(String.init)
            guard let provider = ProviderID(rawValue: modelParts[0]) else { continue }
            var agent = model.agent(id: model.agents.first { $0.agent.name == parts[0] }?.id ?? "")
            if agent == nil { agent = model.createAgent(name: parts[0], openSettings: false) }
            await pause(300)
            if let agent {
                model.setModel(agentId: agent.id, provider: provider, model: modelParts.count > 1 ? modelParts[1] : provider.info.defaultModel,
                               effort: modelParts.count > 2 ? modelParts[2] : agent.effort)
                log.info("debug: agent \(parts[0], privacy: .public) ready as \(parts[1], privacy: .public)")
            }
        }
        await pause(400)
        if let arg = defaults.string(forKey: "debugCreateChannel") {
            let parts = arg.components(separatedBy: "|")
            if let existing = channelNamed(parts[0], model) {
                model.selectChannel(existing.id)
            } else {
                let ids = (parts.count > 1 ? parts[1] : "").split(separator: ",")
                    .compactMap { name in model.agents.first { $0.agent.name.caseInsensitiveCompare(String(name)) == .orderedSame }?.id }
                let error = model.createChannel(name: parts[0], spaceId: model.spaceFilter.spaceId, memberIds: ids)
                log.info("debug: created channel \(parts[0], privacy: .public) members=\(ids.count) error=\(error ?? "-", privacy: .public)")
            }
            await pause(500)
        }
        if let name = defaults.string(forKey: "debugSelectChannel"), let channel = channelNamed(name, model) {
            model.selectChannel(channel.id)
            await pause(300)
        }
        if let arg = defaults.string(forKey: "debugChatFlag") {
            for item in arg.components(separatedBy: ";") {
                let parts = item.split(separator: ":", maxSplits: 1).map(String.init)
                guard parts.count == 2, let entry = named(parts[0], model) else { continue }
                for pair in parts[1].split(separator: ",") {
                    let kv = pair.split(separator: "=").map(String.init)
                    if kv.count == 2, let flag = ChatListFlag(rawValue: kv[0]) {
                        model.setFlag(flag, kv[1] == "1", entry: entry)
                    }
                }
                log.info("debug: flags \(item, privacy: .public)")
            }
            await pause(400)
        }
        if defaults.bool(forKey: "debugNewTab") {
            model.newChat()
            log.info("debug: draft thread tab on \(model.selectedAgent?.name ?? "-", privacy: .public)")
        }
        if let words = defaults.string(forKey: "debugOpenTab"), let agentId = model.selectedAgentId,
           let thread = (try? model.database?.threads(agentId: agentId))??.first(where: { $0.title.localizedCaseInsensitiveContains(words) }) {
            model.openThread(thread.id, agentId: agentId)
            log.info("debug: opened tab \(thread.title, privacy: .public)")
        }
    }

    static func runPhase10(_ model: AppModel, defaults: UserDefaults) async {
        let pause = { (ms: Int) in try? await Task.sleep(for: .milliseconds(ms)) }
        if let arg = defaults.string(forKey: "debugChannelSend"), let channelId = model.selectedChannelId {
            for text in arg.components(separatedBy: "||") where !text.isEmpty {
                var message = text
                if text.hasPrefix("reply:") {
                    message = String(text.dropFirst(6))
                    if let last = ((try? model.database?.channelMessages(channelId: channelId)) ?? []).last(where: { $0.role == .agent }) {
                        model.replyInChannel(to: last)
                    }
                }
                let before = ((try? model.database?.channelMessages(channelId: channelId)) ?? []).count
                model.sendToChannel(message, channelId: channelId)
                log.info("debug: channel send \(message, privacy: .public)")
                await pause(500)
                while model.isChannelBusy(channelId) { await pause(300) }
                await pause(300)
                let all = (try? model.database?.channelMessages(channelId: channelId)) ?? []
                for row in all.dropFirst(before) {
                    let who = row.agentId.flatMap { model.agent(id: $0)?.name } ?? row.role.rawValue
                    let assigned = (row.meta.assigned ?? []).compactMap { model.agent(id: $0)?.name }.joined(separator: ",")
                    log.info("debug: channel row role=\(row.role.rawValue, privacy: .public) who=\(who, privacy: .public) reason=\(row.meta.reason?.rawValue ?? "-", privacy: .public) assigned=\(assigned, privacy: .public) model=\(row.meta.model ?? "-", privacy: .public) text=\(row.content.prefix(160), privacy: .public) error=\(row.meta.error ?? "-", privacy: .public)")
                }
            }
        }
        if defaults.string(forKey: "debugCloseTab") != nil {
            model.closeCurrentTab()
            log.info("debug: closed tab; now \(model.selectedThreadId ?? "main/draft", privacy: .public)")
            await pause(300)
        }
        if let arg = defaults.string(forKey: "debugCycleTab") {
            model.cycleTab(forward: arg != "prev")
            await pause(300)
        }
        if let arg = defaults.string(forKey: "debugChatFilter") {
            let parts = arg.split(separator: "+").map(String.init)
            model.chatFilter = ChatListFilter(kind: ChatKindFilter(rawValue: parts[0]) ?? .all,
                                              state: parts.count > 1 ? ChatStateFilter(rawValue: parts[1]) : nil)
        }
        if let arg = defaults.string(forKey: "debugChatSort"), let sort = ChatListSort(rawValue: arg) {
            model.chatSort = sort
        }
        if defaults.bool(forKey: "debugFilterPopover") {
            await pause(400)
            model.filterPopoverOpen = true
        }
        if defaults.bool(forKey: "debugNewMenu") {
            await pause(400)
            model.newMenuOpen = true
        }
        if let name = defaults.string(forKey: "debugRowMenu"), let entry = named(name, model) {
            await pause(400)
            model.debugRowMenuId = entry.id
        }
        if let arg = defaults.string(forKey: "debugChannelSheet") {
            switch arg {
            case "new": model.mainSheet = .newChannel(spaceId: model.spaceFilter.spaceId)
            case "memories": model.channelInspectorPage = .memories; model.channelInspectorOpen = true
            case "addMember": model.channelInspectorPage = .addMember; model.channelInspectorOpen = true
            default: model.channelInspectorPage = .main; model.channelInspectorOpen = true
            }
        }
        if let arg = defaults.string(forKey: "debugOpenWindow") {
            let parts = arg.split(separator: ":", maxSplits: 1).map(String.init)
            if parts.count == 2, let entry = named(parts[1], model) {
                model.openInNewWindow(parts[0] == "channel" ? .channel(entry.id) : .agent(entry.id))
                log.info("debug: opened window for \(parts[1], privacy: .public)")
                await pause(1200)
            }
        }
        if defaults.bool(forKey: "debugChannelReply"), let channelId = model.selectedChannelId,
           let last = ((try? model.database?.channelMessages(channelId: channelId)) ?? []).last(where: { $0.role == .agent }) {
            model.replyInChannel(to: last)
        }
        if let path = defaults.string(forKey: "debugPhase10Report") { writePhase10Report(model, to: path) }
    }

    private static func writePhase10Report(_ model: AppModel, to path: String) {
        var report: [String: Any] = [:]
        if let channelId = model.selectedChannelId {
            let rows = (try? model.database?.channelMessages(channelId: channelId)) ?? []
            report["channel"] = rows.map { row -> [String: Any] in
                ["role": row.role.rawValue, "agent": row.agentId.flatMap { model.agent(id: $0)?.name } ?? "",
                 "reason": row.meta.reason?.rawValue ?? "", "kind": row.meta.kind?.rawValue ?? "",
                 "assigned": (row.meta.assigned ?? []).compactMap { model.agent(id: $0)?.name },
                 "replyTo": row.meta.replyTo?.agentName ?? "", "model": row.meta.model ?? "", "text": row.content]
            }
        }
        if let agentId = model.selectedAgentId, let db = model.database {
            report["tabs"] = ((try? db.openTabs(agentId: agentId)) ?? []).compactMap { try? db.thread(id: $0)?.title }
            report["draft"] = model.draftThreadAgents.contains(agentId)
            if let threadId = model.selectedThreadId, let last = (try? db.messages(threadId: threadId))?.last {
                report["lastReply"] = ["text": last.content, "steps": (last.meta.steps ?? []).map(\.name),
                                       "model": last.meta.model ?? ""]
            }
        }
        report["filter"] = ["kind": model.chatFilter.kind.rawValue, "state": model.chatFilter.state?.rawValue ?? ""]
        report["sort"] = model.chatSort.rawValue
        let layout = model.chatLayout
        report["layout"] = ["pinned": layout.pinned.map(\.name), "unread": layout.unread.map(\.name),
                            "hidden": layout.hidden.map(\.name)]
        if let data = try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: URL(fileURLWithPath: path))
            log.info("debug: phase 10 report written to \(path, privacy: .public)")
        }
    }
}
#endif
