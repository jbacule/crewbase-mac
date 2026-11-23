import CrewbaseCore
import MarkdownUI
import SwiftUI

private struct CompactChatKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// True inside the dock's quick-chat panel: tighter margins for a narrow column.
    var compactChat: Bool {
        get { self[CompactChatKey.self] }
        set { self[CompactChatKey.self] = newValue }
    }
}

struct MessagesList: View {
    @Environment(AppModel.self) private var model
    @Environment(\.compactChat) private var compact
    let agent: Agent
    let messages: [ChatMessage]
    /// Shows a "NEW" divider above the first reply after this time.
    var newAfter: Int64?
    /// Reactions, pins and attached files. The dock's quick chat (compact) shows them without the hover
    /// actions.
    var extras: ThreadExtras?

    /// The first reply after `newAfter`, which gets the "NEW" divider.
    private var firstNew: String? {
        newAfter.flatMap { after in messages.first { $0.role == .assistant && $0.createdAt > after }?.id }
    }

    private var liveLength: Int {
        messages.last.flatMap { model.live[$0.id]?.text.count } ?? 0
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                // A plain VStack: a LazyVStack with a bottom scroll anchor draws nothing when a chat is shorter
                // than the window (empty and short threads came up blank).
                VStack(alignment: .leading, spacing: 18) {
                    if messages.isEmpty {
                        ChatHello(agent: agent)
                    }
                    ForEach(messages) { message in
                        if message.id == firstNew { NewDivider() }
                        Group {
                            switch message.role {
                            case .user:
                                if message.meta.kind == .reaction {
                                    ReactionNoteLine(message: message)
                                } else {
                                    UserBubble(message: message, agent: agent, chatColor: agent.chatColor, extras: extras)
                                }
                            case .assistant:
                                AgentReply(message: message, live: message.isStreaming ? model.live[message.id] : nil,
                                           agent: agent, extras: extras)
                            case .system: ChatDivider(text: message.content)
                            }
                        }
                        .id(message.id)
                    }
                    if !compact, let last = messages.last, last.role == .assistant, !last.isStreaming,
                       let thread = model.codingThread(last.threadId) {
                        CodingChangesCard(thread: thread, token: last.id)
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
            .onChange(of: liveLength) { proxy.scrollTo("bottom", anchor: .bottom) }
            .onChange(of: messages.last?.content.count) { proxy.scrollTo("bottom", anchor: .bottom) }
            .onChange(of: model.scrollTarget?.token) {
                guard let id = model.scrollTarget?.messageId else { return }
                proxy.scrollTo(id, anchor: model.scrollAnchor)
            }
        }
    }
}

/// The note a reaction sent ("Reacted 👍 to: …"), drawn small on the right instead of as a bubble.
struct ReactionNoteLine: View {
    let message: ChatMessage

    var body: some View {
        HStack(spacing: 6) {
            Spacer(minLength: 80)
            Image(systemName: "face.smiling").font(.system(size: 10.5))
            Text(message.content).lineLimit(1).truncationMode(.tail)
            Text("· \(ThreadTime.string(message.createdAt))").fixedSize()
        }
        .font(.system(size: 12))
        .foregroundStyle(Theme.faint)
        .accessibilityElement(children: .combine)
    }
}

/// A thin "NEW" line above the first reply that arrived while the chat was away.
struct NewDivider: View {
    var body: some View {
        HStack(spacing: 8) {
            Rectangle().fill(Theme.accent.opacity(0.5)).frame(height: 1)
            Text("NEW").font(.system(size: 10, weight: .bold)).tracking(0.6).foregroundStyle(Theme.accentText)
            Rectangle().fill(Theme.accent.opacity(0.5)).frame(height: 1)
        }
        .accessibilityLabel("New messages")
    }
}

private struct ChatHello: View {
    let agent: Agent
    @Environment(\.compactChat) private var compact

    var body: some View {
        VStack(spacing: 10) {
            AgentAvatar(name: agent.name, color: agent.color, size: compact ? 44 : 56)
            Text("\(agent.name) is ready.").font(compact ? .title3.weight(.semibold) : .title2.weight(.semibold))
            Text(agent.summary.isEmpty ? (agent.title.isEmpty ? String(localized: "Ask anything, or hand off a job.") : agent.title) : agent.summary)
                .foregroundStyle(Theme.muted)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, compact ? 40 : 80)
    }
}

/// A centered line in the chat: New Chat, or a new chat the agent started itself.
struct ChatDivider: View {
    let text: String

