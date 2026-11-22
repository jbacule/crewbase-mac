import AppKit
import CrewbaseCore
import Foundation

/// The message the composer replies to, and the thread it belongs to.
struct ChatReplyTarget: Equatable {
    var threadId: String
    var ref: MessageReplyRef
}

/// A tab in the chat's right-side pane (PRD 7.3.6).
enum SidePaneTab: Hashable, Identifiable {
    case sideQuestion
    case file(path: String)

    var id: String {
        switch self {
        case .sideQuestion: "side-question"
        case .file(let path): "file:\(path)"
        }
    }

    var title: String {
        switch self {
        case .sideQuestion: String(localized: "Side Question")
        case .file(let path): (path as NSString).lastPathComponent
        }
    }
}

struct SidePaneState: Equatable {
    var tabs: [SidePaneTab] = []
    var selected: SidePaneTab?
}

/// What the viewer dialog shows: an image (remote or local) or a Mermaid diagram.
enum ViewerItem: Hashable {
    case image(source: String, workspace: String?)
    case mermaid(code: String)

    var id: String {
        switch self {
        case let .image(source, _): "image-\(source.hashValue)"
        case .mermaid(let code): "mermaid-\(code.hashValue)"
        }
    }
}

// MARK: - Message actions, reactions, pins, branches (PRD 7.3.6)

extension AppModel {
    /// React: toggles the person's reaction. A new reaction to an agent reply is also sent to the agent as
    /// "Reacted 👍 to: <first line>".
    func react(_ emoji: String, to message: ChatMessage, agentId: String) {
        guard let db = database else { return }
        do {
            let added = try db.toggleReaction(messageId: message.id, emoji: emoji, actor: .user)
            guard added, message.role == .assistant else { return }
            let note = Reactions.note(emoji: emoji, quoting: message.content)
            _ = send(note, agentId: agentId, threadId: message.threadId, kind: .reaction, onError: { [weak self] in
                self?.sendError = $0
            })
        } catch {
            sendError = error.localizedDescription
        }
    }

    func reply(to message: ChatMessage, agent: Agent) {
        let author = message.role == .user ? ReplyPrompt.youAuthor : agent.name
        replyTo[agent.id] = ChatReplyTarget(threadId: message.threadId,
                                            ref: MessageReplyRef(messageId: message.id, author: author,
                                                                 excerpt: Reactions.excerpt(message.content)))
        composerFocusToken += 1
    }

    func togglePin(_ message: ChatMessage) {
        do {
            let pinned = try database?.togglePin(messageId: message.id) ?? false
            showToast(CBToastMessage(text: pinned ? String(localized: "Pinned") : String(localized: "Unpinned"),
                                     duration: 2.5))
        } catch {
            sendError = error.localizedDescription
        }
    }

    /// Branch from Here: a new side thread with the chat up to this message, opened as a tab.
    func branch(from message: ChatMessage, agentId: String) {
        guard let db = database else { return }
        do {
            let thread = try db.branchThread(fromMessageId: message.id)
            openThread(thread.id, agentId: agentId)
            log.info("Branched thread \(thread.id, privacy: .public) from message \(message.id, privacy: .public)")
        } catch {
            sendError = error.localizedDescription
        }
    }

    /// Mark Unread: the chat shows as unread, with the NEW line above this message.
    func markUnread(from message: ChatMessage, agentId: String) {
        try? database?.setChatFlag(.markedUnread, true, id: agentId, kind: .agent)
        newDividerAfter[agentId] = message.createdAt - 1
        showToast(CBToastMessage(text: String(localized: "Marked as unread"), duration: 2.5))
    }

    /// Delete, with Undo in a toast.
    func deleteMessage(_ message: ChatMessage) {
        guard let db = database else { return }
        do {
            guard let deleted = try db.deleteMessage(id: message.id) else { return }
            showToast(CBToastMessage(text: String(localized: "Message deleted"), actionTitle: String(localized: "Undo"),
                                     action: { try? db.restoreMessage(deleted) }))
        } catch {
            sendError = error.localizedDescription
        }
    }

