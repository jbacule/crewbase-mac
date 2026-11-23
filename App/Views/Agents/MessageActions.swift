import AppKit
import CrewbaseCore
import SwiftUI

// Message actions (PRD 7.3.6): the hover row (React, Reply, ⋯), the ⋯ menu with its React and Send to
// Channel pages, reaction badges, the reply quote, Pinned Messages and the files an agent attached.

/// ☺, ↩ and ⋯ under a message. They fade in on hover and stay in the layout (and for VoiceOver).
struct MessageActionBar: View {
    @Environment(AppModel.self) private var model
    let message: ChatMessage
    let agent: Agent
    let extras: ThreadExtras
    var visible: Bool
    @State private var menuOpen = false
    @State private var reactOpen = false
    @State private var menuPage = MessageMenu.Page.main

    var body: some View {
        HStack(spacing: 0) {
            Button { reactOpen.toggle() } label: { Image(systemName: "face.smiling").font(.system(size: 12.5)) }
                .buttonStyle(CBIconButtonStyle(size: 24, on: reactOpen))
                .help("React")
                .accessibilityLabel("React")
                .cbPopover(isPresented: $reactOpen) {
                    ReactionGrid { emoji in
                        reactOpen = false
                        model.react(emoji, to: message, agentId: agent.id)
                    }
                    .padding(6)
                }
            Button { model.reply(to: message, agent: agent) } label: {
                Image(systemName: "arrowshape.turn.up.left").font(.system(size: 12))
            }
            .buttonStyle(CBIconButtonStyle(size: 24))
            .help("Reply")
            .accessibilityLabel("Reply")
            Button {
                menuPage = .main
                menuOpen.toggle()
            } label: { Image(systemName: "ellipsis").font(.system(size: 12, weight: .semibold)) }
                .buttonStyle(CBIconButtonStyle(size: 24, on: menuOpen))
                .help("More")
                .accessibilityLabel("Message Options")
                .cbPopover(isPresented: $menuOpen) {
                    MessageMenu(message: message, agent: agent, pinned: extras.isPinned(message.id), page: $menuPage)
                }
        }
        .opacity(visible || menuOpen || reactOpen ? 1 : 0)
        .animation(.easeOut(duration: 0.15), value: visible)
        #if DEBUG
        .onAppear { openForDebug() }
        .onChange(of: model.debugMessageMenu) { openForDebug() }
        #endif
    }

    #if DEBUG
    private func openForDebug() {
        guard let spec = model.debugMessageMenu, spec.hasPrefix(message.id + "|") else { return }
        let page = spec.split(separator: "|").last.map(String.init) ?? "menu"
        Task {
            try? await Task.sleep(for: .milliseconds(600))
            switch page {
            case "react": reactOpen = true
            case "reactPage": menuPage = .react; menuOpen = true
            case "channel": menuPage = .channels; menuOpen = true
            default: menuPage = .main; menuOpen = true
            }
        }
    }
    #endif
}

/// The ⋯ menu: Reply, Copy Message, React ›, Send to Channel ›, Pin, Branch from Here, Mark Unread, Delete.
struct MessageMenu: View {
    @Environment(AppModel.self) private var model
    @Environment(\.cbDismissPopover) private var dismiss
    let message: ChatMessage
    let agent: Agent
    let pinned: Bool
    @Binding var page: Page

    enum Page { case main, react, channels }

