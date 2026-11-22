import CrewbaseCore
import SwiftUI

/// Dock surfaces from the design: the edge tab and the quick-chat panel.
enum DockStyle {
    static let tabFill = Color(hex: 0x0A0B0D)
    static let tabRadius: CGFloat = 18
    static let avatarSize: CGFloat = 40
    static let panelRadius: CGFloat = 18
    /// Clear space on the tab's inner side, for the hover enlargement.
    static let innerInset: CGFloat = 4
}

// MARK: - Tab

/// The collapsed tab: the chats on the dock (max 6), chats with news after a divider, and "+", flush
/// with the screen (or window) edge and rounded only on the side that faces in. Sized to its contents
/// and to Dock Size. Hidden, it leaves a strip (with a teal wash while an agent asks), or nothing.
struct DockTabView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let dock: DockController

    var body: some View {
        let edge = model.dockSettings.edge
        let scale = CGFloat(model.dockSettings.sizeScale)
        if dock.stripOnly {
            DockStrip(wash: dock.strip == .wash, visible: dock.strip != .none, edge: edge, height: 220 * scale)
        } else {
            tab(edge: edge, scale: scale)
        }
    }

    private func tab(edge: DockEdge, scale: CGFloat) -> some View {
        let entries = model.dockEntries
        let avatar = DockStyle.avatarSize * scale
        return VStack(spacing: 10 * scale) {
            ForEach(entries.pinned) { entry in button(for: entry, size: avatar) }
            if !entries.extra.isEmpty {
                Rectangle().fill(Color.white.opacity(0.08)).frame(width: 22 * scale, height: 1)
                ForEach(entries.extra) { entry in button(for: entry, size: avatar) }
            }
            if !entries.pinned.isEmpty || !entries.extra.isEmpty {
                Rectangle().fill(Color.white.opacity(0.08)).frame(width: 22 * scale, height: 1)
            }
            DockPlusButton(selected: dock.isExpanded && dock.picking, size: avatar) { dock.tapPlus() }
        }
        .padding(.vertical, 12 * scale)
        .padding(.horizontal, 8 * scale)
        .background(tabShape(edge, scale: scale).fill(DockStyle.tabFill))
        .overlay(tabShape(edge, scale: scale).strokeBorder(Color.white.opacity(0.07), lineWidth: 1))
        .overlay(alignment: edge == .right ? .leading : .trailing) {
            // While hidden only this inner edge shows: the strip, washed teal while an agent asks.
            if dock.strip == .wash {
                DockWash(edge: edge).frame(width: 5).padding(.vertical, 14 * scale)
            }
        }
        .opacity(dock.isHidden && dock.strip == .none ? 0.02 : 1)
        .scaleEffect(dock.hovering && !reduceMotion ? 1.05 : 1, anchor: edge == .right ? .trailing : .leading)
        .animation(Theme.motion(reduceMotion), value: dock.hovering)
        // Room for the hover enlargement; the edge side stays flush.
        .padding(.vertical, 12)
        .padding(edge == .right ? .leading : .trailing, DockStyle.innerInset)
        .fixedSize()
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Crewbase Dock")
    }

    @ViewBuilder private func button(for entry: DockEntry, size: CGFloat) -> some View {
        switch entry {
        case .agent(let agent):
            DockAvatarButton(agent: agent, status: status(for: agent), size: size,
                             selected: dock.isExpanded && !dock.picking && dock.agentId == agent.id) {
                dock.tapAvatar(agent.id)
            }
        case .channel(let summary):
            DockChannelButton(summary: summary, status: status(for: summary), size: size) { dock.tapChannel(summary.id) }
        }
    }

    private func tabShape(_ edge: DockEdge, scale: CGFloat) -> UnevenRoundedRectangle {
        let r = DockStyle.tabRadius * scale
        return edge == .right
            ? UnevenRoundedRectangle(topLeadingRadius: r, bottomLeadingRadius: r, bottomTrailingRadius: 0,
                                     topTrailingRadius: 0, style: .continuous)
            : UnevenRoundedRectangle(topLeadingRadius: 0, bottomLeadingRadius: 0, bottomTrailingRadius: r,
                                     topTrailingRadius: r, style: .continuous)
    }

    private func status(for agent: Agent) -> DockAvatarButton.Status {
        if model.isAgentBusy(agent.id) { return .working }
        if model.unseenReplies[agent.id] != nil || model.needsYouTasks.contains(where: { $0.agentId == agent.id }) {
            return .replyWaiting
        }
        return .idle
    }

    private func status(for summary: ChannelSummary) -> DockAvatarButton.Status {
        if model.isChannelBusy(summary.id) { return .working }
        return summary.isUnread ? .replyWaiting : .idle
    }
}