    var body: some View {
        HStack(spacing: 10) {
            Rectangle().fill(Theme.line).frame(height: 1)
            Text(text).font(.system(size: 11.5, weight: .medium)).foregroundStyle(Theme.faint)
                .lineLimit(1)
                .fixedSize()
            Rectangle().fill(Theme.line).frame(height: 1)
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }
}

private struct UserBubble: View {
    @Environment(AppModel.self) private var model
    let message: ChatMessage
    let agent: Agent
    /// The agent's Chat Color; nil uses the default bubble.
    var chatColor: String?
    var extras: ThreadExtras?
    @Environment(\.compactChat) private var compact
    @State private var hovering = false

    private var fill: Color { chatColor.map { Color(hexString: $0) } ?? Theme.userBubble }
    private var border: Color { chatColor.map { Color(hexString: $0).opacity(0.9) } ?? Theme.userBubbleBorder }
    private var textColor: Color { chatColor.map { Color(hexString: ChatColor.textColor(on: $0)) } ?? Theme.text }

    private var files: [URL] {
        (message.meta.attachments ?? []).map { URL(fileURLWithPath: agent.workspaceDir).appendingPathComponent($0) }
    }

    var body: some View {
        VStack(alignment: .trailing, spacing: 6) {
            let images = files.filter { AttachmentKind.of($0.path) == .image }
            if !images.isEmpty {
                HStack(spacing: 6) {
                    Spacer(minLength: 80)
                    ForEach(images, id: \.self) { SentImageView(url: $0, workspace: agent.workspaceDir) }
                }
            }
            bubble
            if let extras {
                HStack(spacing: 6) {
                    Spacer(minLength: 0)
                    ReactionBadges(message: message, agent: agent, summary: extras.summary(for: message.id))
                    if extras.isPinned(message.id) { PinMark() }
                    if !compact { MessageActionBar(message: message, agent: agent, extras: extras, visible: hovering) }
                }
                .frame(height: compact ? nil : 24)
            }
        }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
    }

    private var bubble: some View {
        HStack {
            Spacer(minLength: compact ? 36 : 80)
            VStack(alignment: .leading, spacing: 7) {
                if let reply = message.meta.replyTo { ReplyQuote(ref: reply, textColor: textColor.opacity(0.75)) }
                // Images show above the bubble; only other files get a chip (PRD 7.25).
                let others = files.filter { AttachmentKind.of($0.path) != .image }
                if !others.isEmpty {
                    FlowRow(spacing: 5) {
                        ForEach(others, id: \.self) { url in
                            FileChip(name: url.lastPathComponent,
                                     symbol: AttachmentKind.of(url.path) == .image ? "photo" : "doc",
                                     size: Self.size(url))
                        }
                    }
                }
                RichMarkdownView(text: message.content,
                                 context: RichContext(workspace: agent.workspaceDir,
                                                      shared: model.database?.paths.sharedDir.path,
                                                      textColor: textColor))
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .background(
                UnevenRoundedRectangle(topLeadingRadius: Theme.bubbleRadius, bottomLeadingRadius: Theme.bubbleRadius,
                                       bottomTrailingRadius: Theme.bubbleTailRadius, topTrailingRadius: Theme.bubbleRadius,
                                       style: .continuous)
                    .fill(fill)
            )
            .overlay(
                UnevenRoundedRectangle(topLeadingRadius: Theme.bubbleRadius, bottomLeadingRadius: Theme.bubbleRadius,
                                       bottomTrailingRadius: Theme.bubbleTailRadius, topTrailingRadius: Theme.bubbleRadius,
                                       style: .continuous)
                    .strokeBorder(border)
            )
        }
    }

    static func size(_ url: URL) -> Int64? {
        ((try? FileManager.default.attributesOfItem(atPath: url.path)[.size]) as? NSNumber)?.int64Value
    }
}

/// A small pin after a pinned message's actions.
struct PinMark: View {
    var body: some View {
        Image(systemName: "pin.fill").font(.system(size: 10)).foregroundStyle(Theme.accentText)
            .help("Pinned")
            .accessibilityLabel("Pinned")
    }
}

struct AgentReply: View {
    @Environment(AppModel.self) private var model
    let message: ChatMessage
    let live: LiveReply?
    var agent: Agent?
    var extras: ThreadExtras?
    @Environment(\.compactChat) private var compact
    @State private var hovering = false