    var body: some View {
        switch page {
        case .main:
            CBMenu(width: 232) {
                CBMenuRow(title: String(localized: "Reply"), symbol: "arrowshape.turn.up.left") {
                    model.reply(to: message, agent: agent)
                }
                CBMenuRow(title: String(localized: "Copy Message"), symbol: "doc.on.doc") {
                    model.copyToPasteboard(message.content)
                }
                if message.role == .assistant, model.speech.settings.readAloud.enabled {
                    let reading = model.speech.reader.speakingId == message.id
                    CBMenuRow(title: reading ? String(localized: "Stop Reading") : String(localized: "Read Aloud"),
                              symbol: reading ? "stop.circle" : "speaker.wave.2") {
                        if reading {
                            model.speech.reader.stop()
                        } else {
                            model.speech.reader.speak(message.content, id: message.id,
                                                      settings: model.speech.settings.readAloud,
                                                      localeIdentifier: model.speech.settings.localeIdentifier)
                        }
                    }
                }
                CBMenuPageRow(title: String(localized: "React"), symbol: "face.smiling") { page = .react }
                CBMenuPageRow(title: String(localized: "Send to Channel"), symbol: "number") { page = .channels }
                CBMenuSeparator()
                CBMenuRow(title: pinned ? String(localized: "Unpin") : String(localized: "Pin"),
                          symbol: pinned ? "pin.slash" : "pin") {
                    model.togglePin(message)
                }
                CBMenuRow(title: String(localized: "Branch from Here"), symbol: "arrow.triangle.branch") {
                    model.branch(from: message, agentId: agent.id)
                }
                CBMenuRow(title: String(localized: "Mark Unread"), symbol: "circle.inset.filled") {
                    model.markUnread(from: message, agentId: agent.id)
                }
                CBMenuSeparator()
                CBMenuRow(title: String(localized: "Delete"), symbol: "trash", destructive: true) {
                    model.deleteMessage(message)
                }
            }
        case .react:
            CBMenu(width: 232) {
                CBMenuBackRow(title: String(localized: "React")) { page = .main }
                ReactionGrid { emoji in
                    dismiss()
                    model.react(emoji, to: message, agentId: agent.id)
                }
                .padding(.horizontal, 3)
                .padding(.bottom, 3)
            }
        case .channels:
            let channels = model.channels(withMember: agent.id)
            CBMenu(width: 240) {
                CBMenuBackRow(title: String(localized: "Send to Channel")) { page = .main }
                if channels.isEmpty {
                    Text("\(agent.name) isn't in any channel yet.")
                        .font(.system(size: 12)).foregroundStyle(Theme.faint)
                        .padding(.horizontal, 9).padding(.vertical, 8)
                } else {
                    ForEach(channels) { summary in
                        CBMenuRow(title: summary.channel.name,
                                  subtitle: summary.members.map(\.name).joined(separator: ", "), symbol: "number") {
                            model.mainSheet = .sendToChannel(message: message, agentId: agent.id, channelId: summary.id)
                        }
                    }
                }
            }
        }
    }
}

/// The 14 reactions in two rows of seven.
struct ReactionGrid: View {
    let pick: (String) -> Void

    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.fixed(26), spacing: 4), count: 7), spacing: 4) {
            ForEach(Reactions.palette, id: \.self) { emoji in
                ReactionCell(emoji: emoji) { pick(emoji) }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Reactions")
    }
}

private struct ReactionCell: View {
    let emoji: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Text(emoji).font(.system(size: 16))
                .frame(width: 26, height: 26)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(hovering ? Theme.cardRaised : .clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(CBPlainFocusStyle(radius: 6))
        .focusEffectDisabled()
        .onHover { hovering = $0 }
        .accessibilityLabel("React \(emoji)")
    }
}

/// "👍 1" pills; the person's own reactions are tinted, and clicking one toggles it.
struct ReactionBadges: View {
    @Environment(AppModel.self) private var model
    let message: ChatMessage
    let agent: Agent
    let summary: [ReactionSummary]

    var body: some View {
        HStack(spacing: 4) {
            ForEach(summary) { item in
                Button {
                    model.react(item.emoji, to: message, agentId: agent.id)
                } label: {
                    HStack(spacing: 3) {
                        Text(item.emoji).font(.system(size: 11.5))
                        Text("\(item.count)").font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(item.mine ? Theme.accentText : Theme.muted)
                    }
                    .padding(.horizontal, 7)
                    .frame(height: 20)
                    .background(Capsule().fill(item.mine ? Theme.accent.opacity(0.14) : Theme.cardRaised))
                    .overlay(Capsule().strokeBorder(item.mine ? Theme.accent.opacity(0.45) : .clear))
                    .contentShape(Capsule())
                }
                .buttonStyle(CBPlainFocusStyle(radius: 10))
                .focusEffectDisabled()
                .help(Self.who(item, agent: agent.name))
                .accessibilityLabel("\(item.emoji) \(Self.who(item, agent: agent.name))")
            }
        }
    }

    static func who(_ item: ReactionSummary, agent: String) -> String {
        switch (item.mine, item.byAgent) {
        case (true, true): String(localized: "You and \(agent)")
        case (true, false): String(localized: "You")
        default: agent
        }
    }
}