    /// The channels an agent is a member of, for Send to Channel.
    func channels(withMember agentId: String) -> [ChannelSummary] {
        channels.filter { summary in summary.members.contains { $0.id == agentId } && pendingDeletes[summary.id] == nil }
    }

    /// Send to Channel: the message goes to the channel as the person's quoted context ("Shared from
    /// <Agent>: …"). Only a note from the person starts the channel's routing.
    func share(_ message: ChatMessage, fromAgent agentId: String, toChannel channelId: String, note: String = "") {
        guard let db = database, let agent = agent(id: agentId) else { return }
        let text = ChannelShare.format(agentName: agent.name, content: message.content, note: note)
        let name = channel(id: channelId)?.channel.name ?? String(localized: "the channel")
        if ChannelShare.routes(note: note) {
            sendToChannel(text, channelId: channelId)
        } else {
            do {
                _ = try db.addChannelMessage(ChannelMessage(channelId: channelId, role: .user, content: text))
            } catch {
                sendError = error.localizedDescription
                return
            }
        }
        showToast(CBToastMessage(text: String(localized: "Sent to \(name)"), actionTitle: String(localized: "Open"),
                                 action: { [weak self] in self?.selectChannel(channelId) }))
    }

    // MARK: Pasted images and attachments

    /// ⌘V of an image: saved now as `uploads/pasted-<timestamp>.png` and attached to the next message.
    @discardableResult
    func pasteImage(_ png: Data, agentId: String) -> URL? {
        guard let agent = agent(id: agentId) else { return nil }
        do {
            let url = try PastedImage.save(png, workspace: URL(fileURLWithPath: agent.workspaceDir))
            var list = pendingAttachments[agentId] ?? []
            list.append(url)
            pendingAttachments[agentId] = list
            log.info("Pasted image saved to \(url.path, privacy: .public)")
            return url
        } catch {
            sendError = error.localizedDescription
            return nil
        }
    }

    /// ✕ on a pending file. A pasted image nobody sent is deleted again.
    func discardAttachment(_ url: URL, agentId: String) {
        removeAttachment(url, agentId: agentId)
        if PastedImage.isPasted(url), url.path.contains("/\(WorkspacePaths.uploadsFolder)/") {
            try? FileManager.default.removeItem(at: url)
        }
    }

    // MARK: Files

    /// Download: a copy in ~/Downloads (renamed on conflict), with Show in Finder in the toast.
    func download(_ url: URL) {
        let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads")
        do {
            let target = Self.uniqueURL(downloads.appendingPathComponent(url.lastPathComponent))
            try FileManager.default.copyItem(at: url, to: target)
            showToast(CBToastMessage(text: String(localized: "Saved \(target.lastPathComponent) to Downloads"),
                                     actionTitle: String(localized: "Show"),
                                     action: { NSWorkspace.shared.activateFileViewerSelecting([target]) }))
        } catch {
            showToast(CBToastMessage(text: String(localized: "Couldn't save the file: \(error.localizedDescription)")))
        }
    }

    /// Download for an image held in memory (remote images, diagrams), saved as PNG.
    func download(_ image: NSImage, name: String) {
        guard let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
              let png = rep.representation(using: .png, properties: [:]) else { return }
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        do {
            try png.write(to: temp, options: .atomic)
            download(temp)
            try? FileManager.default.removeItem(at: temp)
        } catch {
            showToast(CBToastMessage(text: String(localized: "Couldn't save the image.")))
        }
    }

    static func uniqueURL(_ url: URL) -> URL {
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else { return url }
        let base = url.deletingPathExtension().lastPathComponent
        let ext = url.pathExtension
        var n = 2
        while true {
            let name = ext.isEmpty ? "\(base) \(n)" : "\(base) \(n).\(ext)"
            let candidate = url.deletingLastPathComponent().appendingPathComponent(name)
            if !fm.fileExists(atPath: candidate.path) { return candidate }
            n += 1
        }
    }

