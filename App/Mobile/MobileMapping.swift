import CrewbaseCore
import CrewbaseMobileKit
import Foundation

/// Turns the Mac's records into what the phone shows (PRD 7.20).
extension AppModel {
    func mobileSnapshot() -> MSnapshot {
        let mSpaces = spaces.filter { !$0.archived }.map {
            MSpace(id: $0.id, name: $0.name, color: $0.color, icon: $0.icon, sortOrder: $0.sortOrder)
        }
        let working = Set(busyThreads.values)
        let asking = Set(commandPrompts.map(\.agentId)).union(computerAllowPrompts.values.map(\.agentId))
        let mAgents = agents.filter { !$0.agent.hidden }.map { summary -> MAgent in
            let a = summary.agent
            let status: MAgentStatus = asking.contains(a.id) ? .needsYou : working.contains(a.id) ? .working : .idle
            return MAgent(id: a.id, spaceId: a.spaceId, name: a.name, title: a.title, avatar: a.avatar, color: a.color,
                          model: a.model, isCoding: a.permission == .developer, status: status,
                          lastMessage: summary.lastMessage.map { Self.mobileLine($0) }, lastAt: summary.lastAt,
                          pinned: a.pinned, muted: a.muted, unread: isAgentUnread(a.id),
                          mainThreadId: mainThreadByAgent[a.id] ?? (try? database?.mainThread(agentId: a.id))??.id)
        }
        let mChannels = channels.filter { !$0.channel.hidden }.map { s in
            MChannel(id: s.channel.id, spaceId: s.channel.spaceId, name: s.channel.name, title: s.channel.title,
                     memberIds: s.members.map(\.id), leadId: s.leadId, busy: isChannelBusy(s.channel.id),
                     lastMessage: s.lastMessage.map { Self.mobileLine($0) }, lastAt: s.lastAt, pinned: s.channel.pinned,
                     muted: s.channel.muted, unread: s.isUnread)
        }
        return MSnapshot(macName: Host.current().localizedName ?? "Mac", spaces: mSpaces, agents: mAgents,
                         channels: mChannels, needsYou: mobileNeedsYou(), templates: AgentCatalog.all.map {
                             MTemplate(key: $0.key, name: $0.name, avatar: $0.avatar, color: $0.color, title: $0.title,
                                       isCoding: $0.isCoding)
                         }, at: 0, queued: mobileQueued())
    }

    /// Queued messages for the phone's list and Send Now (PRD 7.25), threads first, each in queue order.
    func mobileQueued() -> [MQueued] {
        var out: [MQueued] = []
        for threadId in queuedMessages.keys.sorted() {
            guard let agentId = busyThreads[threadId] ?? (try? database?.thread(id: threadId))??.agentId else { continue }
            for item in queuedMessages[threadId] ?? [] {
                out.append(MQueued(id: item.id, chat: .thread(agentId: agentId, threadId: threadId), text: item.text,
                                   sending: item.sending, fileCount: item.attachments.count))
            }
        }
        for channelId in queuedChannelMessages.keys.sorted() {
            for item in queuedChannelMessages[channelId] ?? [] {
                out.append(MQueued(id: item.id, chat: .channel(channelId), text: item.text, sending: item.sending))
            }
        }
        return out
    }

    func mobileNeedsYou() -> [MNeedsYou] {
        var items: [MNeedsYou] = []
        for request in commandPrompts {
            let name = agent(id: request.agentId)?.name ?? String(localized: "An agent")
            items.append(MNeedsYou(id: request.id, kind: .command, agentId: request.agentId, threadId: request.threadId,
                                   title: String(localized: "\(name) wants to run a command"), detail: request.summary,
                                   reason: request.reason, rule: request.rule, at: request.createdAt))
        }
        for prompt in computerAllowPrompts.values {
            let name = agent(id: prompt.agentId)?.name ?? String(localized: "An agent")
            items.append(MNeedsYou(id: prompt.runKey, kind: .computer, agentId: prompt.agentId, threadId: prompt.threadId,
                                   title: String(localized: "\(name) wants to use your Mac"),
                                   detail: String(localized: "It can see the screen, click and type until this run ends."),
                                   at: Int64(prompt.askedAt.timeIntervalSince1970 * 1000)))
        }
        for task in needsYouTasks {
            let name = agent(id: task.agentId)?.name ?? String(localized: "An agent")
            items.append(MNeedsYou(id: task.id, kind: .task, agentId: task.agentId, threadId: task.threadId,
                                   title: String(localized: "\(name) finished a task"),
                                   detail: task.summary.isEmpty ? task.prompt : task.summary, at: task.updatedAt))
        }
        for (agentId, at) in unseenReplies {
            let name = agent(id: agentId)?.name ?? String(localized: "An agent")
            items.append(MNeedsYou(id: "reply:" + agentId, kind: .reply, agentId: agentId,
                                   threadId: mainThreadByAgent[agentId], title: String(localized: "\(name) replied"),
                                   detail: Self.mobileLine(unseenReplyText[agentId] ?? ""), at: at))
        }
        return items.sorted { $0.at > $1.at }
    }

