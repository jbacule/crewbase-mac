import CrewbaseMobileKit
import MarkdownUI
import PhotosUI
import SwiftUI

/// An agent's chat or a channel (boards M2, M3, M5): messages, a reply streaming in, Allow cards, the
/// coding chat's branch and PR, and the composer.
struct ChatView: View {
    @Environment(MobileStore.self) private var store
    @Environment(\.horizontalSizeClass) private var sizeClass
    let target: ChatTarget
    @State private var editingQueued: MQueued?
    @State private var queuedDraft = ""
    @State private var draft = ""
    @State private var photos: [PhotosPickerItem] = []
    @State private var photoData: [Data] = []
    @State private var showMembers = false
    @State private var showThreads = false
    @State private var renaming: MThread?
    @State private var newTitle = ""
    @FocusState private var focused: Bool
    @State private var dictation = MobileDictation()

    var body: some View {
        VStack(spacing: 0) {
            if sizeClass == .regular, let agentId = target.agentId { threadTabs(agentId) }
            if let thread = currentThread, thread.isCoding { codingBar(thread) }
            messagesList
            composer
        }
        .background(Theme.bg)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { toolbar }
        .toolbar(.hidden, for: .tabBar)
        .toolbarBackground(Theme.bg, for: .navigationBar)
        .toolbarBackgroundVisibility(.visible, for: .navigationBar)
        .sheet(isPresented: $showThreads) {
            if let agentId = target.agentId { ThreadsSheet(agentId: agentId) }
        }
        .sheet(isPresented: $showMembers) {
            if let channel { ChannelMembersSheet(channel: channel) }
        }
        .alert(String(localized: "Rename Chat"), isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField(String(localized: "Name"), text: $newTitle)
            Button(String(localized: "Rename")) {
                if let thread = renaming { store.command(.renameThread(threadId: thread.id, title: newTitle)) }
                if let agentId = target.agentId { store.send(.threads(agentId: agentId)) }
            }
            Button(String(localized: "Cancel"), role: .cancel) {}
        }
        .onChange(of: photos) { _, items in
            Task {
                var out: [Data] = []
                for item in items {
                    if let data = try? await item.loadTransferable(type: Data.self),
                       let image = UIImage(data: data), let jpeg = Self.scaled(image).jpegData(compressionQuality: 0.8) {
                        out.append(jpeg)
                    }
                }
                photoData = out
            }
        }
    }

    // MARK: Header