/// The strip an in-window dock leaves while hidden: a thin bar on the window's edge.
private struct DockStrip: View {
    let wash: Bool
    let visible: Bool
    let edge: DockEdge
    let height: CGFloat

    var body: some View {
        ZStack {
            Rectangle().fill(DockStyle.tabFill.opacity(visible ? 0.9 : 0.02))
            if wash { DockWash(edge: edge) }
        }
        .frame(width: DockLayout.hiddenStrip + 1, height: height)
        .accessibilityLabel(wash ? "Crewbase Dock, an agent needs you" : "Crewbase Dock")
    }
}

/// The teal wash that runs up the strip while an agent asks something (static with Reduce Motion).
struct DockWash: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let edge: DockEdge

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: reduceMotion)) { context in
            let t = reduceMotion ? 0.5 : context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.8) / 1.8
            GeometryReader { proxy in
                let band = proxy.size.height * 0.55
                let y = proxy.size.height - (proxy.size.height + band) * t
                Rectangle()
                    .fill(Theme.accent.opacity(0.35))
                    .overlay(
                        LinearGradient(colors: [Theme.accent.opacity(0), Theme.accentHover, Theme.accent.opacity(0)],
                                       startPoint: .top, endPoint: .bottom)
                            .frame(height: band)
                            .offset(y: y)
                        , alignment: .top)
                    .clipShape(Capsule())
            }
        }
        .accessibilityHidden(true)
    }
}

struct DockAvatarButton: View {
    enum Status { case idle, working, replyWaiting }
    let agent: Agent
    let status: Status
    var size: CGFloat = DockStyle.avatarSize
    let selected: Bool
    let action: () -> Void
    @Environment(AppModel.self) private var model

    var body: some View {
        Button(action: action) {
            AgentAvatar(emoji: agent.avatar, color: agent.color, size: size,
                        spaceColor: model.spaceColor(for: agent))
                .overlay {
                    if selected {
                        RoundedRectangle(cornerRadius: size * 0.28 + 3, style: .continuous)
                            .strokeBorder(Theme.accent, lineWidth: 2)
                            .padding(-3)
                    }
                }
                .overlay(alignment: .topTrailing) { DockStatusDot(status: status) }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .help(agent.name)
        .accessibilityLabel(DockStatusDot.label(agent.name, status))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct DockChannelButton: View {
    let summary: ChannelSummary
    let status: DockAvatarButton.Status
    let size: CGFloat
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ChannelAvatarStack(members: summary.members, size: size)
                .overlay(alignment: .topTrailing) { DockStatusDot(status: status) }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .help(summary.channel.name)
        .accessibilityLabel(DockStatusDot.label(summary.channel.name, status))
    }
}

private struct DockStatusDot: View {
    let status: DockAvatarButton.Status

    static func label(_ name: String, _ status: DockAvatarButton.Status) -> String {
        switch status {
        case .working: String(localized: "\(name), working")
        case .replyWaiting: String(localized: "\(name), reply waiting")
        case .idle: name
        }
    }

    var body: some View {
        if status != .idle {
            CBStatusDot(status: status == .working ? .working : .done, size: 9)
                .overlay(Circle().strokeBorder(DockStyle.tabFill, lineWidth: 2).padding(-2))
                .offset(x: 3, y: -3)
        }
    }
}

/// Show Finished Work: agent, the first line of the result, Open.
struct DockFinishedCardView: View {
    @Environment(AppModel.self) private var model
    let dock: DockController

    var body: some View {
        Group {
            if let work = dock.finishedCard {
                HStack(spacing: 10) {
                    avatar(work)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 5) {
                            Image(systemName: "checkmark.circle.fill").font(.system(size: 11)).foregroundStyle(Theme.success)
                            Text(name(work)).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                        }
                        Text(FirstLine.of(work.text)).font(.system(size: 12)).foregroundStyle(Theme.muted).lineLimit(2)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    Button(String(localized: "Open")) { dock.openFinished() }
                        .buttonStyle(.cb(.secondary, .small))
                }
                .padding(.horizontal, 12)
                .frame(width: DockController.cardSize.width, height: DockController.cardSize.height)
                .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Theme.pane.opacity(0.98)))
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Theme.lineStrong))
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .accessibilityElement(children: .contain)
                .accessibilityLabel("\(name(work)) finished")
            }
        }
        .foregroundStyle(Theme.text)
    }

    private func name(_ work: FinishedWork) -> String {
        work.isChannel ? model.channel(id: work.chatId)?.channel.name ?? "" : model.agent(id: work.chatId)?.name ?? ""
    }

    @ViewBuilder private func avatar(_ work: FinishedWork) -> some View {
        if work.isChannel, let summary = model.channel(id: work.chatId) {
            ChannelAvatarStack(members: summary.members, size: 32)
        } else if let agent = model.agent(id: work.chatId) {
            AgentAvatar(emoji: agent.avatar, color: agent.color, size: 32, spaceColor: model.spaceColor(for: agent))
        }
    }
}

