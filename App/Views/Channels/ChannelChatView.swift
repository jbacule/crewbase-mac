import AppKit
import CrewbaseCore
import SwiftUI

/// A channel: header with the members, the shared messages, per-member "Working…" rows, and a composer
/// with @ suggestions and a Reply bar (PRD 7.3.3).
struct ChannelChatView: View {
    @Environment(AppModel.self) private var model
    let channelId: String
    @State private var messages: [ChannelMessage] = []
    @State private var draft = ""
    @State private var highlighted = 0

    var body: some View {
        if let summary = model.channel(id: channelId) {
            let suggestions = MentionSuggestions.list(for: draft, members: summary.members)
            VStack(spacing: 0) {
                ChannelHeader(summary: summary)
                Rectangle().fill(Theme.line).frame(height: 1)
                ChannelMessagesList(summary: summary, messages: messages)
                    .id(channelId)
                if summary.members.count < Channel.memberRange.lowerBound {
                    AddMemberNotice(channelId: channelId)
                } else {
                    VStack(spacing: 0) {
                        if let suggestions, !suggestions.isEmpty {
                            MentionSuggestionList(items: suggestions, highlighted: min(highlighted, suggestions.count - 1)) {
                                accept($0)
                            }
                            .frame(maxWidth: 760)
                            .padding(.horizontal, 24)
                        }
                        if let reply = model.channelReplyTo[channelId] {
                            ReplyBar(reply: reply) { model.channelReplyTo[channelId] = nil }
                                .frame(maxWidth: 760)
                                .padding(.horizontal, 24)
                        }
                        Composer(name: summary.channel.name, attachmentKey: nil, text: $draft, config: channelConfig(ComposerConfig(
                            threadId: nil, focusToken: model.composerFocusToken, error: model.channelError,
                            allowsAttachments: false,
                            send: { model.sendToChannel($0, channelId: channelId) },
                            stop: { model.stopChannel(channelId) },
                            placeholder: model.channelReplyTo[channelId] != nil ? String(localized: "Reply…")
                                : String(localized: "Message \(summary.channel.name) · type @ to ask one member"),
                            busy: model.isChannelBusy(channelId),
                            onTab: {
                                guard let list = MentionSuggestions.list(for: draft, members: summary.members),
                                      !list.isEmpty else { return false }
                                accept(list[min(highlighted, list.count - 1)])
                                return true
                            },
                            onArrow: { up in
                                guard let list = MentionSuggestions.list(for: draft, members: summary.members),
                                      !list.isEmpty else { return false }
                                highlighted = (min(highlighted, list.count - 1) + (up ? list.count - 1 : 1)) % list.count
                                return true
                            },
                            nextPromptKey: NextPromptKey.channel(channelId)), channelId: channelId))
                    }
                }
            }
            .background(Theme.ground)
            .onChange(of: draft) { highlighted = 0 }
            .task(id: channelId) { await observe() }
            .onAppear {
                try? model.database?.markChannelRead(id: channelId)
                #if DEBUG
                if let text = UserDefaults.standard.string(forKey: "debugChannelDraft") { draft = text }
                #endif
            }
        } else {
            ContentUnavailableView("Channel Not Found", systemImage: "number",
                                   description: Text("It may have been deleted."))
        }
    }

    private func channelConfig(_ base: ComposerConfig, channelId: String) -> ComposerConfig {
        var config = base
        model.configureChannelQueue(&config, channelId: channelId)
        return config
    }

    private func accept(_ item: MentionSuggestion) {
        draft = MentionSuggestions.insert(item.name, into: draft)
        highlighted = 0
        model.composerFocusToken += 1
    }

    private func observe() async {
        guard let db = model.database else { return }
        messages = []
        do {
            for try await value in db.observeChannelMessages(channelId: channelId) {
                messages = value
                if NSApp.isActive { try? db.markChannelRead(id: channelId) }
            }
        } catch {}
    }
}

// MARK: - Header

private struct ChannelHeader: View {
    @Environment(AppModel.self) private var model
    let summary: ChannelSummary

