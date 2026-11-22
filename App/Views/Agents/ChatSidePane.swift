import AppKit
import CrewbaseCore
import Quartz
import SwiftUI

/// The chat's right-side pane (PRD 7.3.6): preview tabs for files an agent attached, and Side Question.
struct ChatSidePane: View {
    @Environment(AppModel.self) private var model
    let agent: Agent
    let chatThreadId: String?
    let state: SidePaneState

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 4) {
                        ForEach(state.tabs) { tab in
                            SidePaneTabView(tab: tab, active: tab == state.selected) {
                                model.openSidePane(tab, agentId: agent.id)
                            } close: {
                                model.closeSideTab(tab, agentId: agent.id)
                            }
                        }
                    }
                }
                Button { model.closeSidePane(agentId: agent.id) } label: { Image(systemName: "sidebar.trailing") }
                    .buttonStyle(CBIconButtonStyle(size: 28))
                    .help("Close Pane")
                    .accessibilityLabel("Close Pane")
            }
            .padding(.horizontal, 10)
            .frame(height: Theme.headerHeight)
            Rectangle().fill(Theme.line).frame(height: 1)
            switch state.selected {
            case .sideQuestion?:
                SideQuestionPanel(agent: agent, chatThreadId: chatThreadId)
            case .file(let path)?:
                FilePreviewPanel(url: URL(fileURLWithPath: path))
            case nil:
                Spacer()
            }
        }
        .background(Theme.pane)
    }
}

private struct SidePaneTabView: View {
    let tab: SidePaneTab
    let active: Bool
    let select: () -> Void
    let close: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: icon).font(.system(size: 11))
            Text(tab.title).font(.system(size: 12.5)).lineLimit(1).truncationMode(.middle).frame(maxWidth: 140)
            Button(action: close) {
                Image(systemName: "xmark").font(.system(size: 8, weight: .bold)).frame(width: 14, height: 14)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .focusEffectDisabled()
            .opacity(hovering || active ? 1 : 0)
            .accessibilityLabel("Close \(tab.title)")
        }
        .foregroundStyle(active ? Theme.text : Theme.muted)
        .padding(.leading, 9)
        .padding(.trailing, 6)
        .frame(height: 28)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(active ? Theme.card : (hovering ? Theme.card.opacity(0.6) : .clear)))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(active ? Theme.lineStrong : .clear))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture(perform: select)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(tab.title)
        .accessibilityAddTraits(active ? [.isButton, .isSelected] : [.isButton])
    }

    private var icon: String {
        switch tab {
        case .sideQuestion: "questionmark.bubble"
        case .file(let path): AttachmentKind.of(path) == .image ? "photo" : "doc.text"
        }
    }
}

// MARK: - Preview

