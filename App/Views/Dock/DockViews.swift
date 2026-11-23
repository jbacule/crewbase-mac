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
                DockWash(edge: edge).frame(width: DockLayout.hiddenStrip).padding(.vertical, 14 * scale)
            } else if dock.isHidden, dock.strip == .plain {
                // A light handle, so the hidden dock reads on dark screens too.
                Capsule().fill(Color.white.opacity(0.32)).frame(width: 3).padding(.vertical, 18 * scale)
                    .padding(edge == .right ? .leading : .trailing, 1)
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
                             selected: dock.shownAgentId == agent.id) {
                dock.tapAvatar(agent.id)
            }
        case .channel(let summary):
            DockChannelButton(summary: summary, status: status(for: summary), size: size,
                              selected: dock.shownChannelId == summary.id) { dock.tapChannel(summary.id) }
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
        if model.unseenReplies[agent.id] != nil || model.needsYouTasks.contains(where: { $0.agentId == agent.id })
            || model.commandPrompts.contains(where: { $0.agentId == agent.id }) {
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
/// Core Animation drives the sweep in the render server: a SwiftUI timeline redrew the strip 30 times a
/// second and cost the app about 9% CPU for as long as an agent waited (PRD 7.17).
struct DockWash: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let edge: DockEdge

    var body: some View {
        DockWashLayer(animated: !reduceMotion)
            .clipShape(Capsule())
            .accessibilityHidden(true)
    }
}

private struct DockWashLayer: NSViewRepresentable {
    let animated: Bool

    func makeNSView(context: Context) -> WashView { WashView() }

    func updateNSView(_ view: WashView, context: Context) {
        view.animated = animated
    }

    final class WashView: NSView {
        private let band = CAGradientLayer()
        var animated = true {
            didSet { if animated != oldValue { restart() } }
        }

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            layer?.backgroundColor = NSColor(red: 0x2D / 255, green: 0xD4 / 255, blue: 0xBF / 255, alpha: 0.6).cgColor
            let clear = NSColor(red: 0x2D / 255, green: 0xD4 / 255, blue: 0xBF / 255, alpha: 0).cgColor
            band.colors = [clear, NSColor(red: 0x5E / 255, green: 0xEA / 255, blue: 0xD4 / 255, alpha: 1).cgColor, clear]
            band.startPoint = CGPoint(x: 0.5, y: 0)
            band.endPoint = CGPoint(x: 0.5, y: 1)
            layer?.addSublayer(band)
        }

        required init?(coder: NSCoder) { nil }

        override func layout() {
            super.layout()
            restart()
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            restart()
        }

        /// One band, 55% of the strip, sweeping bottom to top every 1.8 seconds (centered when still).
        private func restart() {
            let height = bounds.height
            let bandHeight = height * 0.55
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            band.removeAllAnimations()
            band.bounds = CGRect(x: 0, y: 0, width: bounds.width, height: bandHeight)
            band.position = CGPoint(x: bounds.midX, y: bounds.midY)
            CATransaction.commit()
            guard animated, window != nil, height > 0 else { return }
            let sweep = CABasicAnimation(keyPath: "position.y")
            // AppKit layers are bottom-up: from below the strip to above it.
            sweep.fromValue = -bandHeight / 2
            sweep.toValue = height + bandHeight / 2
            sweep.duration = 1.8
            sweep.repeatCount = .infinity
            band.add(sweep, forKey: "sweep")
        }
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

    private var planStep: String? { status == .working ? model.currentPlanStep(agentId: agent.id) : nil }