    /// The agent's tabs for the phone: its main chat, other chats and coding chats.
    func mobileThreads(agentId: String) -> [MThread] {
        guard let db = database else { return [] }
        let main = mainThreadByAgent[agentId] ?? (try? db.mainThread(agentId: agentId))??.id
        let threads = ((try? db.threads(agentId: agentId)) ?? []).filter { $0.source == .chat }
        return threads.map { t in
            MThread(id: t.id, agentId: agentId, title: t.title, isMain: t.id == main, busy: busyThreads[t.id] != nil,
                    updatedAt: t.updatedAt, projectName: t.projectPath.map { URL(fileURLWithPath: $0).lastPathComponent },
                    branch: t.branch, worktree: t.worktreePath != nil, prURL: t.prURL)
        }
        .sorted { ($0.isMain ? 1 : 0, $0.updatedAt) > ($1.isMain ? 1 : 0, $1.updatedAt) }
    }

    static func mobileLine(_ text: String) -> String {
        let line = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        return line.count > 140 ? String(line.prefix(139)) + "…" : line
    }

    static func mobileMessage(_ m: ChatMessage, extras: ThreadExtras?) -> MMessage {
        let role: MRole = switch m.role {
        case .user: .user
        case .assistant: .agent
        default: .system
        }
        var files = (m.meta.attachments ?? []).map { path in
            mobileFile(path)
        }
        for attachment in extras?.attachments[m.id] ?? [] where !files.contains(where: { $0.path == attachment.path }) {
            files.append(MFile(path: attachment.path, name: attachment.name, size: attachment.size,
                               isImage: attachment.kind == .image))
        }
        let reactions = (extras?.summary(for: m.id) ?? []).map { MReaction(emoji: $0.emoji, count: $0.count, mine: $0.mine) }
        return MMessage(id: m.id, role: role, text: m.content,
                        steps: (m.meta.steps ?? []).map { MStep(name: $0.name, detail: $0.detail) },
                        plan: m.meta.plan.map(mobilePlan), files: files,
                        reactions: reactions, streaming: m.isStreaming, error: m.meta.error, createdAt: m.createdAt,
                        suggestion: m.meta.suggestion)
    }

    static func mobilePlan(_ items: [PlanItem]) -> [MPlanItem] {
        items.map { item in
            let status: MPlanItem.Status = switch item.status {
            case .pending: .pending
            case .inProgress: .inProgress
            case .completed: .completed
            }
            return MPlanItem(text: item.text, activeForm: item.activeForm, status: status)
        }
    }

    static func mobileMessage(_ m: ChannelMessage) -> MMessage {
        let role: MRole = switch m.role {
        case .user: .user
        case .agent: .agent
        default: .system
        }
        let streaming = m.meta.status == .running || m.meta.status == .queued
        return MMessage(id: m.id, role: role, agentId: m.agentId, text: m.content,
                        steps: (m.meta.steps ?? []).map { MStep(name: $0.name, detail: $0.detail) },
                        streaming: streaming, error: m.meta.error, createdAt: m.createdAt,
                        suggestion: m.meta.suggestion)
    }

    static func mobileFile(_ path: String) -> MFile {
        let url = URL(fileURLWithPath: path)
        let size = ((try? FileManager.default.attributesOfItem(atPath: path))?[.size] as? NSNumber)?.int64Value ?? 0
        let ext = url.pathExtension.lowercased()
        return MFile(path: path, name: url.lastPathComponent, size: size,
                     isImage: ["png", "jpg", "jpeg", "gif", "heic", "webp"].contains(ext))
    }
}