    private var agent: MAgent? { store.agent(target.agentId) }
    private var channel: MChannel? {
        if case .channel(let id) = target { return store.channel(id) }
        return nil
    }
    private var currentThread: MThread? {
        guard case let .agent(agentId, threadId?) = target else { return nil }
        return store.threads[agentId]?.first { $0.id == threadId }
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .principal) {
            HStack(spacing: 8) {
                if let agent {
                    LetterTile(name: agent.name, color: agent.color, size: 30)
                    VStack(alignment: .leading, spacing: 0) {
                        Text(currentThread?.branch ?? agent.name).font(.system(size: 15, weight: .semibold))
                            .fontDesign(currentThread?.isCoding == true ? .monospaced : .default).lineLimit(1)
                        Text(subtitle).font(.system(size: 11.5)).foregroundStyle(store.isBusy(target) ? Theme.working : Theme.muted).lineLimit(1)
                    }
                } else if let channel {
                    ChannelTile(members: channel.memberIds.compactMap { store.agent($0) }, size: 30)
                    VStack(alignment: .leading, spacing: 0) {
                        Text("# " + channel.name).font(.system(size: 15, weight: .semibold)).lineLimit(1)
                        Text(subtitle).font(.system(size: 11.5)).foregroundStyle(Theme.muted).lineLimit(1)
                    }
                }
            }
            .accessibilityElement(children: .combine)
        }
        if target.agentId != nil, sizeClass != .regular {
            ToolbarItem(placement: .topBarTrailing) {
                Button { showThreads = true } label: { Image(systemName: "square.stack") }
                    .accessibilityLabel(String(localized: "Chats with This Agent"))
            }
        }
        if channel != nil {
            ToolbarItem(placement: .topBarTrailing) {
                Button { showMembers = true } label: { Image(systemName: "person.2") }
                    .accessibilityLabel(String(localized: "Members"))
                    .disabled(!store.canSend)
            }
        }
        if let agentId = target.agentId, sizeClass == .regular {
            ToolbarItem(placement: .topBarTrailing) {
                Button { store.open(.agent(agentId: agentId, threadId: nil)) } label: { Image(systemName: "square.and.pencil") }
                    .keyboardShortcut("n", modifiers: .command)
                    .accessibilityLabel(String(localized: "New Chat"))
            }
        }
    }

    private var subtitle: String {
        if store.isBusy(target) { return String(localized: "Working…") }
        if let channel {
            let lead = store.agent(channel.leadId)?.name
            return lead.map { String(localized: "\(channel.memberIds.count) members · Lead: \($0)") }
                ?? String(localized: "\(channel.memberIds.count) members")
        }
        if let thread = currentThread, thread.isCoding {
            return [agent?.name, thread.projectName, thread.worktree ? String(localized: "Worktree") : nil].compactMap { $0 }.joined(separator: " · ")
        }
        if case .agent(_, nil) = target { return String(localized: "New chat") }
        return agent?.model ?? ""
    }

    private func threadTabs(_ agentId: String) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(store.threads[agentId] ?? []) { thread in
                    let on: Bool = {
                        if case let .agent(_, t) = target { return t == thread.id }
                        return false
                    }()
                    Button { store.open(.agent(agentId: agentId, threadId: thread.id)) } label: {
                        HStack(spacing: 6) {
                            Text(thread.isMain ? String(localized: "Main Chat") : (thread.branch ?? thread.title))
                                .fontDesign(thread.isCoding ? .monospaced : .default).lineLimit(1)
                            if thread.busy { StatusDot(color: Theme.working, size: 6) }
                        }
                        .font(.system(size: 13.5))
                        .foregroundStyle(on ? Theme.text : Theme.muted)
                        .padding(.horizontal, 12).frame(height: 32)
                        .background(on ? Theme.card : .clear, in: RoundedRectangle(cornerRadius: 9))
                        .overlay(RoundedRectangle(cornerRadius: 9).stroke(on ? Theme.border : .clear))
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        Button(String(localized: "Rename"), systemImage: "pencil") {
                            newTitle = thread.title
                            renaming = thread
                        }
                    }
                }
                Button { store.open(.agent(agentId: agentId, threadId: nil)) } label: {
                    Image(systemName: "plus").font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.muted)
                        .frame(width: 32, height: 32)
                }
                .accessibilityLabel(String(localized: "New Chat"))
            }
            .padding(.horizontal, 14).padding(.vertical, 8)
        }
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.line).frame(height: 1) }
    }

    private func codingBar(_ thread: MThread) -> some View {
        HStack(spacing: 10) {
            if let project = thread.projectName { Text(project) }
            if let branch = thread.branch { Text(branch).fontDesign(.monospaced) }
            if thread.worktree { Text("Worktree") }
            Spacer(minLength: 0)
            if let pr = thread.prURL, let url = URL(string: pr) {
                Link(destination: url) {
                    Text(pr.split(separator: "/").last.map { "PR #\($0)" } ?? "PR").foregroundStyle(Theme.accentText)
                }
            }
        }
        .font(.system(size: 12.5)).foregroundStyle(Theme.muted).lineLimit(1)
        .padding(.horizontal, 16).frame(height: 34)
        .background(Theme.panel)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.line).frame(height: 1) }
    }

    // MARK: Messages

    private var allowCards: [MNeedsYou] {
        guard case let .agent(agentId, threadId) = target else { return [] }
        return store.needsYou.filter { ($0.kind == .command || $0.kind == .computer) && $0.agentId == agentId && ($0.threadId == threadId || $0.threadId == nil) }
    }

    private var messagesList: some View {
        let messages = store.messages(for: target)
        let pending = store.pendingLive(for: target)
        return ScrollViewReader { proxy in
            ScrollView {
                // A plain stack: at most 80 messages, and a lazy one anchored to the bottom can leave cells blank.
                VStack(alignment: .leading, spacing: 12) {
                    if messages.isEmpty, pending.isEmpty {
                        emptyState.padding(.top, 60)
                    }
                    ForEach(messages) { message in
                        MessageRow(message: message, live: store.live[message.id], isChannel: channel != nil, agentId: target.agentId)
                            .id(message.id)
                    }
                    ForEach(pending, id: \.0) { id, run in
                        MessageRow(message: MMessage(id: id, role: .agent, agentId: channel != nil ? run.agentId : nil, text: "",
                                                     streaming: true, createdAt: Int64(Date().timeIntervalSince1970 * 1000)),
                                   live: run, isChannel: channel != nil, agentId: target.agentId)
                            .id(id)
                    }
                    ForEach(allowCards) { item in AllowCard(item: item).id(item.id) }
                    Color.clear.frame(height: 1).id("bottom")
                }
                .padding(.horizontal, 16).padding(.vertical, 14)
                .frame(maxWidth: 760)
                .frame(maxWidth: .infinity)
            }
            .defaultScrollAnchor(.bottom)
            .scrollDismissesKeyboard(.interactively)
            .onAppear { proxy.scrollTo("bottom", anchor: .bottom) }
            .onChange(of: messages.count) { old, _ in
                if old == 0 { proxy.scrollTo("bottom", anchor: .bottom) }
            }
            .onChange(of: messages.last?.id) { _, _ in withAnimation { proxy.scrollTo("bottom", anchor: .bottom) } }
            .onChange(of: pending.map(\.1.text.count).reduce(0, +)) { _, _ in proxy.scrollTo("bottom", anchor: .bottom) }
            .onChange(of: allowCards.count) { _, _ in withAnimation { proxy.scrollTo("bottom", anchor: .bottom) } }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 8) {
            if let agent {
                LetterTile(name: agent.name, color: agent.color, size: 56)
                Text(agent.name).font(.system(size: 17, weight: .semibold))
                Text(agent.title).font(.system(size: 13.5)).foregroundStyle(Theme.muted).multilineTextAlignment(.center)
            } else if let channel {
                Text("# " + channel.name).font(.system(size: 17, weight: .semibold))
                Text(channel.title).font(.system(size: 13.5)).foregroundStyle(Theme.muted)
            }
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: Composer

    private var composer: some View {
        VStack(spacing: 8) {
            let queued = store.queued(for: target)
            if !queued.isEmpty {
                VStack(spacing: 6) {
                    ForEach(queued) { item in
                        QueuedRow(item: item, canSend: store.canSend,
                                  sendNow: { store.sendQueuedNow(item) },
                                  remove: { store.removeQueued(item) },
                                  edit: {
                                      editingQueued = item
                                      queuedDraft = item.text
                                  })
                    }
                }
                .alert(String(localized: "Edit Queued Message"), isPresented: Binding(
                    get: { editingQueued != nil }, set: { if !$0 { editingQueued = nil } })) {
                    TextField(String(localized: "Message"), text: $queuedDraft, axis: .vertical)
                    Button(String(localized: "Cancel"), role: .cancel) { editingQueued = nil }
                    Button(String(localized: "Save")) {
                        if let item = editingQueued, queuedDraft != item.text { store.editQueued(item, text: queuedDraft) }
                        editingQueued = nil
                    }
                }
            }
            if dictation.isActive || dictation.error != nil {
                DictationStatusBar(dictation: dictation)
            }
            if !photoData.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack {
                        ForEach(Array(photoData.enumerated()), id: \.offset) { i, data in
                            if let image = UIImage(data: data) {
                                Image(uiImage: image).resizable().scaledToFill().frame(width: 56, height: 56)
                                    .clipShape(RoundedRectangle(cornerRadius: 10))
                                    .overlay(alignment: .topTrailing) {
                                        Button {
                                            photoData.remove(at: i)
                                            if i < photos.count { photos.remove(at: i) }
                                        } label: {
                                            Image(systemName: "xmark.circle.fill").foregroundStyle(.white, .black.opacity(0.6))
                                        }
                                        .accessibilityLabel(String(localized: "Remove Photo"))
                                    }
                            }
                        }
                    }
                }
            }
            HStack(alignment: .bottom, spacing: 8) {
                if target.agentId != nil {
                    PhotosPicker(selection: $photos, maxSelectionCount: 4, matching: .images) {
                        Image(systemName: "plus").font(.system(size: 18, weight: .medium)).foregroundStyle(Theme.muted)
                            .frame(width: 38, height: 38).background(Theme.card, in: Circle())
                    }
                    .accessibilityLabel(String(localized: "Add Photos"))
                    .disabled(!store.canSend)
                }
                let suggestion = self.suggestion
                TextField(suggestion?.suggestion ?? placeholder, text: $draft, axis: .vertical)
                    .lineLimit(1...6)
                    .focused($focused)
                    .font(.system(size: 15.5))
                    .padding(.leading, 14).padding(.vertical, 9)
                    .padding(.trailing, suggestion == nil ? 14 : 62)
                    .background(RoundedRectangle(cornerRadius: 20).stroke(Theme.border))
                    .overlay(alignment: .trailing) {
                        if suggestion != nil {
                            Button(String(localized: "Use"), action: useSuggestion)
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(Theme.accent)
                                .padding(.horizontal, 10).padding(.vertical, 5)
                                .background(Theme.card, in: Capsule())
                                .padding(.trailing, 6)
                                .accessibilityLabel(String(localized: "Use Suggestion"))
                                .accessibilityHint(suggestion?.suggestion ?? "")
                        }
                    }
                    // A swipe right on the composer uses the suggestion too.
                    .simultaneousGesture(DragGesture(minimumDistance: 24).onEnded { value in
                        guard suggestion != nil, value.translation.width > 60,
                              abs(value.translation.height) < abs(value.translation.width) / 2 else { return }
                        useSuggestion()
                    })
                    .disabled(!store.canSend)
                    .onChange(of: draft) { _, value in
                        dictation.edited(value)
                        // Typing ignores the suggestion.
                        if !value.isEmpty { dismissSuggestion() }
                    }
                    .onChange(of: dictation.isActive) { _, active in if active { dismissSuggestion() } }
                    .onChange(of: photoData.count) { _, count in if count > 0 { dismissSuggestion() } }
                    // iPad keyboard: Tab uses the suggestion, Esc dismisses it.
                    .onKeyPress(.tab) {
                        guard suggestion != nil else { return .ignored }
                        useSuggestion()
                        return .handled
                    }
                    .onKeyPress(.escape) {
                        if dictation.isActive {
                            dictation.cancel()
                            return .handled
                        }
                        guard suggestion != nil else { return .ignored }
                        dismissSuggestion()
                        return .handled
                    }
                    .onKeyPress(.return, phases: .down) { press in
                        // Hardware keyboard: Return sends, Shift-Return adds a line (⌘Return also sends).
                        if press.modifiers.contains(.shift) { return .ignored }
                        // While dictating, Return stops and the words stay to edit.
                        if dictation.isActive {
                            Task { @MainActor in dictation.stop() }
                            return .handled
                        }
                        // After the key event ends, or the text view writes its text back over the cleared draft.
                        Task { @MainActor in send() }
                        return .handled
                    }
                Button(action: toggleDictation) {
                    Image(systemName: dictation.isActive ? "mic.fill" : "mic")
                        .font(.system(size: 16, weight: dictation.isActive ? .semibold : .regular))
                        .foregroundStyle(dictation.isActive ? Theme.onAccent : Theme.muted)
                        .frame(width: 38, height: 38)
                        .background(dictation.isActive ? Theme.accent : Theme.card, in: Circle())
                }
                .accessibilityLabel(dictation.isActive ? String(localized: "Stop Dictation") : String(localized: "Dictate"))
                .disabled(!store.canSend && !dictation.isActive)
                if store.isBusy(target), draft.isEmpty, !dictation.isActive {
                    Button { store.stop(target) } label: {
                        Image(systemName: "stop.fill").font(.system(size: 14)).foregroundStyle(Theme.text)
                            .frame(width: 38, height: 38).background(Theme.raised, in: Circle())
                    }
                    .accessibilityLabel(String(localized: "Stop"))
                    .keyboardShortcut(".", modifiers: .command)
                } else {
                    Button(action: send) {
                        Image(systemName: "arrow.up").font(.system(size: 16, weight: .bold))
                            .foregroundStyle(canSendDraft ? Theme.onAccent : Theme.faint)
                            .frame(width: 38, height: 38).background(canSendDraft ? Theme.accent : Theme.raised, in: Circle())
                    }
                    .disabled(!canSendDraft)
                    .accessibilityLabel(String(localized: "Send"))
                    .keyboardShortcut(.return, modifiers: .command)
                }
            }
            if !store.macOnline {
                Text("Your Mac is offline. You can read, and send once it’s back.").font(.system(size: 12)).foregroundStyle(Theme.muted)
            }
        }
        .padding(.horizontal, 12).padding(.top, 8).padding(.bottom, 10)
        .background(Theme.bg)
        .overlay(alignment: .top) { Rectangle().fill(Theme.line).frame(height: 1) }
    }

    private var placeholder: String {
        if let channel { return String(localized: "Message # \(channel.name)") }
        if let agent { return String(localized: "Message \(agent.name)") }
        return String(localized: "Message")
    }

    /// The reply whose suggested next prompt shows in the empty composer (PRD 7.24).
    private var suggestion: MMessage? {
        guard draft.isEmpty, photoData.isEmpty, !dictation.isActive, allowCards.isEmpty else { return nil }
        return store.nextPrompt(for: target)
    }

    /// Use: fills the composer with the suggestion to edit or send. It's never sent on its own.
    private func useSuggestion() {
        guard let message = suggestion, let text = message.suggestion else { return }
        store.dismissedSuggestions.insert(message.id)
        draft = text
        focused = true
    }

    private func dismissSuggestion() {
        guard let message = store.nextPrompt(for: target) else { return }
        store.dismissedSuggestions.insert(message.id)
    }

    private var canSendDraft: Bool {
        store.canSend && (!draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !photoData.isEmpty)
    }

    private func toggleDictation() {
        if dictation.isActive {
            dictation.stop()
        } else {
            dictation.start(current: draft) { draft = $0 }
        }
    }

    private func send() {
        // Send while dictating: the last words go in first.
        if dictation.isActive {
            dictation.stop { send() }
            return
        }
        guard canSendDraft else { return }
        store.sendMessage(draft.trimmingCharacters(in: .whitespacesAndNewlines), photos: photoData, in: target)
        draft = ""
        photos = []
        photoData = []
    }

    static func scaled(_ image: UIImage, max side: CGFloat = 2048) -> UIImage {
        let scale = min(1, side / max(image.size.width, image.size.height))
        guard scale < 1 else { return image }
        let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        return UIGraphicsImageRenderer(size: size).image { _ in image.draw(in: CGRect(origin: .zero, size: size)) }
    }
}