    // MARK: Side pane

    /// Opens the image or diagram viewer. From the dock's quick chat it opens over the main window, which
    /// comes forward with that chat, since the viewer is a main-window sheet (PRD 7.17).
    func openViewer(_ item: ViewerItem) {
        if let dock, dock.isExpanded { dock.openInCrewbase() }
        mainSheet = .viewer(item)
    }

    /// Opens an agent file's preview tab; from the dock the chat moves to the main window first.
    func openFilePreview(path: String, agentId: String) {
        if let dock, dock.isExpanded { dock.openInCrewbase() }
        openSidePane(.file(path: path), agentId: agentId)
    }

    func openSidePane(_ tab: SidePaneTab, agentId: String) {
        var state = sidePanes[agentId] ?? SidePaneState()
        if !state.tabs.contains(tab) { state.tabs.append(tab) }
        state.selected = tab
        Theme.animate { sidePanes[agentId] = state }
    }

    func closeSideTab(_ tab: SidePaneTab, agentId: String) {
        guard var state = sidePanes[agentId], let index = state.tabs.firstIndex(of: tab) else { return }
        state.tabs.remove(at: index)
        if state.selected == tab { state.selected = state.tabs.indices.contains(index) ? state.tabs[index] : state.tabs.last }
        if tab == .sideQuestion { endSideQuestions(agentId: agentId) }
        Theme.animate { sidePanes[agentId] = state.tabs.isEmpty ? nil : state }
    }

    func closeSidePane(agentId: String) {
        endSideQuestions(agentId: agentId)
        Theme.animate { sidePanes[agentId] = nil }
    }

    /// Closing Side Question removes its threads: nothing there belongs to the chat.
    private func endSideQuestions(agentId: String) {
        guard let db = database else { return }
        let threads = (try? db.threads(agentId: agentId).map(\.id)) ?? []
        for (chat, side) in sideThreads where threads.contains(chat) || (try? db.thread(id: side))?.agentId == agentId {
            if isThreadBusy(side) { stop(threadId: side) }
            sideThreads[chat] = nil
            sideSeenUpTo[side] = nil
            try? db.deleteThread(id: side)
        }
    }

    /// Asks a Side Question about `chatThreadId`. The agent reads that chat (the first question carries
    /// its transcript, later ones what was added since); nothing goes back into it.
    func askSideQuestion(_ raw: String, agentId: String, chatThreadId: String) {
        let question = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty, let db = database, let queue, let agent = agent(id: agentId) else { return }
        do {
            let sideId: String
            if let existing = sideThreads[chatThreadId], (try? db.thread(id: existing)) != nil {
                sideId = existing
            } else {
                sideId = try db.createSideThread(agentId: agentId).id
                sideThreads[chatThreadId] = sideId
            }
            guard !isThreadBusy(sideId) else { return }
            let since = sideSeenUpTo[sideId]
            let chat = try db.messages(threadId: chatThreadId).filter { !$0.isStreaming && $0.createdAt > (since ?? -1) }
            let prompt = ChatTranscript.sideQuestion(question, chat: chat, agentName: agent.name,
                                                     threadId: chatThreadId, first: since == nil)
            if let last = chat.last?.createdAt { sideSeenUpTo[sideId] = last } else if since == nil { sideSeenUpTo[sideId] = 0 }
            busyThreads[sideId] = agentId
            Task { [weak self] in
                do {
                    try await queue.send(agentId: agentId, threadId: sideId, text: question, source: .side,
                                         promptOverride: prompt)
                } catch RunQueueError.stopped {
                } catch {
                    self?.sendError = error.localizedDescription
                    self?.busyThreads[sideId] = nil
                }
            }
        } catch {
            sendError = error.localizedDescription
        }
    }
}