/// The quoted line above a reply: author and first line, with an accent bar.
struct ReplyQuote: View {
    let ref: MessageReplyRef
    var textColor: Color = Theme.muted

    var body: some View {
        HStack(spacing: 6) {
            Rectangle().fill(Theme.accent.opacity(0.7)).frame(width: 2)
            VStack(alignment: .leading, spacing: 1) {
                Text(ref.author).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Theme.accentText)
                Text(ref.excerpt).font(.system(size: 12)).foregroundStyle(textColor).lineLimit(1)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Replying to \(ref.author): \(ref.excerpt)")
    }
}

/// Above the composer while replying: "Replying to <Name>", the first line and ✕.
struct ChatReplyBar: View {
    let ref: MessageReplyRef
    let close: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "arrowshape.turn.up.left").font(.system(size: 11)).foregroundStyle(Theme.accentText)
            VStack(alignment: .leading, spacing: 1) {
                Text(ref.author == ReplyPrompt.youAuthor ? String(localized: "Replying to yourself")
                     : String(localized: "Replying to \(ref.author)"))
                    .font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.text)
                Text(ref.excerpt).font(.system(size: 12)).foregroundStyle(Theme.muted).lineLimit(1)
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

// MARK: - Pinned Messages

/// The header's pin button with a dropdown of pinned messages (sender, time, text). Picking one scrolls
/// to it.
struct PinnedMessagesButton: View {
    @Environment(AppModel.self) private var model
    let agent: Agent
    let pins: [MessagePin]
    let messages: [ChatMessage]
    @State private var open = false

    var body: some View {
        Button { open.toggle() } label: {
            HStack(spacing: 4) {
                Image(systemName: "pin").font(.system(size: 11))
                Text("\(pins.count)").font(.system(size: 12, weight: .semibold))
            }
        }
        .buttonStyle(.cb(.ghost, .small, selected: open))
        .fixedSize()
        .help("Pinned Messages")
        .accessibilityLabel("Pinned Messages, \(pins.count)")
        .cbPopover(isPresented: $open) {
            CBMenu(width: 300) {
                CBMenuGroupLabel(String(localized: "Pinned Messages"))
                ScrollView {
                    VStack(spacing: 1) {
                        ForEach(pins, id: \.messageId) { pin in
                            if let message = messages.first(where: { $0.id == pin.messageId }) {
                                PinnedRow(message: message, sender: message.role == .user ? String(localized: "You") : agent.name) {
                                    open = false
                                    model.scrollAnchor = .center
                                    model.scrollTarget = (message.id, (model.scrollTarget?.token ?? 0) + 1)
                                } unpin: {
                                    model.togglePin(message)
                                }
                            }
                        }
                    }
                }
                .frame(maxHeight: 360)
                .fixedSize(horizontal: false, vertical: pins.count < 6)
            }
        }
        #if DEBUG
        .onChange(of: model.debugPinnedMenu) { if model.debugPinnedMenu { open = true } }
        .onAppear {
            if model.debugPinnedMenu {
                Task {
                    try? await Task.sleep(for: .milliseconds(700))
                    open = true
                }
            }
        }
        #endif
    }
}

private struct PinnedRow: View {
    let message: ChatMessage
    let sender: String
    let open: () -> Void
    let unpin: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack(alignment: .top, spacing: 6) {
            VStack(alignment: .leading, spacing: 2) {
                Text("\(sender) · \(ThreadTime.string(message.createdAt))")
                    .font(.system(size: 12)).foregroundStyle(Theme.muted).lineLimit(1)
                Text(Reactions.excerpt(message.content, limit: 160))
                    .font(.system(size: 12.5)).foregroundStyle(Theme.text).lineLimit(2)
                    .multilineTextAlignment(.leading)
            }
            Spacer(minLength: 4)
            if hovering {
                Button(action: unpin) { Image(systemName: "pin.slash").font(.system(size: 10)) }
                    .buttonStyle(CBIconButtonStyle(size: 22))
                    .help("Unpin")
                    .accessibilityLabel("Unpin")
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(hovering ? Theme.cardRaised : .clear))
        .contentShape(Rectangle())
        .onTapGesture(perform: open)
        .onHover { hovering = $0 }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction(named: "Unpin", unpin)
    }
}

// MARK: - Files

/// A file an agent attached (`attach_file`): images as a card, other files as a chip; both open the
/// preview pane.
struct AgentFileView: View {
    @Environment(AppModel.self) private var model
    let attachment: MessageAttachment
    let agentId: String
    @State private var thumbnail: NSImage?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if attachment.kind == .image {
                Button(action: open) {
                    Group {
                        if let thumbnail {
                            Image(nsImage: thumbnail).resizable().aspectRatio(thumbnail.size, contentMode: .fit)
                                .frame(maxWidth: min(thumbnail.size.width, 320), maxHeight: 220)
                        } else {
                            RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.cardRaised)
                                .frame(width: 200, height: 130)
                        }
                    }
                    .background(Theme.pane)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.lineStrong))
                    .contentShape(Rectangle())
                }
                .buttonStyle(CBPlainFocusStyle(radius: 10))
                .focusEffectDisabled()
                .accessibilityLabel("Open \(attachment.name)")
            }
            HStack(spacing: 8) {
                Button(action: open) {
                    FileChip(name: attachment.name, symbol: attachment.kind == .image ? "photo" : "doc.text",
                             tint: Theme.agentFile)
                }
                .buttonStyle(CBPlainFocusStyle(radius: 6))
                .focusEffectDisabled()
                .help("Preview \(attachment.name)")
                .accessibilityLabel("Preview \(attachment.name)")
                Text("attached by the agent").font(.system(size: 12)).foregroundStyle(Theme.faint)
            }
        }
        .task(id: attachment.path) {
            guard attachment.kind == .image else { return }
            thumbnail = await ImageStore.loadLocal(URL(fileURLWithPath: attachment.path), maxSize: 640)
        }
    }

    private func open() {
        model.openFilePreview(path: attachment.path, agentId: agentId)
    }
}