// MARK: - Message

/// One message queued on the Mac while the chat works (PRD 7.25): tap the text to edit it, Send Now sends just
/// this one, ✕ removes it. Sending… shows until the agent reads it.
struct QueuedRow: View {
    let item: MQueued
    let canSend: Bool
    let sendNow: () -> Void
    let remove: () -> Void
    let edit: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            if item.sending {
                ProgressView().controlSize(.mini)
                Text("Sending").font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.accentText)
            } else {
                Image(systemName: "clock").font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.faint)
                Text("Queued").font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.muted)
            }
            if item.fileCount > 0 {
                Image(systemName: "photo").font(.system(size: 11)).foregroundStyle(Theme.faint)
            }
            Text(item.text.replacingOccurrences(of: "\n", with: " "))
                .font(.system(size: 14)).foregroundStyle(Theme.text).lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .onTapGesture { if !item.sending, canSend { edit() } }
                .accessibilityAddTraits(item.sending ? [] : .isButton)
                .accessibilityHint(item.sending ? "" : String(localized: "Edits the queued message"))
            if !item.sending {
                Button(action: sendNow) {
                    Label(String(localized: "Send Now"), systemImage: "arrow.up")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(Theme.onAccent)
                        .padding(.horizontal, 10).padding(.vertical, 6)
                        .background(Theme.accent, in: Capsule())
                }
                .disabled(!canSend)
                Button(action: remove) {
                    Image(systemName: "xmark").font(.system(size: 11, weight: .bold)).foregroundStyle(Theme.muted)
                        .frame(width: 28, height: 28).background(Theme.raised, in: Circle())
                }
                .accessibilityLabel(String(localized: "Remove from Queue"))
                .disabled(!canSend)
            }
        }
        .padding(.leading, 12).padding(.trailing, 6).padding(.vertical, 6)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 14))
    }
}