    var body: some View {
        let channel = summary.channel
        HStack(spacing: 10) {
            Button {
                openSettings()
            } label: {
                HStack(spacing: 10) {
                    ChannelAvatarStack(members: summary.members, size: 30)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(channel.name).font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.text).lineLimit(1)
                        Text(channel.title.isEmpty
                             ? (summary.members.count == 1 ? String(localized: "1 member") : String(localized: "\(summary.members.count) members"))
                             : channel.title)
                            .font(.system(size: 12)).foregroundStyle(Theme.muted).lineLimit(1)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(CBPlainFocusStyle(radius: 8))
            .focusEffectDisabled()
            .accessibilityLabel("Channel \(channel.name), \(summary.members.count) members, open settings")

            CBMenuButton(accessibilityLabel: String(localized: "Channel Options")) {
                Image(systemName: "chevron.down").font(.system(size: 10, weight: .semibold)).foregroundStyle(Theme.muted)
                    .frame(width: 22, height: 28).contentShape(Rectangle())
            } menu: {
                CBMenu(width: 220) {
                    CBMenuRow(title: String(localized: "Channel Settings"), symbol: "slider.horizontal.3") { openSettings() }
                    CBMenuRow(title: String(localized: "New Conversation"), symbol: "arrow.counterclockwise") {
                        try? model.database?.startNewChannelConversation(channelId: channel.id)
                    }
                    CBMenuRow(title: String(localized: "Open in New Window"), symbol: "macwindow.badge.plus") {
                        model.openInNewWindow(.channel(channel.id))
                    }
                    CBMenuSeparator()
                    CBMenuRow(title: String(localized: "Delete History…"), symbol: "clock.arrow.circlepath", destructive: true) {
                        model.mainSheet = .deleteChannelHistory(channel.id)
                    }
                    CBMenuRow(title: String(localized: "Delete Channel…"), symbol: "trash", destructive: true) {
                        model.mainSheet = .deleteChannel(channel.id)
                    }
                }
            }

            Spacer(minLength: 6)
            Text(model.space(id: channel.spaceId)?.name ?? String(localized: "Personal"))
                .font(.system(size: 12)).foregroundStyle(Theme.faint).lineLimit(1)
            Button { openSettings(toggle: true) } label: { Image(systemName: "slider.horizontal.3") }
                .buttonStyle(CBIconButtonStyle(on: model.channelInspectorOpen && model.selectedChannelId == channel.id,
                                               bordered: true))
                .help("Channel Settings")
                .accessibilityLabel("Channel Settings")
        }
        .padding(.leading, 16)
        .padding(.trailing, 14)
        .frame(height: 52)
        .background(Theme.ground)
    }

    private func openSettings(toggle: Bool = false) {
        if model.selectedChannelId != summary.id { model.selectChannel(summary.id) }
        model.channelInspectorPage = .main
        model.channelInspectorOpen = toggle ? !model.channelInspectorOpen : true
    }
}

// MARK: - Messages

struct ChannelMessagesList: View {
    @Environment(AppModel.self) private var model
    @Environment(\.compactChat) private var compact
    let summary: ChannelSummary
    let messages: [ChannelMessage]

    var body: some View {
        let working = model.workingMembers(channelId: summary.id)
        let workingAgents = summary.members.filter { working.contains($0.id) }
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if messages.isEmpty { ChannelHello(summary: summary) }
                    ForEach(messages) { message in
                        switch message.role {
                        case .user: ChannelUserBubble(message: message, members: summary.members)
                        case .agent: ChannelAgentReply(message: message, agent: model.agent(id: message.agentId ?? ""))
                        case .system: ChannelSystemLine(message: message, members: summary.members)
                        }
                    }
                    ForEach(workingAgents) { agent in
                        HStack(spacing: 8) {
                            Circle().fill(Theme.working).frame(width: 6, height: 6)
                            Text("\(agent.name) is working…").font(.system(size: 12.5)).foregroundStyle(Theme.muted)
                        }
                        .padding(.leading, 40)
                        .accessibilityElement(children: .combine)
                    }
                    Color.clear.frame(height: 1).id("bottom")
                }
                .frame(maxWidth: 760)
                .padding(.horizontal, compact ? 14 : 24)
                .padding(.vertical, compact ? 14 : 20)
                .frame(maxWidth: .infinity)
            }
            .defaultScrollAnchor(.bottom)
            .onAppear { proxy.scrollTo("bottom", anchor: .bottom) }
            .onChange(of: messages.count) { proxy.scrollTo("bottom", anchor: .bottom) }
            .onChange(of: working.count) { proxy.scrollTo("bottom", anchor: .bottom) }
        }
    }
}