    private var text: String {
        if let live, live.text.count >= message.content.count { return live.text }
        return message.content
    }

    private var steps: [Step] {
        let stored = message.meta.steps ?? []
        if let live, live.steps.count > stored.count { return live.steps }
        return stored
    }

    private var plan: [PlanItem] {
        live?.plan ?? message.meta.plan ?? []
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if !plan.isEmpty {
                PlanCard(items: plan, working: message.isStreaming)
            }
            if !text.isEmpty {
                RichMarkdownView(text: text, context: RichContext(workspace: agent?.workspaceDir,
                                                                  shared: model.database?.paths.sharedDir.path,
                                                                  streaming: message.isStreaming))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(
                        UnevenRoundedRectangle(topLeadingRadius: Theme.bubbleRadius, bottomLeadingRadius: Theme.bubbleTailRadius,
                                               bottomTrailingRadius: Theme.bubbleRadius, topTrailingRadius: Theme.bubbleRadius,
                                               style: .continuous)
                            .fill(Theme.card)
                    )
                    .overlay(
                        UnevenRoundedRectangle(topLeadingRadius: Theme.bubbleRadius, bottomLeadingRadius: Theme.bubbleTailRadius,
                                               bottomTrailingRadius: Theme.bubbleRadius, topTrailingRadius: Theme.bubbleRadius,
                                               style: .continuous)
                            .strokeBorder(Theme.line)
                    )
            } else if message.isStreaming {
                TypingIndicator()
            }
            if let agent, let files = extras?.attachments[message.id], !files.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(files) { AgentFileView(attachment: $0, agentId: agent.id) }
                }
                .padding(.leading, 4)
            }
            if let prompt = model.computerAllowPrompts[message.id] {
                ComputerAllowCard(prompt: prompt)
            }
            ForEach(model.commandPrompts.filter { $0.messageId == message.id }) { request in
                CommandAllowCard(request: request)
            }
            if let notice = message.meta.limit, notice.choice == nil, !message.isStreaming {
                LimitCard(message: message, notice: notice)
            } else if let error = message.meta.error, !error.isEmpty {
                if let choice = message.meta.limit?.choice, !choice.isEmpty {
                    SwitchedNote(text: String(localized: "\(message.meta.limit.map { $0.provider.info.shortModelName($0.model) } ?? "") hit its limit · Continued on \(choice)"),
                                 color: Theme.muted)
                } else {
                    RunErrorCard(message: message, error: error)
                }
            }
            if let switched = message.meta.switchedTo, !switched.isEmpty, message.meta.error == nil {
                SwitchedNote(text: String(localized: "Switched to \(switched)"))
            }
            HStack(spacing: 10) {
                StepsDisclosure(steps: steps, working: message.isStreaming,
                                duration: message.isStreaming ? nil : message.meta.durationMs)
                if !message.isStreaming {
                    Text(footer)
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.faint)
                        .lineLimit(1)
                }
                // After the footer, so the hidden bar leaves no gap before it.
                if let agent, let extras, !message.isStreaming, !compact {
                    MessageActionBar(message: message, agent: agent, extras: extras, visible: hovering)
                        .padding(.leading, -6)
                }
                Spacer(minLength: 0)
                if let agent, let extras {
                    if extras.isPinned(message.id) { PinMark() }
                    ReactionBadges(message: message, agent: agent, summary: extras.summary(for: message.id))
                }
            }
            .padding(.horizontal, 4)
            .frame(minHeight: extras == nil || compact ? nil : 24)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.trailing, compact ? 20 : 60)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
    }

    private var footer: String {
        var parts = [RelativeTime.string(fromMillis: message.createdAt)]
        // With steps, the duration shows in "N steps · 4s ›".
        if let ms = message.meta.durationMs, steps.isEmpty { parts.append(RelativeTime.duration(ms: ms)) }
        if let model = message.meta.model {
            parts.append(message.meta.provider?.info.modelName(model) ?? model)
        }
        if message.meta.status == .stopped { parts.append(String(localized: "Stopped")) }
        return parts.joined(separator: " · ")
    }
}