struct MessageRow: View {
    @Environment(MobileStore.self) private var store
    let message: MMessage
    var live: LiveRun?
    var isChannel: Bool
    var agentId: String?
    @State private var showSteps = false

    private var text: String {
        if let live, live.text.count > message.text.count { return live.text }
        return message.text
    }
    private var steps: [MStep] {
        if let live, live.steps.count > message.steps.count { return live.steps }
        return message.steps
    }
    private var plan: [MPlanItem] { live?.plan ?? message.plan ?? [] }
    private var streaming: Bool { (live.map { !$0.done } ?? false) || message.streaming }

    var body: some View {
        switch message.role {
        case .user:
            VStack(alignment: .trailing, spacing: 6) {
                files
                if !message.text.isEmpty {
                    Text(message.text).font(.system(size: 15.5)).foregroundStyle(Theme.text)
                        .padding(.horizontal, 13).padding(.vertical, 10)
                        .background(Theme.userBubble, in: RoundedRectangle(cornerRadius: 18))
                        .overlay(RoundedRectangle(cornerRadius: 18).stroke(Theme.userBorder))
                        .textSelection(.enabled)
                }
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
            .padding(.leading, 40)
        case .system:
            Text(message.text).font(.system(size: 12)).foregroundStyle(Theme.faint)
                .frame(maxWidth: .infinity)
        case .agent:
            VStack(alignment: .leading, spacing: 6) {
                if isChannel, let a = store.agent(message.agentId ?? live?.agentId) {
                    Text(a.name).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Color(hex: a.color)).padding(.leading, 4)
                }
                if !plan.isEmpty { PlanCard(items: plan, working: streaming) }
                if !steps.isEmpty || streaming { stepsLine }
                if showSteps { stepsList }
                if !text.isEmpty {
                    Markdown(text)
                        .markdownTheme(.crewbase)
                        .markdownSoftBreakMode(.lineBreak)
                        .textSelection(.enabled)
                        .padding(.horizontal, 13).padding(.vertical, 10)
                        .background(Theme.card, in: RoundedRectangle(cornerRadius: 18))
                        .overlay(RoundedRectangle(cornerRadius: 18).stroke(Theme.line))
                } else if streaming {
                    TypingDots().padding(.horizontal, 13).padding(.vertical, 12)
                        .background(Theme.card, in: RoundedRectangle(cornerRadius: 18))
                }
                if let error = message.error, !error.isEmpty {
                    Label(error, systemImage: "exclamationmark.triangle").font(.system(size: 12.5)).foregroundStyle(Theme.error)
                }
                files
                if !message.reactions.isEmpty {
                    HStack(spacing: 6) {
                        ForEach(message.reactions, id: \.emoji) { r in
                            Text("\(r.emoji) \(r.count)").font(.system(size: 12.5))
                                .padding(.horizontal, 8).padding(.vertical, 3)
                                .background(r.mine ? Theme.accent.opacity(0.18) : Theme.card, in: Capsule())
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.trailing, 24)
            .contextMenu {
                Button(String(localized: "Copy"), systemImage: "doc.on.doc") { UIPasteboard.general.string = text }
                if let agentId, case let .agent(_, threadId?) = store.openChat {
                    ForEach(["👍", "❤️", "🎉", "👀"], id: \.self) { emoji in
                        Button(String(localized: "React \(emoji)")) {
                            store.command(.react(threadId: threadId, messageId: message.id, agentId: agentId, emoji: emoji))
                        }
                    }
                }
            }
        }
    }

    private var stepsLine: some View {
        Button { withAnimation(.snappy) { showSteps.toggle() } } label: {
            HStack(spacing: 6) {
                StatusDot(color: streaming ? Theme.working : Theme.faint, size: 7)
                Text(stepsSummary).lineLimit(1)
                Image(systemName: showSteps ? "chevron.down" : "chevron.right").font(.system(size: 10, weight: .semibold))
            }
            .font(.system(size: 12.5)).foregroundStyle(Theme.muted)
        }
        .buttonStyle(.plain)
        .padding(.leading, 4)
        .accessibilityLabel(stepsSummary)
        .accessibilityHint(String(localized: "Shows the steps"))
    }

    private var stepsSummary: String {
        let last = steps.suffix(2).map(\.name).joined(separator: ", ")
        if steps.isEmpty { return String(localized: "Thinking…") }
        return String(localized: "\(steps.count) steps · \(last)")
    }

    private var stepsList: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(steps.enumerated()), id: \.offset) { _, step in
                VStack(alignment: .leading, spacing: 1) {
                    Text(step.name).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Theme.soft)
                    if !step.detail.isEmpty {
                        Text(step.detail).font(.system(size: 12, design: .monospaced)).foregroundStyle(Theme.muted).lineLimit(3)
                    }
                }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.panel, in: RoundedRectangle(cornerRadius: 12))
    }