private struct DockPlusButton: View {
    let selected: Bool
    var size: CGFloat = DockStyle.avatarSize
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: "plus")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(selected || hovering ? Theme.text : Theme.muted)
                .frame(width: size, height: size)
                .background(RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
                    .fill(Color.white.opacity(selected || hovering ? 0.1 : 0.05)))
                .overlay(RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
                    .strokeBorder(selected ? Theme.accent : Color.white.opacity(0.1), lineWidth: selected ? 2 : 1))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .onHover { hovering = $0 }
        .help("New Chat")
        .accessibilityLabel("New Chat")
    }
}

// MARK: - Quick chat

/// The quick-chat panel beside the tab: header, the chat and the shared composer.
struct DockChatPanel: View {
    @Environment(AppModel.self) private var model
    let dock: DockController

    var body: some View {
        let agent = dock.agentId.flatMap { model.agent(id: $0) }
        VStack(spacing: 0) {
            if dock.picking || agent == nil {
                DockPickerHeader(dock: dock)
                CBDivider()
                DockAgentPicker(dock: dock)
            } else if let agent {
                DockChatHeader(dock: dock, agent: agent)
                CBDivider()
                DockConversation(dock: dock, agent: agent)
            }
        }
        .frame(width: DockController.panelSize.width, height: DockController.panelSize.height)
        .background(RoundedRectangle(cornerRadius: DockStyle.panelRadius, style: .continuous)
            .fill(Theme.pane.opacity(0.97)))
        .overlay(RoundedRectangle(cornerRadius: DockStyle.panelRadius, style: .continuous)
            .strokeBorder(Theme.lineStrong))
        .clipShape(RoundedRectangle(cornerRadius: DockStyle.panelRadius, style: .continuous))
        .foregroundStyle(Theme.text)
        .environment(\.compactChat, true)
    }
}

private struct DockChatHeader: View {
    @Environment(AppModel.self) private var model
    let dock: DockController
    let agent: Agent
    @State private var threads: [ChatThread] = []

    var body: some View {
        HStack(spacing: 10) {
            AgentAvatar(emoji: agent.avatar, color: agent.color, size: 32, spaceColor: model.spaceColor(for: agent))
            VStack(alignment: .leading, spacing: 1) {
                Text(agent.name).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                Text(subtitle).font(.system(size: 12)).foregroundStyle(Theme.muted).lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button { dock.newChat() } label: { Image(systemName: "square.and.pencil") }
                .buttonStyle(CBIconButtonStyle(size: 30))
                .help("New Chat")
                .accessibilityLabel("New Chat")
            Button { dock.openInCrewbase() } label: { Image(systemName: "arrow.up.forward.app") }
                .buttonStyle(CBIconButtonStyle(size: 30))
                .help("Open in Crewbase")
                .accessibilityLabel("Open in Crewbase")
        }
        .padding(.horizontal, 14)
        .frame(height: 58)
        .task(id: agent.id) { await observeThreads() }
    }

    private var subtitle: String {
        let modelName = agent.provider.info.shortModelName(agent.model)
        let title = threads.first { $0.id == dock.threadId }?.title
        guard dock.threadId != nil, let title, title != ChatThread.defaultTitle else {
            return String(localized: "New Chat · \(modelName)")
        }
        return "\(title) · \(modelName)"
    }

    private func observeThreads() async {
        guard let db = model.database else { return }
        do {
            for try await value in db.observeThreads(agentId: agent.id) { threads = value }
        } catch {}
    }
}

private struct DockConversation: View {
    @Environment(AppModel.self) private var model
    let dock: DockController
    let agent: Agent
    @State private var messages: [ChatMessage] = []