    var body: some View {
        Button(action: action) {
            AgentAvatar(name: agent.name, color: agent.color, size: size,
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
        .help(planStep.map { "\(agent.name) · \($0)" } ?? agent.name)
        .accessibilityLabel(DockStatusDot.label(agent.name, status) + (planStep.map { ", \($0)" } ?? ""))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct DockChannelButton: View {
    let summary: ChannelSummary
    let status: DockAvatarButton.Status
    let size: CGFloat
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ChannelAvatarStack(members: summary.members, size: size)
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
        .help(summary.channel.name)
        .accessibilityLabel(DockStatusDot.label(summary.channel.name, status))
        .accessibilityAddTraits(selected ? .isSelected : [])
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
            AgentAvatar(name: agent.name, color: agent.color, size: 32, spaceColor: model.spaceColor(for: agent))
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

/// The quick-chat panel beside the tab: header, the chat (an agent's or a channel's) and the shared composer.
struct DockChatPanel: View {
    @Environment(AppModel.self) private var model
    let dock: DockController

    var body: some View {
        let agent = dock.agentId.flatMap { model.agent(id: $0) }
        let channel = dock.channelId.flatMap { model.channel(id: $0) }
        VStack(spacing: 0) {
            if !dock.picking, let channel {
                DockChannelHeader(dock: dock, summary: channel)
                CBDivider()
                DockChannelConversation(dock: dock, summary: channel)
            } else if !dock.picking, dock.channelId == nil, let agent {
                DockChatHeader(dock: dock, agent: agent)
                CBDivider()
                DockConversation(dock: dock, agent: agent)
            } else {
                DockPickerHeader(dock: dock)
                CBDivider()
                DockAgentPicker(dock: dock)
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

/// New Chat and Open in Crewbase, shared by the agent and channel headers.
private struct DockHeaderButtons: View {
    let newChatLabel: String
    let newChat: () -> Void
    let openInCrewbase: () -> Void

    var body: some View {
        Button(action: newChat) { Image(systemName: "square.and.pencil") }
            .buttonStyle(CBIconButtonStyle(size: 30))
            .help(newChatLabel)
            .accessibilityLabel(newChatLabel)
        Button(action: openInCrewbase) { Image(systemName: "arrow.up.forward.app") }
            .buttonStyle(CBIconButtonStyle(size: 30))
            .help("Open in Crewbase")
            .accessibilityLabel("Open in Crewbase")
    }
}

private struct DockChatHeader: View {
    @Environment(AppModel.self) private var model
    let dock: DockController
    let agent: Agent
    @State private var threads: [ChatThread] = []

    var body: some View {
        HStack(spacing: 10) {
            AgentAvatar(name: agent.name, color: agent.color, size: 32, spaceColor: model.spaceColor(for: agent))
            VStack(alignment: .leading, spacing: 1) {
                Text(agent.name).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                Text(subtitle).font(.system(size: 12)).foregroundStyle(Theme.muted).lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            DockHeaderButtons(newChatLabel: String(localized: "New Chat"), newChat: { dock.newChat() },
                              openInCrewbase: { dock.openInCrewbase() })
        }
        .padding(.horizontal, 14)
        .frame(height: 58)
        .task(id: agent.id) { await observeThreads() }
    }

    private var subtitle: String {
        let modelName = agent.provider.info.shortModelName(agent.model)
        // Thread titles come from the first message: show them as plain text, not Markdown.
        let title = threads.first { $0.id == dock.threadId }.map { PlainPreview.of($0.title, limit: 80) }
        guard dock.threadId != nil, let title, !title.isEmpty, title != ChatThread.defaultTitle else {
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
    @State private var extras = ThreadExtras()
    @State private var dropTargeted = false

    var body: some View {
        @Bindable var dock = dock
        VStack(spacing: 0) {
            MessagesList(agent: agent, messages: messages, extras: extras)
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
            Composer(agent: agent, text: $dock.draft, config: config)
        }
        .overlay {
            if dropTargeted {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Theme.accent, style: StrokeStyle(lineWidth: 2, dash: [6, 5]))
                    .background(Theme.accent.opacity(0.06))
                    .overlay(Text("Drop to attach").font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.accentText))
                    .padding(8)
                    .allowsHitTesting(false)
            }
        }
        // Drop files to attach them, as in the main window (PRD 7.17).
        .dropDestination(for: URL.self) { urls, _ in
            let files = urls.filter(\.isFileURL)
            guard !files.isEmpty else { return false }
            model.attach(files, agentId: agent.id)
            return true
        } isTargeted: { dropTargeted = $0 }
        .task(id: dock.threadId) { await observe(dock.threadId) }
        .task(id: dock.threadId) { await observeExtras(dock.threadId) }
    }

    /// The main chat's composer, narrowed: attachments and paste, Queue or Steer while a reply runs, ⌘Return
    /// for a background task, and Esc to close the dock (PRD 7.17).
    private var config: ComposerConfig {
        var config = ComposerConfig(
            threadId: dock.threadId, focusToken: dock.focusToken, error: dock.error, compact: true,
            helper: String(localized: "Return sends · ⌘Return runs it as a background task"),
            send: { dock.send($0) }, sendInBackground: { dock.sendInBackground($0) }, stop: { dock.stop() })
        config.sendsWhileBusy = true
        config.busyHelper = agent.whileWorking.resolved(appDefault: model.whileWorkingDefault) == .steer
            ? String(localized: "Return stops this reply and sends your message now.")
            : String(localized: "Return queues your message until this reply is done.")
        config.nextPromptKey = dock.threadId.map(NextPromptKey.thread)
        if let threadId = dock.threadId {
            config.queued = model.queuedMessages[threadId] ?? []
            config.removeQueued = { model.removeQueued(threadId: threadId, at: $0) }
        }
        config.onCancel = {
            dock.collapse()
            return true
        }
        return config
    }

    private func observe(_ threadId: String?) async {
        messages = []
        guard let db = model.database, let threadId else { return }
        do {
            for try await value in db.observeMessages(threadId: threadId) { messages = value }
        } catch {}
    }

    private func observeExtras(_ threadId: String?) async {
        extras = ThreadExtras()
        guard let db = model.database, let threadId else { return }
        do {
            for try await value in db.observeThreadExtras(threadId: threadId) { extras = value }
        } catch {}
    }
}

// MARK: Channel quick chat

private struct DockChannelHeader: View {
    @Environment(AppModel.self) private var model
    let dock: DockController
    let summary: ChannelSummary

    var body: some View {
        HStack(spacing: 10) {
            ChannelAvatarStack(members: summary.members, size: 32)
            VStack(alignment: .leading, spacing: 1) {
                Text(summary.channel.name).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                Text(summary.members.map(\.name).joined(separator: ", "))
                    .font(.system(size: 12)).foregroundStyle(Theme.muted).lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            DockHeaderButtons(newChatLabel: String(localized: "New Conversation"),
                              newChat: { try? model.database?.startNewChannelConversation(channelId: summary.id) },
                              openInCrewbase: { dock.openInCrewbase() })
        }
        .padding(.horizontal, 14)
        .frame(height: 58)
    }
}

/// A channel in the quick chat: its messages, members at work, @ suggestions, the Reply bar and a composer
/// (PRD 7.17). Background tasks and attachments stay agent-only, as in the main window's channel.
private struct DockChannelConversation: View {
    @Environment(AppModel.self) private var model
    let dock: DockController
    let summary: ChannelSummary
    @State private var messages: [ChannelMessage] = []
    @State private var highlighted = 0

    var body: some View {
        @Bindable var dock = dock
        let suggestions = MentionSuggestions.list(for: dock.draft, members: summary.members)
        VStack(spacing: 0) {
            ChannelMessagesList(summary: summary, messages: messages)
            if summary.members.count < Channel.memberRange.lowerBound {
                Text("Add members in Crewbase to chat here.")
                    .font(.system(size: 12.5)).foregroundStyle(Theme.muted)
                    .padding(14)
            } else {
                VStack(spacing: 0) {
                    if let suggestions, !suggestions.isEmpty {
                        MentionSuggestionList(items: suggestions, highlighted: min(highlighted, suggestions.count - 1)) {
                            accept($0)
                        }
                        .padding(.horizontal, 12)
                    }
                    if let reply = model.channelReplyTo[summary.id] {
                        ReplyBar(reply: reply) { model.channelReplyTo[summary.id] = nil }
                            .padding(.horizontal, 12)
                    }
                    Composer(name: summary.channel.name, attachmentKey: nil, text: $dock.draft, config: config(suggestions))
                }
            }
        }
        .onChange(of: dock.draft) { highlighted = 0 }
        .task(id: summary.id) { await observe() }
    }

    private func config(_ suggestions: [MentionSuggestion]?) -> ComposerConfig {
        var config = ComposerConfig(
            threadId: nil, focusToken: dock.focusToken, error: model.channelError, compact: true,
            allowsAttachments: false,
            helper: String(localized: "Return sends · @Name asks one member"),
            send: { dock.send($0) }, stop: { dock.stop() },
            placeholder: model.channelReplyTo[summary.id] != nil ? String(localized: "Reply…")
                : String(localized: "Message \(summary.channel.name)"),
            busy: model.isChannelBusy(summary.id),
            onTab: {
                guard let list = MentionSuggestions.list(for: dock.draft, members: summary.members), !list.isEmpty else {
                    return false
                }
                accept(list[min(highlighted, list.count - 1)])
                return true
            },
            onArrow: { up in
                guard let list = MentionSuggestions.list(for: dock.draft, members: summary.members), !list.isEmpty else {
                    return false
                }
                highlighted = (min(highlighted, list.count - 1) + (up ? list.count - 1 : 1)) % list.count
                return true
            })
        config.nextPromptKey = NextPromptKey.channel(summary.id)
        config.onCancel = {
            dock.collapse()
            return true
        }
        return config
    }

    private func accept(_ item: MentionSuggestion) {
        dock.draft = MentionSuggestions.insert(item.name, into: dock.draft)
        highlighted = 0
        dock.focusToken += 1
    }

    private func observe() async {
        guard let db = model.database else { return }
        messages = []
        do {
            for try await value in db.observeChannelMessages(channelId: summary.id) {
                messages = value
                // Read while the dock shows it.
                if dock.shownChannelId == summary.id { try? db.markChannelRead(id: summary.id) }
            }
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
                AgentAvatar(name: agent.name, color: agent.color, size: 30, spaceColor: model.spaceColor(for: agent))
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