private struct ChannelHello: View {
    let summary: ChannelSummary
    @Environment(\.compactChat) private var compact

    var body: some View {
        VStack(spacing: 10) {
            ChannelAvatarStack(members: summary.members, size: compact ? 44 : 56)
            Text(summary.channel.name).font(.title2.weight(.semibold))
            Text(summary.members.map(\.name).joined(separator: ", "))
                .foregroundStyle(Theme.muted)
                .multilineTextAlignment(.center)
            Text("“@Name” asks one member and “@Everyone” asks all of them. Anything else goes to \(summary.members.first { $0.id == summary.leadId }?.name ?? String(localized: "the lead")), who answers or hands it on.")
                .font(.system(size: 12.5))
                .foregroundStyle(Theme.faint)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 420)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, compact ? 30 : 70)
    }
}

/// The person's message: quoted reply above, mentions as chips with the agent's avatar.
private struct ChannelUserBubble: View {
    let message: ChannelMessage
    let members: [Agent]
    @Environment(\.compactChat) private var compact

    var body: some View {
        HStack {
            Spacer(minLength: compact ? 36 : 80)
            VStack(alignment: .leading, spacing: 6) {
                if let reply = message.meta.replyTo {
                    HStack(spacing: 6) {
                        Rectangle().fill(Theme.accent.opacity(0.7)).frame(width: 2)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(reply.agentName).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Theme.accentText)
                            Text(reply.excerpt).font(.system(size: 12)).foregroundStyle(Theme.muted).lineLimit(1)
                        }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                }
                if MentionText.hasMention(message.content, members: members) {
                    Text(MentionText.attributed(message.content, members: members))
                        .font(.system(size: 14))
                        .textSelection(.enabled)
                } else {
                    // The person's Markdown (a shared message's quote, lists, code) renders like replies.
                    RichMarkdownView(text: message.content)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .background(UnevenRoundedRectangle(topLeadingRadius: Theme.bubbleRadius, bottomLeadingRadius: Theme.bubbleRadius,
                                               bottomTrailingRadius: Theme.bubbleTailRadius, topTrailingRadius: Theme.bubbleRadius,
                                               style: .continuous).fill(Theme.userBubble))
            .overlay(UnevenRoundedRectangle(topLeadingRadius: Theme.bubbleRadius, bottomLeadingRadius: Theme.bubbleRadius,
                                            bottomTrailingRadius: Theme.bubbleTailRadius, topTrailingRadius: Theme.bubbleRadius,
                                            style: .continuous).strokeBorder(Theme.userBubbleBorder))
        }
    }
}

/// One member's reply: avatar, name in its color, the bubble, a meta line, and hover actions.
private struct ChannelAgentReply: View {
    @Environment(AppModel.self) private var model
    let message: ChannelMessage
    let agent: Agent?
    @Environment(\.compactChat) private var compact
    @State private var hovering = false
    @State private var menuOpen = false

    private var name: String {
        let base = agent?.name ?? message.meta.agentName ?? String(localized: "Agent")
        return agent == nil ? String(localized: "\(base) (Deleted)") : base
    }

