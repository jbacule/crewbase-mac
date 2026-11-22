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
                        switch message.role {
                        case .user: UserBubble(message: message)
                        case .assistant: AgentReply(message: message, live: message.isStreaming ? model.live[message.id] : nil)
                        }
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
        }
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
            AgentAvatar(emoji: agent.avatar, color: agent.color, size: compact ? 44 : 56)
            Text("\(agent.name) is ready.").font(compact ? .title3.weight(.semibold) : .title2.weight(.semibold))
            Text(agent.summary.isEmpty ? (agent.title.isEmpty ? String(localized: "Ask anything, or hand off a job.") : agent.title) : agent.summary)
                .foregroundStyle(Theme.muted)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, compact ? 40 : 80)
    }
}

private struct UserBubble: View {
    let message: ChatMessage
    @Environment(\.compactChat) private var compact

    var body: some View {
        VStack(alignment: .trailing, spacing: 6) {
            if let files = message.meta.attachments, !files.isEmpty {
                HStack(spacing: 6) {
                    Spacer(minLength: 80)
                    ForEach(files, id: \.self) { AttachmentChip(name: ($0 as NSString).lastPathComponent) }
                }
            }
            bubble
        }
    }

    private var bubble: some View {
        HStack {
            Spacer(minLength: compact ? 36 : 80)
            Text(message.content)
                .font(.system(size: 14))
                .textSelection(.enabled)
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .background(
                    UnevenRoundedRectangle(topLeadingRadius: Theme.bubbleRadius, bottomLeadingRadius: Theme.bubbleRadius,
                                           bottomTrailingRadius: Theme.bubbleTailRadius, topTrailingRadius: Theme.bubbleRadius,
                                           style: .continuous)
                        .fill(Theme.userBubble)
                )
                .overlay(
                    UnevenRoundedRectangle(topLeadingRadius: Theme.bubbleRadius, bottomLeadingRadius: Theme.bubbleRadius,
                                           bottomTrailingRadius: Theme.bubbleTailRadius, topTrailingRadius: Theme.bubbleRadius,
                                           style: .continuous)
                        .strokeBorder(Theme.userBubbleBorder)
                )
        }
    }
}

struct AgentReply: View {
    let message: ChatMessage
    let live: LiveReply?
    @Environment(\.compactChat) private var compact

    private var text: String {
        if let live, live.text.count >= message.content.count { return live.text }
        return message.content
    }

    private var steps: [Step] {
        let stored = message.meta.steps ?? []
        if let live, live.steps.count > stored.count { return live.steps }
        return stored
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if !text.isEmpty {
                Markdown(text)
                    .markdownTheme(.crewbase)
                    .textSelection(.enabled)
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
            if let error = message.meta.error, !error.isEmpty {
                RunErrorCard(message: message, error: error)
            }
            HStack(spacing: 10) {
                StepsDisclosure(steps: steps, working: message.isStreaming)
                if !message.isStreaming {
                    Text(footer)
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.faint)
                }
            }
            .padding(.horizontal, 4)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.trailing, compact ? 20 : 60)
    }

    private var footer: String {
        var parts = [RelativeTime.string(fromMillis: message.createdAt)]
        if let ms = message.meta.durationMs { parts.append(RelativeTime.duration(ms: ms)) }
        if let model = message.meta.model {
            parts.append(message.meta.provider?.info.modelName(model) ?? model)
        }
        if message.meta.status == .stopped { parts.append(String(localized: "Stopped")) }
        return parts.joined(separator: " · ")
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
    @State private var open = false

    var body: some View {
        if !steps.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                Button {
                    Theme.animate { open.toggle() }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 9, weight: .bold))
                            .rotationEffect(.degrees(open ? 90 : 0))
                        Text(steps.count == 1 ? String(localized: "1 step") : String(localized: "\(steps.count) steps"))
                        if working { Text("· Working").foregroundStyle(Theme.working) }
                    }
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

extension MarkdownUI.Theme {
    /// The basic theme with Crewbase colors. (Block-style closures are avoided: MarkdownUI's block
    /// configuration closures trip Swift 6 isolation checks.)
    @MainActor static let crewbase = MarkdownUI.Theme.basic
        .text {
            ForegroundColor(Theme.text)
            FontSize(14)
        }
        .link {
            ForegroundColor(Theme.accentText)
        }
        .code {
            FontFamilyVariant(.monospaced)
            FontSize(.em(0.88))
            BackgroundColor(Theme.cardRaised)
        }
}