/// "Switched to <model>" under a reply that continued on a backup model.
struct SwitchedNote: View {
    let text: String
    var color: Color = Theme.accentText

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: "arrow.triangle.swap").font(.system(size: 10, weight: .semibold))
            Text(text).font(.system(size: 11.5, weight: .medium)).lineLimit(1)
        }
        .foregroundStyle(color)
        .padding(.horizontal, 4)
        .accessibilityElement(children: .combine)
    }
}

/// "<model> hit its 5-hour limit": one button per available backup, and Cancel (PRD 7.3.4).
struct LimitCard: View {
    @Environment(AppModel.self) private var model
    let message: ChatMessage
    let notice: LimitNotice

    var body: some View {
        let name = notice.provider.info.shortModelName(notice.model)
        VStack(alignment: .leading, spacing: 4) {
            Text("\(name) hit its \(notice.windowLabel)").font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Theme.text)
            Text(subtitle).font(.system(size: 12)).foregroundStyle(Theme.muted)
                .padding(.bottom, 6)
            FlowRow(spacing: 6) {
                ForEach(Array(notice.options.enumerated()), id: \.offset) { _, option in
                    Button(model.backupLabel(option, includeAccount: option.accountId != nil)) {
                        guard let agentId = model.agentId(forThread: message.threadId) else { return }
                        model.continueOnBackup(messageId: message.id, threadId: message.threadId, agentId: agentId,
                                               option: option)
                    }
                    .buttonStyle(.cb(.secondary, .small))
                    .lineLimit(1)
                }
                Button(String(localized: "Cancel")) {
                    model.dismissLimitCard(messageId: message.id, threadId: message.threadId)
                }
                .buttonStyle(CBLinkButtonStyle(color: Theme.muted))
                .padding(.horizontal, 6)
                .frame(height: 30)
            }
        }
        .padding(12)
        .frame(maxWidth: 460, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous).fill(Theme.card))
        .overlay(RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous).strokeBorder(Theme.lineStrong))
        .accessibilityElement(children: .contain)
    }

    private var subtitle: String {
        guard let resetsAt = notice.resetsAt else { return String(localized: "Continue on another model?") }
        let seconds = max(0, Double(resetsAt) - Date().timeIntervalSince1970)
        let minutes = Int((seconds / 60).rounded(.up))
        let span = minutes >= 60 ? "\(minutes / 60)h \(minutes % 60)m" : "\(minutes)m"
        return String(localized: "Resets in \(span). Continue on another model?")
    }
}

/// Lays buttons out in rows, wrapping when they don't fit.
struct FlowRow: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, row: CGFloat = 0, widest: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width {
                y += row + spacing
                x = 0
                row = 0
            }
            x += size.width + spacing
            row = max(row, size.height)
            widest = max(widest, x - spacing)
        }
        return CGSize(width: min(widest, width), height: y + row)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, row: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > bounds.minX, x + size.width > bounds.maxX {
                y += row + spacing
                x = bounds.minX
                row = 0
            }
            view.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            row = max(row, size.height)
        }
    }
}

/// A failed run: one short line, with the CLI's stderr tail under "Show Details".
struct RunErrorCard: View {
    let message: ChatMessage
    let error: String
    @State private var open = false

    /// Older messages stored the raw stderr tail as the error; summarize those here.
    private var summary: String {
        if message.meta.errorDetail != nil || (!error.contains("\n") && error.count <= RunErrorSummary.maxLength) {
            return error
        }
        return RunErrorSummary.summarize(provider: message.meta.provider ?? .claude, error: error)
    }

    private var detail: String? {
        if let detail = message.meta.errorDetail, !detail.isEmpty { return detail }
        return summary == error ? nil : error
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.error)
                Text(summary)
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.text)
                    .lineLimit(2)
                    .textSelection(.enabled)
                Spacer(minLength: 6)
                if detail != nil {
                    Button {
                        Theme.animate { open.toggle() }
                    } label: {
                        HStack(spacing: 4) {
                            Text(open ? "Hide Details" : "Show Details")
                            Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold))
                                .rotationEffect(.degrees(open ? 180 : 0))
                        }
                    }
                    .buttonStyle(CBLinkButtonStyle())
                }
            }
            if open, let detail {
                ScrollView {
                    Text(detail)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(Theme.muted)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10)
                }
                .frame(maxHeight: 220)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.ground))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Theme.line))
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous).fill(Theme.error.opacity(0.08)))
        .overlay(RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous).strokeBorder(Theme.error.opacity(0.35)))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Error: \(summary)")
    }
}