    @ViewBuilder
    private var files: some View {
        ForEach(message.files) { file in
            if file.isImage {
                FileImage(file: file)
            } else {
                HStack(spacing: 8) {
                    Image(systemName: "doc").foregroundStyle(Theme.muted)
                    Text(file.name).font(.system(size: 13.5)).lineLimit(1)
                    Text(ByteCountFormatter.string(fromByteCount: file.size, countStyle: .file)).font(.system(size: 12)).foregroundStyle(Theme.faint)
                }
                .padding(.horizontal, 12).padding(.vertical, 9)
                .background(Theme.card, in: RoundedRectangle(cornerRadius: 12))
            }
        }
    }
}

struct FileImage: View {
    @Environment(MobileStore.self) private var store
    let file: MFile

    var body: some View {
        Group {
            if let data = store.files[file.path], let image = UIImage(data: data) {
                Image(uiImage: image).resizable().scaledToFit()
            } else {
                RoundedRectangle(cornerRadius: 14).fill(Theme.card)
                    .overlay(ProgressView().tint(Theme.muted))
                    .frame(height: 140)
            }
        }
        .frame(maxWidth: 300, maxHeight: 260)
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(Theme.border))
        .accessibilityLabel(file.name)
        .onAppear { store.requestFile(file.path) }
    }
}