    var body: some View {
        let color = agent?.color ?? message.meta.agentColor ?? "#9AA3AD"
        HStack(alignment: .top, spacing: 10) {
            AgentAvatar(name: name, color: color, size: compact ? 24 : 30)
                .padding(.top, 20)
            VStack(alignment: .leading, spacing: 4) {
                Text(name).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Color(hexString: color))
                if !message.content.isEmpty {
                    RichMarkdownView(text: message.content,
                                     context: RichContext(workspace: agent?.workspaceDir,
                                                          shared: model.database?.paths.sharedDir.path))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .background(UnevenRoundedRectangle(topLeadingRadius: Theme.bubbleTailRadius,
                                                           bottomLeadingRadius: Theme.bubbleRadius,
                                                           bottomTrailingRadius: Theme.bubbleRadius,
                                                           topTrailingRadius: Theme.bubbleRadius, style: .continuous)
                            .fill(Theme.card))
                        .overlay(UnevenRoundedRectangle(topLeadingRadius: Theme.bubbleTailRadius,
                                                        bottomLeadingRadius: Theme.bubbleRadius,
                                                        bottomTrailingRadius: Theme.bubbleRadius,
                                                        topTrailingRadius: Theme.bubbleRadius, style: .continuous)
                            .strokeBorder(Theme.line))
                        .overlay(alignment: .topTrailing) {
                            if hovering || menuOpen { actions.offset(x: 8, y: -14) }
                        }
                }
                if let threadId = message.meta.codingThreadId, let agentId = message.agentId {
                    HandoffWorkCard(threadId: threadId, agentId: agentId, round: message.meta.handoffRound ?? 1)
                }
                if let error = message.meta.error, !error.isEmpty {
                    RunErrorCard(message: ChatMessage(threadId: "", role: .assistant, content: message.content,
                                                      meta: MessageMeta(provider: message.meta.provider, error: error,
                                                                        errorDetail: message.meta.errorDetail)),
                                 error: error)
                }
                HStack(spacing: 10) {
                    StepsDisclosure(steps: message.meta.steps ?? [], working: false)
                    Text(footer).font(.system(size: 11)).foregroundStyle(Theme.faint)
                }
                .padding(.horizontal, 4)
            }
            Spacer(minLength: compact ? 8 : 40)
        }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(name) replied")
    }

    private var actions: some View {
        HStack(spacing: 2) {
            Button { model.replyInChannel(to: message) } label: { Image(systemName: "arrowshape.turn.up.left") }
                .buttonStyle(CBIconButtonStyle(size: 26))
                .help("Reply")
                .accessibilityLabel("Reply to \(name)")
            Button { menuOpen.toggle() } label: { Image(systemName: "ellipsis") }
                .buttonStyle(CBIconButtonStyle(size: 26, on: menuOpen))
                .accessibilityLabel("Message Options")
                .cbPopover(isPresented: $menuOpen) {
                    CBMenu(width: 190) {
                        CBMenuRow(title: String(localized: "Reply"), symbol: "arrowshape.turn.up.left") {
                            model.replyInChannel(to: message)
                        }
                        CBMenuRow(title: String(localized: "Copy Message"), symbol: "doc.on.doc") {
                            model.copyToPasteboard(message.content)
                        }
                        CBMenuSeparator()
                        CBMenuRow(title: String(localized: "Delete"), symbol: "trash", destructive: true) {
                            let removed = message
                            let database = model.database
                            model.deleteChannelMessage(message.id)
                            model.showToast(CBToastMessage(text: String(localized: "Message deleted"),
                                                           actionTitle: String(localized: "Undo"),
                                                           action: { _ = try? database?.addChannelMessage(removed) }))
                        }
                    }
                }
        }
        .padding(2)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Theme.panel))
        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Theme.lineStrong))
    }

    private var footer: String {
        var parts = [ChannelTime.string(message.createdAt)]
        if let ms = message.meta.durationMs { parts.append(RelativeTime.duration(ms: ms)) }
        if let id = message.meta.model { parts.append(message.meta.provider?.info.modelName(id) ?? id) }
        if message.meta.status == .stopped { parts.append(String(localized: "Stopped")) }
        return parts.joined(separator: " · ")
    }
}

/// "Assigned to A and B · 09:32", or the New Conversation divider.
private struct ChannelSystemLine: View {
    @Environment(AppModel.self) private var model
    let message: ChannelMessage
    let members: [Agent]