struct StepsDisclosure: View {
    let steps: [Step]
    let working: Bool
    /// Shown as "N steps · 4s ›".
    var duration: Int64?
    @State private var open = false

    var body: some View {
        if !steps.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                Button {
                    Theme.animate { open.toggle() }
                } label: {
                    HStack(spacing: 4) {
                        Text(steps.count == 1 ? String(localized: "1 step") : String(localized: "\(steps.count) steps"))
                        if let duration { Text("· \(RelativeTime.duration(ms: duration))") }
                        if working { Text("· Working").foregroundStyle(Theme.working) }
                        Image(systemName: "chevron.right")
                            .font(.system(size: 8, weight: .bold))
                            .rotationEffect(.degrees(open ? 90 : 0))
                    }
                    .lineLimit(1)
                    .fixedSize()
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Theme.muted)
                }
                .buttonStyle(.plain)
                .focusEffectDisabled()
                .accessibilityLabel(open ? "Hide Steps" : "Show Steps")
                if open {
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(Array(steps.enumerated()), id: \.offset) { _, step in
                            HStack(alignment: .firstTextBaseline, spacing: 6) {
                                Text(step.name)
                                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                    .foregroundStyle(Theme.accentText)
                                Text(step.detail)
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundStyle(Theme.muted)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                        }
                    }
                    .padding(.leading, 13)
                    .textSelection(.enabled)
                }
            }
        }
    }
}

struct TypingIndicator: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(minimumInterval: 0.12, paused: reduceMotion)) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            HStack(spacing: 5) {
                ForEach(0..<3, id: \.self) { i in
                    let phase = reduceMotion ? 0.6 : (sin(t * 5 - Double(i) * 0.7) + 1) / 2
                    Circle()
                        .fill(Theme.muted)
                        .frame(width: 7, height: 7)
                        .opacity(0.35 + 0.65 * phase)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 13)
            .background(
                UnevenRoundedRectangle(topLeadingRadius: Theme.bubbleRadius, bottomLeadingRadius: Theme.bubbleTailRadius,
                                       bottomTrailingRadius: Theme.bubbleRadius, topTrailingRadius: Theme.bubbleRadius,
                                       style: .continuous)
                    .fill(Theme.card)
            )
        }
        .accessibilityLabel("Agent is typing")
    }
}

/// "<Agent> wants to use your computer": asked once per run before its first click or keystroke
/// (PRD 7.16). No answer within a minute counts as Deny.
struct ComputerAllowCard: View {
    @Environment(AppModel.self) private var model
    let prompt: ComputerAllowPrompt

    var body: some View {
        let name = model.agent(id: prompt.agentId)?.name ?? String(localized: "The agent")
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 7) {
                Image(systemName: "cursorarrow.rays").font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.waiting)
                Text("\(name) wants to use your computer").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.text)
            }
            Text("It can see the screen, click and type until this run ends. It never types into password fields.")
                .font(.system(size: 12)).foregroundStyle(Theme.muted)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.bottom, 6)
            HStack(spacing: 8) {
                Button(String(localized: "Allow for This Run")) { model.computerUse?.answer(runKey: prompt.runKey, allow: true) }
                    .buttonStyle(.cb(.primary, .small))
                Button(String(localized: "Deny")) { model.computerUse?.answer(runKey: prompt.runKey, allow: false) }
                    .buttonStyle(.cb(.secondary, .small))
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    let left = max(0, Int(ComputerAllowLedger.timeout - context.date.timeIntervalSince(prompt.askedAt)))
                    Text("Denies in \(left)s").font(.system(size: 11.5).monospacedDigit()).foregroundStyle(Theme.faint)
                }
                .padding(.leading, 4)
            }
        }
        .padding(12)
        .frame(maxWidth: 460, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous).fill(Theme.card))
        .overlay(RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous).strokeBorder(Theme.waiting.opacity(0.55)))
        .accessibilityElement(children: .contain)
        .onAppear {
            // Bring the prompt into view: it waits on the person.
            model.scrollAnchor = .bottom
            model.scrollTarget = (prompt.runKey, (model.scrollTarget?.token ?? 0) + 1)
        }
    }
}