/// A tinted file chip: "▣ image.png 173 KB".
struct FileChip: View {
    let name: String
    var symbol = "doc"
    var size: Int64?
    var tint: Color = Theme.accentHover
    var remove: (() -> Void)?

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: symbol).font(.system(size: 10.5))
            Text(name).lineLimit(1).truncationMode(.middle).frame(maxWidth: 200, alignment: .leading).fixedSize()
            if let size { Text(FileSizeText.string(size)).foregroundStyle(Theme.faint) }
            if let remove {
                Button(action: remove) { Image(systemName: "xmark").font(.system(size: 8, weight: .bold)) }
                    .buttonStyle(.plain)
                    .focusEffectDisabled()
                    .foregroundStyle(Theme.muted)
                    .accessibilityLabel("Remove \(name)")
            }
        }
        .font(.system(size: 12))
        .foregroundStyle(tint)
        .padding(.horizontal, 7)
        .frame(height: 22)
        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(tint.opacity(0.12)))
        .fixedSize()
    }
}

/// A sent image above the person's bubble, with Download and Expand on hover.
struct SentImageView: View {
    @Environment(AppModel.self) private var model
    let url: URL
    let workspace: String
    @State private var image: NSImage?
    @State private var hovering = false

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image).resizable().aspectRatio(image.size, contentMode: .fit)
                    .frame(maxWidth: min(image.size.width, 260), maxHeight: 180)
            } else {
                RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.cardRaised).frame(width: 160, height: 110)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.lineStrong))
        .overlay(alignment: .topTrailing) {
            if hovering {
                HStack(spacing: 2) {
                    Button { model.download(url) } label: { Image(systemName: "arrow.down.to.line").font(.system(size: 11)) }
                        .buttonStyle(CBIconButtonStyle(size: 24))
                        .help("Download")
                        .accessibilityLabel("Download")
                    Button { expand() } label: {
                        Image(systemName: "arrow.up.left.and.arrow.down.right").font(.system(size: 11))
                    }
                    .buttonStyle(CBIconButtonStyle(size: 24))
                    .help("Expand")
                    .accessibilityLabel("Expand")
                }
                .padding(2)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.panel.opacity(0.92)))
                .padding(6)
            }
        }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture(count: 2, perform: expand)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(url.lastPathComponent)
        .task(id: url) { image = await ImageStore.loadLocal(url, maxSize: 640) }
    }

    private func expand() {
        model.openViewer(.image(source: url.path, workspace: workspace))
    }
}