/// A file's Quick Look preview with Open Externally, Download and Reveal.
private struct FilePreviewPanel: View {
    @Environment(AppModel.self) private var model
    let url: URL

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(url.lastPathComponent).font(.system(size: 13, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                    Text(sizeText).font(.system(size: 11.5)).foregroundStyle(Theme.faint)
                }
                Spacer(minLength: 6)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            HStack(spacing: 6) {
                Button(String(localized: "Open Externally")) { NSWorkspace.shared.open(url) }
                    .buttonStyle(.cb(.secondary, .small))
                Button(String(localized: "Download")) { model.download(url) }
                    .buttonStyle(.cb(.secondary, .small))
                Button(String(localized: "Reveal")) { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                    .buttonStyle(.cb(.ghost, .small))
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 10)
            Rectangle().fill(Theme.line).frame(height: 1)
            if FileManager.default.fileExists(atPath: url.path) {
                PanePreview(url: url)
            } else {
                Text("This file is no longer there.").font(.system(size: 12.5)).foregroundStyle(Theme.muted)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private var sizeText: String {
        let size = ((try? FileManager.default.attributesOfItem(atPath: url.path)[.size]) as? NSNumber)?.int64Value ?? 0
        return FileSizeText.string(size)
    }
}

/// Images draw directly (so they show in debug snapshots too); other files use Quick Look.
private struct PanePreview: View {
    let url: URL
    @State private var image: NSImage?

    var body: some View {
        Group {
            if let image {
                ScrollView([.vertical, .horizontal]) {
                    Image(nsImage: image).resizable().aspectRatio(image.size, contentMode: .fit)
                        .frame(maxWidth: 352)
                        .padding(14)
                }
            } else if AttachmentKind.of(url.path) == .image {
                Color.clear
            } else {
                QuickLookPane(url: url)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: url) {
            guard AttachmentKind.of(url.path) == .image else { return }
            image = await ImageStore.loadLocal(url, maxSize: 1200)
        }
    }
}

private struct QuickLookPane: NSViewRepresentable {
    let url: URL

    func makeNSView(context: Context) -> QLPreviewView {
        let view = QLPreviewView(frame: .zero, style: .compact) ?? QLPreviewView()
        view.autostarts = true
        view.previewItem = url as NSURL
        return view
    }

    func updateNSView(_ view: QLPreviewView, context: Context) {
        if (view.previewItem as? NSURL) as URL? != url { view.previewItem = url as NSURL }
    }
}

// MARK: - Side Question

/// "Ask about this chat": the agent reads the chat to answer; nothing here goes back into it.
private struct SideQuestionPanel: View {
    @Environment(AppModel.self) private var model
    let agent: Agent
    let chatThreadId: String?
    @State private var messages: [ChatMessage] = []
    @State private var draft = ""

    var body: some View {
        let sideId = chatThreadId.flatMap { model.sideThreads[$0] }
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Side Question").font(.system(size: 14, weight: .semibold))
                Text("\(agent.name) reads this chat to answer. Nothing here goes back into it.")
                    .font(.system(size: 12)).foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        ForEach(messages.filter { $0.role != .system }) { message in
                            if message.role == .user {
                                HStack {
                                    Spacer(minLength: 30)
                                    Text(message.content).font(.system(size: 13)).textSelection(.enabled)
                                        .padding(.horizontal, 11).padding(.vertical, 7)
                                        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.userBubble))
                                        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.userBubbleBorder))
                                }
                            } else {
                                AgentReply(message: message, live: message.isStreaming ? model.live[message.id] : nil,
                                           agent: agent, extras: nil)
                            }
                        }
                        Color.clear.frame(height: 1).id("bottom")
                    }
                    .padding(.horizontal, 14)
                    .padding(.bottom, 10)
                }
                .environment(\.compactChat, true)
                .onChange(of: messages.count) { proxy.scrollTo("bottom", anchor: .bottom) }
                .onChange(of: messages.last?.content.count) { proxy.scrollTo("bottom", anchor: .bottom) }
            }
            HStack(spacing: 6) {
                CBTextField(placeholder: String(localized: "Ask a side question"), text: $draft) { ask() }
                Button(action: ask) {
                    Image(systemName: "arrow.up").font(.system(size: 12, weight: .bold)).foregroundStyle(Theme.accentInk)
                        .frame(width: 30, height: 30)
                        .background(Circle().fill(Theme.accent))
                        .opacity(canAsk(sideId) ? 1 : 0.45)
                }
                .buttonStyle(.plain)
                .focusEffectDisabled()
                .disabled(!canAsk(sideId))
                .accessibilityLabel("Ask")
            }
            .padding(12)
        }
        .task(id: sideId) { await observe(sideId) }
    }

    private func canAsk(_ sideId: String?) -> Bool {
        chatThreadId != nil && !draft.trimmingCharacters(in: .whitespaces).isEmpty && !model.isThreadBusy(sideId)
    }

    private func ask() {
        guard let chatThreadId, canAsk(model.sideThreads[chatThreadId]) else { return }
        model.askSideQuestion(draft, agentId: agent.id, chatThreadId: chatThreadId)
        draft = ""
    }

    private func observe(_ sideId: String?) async {
        messages = []
        guard let db = model.database, let sideId else { return }
        do {
            for try await value in db.observeMessages(threadId: sideId) { messages = value }
        } catch {}
    }
}

// MARK: - Skill picker

/// The `$` skill picker above the composer.
struct SkillSuggestionList: View {
    let skills: [Skill]
    let highlighted: Int
    let assigned: Set<String>
    let pick: (Skill) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            CBMenuGroupLabel(String(localized: "Use a Skill"))
            ForEach(Array(skills.enumerated()), id: \.element.id) { index, skill in
                Button { pick(skill) } label: {
                    HStack(spacing: 9) {
                        Image(systemName: "sparkles").font(.system(size: 11)).foregroundStyle(Theme.accentText)
                            .frame(width: 24, height: 24)
                            .background(RoundedRectangle(cornerRadius: 7).fill(Theme.accent.opacity(0.15)))
                        Text(skill.name).font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.text).fixedSize()
                        Text(skill.summary).font(.system(size: 12)).foregroundStyle(Theme.muted).lineLimit(1)
                        Spacer(minLength: 6)
                        if assigned.contains(skill.id) {
                            Text("Assigned").font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.faint)
                        }
                        Text("$\(skill.slug)").font(.system(size: 11, design: .monospaced)).foregroundStyle(Theme.faint)
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 6)
                    .background(RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(index == highlighted ? Theme.cardRaised : .clear))
                    .contentShape(Rectangle())
                }
                .buttonStyle(CBPlainFocusStyle(radius: 7))
                .focusEffectDisabled()
                .accessibilityLabel("Use skill \(skill.name)")
            }
        }
        .padding(6)
        .background(RoundedRectangle(cornerRadius: Theme.menuRadius, style: .continuous).fill(Theme.panel))
        .overlay(RoundedRectangle(cornerRadius: Theme.menuRadius, style: .continuous).strokeBorder(Theme.lineStrong))
        .shadow(color: .black.opacity(0.35), radius: 14, y: 6)
        .padding(.bottom, 6)
    }
}