    var body: some View {
        switch message.meta.kind {
        case .newConversation:
            HStack(spacing: 8) {
                Rectangle().fill(Theme.line).frame(height: 1)
                Text("New Conversation · \(ChannelTime.string(message.createdAt))")
                    .font(.system(size: 11.5, weight: .medium)).foregroundStyle(Theme.faint).fixedSize()
                Rectangle().fill(Theme.line).frame(height: 1)
            }
            .accessibilityLabel("New conversation started")
        default:
            let ids = message.meta.assigned ?? []
            let agents = ids.compactMap { id in model.agent(id: id) }
            HStack(spacing: 5) {
                Text("Assigned to")
                ForEach(Array(agents.enumerated()), id: \.element.id) { index, agent in
                    if index > 0 { Text(index == agents.count - 1 ? String(localized: "and") : ",") }
                    AgentAvatar(name: agent.name, color: agent.color, size: 16)
                    Text(agent.name)
                }
                if agents.isEmpty { Text("Everyone") }
                Text("· \(ChannelTime.string(message.createdAt))")
            }
            .font(.system(size: 12))
            .foregroundStyle(Theme.muted)
            .frame(maxWidth: .infinity)
            .accessibilityElement(children: .combine)
        }
    }
}

enum ChannelTime {
    /// "09:32" today, else "Nov 20, 09:32".
    static func string(_ ms: Int64, now: Date = Date()) -> String {
        let date = Date(timeIntervalSince1970: TimeInterval(ms) / 1000)
        let time = date.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits))
        if Calendar.current.isDate(date, inSameDayAs: now) { return time }
        return date.formatted(.dateTime.month(.abbreviated).day()) + ", " + time
    }
}

// MARK: - Composer extras

struct ReplyBar: View {
    let reply: ChannelReplyRef
    let close: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "arrowshape.turn.up.left").font(.system(size: 11)).foregroundStyle(Theme.accentText)
            VStack(alignment: .leading, spacing: 1) {
                Text("Replying to \(reply.agentName)").font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.text)
                Text(reply.excerpt).font(.system(size: 12)).foregroundStyle(Theme.muted).lineLimit(1)
            }
            Spacer(minLength: 6)
            Button(action: close) { Image(systemName: "xmark").font(.system(size: 9, weight: .bold)) }
                .buttonStyle(CBIconButtonStyle(size: 22))
                .accessibilityLabel("Cancel Reply")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.card))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.line))
        .padding(.bottom, 6)
    }
}

private struct AddMemberNotice: View {
    @Environment(AppModel.self) private var model
    let channelId: String

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "person.badge.plus").foregroundStyle(Theme.muted)
            Text("Add a member to keep going").font(.system(size: 13)).foregroundStyle(Theme.text)
            Spacer()
            Button(String(localized: "Add Member")) {
                model.channelInspectorPage = .addMember
                model.channelInspectorOpen = true
            }
            .buttonStyle(.cb(.secondary, .small))
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous).fill(Theme.card))
        .overlay(RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous).strokeBorder(Theme.line))
        .frame(maxWidth: 760)
        .padding(.horizontal, 24)
        .padding(.bottom, 18)
        .frame(maxWidth: .infinity)
    }
}

struct MentionSuggestion: Identifiable, Equatable {
    var id: String
    var name: String
    var subtitle: String
    var agent: Agent?
}

enum MentionSuggestions {
    /// Suggestions while the text ends in "@partial" (nil when no "@" is being typed).
    static func list(for text: String, members: [Agent]) -> [MentionSuggestion]? {
        guard let query = currentQuery(text) else { return nil }
        let q = query.lowercased().replacingOccurrences(of: " ", with: "")
        var items: [MentionSuggestion] = []
        if q.isEmpty || "everyone".hasPrefix(q) {
            items.append(MentionSuggestion(id: "everyone", name: ChannelRouting.everyoneToken,
                                           subtitle: String(localized: "Each agent in this channel answers")))
        }
        for agent in members where q.isEmpty || agent.name.lowercased().replacingOccurrences(of: " ", with: "").hasPrefix(q) {
            items.append(MentionSuggestion(id: agent.id, name: agent.name,
                                           subtitle: agent.summary.isEmpty ? agent.title : agent.summary, agent: agent))
        }
        return items
    }