    var body: some View {
        @Bindable var dock = dock
        VStack(spacing: 0) {
            MessagesList(agent: agent, messages: messages)
            if let notice = dock.notice {
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.accentText)
                    Text(notice).foregroundStyle(Theme.muted).lineLimit(2)
                }
                .font(.system(size: 12))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
                .padding(.bottom, 6)
            }
            Composer(agent: agent, text: $dock.draft, config: ComposerConfig(
                threadId: dock.threadId, focusToken: dock.focusToken, error: dock.error, compact: true,
                allowsAttachments: false,
                helper: String(localized: "Return sends · ⌘Return runs it as a background task"),
                send: { dock.send($0) }, sendInBackground: { dock.sendInBackground($0) }, stop: { dock.stop() }))
        }
        .task(id: dock.threadId) { await observe(dock.threadId) }
    }

    private func observe(_ threadId: String?) async {
        messages = []
        guard let db = model.database, let threadId else { return }
        do {
            for try await value in db.observeMessages(threadId: threadId) { messages = value }
        } catch {}
    }
}

private struct DockPickerHeader: View {
    @Environment(AppModel.self) private var model
    let dock: DockController

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "square.and.pencil")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Theme.accentText)
                .frame(width: 32, height: 32)
                .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Theme.accent.opacity(0.12)))
            VStack(alignment: .leading, spacing: 1) {
                Text("New Chat").font(.system(size: 14, weight: .semibold))
                Text(scopeName).font(.system(size: 12)).foregroundStyle(Theme.muted).lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 14)
        .frame(height: 58)
    }

    private var scopeName: String {
        switch model.spaceFilter {
        case .all: String(localized: "All Agents")
        case .personal: String(localized: "Personal")
        case .space(let id): model.space(id: id)?.name ?? String(localized: "All Agents")
        }
    }
}

/// "+": pick an agent (from the agents list's current space filter) to start a new chat with.
private struct DockAgentPicker: View {
    @Environment(AppModel.self) private var model
    let dock: DockController

    var body: some View {
        let agents = model.dockPickerAgents
        if agents.isEmpty {
            BrandEmptyState(title: String(localized: "No Agents Here"),
                            message: String(localized: "This space has no agents yet. Create one in Crewbase."),
                            markSize: 40)
                .frame(maxHeight: .infinity)
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    CBSectionLabel(String(localized: "Choose an Agent"), narrow: true)
                        .padding(.horizontal, 10)
                        .padding(.bottom, 4)
                    ForEach(agents) { agent in
                        DockPickerRow(agent: agent) { dock.startNewChat(agentId: agent.id) }
                    }
                }
                .padding(10)
            }
        }
    }
}

private struct DockPickerRow: View {
    @Environment(AppModel.self) private var model
    let agent: Agent
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                AgentAvatar(emoji: agent.avatar, color: agent.color, size: 30, spaceColor: model.spaceColor(for: agent))
                VStack(alignment: .leading, spacing: 1) {
                    Text(agent.name).font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.text).lineLimit(1)
                    Text(detail).font(.system(size: 11.5)).foregroundStyle(Theme.faint).lineLimit(1)
                }
                Spacer(minLength: 6)
                if model.isAgentBusy(agent.id) { CBStatusDot(status: .working, size: 8) }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(hovering ? Theme.cardRaised : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .onHover { hovering = $0 }
        .accessibilityLabel("New chat with \(agent.name)")
    }

    private var detail: String {
        let space = model.space(for: agent)?.name ?? String(localized: "Personal")
        let title = agent.title.isEmpty ? agent.provider.info.shortModelName(agent.model) : agent.title
        return "\(title) · \(space)"
    }
}