struct TypingDots: View {
    @State private var phase = 0.0
    var body: some View {
        HStack(spacing: 4) {
            ForEach(0..<3) { i in
                Circle().fill(Theme.muted).frame(width: 6, height: 6)
                    .opacity(0.35 + 0.65 * abs(sin(phase + Double(i) * 0.6)))
            }
        }
        .onAppear { withAnimation(.linear(duration: 1.2).repeatForever(autoreverses: false)) { phase = .pi } }
        .accessibilityLabel(String(localized: "Working"))
    }
}

/// "Builder wants to push": Allow, Always Allow, Deny (PRD 7.18 on the phone).
struct AllowCard: View {
    @Environment(MobileStore.self) private var store
    let item: MNeedsYou

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                if let a = store.agent(item.agentId) { LetterTile(name: a.name, color: a.color, size: 30) }
                Text(item.title).font(.system(size: 15, weight: .semibold))
            }
            if item.kind == .command {
                Text(item.detail).font(.system(size: 13, design: .monospaced)).foregroundStyle(Theme.text)
                    .padding(10).frame(maxWidth: .infinity, alignment: .leading)
                    .background(Theme.bg, in: RoundedRectangle(cornerRadius: 10))
                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(Theme.line))
                    .textSelection(.enabled)
            } else {
                Text(item.detail).font(.system(size: 13)).foregroundStyle(Theme.muted)
            }
            if let reason = item.reason, !reason.isEmpty {
                Text(reason).font(.system(size: 12.5)).foregroundStyle(Theme.muted)
            }
            HStack(spacing: 8) {
                Button(item.kind == .computer ? String(localized: "Allow for This Run") : String(localized: "Allow")) {
                    store.command(.answer(needsYouId: item.id, kind: item.kind, allow: true, always: false))
                }
                .buttonStyle(PrimaryButtonStyle())
                Button(String(localized: "Deny")) {
                    store.command(.answer(needsYouId: item.id, kind: item.kind, allow: false, always: false))
                }
                .buttonStyle(SecondaryButtonStyle())
            }
            if item.kind == .command, let rule = item.rule {
                Button(String(localized: "Always Allow “\(rule)”")) {
                    store.command(.answer(needsYouId: item.id, kind: item.kind, allow: true, always: true))
                }
                .font(.system(size: 13.5)).foregroundStyle(Theme.accentText).frame(maxWidth: .infinity)
            }
        }
        .padding(14)
        .background(Theme.panel, in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(Theme.accent.opacity(0.6)))
        .disabled(!store.canSend)
    }
}