    /// The text after the last "@" when it starts a word and is still being typed.
    static func currentQuery(_ text: String) -> String? {
        guard let at = text.lastIndex(of: "@") else { return nil }
        if at > text.startIndex, !text[text.index(before: at)].isWhitespace { return nil }
        let rest = text[text.index(after: at)...]
        guard rest.count <= 30, !rest.contains("\n"), !rest.hasSuffix(" ") || rest.isEmpty else { return nil }
        return String(rest)
    }

    static func insert(_ name: String, into text: String) -> String {
        guard let at = text.lastIndex(of: "@") else { return text + "@\(name) " }
        return String(text[..<at]) + "@\(name) "
    }
}

struct MentionSuggestionList: View {
    let items: [MentionSuggestion]
    let highlighted: Int
    let pick: (MentionSuggestion) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                Button { pick(item) } label: {
                    HStack(spacing: 9) {
                        if let agent = item.agent {
                            AgentAvatar(name: agent.name, color: agent.color, size: 24)
                        } else {
                            Image(systemName: "person.3.fill").font(.system(size: 11)).foregroundStyle(Theme.accentText)
                                .frame(width: 24, height: 24)
                                .background(RoundedRectangle(cornerRadius: 7).fill(Theme.accent.opacity(0.15)))
                        }
                        Text(item.name).font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.text).fixedSize()
                        Text(item.subtitle).font(.system(size: 12)).foregroundStyle(Theme.muted).lineLimit(1)
                        Spacer(minLength: 6)
                        if item.agent != nil {
                            Text("Agent").font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.faint)
                        }
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 6)
                    .background(RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(index == highlighted ? Theme.cardRaised : .clear))
                    .contentShape(Rectangle())
                }
                .buttonStyle(CBPlainFocusStyle(radius: 7))
                .focusEffectDisabled()
                .accessibilityLabel("Mention \(item.name)")
            }
        }
        .padding(6)
        .background(RoundedRectangle(cornerRadius: Theme.menuRadius, style: .continuous).fill(Theme.panel))
        .overlay(RoundedRectangle(cornerRadius: Theme.menuRadius, style: .continuous).strokeBorder(Theme.lineStrong))
        .shadow(color: .black.opacity(0.35), radius: 14, y: 6)
        .padding(.bottom, 6)
    }
}

/// Mentions drawn as chips (the agent's avatar and name on an accent tint).
enum MentionText {
    /// True when the text mentions a member or Everyone (drawn as chips).
    static func hasMention(_ text: String, members: [Agent]) -> Bool {
        guard text.contains("@") else { return false }
        let lower = text.lowercased()
        return (members.map(\.name) + [ChannelRouting.everyoneToken]).contains { lower.contains("@" + $0.lowercased()) }
    }

    static func attributed(_ text: String, members: [Agent]) -> AttributedString {
        var result = AttributedString()
        var rest = Substring(text)
        while let at = rest.firstIndex(of: "@") {
            result += AttributedString(String(rest[..<at]))
            let after = rest[rest.index(after: at)...]
            let candidates: [(String, Agent?)] = members.sorted { $0.name.count > $1.name.count }.map { ($0.name, $0) }
                + [(ChannelRouting.everyoneToken, nil)]
            var matched = false
            for (name, agent) in candidates where after.lowercased().hasPrefix(name.lowercased()) {
                let end = after.index(after.startIndex, offsetBy: name.count)
                if end < after.endIndex, after[end].isLetter || after[end].isNumber { continue }
                var chip = AttributedString(" @\(agent?.name ?? ChannelRouting.everyoneToken) ")
                chip.foregroundColor = Theme.accentHover
                chip.backgroundColor = Theme.accent.opacity(0.16)
                chip.font = .system(size: 14, weight: .semibold)
                result += chip
                rest = after[end...]
                matched = true
                break
            }
            if !matched {
                result += AttributedString("@")
                rest = after
            }
        }
        result += AttributedString(String(rest))
        return result
    }
}