// MARK: - Threads

/// The agent's chats: main, others and coding chats (board M2, right phone).
struct ThreadsSheet: View {
    @Environment(MobileStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let agentId: String

    var body: some View {
        NavigationStack {
            List {
                Button {
                    store.open(.agent(agentId: agentId, threadId: nil))
                    dismiss()
                } label: {
                    Label(String(localized: "New Chat"), systemImage: "square.and.pencil").foregroundStyle(Theme.accentText)
                }
                .listRowBackground(Theme.card)
                ForEach(store.threads[agentId] ?? []) { thread in
                    Button {
                        store.open(.agent(agentId: agentId, threadId: thread.id))
                        dismiss()
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(thread.isMain ? String(localized: "Main Chat") : (thread.branch ?? thread.title))
                                    .font(.system(size: 15, weight: .medium)).foregroundStyle(Theme.text)
                                    .fontDesign(thread.isCoding ? .monospaced : .default)
                                if thread.isCoding {
                                    Text([thread.projectName, thread.worktree ? String(localized: "Worktree") : nil, thread.prURL.map { _ in "PR" }]
                                        .compactMap { $0 }.joined(separator: " · "))
                                        .font(.system(size: 12)).foregroundStyle(Theme.muted)
                                } else if !thread.isMain {
                                    Text(thread.updatedAt.shortTime).font(.system(size: 12)).foregroundStyle(Theme.muted)
                                }
                            }
                            Spacer()
                            if thread.busy { StatusDot(color: Theme.working) }
                        }
                    }
                    .listRowBackground(Theme.card)
                }
            }
            .scrollContentBackground(.hidden)
            .background(Theme.bg)
            .navigationTitle(store.agent(agentId)?.name ?? "")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button(String(localized: "Done")) { dismiss() } }
            }
            .onAppear { store.send(.threads(agentId: agentId)) }
        }
        .presentationDetents([.medium, .large])
    }
}

extension MarkdownUI.Theme {
    /// The basic theme with Crewbase colors. (Block-style closures are avoided: MarkdownUI's block
    /// configuration closures trip Swift 6 isolation checks, as on the Mac.)
    @MainActor static var crewbase: MarkdownUI.Theme {
        MarkdownUI.Theme.basic
            .text {
                ForegroundColor(Theme.soft)
                FontSize(15.5)
            }
            .link {
                ForegroundColor(Theme.accentText)
            }
            .code {
                FontFamilyVariant(.monospaced)
                FontSize(.em(0.88))
                BackgroundColor(Theme.raised)
            }
    }
}
