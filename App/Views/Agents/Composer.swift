import AppKit
import CrewbaseCore
import SwiftUI

/// Where a composer sends and how it looks. The main window's chat and the dock's quick chat share
/// the composer and differ only here.
struct ComposerConfig {
    /// The thread the composer sends into; nil is a new chat.
    var threadId: String?
    var focusToken: Int
    var error: String?
    /// Narrow layout for the dock panel.
    var compact = false
    var allowsAttachments = true
    /// Helper text under the field.
    var helper: String?
    var send: (String) -> Void
    /// ⌘Return; nil when the composer has no background send.
    var sendInBackground: ((String) -> Void)?
    var stop: () -> Void
    /// Replaces "Message <Name>".
    var placeholder: String?
    /// Overrides the thread's busy state (channels: any member running).
    var busy: Bool?
    /// Tab or Return in the field; returns true when handled (accepts the highlighted @ suggestion).
    var onTab: (() -> Bool)?
    /// Up and Down arrows in the field; returns true when handled (moves through @ suggestions).
    var onArrow: ((_ up: Bool) -> Bool)?
    /// Return still sends while the thread runs (Queue or Steer, PRD 7.3.4); `busyHelper` says which.
    var sendsWhileBusy = false
    var busyHelper: String?
    /// Messages waiting in Queue mode, and what each row offers (PRD 7.25): remove, Send Now, edit in place.
    var queued: [QueuedMessage] = []
    var removeQueued: ((String) -> Void)?
    var sendQueuedNow: ((String) -> Void)?
    var editQueued: ((_ id: String, _ text: String) -> Void)?
    /// ⌘Return while busy: sends the message now instead of queueing it (PRD 7.25). Idle, ⌘Return keeps
    /// `sendInBackground`.
    var sendNow: ((String) -> Void)?
    /// The "+" menu (PRD 7.3.6); nil shows a plain attach button.
    var plusMenu: ComposerPlusMenu?
    /// Esc in the field; returns true when handled (the dock collapses). Nil keeps the text view's own Esc.
    var onCancel: (() -> Bool)?
    /// Which composer dictation writes to (PRD 7.21); nil derives it: the dock's, or the chat's.
    var dictationKey: String?
    /// Whose suggested next prompt shows as ghost text (`NextPromptKey`, PRD 7.24); nil shows none.
    var nextPromptKey: String?
}

/// What the composer's "+" menu offers. Side Question and New Chat are nil where they don't apply.
struct ComposerPlusMenu {
    var useSkill: () -> Void
    var sideQuestion: (() -> Void)?
    /// Main chat only.
    var newChat: (() -> Void)?
}

struct Composer: View {
    @Environment(AppModel.self) private var model
    /// Who the composer writes to, for the placeholder and accessibility label.
    let name: String
    /// Whose pending attachments show (an agent id); nil hides attachments.
    let attachmentKey: String?
    @Binding var text: String
    let config: ComposerConfig
    @State private var height: CGFloat = 22
    @State private var focused = false
    @State private var plusOpen = false
    @State private var dictationToken = UUID()

    init(agent: Agent, text: Binding<String>, config: ComposerConfig) {
        self.init(name: agent.name, attachmentKey: agent.id, text: text, config: config)
    }

    init(name: String, attachmentKey: String?, text: Binding<String>, config: ComposerConfig) {
        self.name = name
        self.attachmentKey = attachmentKey
        self._text = text
        self.config = config
    }

    private var allowsAttachments: Bool { config.allowsAttachments && attachmentKey != nil }
    private var dictationKey: String {
        config.dictationKey ?? (config.compact ? DictationKeys.dock : DictationKeys.chat(attachmentKey ?? name))
    }
    private var dictating: Bool { model.speech.isActive(dictationKey) }
    private var busy: Bool { config.busy ?? model.isThreadBusy(config.threadId) }
    private var pendingFiles: [URL] {
        allowsAttachments ? attachmentKey.flatMap { model.pendingAttachments[$0] } ?? [] : []
    }
    /// The suggested next prompt, shown only while the composer is empty and the chat is idle (PRD 7.24).
    private var suggestion: String? {
        guard text.isEmpty, !busy, !dictating, pendingFiles.isEmpty else { return nil }
        return model.nextPrompt(for: config.nextPromptKey)
    }

    var body: some View {
        VStack(spacing: 6) {
            if let error = config.error {
                Text(error)
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.error)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if !config.queued.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(config.queued) { item in
                        QueuedMessageRow(item: item, compact: config.compact, remove: config.removeQueued,
                                         sendNow: config.sendQueuedNow, edit: config.editQueued)
                    }
                }
            }
            let pending = allowsAttachments ? attachmentKey.flatMap { model.pendingAttachments[$0] } ?? [] : []
            let images = pending.filter { AttachmentKind.of($0.path) == .image }
            // Images show as thumbnails only (with [Image #N] in the text); other files keep their chips.
            let files = pending.filter { AttachmentKind.of($0.path) != .image }
            // Chips sit beside the text only when there's room: in the narrow dock (compact) they'd squeeze
            // the text view to nothing, so they take their own row there, as they do past two files.
            let chipsInline = !config.compact && files.count <= 2
            VStack(alignment: .leading, spacing: 6) {
            if dictating {
                DictationBar(level: model.speech.level, phase: model.speech.phase, compact: config.compact)
            } else if let failure = model.speech.failure, failure.key == dictationKey {
                DictationFailureBar(failure: failure)
            }
            if !images.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(Array(images.enumerated()), id: \.element) { index, url in
                            ComposerThumbnail(url: url, number: index + 1, open: { openImage(url) }) { remove(url) }
                        }
                    }
                    .padding(.top, 6)
                    .padding(.horizontal, 6)
                    .padding(.bottom, 2)
                }
            }
            if !files.isEmpty, !chipsInline {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(files, id: \.self) { url in chip(url) }
                    }
                    .padding(.horizontal, 2)
                }
            }
            HStack(alignment: .bottom, spacing: 6) {
                if allowsAttachments {
                    if let plus = config.plusMenu {
                        Button { plusOpen.toggle() } label: {
                            Image(systemName: "plus").font(.system(size: 14, weight: .medium))
                        }
                        .buttonStyle(CBIconButtonStyle(size: 30, on: plusOpen))
                        .background(RoundedRectangle(cornerRadius: Theme.buttonRadius, style: .continuous).fill(Theme.cardRaised))
                        .padding(.bottom, 2)
                        .help("Add")
                        .accessibilityLabel("Add")
                        .cbPopover(isPresented: $plusOpen, edge: .above) { plusMenu(plus) }
                        #if DEBUG
                        .onChange(of: model.debugPlusMenu) { if model.debugPlusMenu { plusOpen = true } }
                        .onAppear {
                            if model.debugPlusMenu {
                                Task {
                                    try? await Task.sleep(for: .milliseconds(700))
                                    plusOpen = true
                                }
                            }
                        }
                        #endif
                    } else {
                        Button { model.chooseAttachments(agentId: attachmentKey) } label: {
                            Image(systemName: "paperclip").font(.system(size: 15))
                        }
                        .buttonStyle(CBIconButtonStyle(size: 32))
                        .help("Attach Files")
                        .accessibilityLabel("Attach Files")
                    }
                }
                if !files.isEmpty, chipsInline {
                    HStack(spacing: 5) {
                        ForEach(files, id: \.self) { url in chip(url) }
                    }
                    .padding(.bottom, 6)
                }
                ZStack(alignment: .topLeading) {
                    if text.isEmpty {
                        if let suggestion {
                            NextPromptGhost(text: suggestion)
                                .padding(.top, 2)
                                .allowsHitTesting(false)
                        } else {
                            Text(config.placeholder ?? String(localized: "Message \(name)"))
                                .font(.system(size: 14))
                                .foregroundStyle(Theme.faint)
                                .lineLimit(1)
                                .padding(.top, 2)
                                .allowsHitTesting(false)
                        }
                    }
                    ComposerTextView(text: $text, height: $height, focused: $focused, focusToken: config.focusToken,
                                     onCommandSubmit: config.sendInBackground == nil && config.sendNow == nil
                                         ? nil : { submitCommandReturn() },
                                     onTab: config.onTab, onTabKey: { acceptSuggestion() }, onArrow: config.onArrow,
                                     onCancel: { cancelPressed() },
                                     onPaste: allowsAttachments ? { handlePaste($0, before: $1) } : nil) {
                        submit()
                    }
                    .frame(height: height)
                    .accessibilityLabel(config.placeholder ?? String(localized: "Message \(name)"))
                    .accessibilityHint(suggestion.map { String(localized: "Suggested: \($0). Press Tab to use it.") } ?? "")
                }
                .padding(.vertical, 6)
                .padding(.leading, allowsAttachments ? 0 : 6)
                .frame(minWidth: 80)
                .layoutPriority(1)

                if model.speech.isEnabled || dictating {
                Button { model.speech.toggle(dictationKey) } label: {
                    Image(systemName: dictating ? "mic.fill" : "mic")
                        .font(.system(size: 15, weight: dictating ? .semibold : .regular))
                        .foregroundStyle(dictating ? Theme.accent : Theme.muted)
                }
                .buttonStyle(CBIconButtonStyle(size: 32, on: dictating))
                .padding(.bottom, 1)
                .help(dictating ? String(localized: "Stop Dictation") : micHelp)
                .accessibilityLabel(dictating ? String(localized: "Stop Dictation") : String(localized: "Dictate"))
                }

                if busy {
                    Button(action: config.stop) {
                        RoundedRectangle(cornerRadius: 2.5)
                            .fill(Theme.stopInk)
                            .frame(width: 11, height: 11)
                            .frame(width: 34, height: 34)
                            .background(Circle().fill(Theme.stopFill))
                    }
                    .buttonStyle(.plain)
                    .focusEffectDisabled()
                    .help("Stop")
                    .accessibilityLabel("Stop")
                } else {
                    let empty = text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && pending.isEmpty
                    Button(action: submit) {
                        // Empty, it's a plain gray circle: a faded teal one read as broken.
                        Image(systemName: "arrow.up")
                            .font(.system(size: 14, weight: .bold))
                            .foregroundStyle(empty ? Theme.faint : Theme.accentInk)
                            .frame(width: 34, height: 34)
                            .background(Circle().fill(empty ? Color.white.opacity(0.08) : Theme.accent))
                    }
                    .buttonStyle(.plain)
                    .focusEffectDisabled()
                    .disabled(empty)
                    .help("Send")
                    .accessibilityLabel("Send")
                }
            }
            }
            .padding(.leading, 6)
            .padding(.trailing, 8)
            .padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: Theme.composerRadius, style: .continuous).fill(Theme.card))
            .overlay(RoundedRectangle(cornerRadius: Theme.composerRadius, style: .continuous)
                .strokeBorder(focused ? Theme.accent : Theme.lineStrong))
            if busy, config.sendsWhileBusy, let helper = config.busyHelper {
                Text(helper)
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.faint)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 4)
            } else if let helper = config.helper {
                Text(helper)
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.faint)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 4)
            }
        }
        .onAppear(perform: registerDictation)
        .onDisappear { model.speech.unregister(key: dictationKey, token: dictationToken) }
        .onChange(of: config.threadId) { registerDictation() }
        .onChange(of: busy) { registerDictation() }
        .onChange(of: dictationKey) { old, _ in
            model.speech.unregister(key: old, token: dictationToken)
            registerDictation()
        }
        .onChange(of: text) { _, value in
            model.speech.composerEdited(dictationKey, text: value)
            registerDictation()
            // Typing or pasting dismisses the suggestion (Tab already took it).
            if !value.isEmpty { model.dismissNextPrompt(config.nextPromptKey) }
        }
        .onChange(of: model.nextPrompt(for: config.nextPromptKey)) { _, value in
            // One that arrives after the person started writing is dismissed right away.
            if value != nil, !text.isEmpty || !pendingFiles.isEmpty { model.dismissNextPrompt(config.nextPromptKey) }
        }
        .onChange(of: dictating) { _, value in if value { model.dismissNextPrompt(config.nextPromptKey) } }
        .onChange(of: pendingFiles.count) { _, count in if count > 0 { model.dismissNextPrompt(config.nextPromptKey) } }
        .onChange(of: focused) { _, value in model.speech.focusChanged(key: dictationKey, focused: value) }
        .frame(maxWidth: 760)
        .padding(.horizontal, config.compact ? 12 : 24)
        .padding(.bottom, config.compact ? 12 : 18)
        .padding(.top, 4)
        .frame(maxWidth: .infinity)
    }

    private func chip(_ url: URL) -> some View {
        FileChip(name: url.lastPathComponent, symbol: AttachmentKind.of(url.path) == .image ? "photo" : "doc",
                 size: ((try? FileManager.default.attributesOfItem(atPath: url.path)[.size]) as? NSNumber)?.int64Value) {
            remove(url)
        }
    }

    /// ✕ on a file. For an image, its `[Image #N]` mentions go too and later images move up a number.
    private func remove(_ url: URL) {
        guard let key = attachmentKey else { return }
        let images = (model.pendingAttachments[key] ?? []).filter { AttachmentKind.of($0.path) == .image }
        if let index = images.firstIndex(of: url) { text = ImageTokens.removing(index + 1, from: text) }
        model.discardAttachment(url, agentId: key)
    }

    /// A click on a thumbnail shows the image large.
    private func openImage(_ url: URL) {
        let workspace = attachmentKey.flatMap { model.agent(id: $0)?.workspaceDir } ?? url.deletingLastPathComponent().path
        model.openViewer(.image(source: url.path, workspace: workspace))
    }

    private func plusMenu(_ plus: ComposerPlusMenu) -> some View {
        CBMenu(width: 210) {
            CBMenuRow(title: String(localized: "Attach Files"), symbol: "paperclip") { model.chooseAttachments(agentId: attachmentKey) }
            Button {
                plusOpen = false
                plus.useSkill()
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "sparkles").frame(width: 16).foregroundStyle(Theme.muted)
                    Text("Use a Skill").font(.system(size: 13)).foregroundStyle(Theme.text)
                    Spacer(minLength: 10)
                    Text("$").font(.system(size: 12, design: .monospaced)).foregroundStyle(Theme.faint)
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 7)
                .contentShape(Rectangle())
            }
            .buttonStyle(CBMenuRowButtonStyle())
            if let side = plus.sideQuestion {
                CBMenuRow(title: String(localized: "Side Question"), symbol: "questionmark.bubble") { side() }
            }
            if let newChat = plus.newChat {
                CBMenuRow(title: String(localized: "New Chat"), symbol: "square.and.pencil") { newChat() }
            }
        }
    }

    /// ⌘V or Edit › Paste: files copied in Finder attach; image data (a screenshot, Preview, a browser's Copy
    /// Image) is saved as a pasted PNG and attached like a dropped image; text pastes as text (PRD 7.25).
    /// Returns what to type at the caret: `[Image #N]` for each image, as Claude Code's CLI does ("" when the
    /// paste only attached files), or nil to paste as text.
    private func handlePaste(_ pasteboard: NSPasteboard, before previous: Character?) -> String? {
        guard let key = attachmentKey else { return nil }
        let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        var added: [URL] = []
        switch FocusTextView.pasteChoice(pasteboard) {
        case .files:
            let before = Set(model.pendingAttachments[key] ?? [])
            model.attach(urls, agentId: key)
            added = (model.pendingAttachments[key] ?? []).filter { !before.contains($0) }
        case .image:
            // Several images copied at once (Photos, Preview's sidebar) each become an attachment.
            added = FocusTextView.pastedPNGs(pasteboard).compactMap { model.pasteImage($0, agentId: key) }
            guard !added.isEmpty else { return nil }
        case .text:
            return nil
        }
        let images = (model.pendingAttachments[key] ?? []).filter { AttachmentKind.of($0.path) == .image }
        var insert = ""
        var last = previous
        for url in added {
            guard let index = images.firstIndex(of: url) else { continue }
            let token = ImageTokens.insertion(index + 1, after: last)
            insert += token
            last = token.last
        }
        return insert
    }

    private var micHelp: String {
        if let spec = model.speech.settings.pushToTalk {
            return String(localized: "Dictate (or hold \(spec.display))")
        }
        return String(localized: "Dictate")
    }

    /// Lets the speech model read, write and send this composer's text.
    private func registerDictation() {
        let binding = $text
        let model = self.model
        let config = self.config
        let files = allowsAttachments ? attachmentKey : nil
        let key = dictationKey
        model.speech.register(DictationTarget(key: dictationKey, name: name, token: dictationToken,
                                              text: { binding.wrappedValue },
                                              setText: { binding.wrappedValue = $0 },
                                              send: { Self.send(model: model, config: config, attachmentKey: files, text: binding, dictationKey: key) }))
    }

    /// Esc: cancels dictation first, then dismisses the suggestion, then whatever the composer's owner does.
    private func cancelPressed() -> Bool {
        if dictating {
            model.speech.cancel()
            return true
        }
        if suggestion != nil {
            model.dismissNextPrompt(config.nextPromptKey)
            return true
        }
        return config.onCancel?() ?? false
    }

    /// Tab: puts the suggestion into the composer as real text, ready to edit or send. Never sends.
    private func acceptSuggestion() -> Bool {
        guard let suggestion else { return false }
        model.dismissNextPrompt(config.nextPromptKey)
        text = suggestion
        return true
    }

    /// Return: stops dictation (the words stay to edit), else sends.
    private func submit() {
        if dictating {
            model.speech.stop()
            return
        }
        send()
    }

    private func send() {
        Self.send(model: model, config: config, attachmentKey: allowsAttachments ? attachmentKey : nil, text: $text,
                  dictationKey: dictationKey)
    }

    /// Sends the text (and pending files) as Return does. Static so dictation can call it after the view's
    /// update, without reading the environment.
    private static func send(model: AppModel, config: ComposerConfig, attachmentKey: String?, text: Binding<String>,
                             dictationKey: String) {
        let busy = config.busy ?? model.isThreadBusy(config.threadId)
        guard !busy || config.sendsWhileBusy else { return }
        let value = text.wrappedValue
        let hasFiles = !(attachmentKey.flatMap { model.pendingAttachments[$0] } ?? []).isEmpty
        guard !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || hasFiles else { return }
        text.wrappedValue = ""
        model.speech.composerSent(dictationKey)
        config.send(value)
    }

    /// ⌘Return: while a reply runs, sends the message now (PRD 7.25); otherwise hands the text off as a
    /// background task. Returns false when the composer has neither.
    private func submitCommandReturn() -> Bool {
        let action = busy ? config.sendNow : config.sendInBackground
        guard let action else { return false }
        // Dictating: ⌘Return stops first (the last words are still coming in); press it again to send.
        if dictating {
            model.speech.stop()
            return true
        }
        let value = text
        let hasFiles = allowsAttachments && !(attachmentKey.flatMap { model.pendingAttachments[$0] } ?? []).isEmpty
        guard !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || hasFiles else { return true }
        text = ""
        model.speech.composerSent(dictationKey)
        action(value)
        return true
    }
}

/// One queued message above the composer (PRD 7.25): click the text to edit it (Return saves, Esc
/// cancels), Send Now to send just this one, ✕ to remove it. Once sent it shows Sending… until the agent
/// reads it.
struct QueuedMessageRow: View {
    let item: QueuedMessage
    var compact = false
    var remove: ((String) -> Void)?
    var sendNow: ((String) -> Void)?
    var edit: ((String, String) -> Void)?
    @State private var editing = false
    @State private var draft = ""
    @FocusState private var fieldFocused: Bool

    var body: some View {
        HStack(spacing: 7) {
            if item.sending {
                ProgressView().controlSize(.mini).frame(width: 12, height: 12)
                Text("Sending").font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.accent)
            } else {
                Image(systemName: "clock").font(.system(size: 10, weight: .semibold)).foregroundStyle(Theme.faint)
                Text("Queued").font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.muted)
            }
            if !item.attachments.isEmpty {
                Image(systemName: "paperclip").font(.system(size: 10)).foregroundStyle(Theme.faint)
                    .help(item.attachments.map { ($0 as NSString).lastPathComponent }.joined(separator: ", "))
            }
            if editing {
                TextField("", text: $draft)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.text)
                    .focused($fieldFocused)
                    .onSubmit(save)
                    .onExitCommand { editing = false }
                    .onChange(of: fieldFocused) { _, focused in if !focused, editing { save() } }
                    .accessibilityLabel("Edit Queued Message")
            } else {
                Text(item.text.replacingOccurrences(of: "\n", with: " ")).font(.system(size: 12)).foregroundStyle(Theme.text)
                    .lineLimit(1).truncationMode(.tail)
                    .contentShape(Rectangle())
                    .onTapGesture { startEditing() }
                    .help(edit != nil && !item.sending ? String(localized: "Click to edit") : item.text)
            }
            Spacer(minLength: 4)
            if !item.sending, !editing {
                if let sendNow {
                    Button { sendNow(item.id) } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "arrow.up").font(.system(size: 9, weight: .bold))
                            if !compact { Text("Send Now").font(.system(size: 11, weight: .semibold)) }
                        }
                    }
                    .buttonStyle(.cb(.secondary, .small))
                    .help("Send Now")
                    .accessibilityLabel("Send Now")
                }
                if let remove {
                    Button { remove(item.id) } label: {
                        Image(systemName: "xmark").font(.system(size: 9, weight: .bold))
                    }
                    .buttonStyle(CBIconButtonStyle(size: 20))
                    .help("Remove from Queue")
                    .accessibilityLabel("Remove Queued Message")
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.cardRaised))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
            .strokeBorder(editing ? Theme.accent : .clear))
    }

    private func startEditing() {
        guard edit != nil, !item.sending else { return }
        draft = item.text
        editing = true
        DispatchQueue.main.async { fieldFocused = true }
    }

    private func save() {
        guard editing else { return }
        editing = false
        if draft != item.text { edit?(item.id, draft) }
    }
}

/// An auto-growing plain-text editor. Return sends; Shift-Return inserts a new line.
struct ComposerTextView: NSViewRepresentable {
    @Binding var text: String
    @Binding var height: CGFloat
    @Binding var focused: Bool
    var focusToken: Int
    /// ⌘Return; returns true when handled.
    var onCommandSubmit: (() -> Bool)?
    var onTab: (() -> Bool)?
    /// The Tab key only (not Return), after `onTab`: accepts the suggested next prompt.
    var onTabKey: (() -> Bool)?
    var onArrow: ((Bool) -> Bool)?
    /// Esc; returns true when handled. (NSTextView's own Esc opens word completion.)
    var onCancel: (() -> Bool)?
    /// ⌘V with the character before the caret; returns the text to insert when it took the pasteboard
    /// (images and files), nil to paste as text.
    var onPaste: ((NSPasteboard, Character?) -> String?)?
    var onSubmit: () -> Void

    static let minHeight: CGFloat = 22
    static let maxHeight: CGFloat = 180

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let textView = FocusTextView()
        textView.updateDragTypeRegistration()
        // Writing Tools' inline button draws beside the caret, over the paperclip or + button.
        if #available(macOS 15.0, *) { textView.writingToolsBehavior = .none }
        textView.onFocusChange = { [weak coordinator = context.coordinator] in coordinator?.setFocused($0) }
        textView.onCommandReturn = { [weak coordinator = context.coordinator] in
            coordinator?.parent.onCommandSubmit?() ?? false
        }
        textView.onPaste = { [weak coordinator = context.coordinator] pasteboard, previous in
            coordinator?.parent.onPaste?(pasteboard, previous)
        }
        textView.takesPastedAttachments = { [weak coordinator = context.coordinator] in
            coordinator?.parent.onPaste != nil
        }
        textView.delegate = context.coordinator
        textView.isRichText = false
        textView.importsGraphics = false
        textView.allowsUndo = true
        textView.font = .systemFont(ofSize: 14)
        textView.textColor = .labelColor
        textView.drawsBackground = false
        textView.textContainerInset = NSSize(width: 0, height: 2)
        textView.textContainer?.lineFragmentPadding = 0
        textView.textContainer?.widthTracksTextView = true
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.string = text

        let scroll = NSScrollView()
        scroll.documentView = textView
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        context.coordinator.textView = textView
        DispatchQueue.main.async { textView.window?.makeFirstResponder(textView) }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let textView = context.coordinator.textView else { return }
        if textView.string != text {
            textView.string = text
            // Text put in from outside (a suggestion, dictation) leaves the caret at its end.
            textView.setSelectedRange(NSRange(location: (text as NSString).length, length: 0))
            context.coordinator.recalculateHeight()
        }
        if context.coordinator.lastFocusToken != focusToken {
            context.coordinator.lastFocusToken = focusToken
            DispatchQueue.main.async { textView.window?.makeFirstResponder(textView) }
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: ComposerTextView
        weak var textView: NSTextView?
        var lastFocusToken: Int

        init(_ parent: ComposerTextView) {
            self.parent = parent
            self.lastFocusToken = parent.focusToken
        }

        func setFocused(_ value: Bool) {
            let binding = parent.$focused
            DispatchQueue.main.async { binding.wrappedValue = value }
        }

        func textDidChange(_ notification: Notification) {
            guard let textView else { return }
            parent.text = textView.string
            recalculateHeight()
        }

        func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            if selector == #selector(NSResponder.insertTab(_:)) {
                if parent.onTab?() == true { return true }
                // Then the suggested next prompt; with neither, Tab works as before.
                return parent.onTabKey?() ?? false
            }
            if selector == #selector(NSResponder.moveUp(_:)) { return parent.onArrow?(true) ?? false }
            if selector == #selector(NSResponder.moveDown(_:)) { return parent.onArrow?(false) ?? false }
            if selector == #selector(NSResponder.cancelOperation(_:)) { return parent.onCancel?() ?? false }
            guard selector == #selector(NSResponder.insertNewline(_:)) else { return false }
            let flags = NSApp.currentEvent?.modifierFlags ?? []
            if flags.contains(.shift) || flags.contains(.option) {
                textView.insertNewlineIgnoringFieldEditor(nil)
                return true
            }
            // Return picks the highlighted @ suggestion when the list is open.
            if parent.onTab?() == true { return true }
            parent.onSubmit()
            return true
        }

        func recalculateHeight() {
            guard let textView, let container = textView.textContainer,
                  let layout = textView.layoutManager else { return }
            layout.ensureLayout(for: container)
            let used = layout.usedRect(for: container).height + textView.textContainerInset.height * 2
            let clamped = min(max(used, ComposerTextView.minHeight), ComposerTextView.maxHeight)
            if abs(clamped - parent.height) > 0.5 {
                let binding = parent.$height
                DispatchQueue.main.async { binding.wrappedValue = clamped }
            }
        }
    }
}

/// Reports first-responder changes so the composer can draw its focus border.
final class FocusTextView: NSTextView {
    var onFocusChange: ((Bool) -> Void)?
    /// ⌘Return; returns true when handled.
    var onCommandReturn: (() -> Bool)?
    /// ⌘V with the character before the caret; returns what to insert when the pasteboard was taken (an image
    /// or files), nil to paste it as text.
    var onPaste: ((NSPasteboard, Character?) -> String?)?
    /// Whether this composer attaches pasted images and files (channels don't).
    var takesPastedAttachments: (() -> Bool)?

    override func paste(_ sender: Any?) {
        let range = selectedRange()
        let text = string as NSString
        let previous = range.location > 0 && range.location <= text.length
            ? Character(text.substring(with: NSRange(location: range.location - 1, length: 1))) : nil
        if let insert = onPaste?(NSPasteboard.general, previous) {
            // Typed like text, so undo and the composer's binding follow.
            if !insert.isEmpty { insertText(insert, replacementRange: range) }
            return
        }
        super.paste(sender)
    }

    /// PNG data for every image on the pasteboard, one per pasteboard item: PNG as it is, anything else
    /// (TIFF from a screenshot or Preview, JPEG, HEIC) converted.
    static func pastedPNGs(_ pasteboard: NSPasteboard) -> [Data] {
        let images = (pasteboard.pasteboardItems ?? []).compactMap { item -> Data? in
            if let png = item.data(forType: .png) { return png }
            for type in item.types where PasteDecision.imageTypes.contains(type.rawValue) {
                if let data = item.data(forType: type), let png = NSImage(data: data)?.pngData() { return png }
            }
            return nil
        }
        if !images.isEmpty { return images }
        return NSImage(pasteboard: pasteboard)?.pngData().map { [$0] } ?? []
    }

    /// What a paste would do with the pasteboard.
    static func pasteChoice(_ pasteboard: NSPasteboard) -> PasteChoice {
        let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        return PasteDecision.decide(types: (pasteboard.types ?? []).map(\.rawValue), hasFileURLs: !urls.isEmpty,
                                    string: pasteboard.string(forType: .string))
    }

    /// A plain-text view disables Paste (and so ⌘V) when the pasteboard holds only an image: it can't read
    /// image types. A composer that takes attachments keeps Paste on for images and files (PRD 7.25).
    override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        if item.action == #selector(paste(_:)), takesPastedAttachments?() == true, isEditable,
           Self.pasteChoice(NSPasteboard.general) != .text {
            return true
        }
        return super.validateUserInterfaceItem(item)
    }

    /// Files dropped on the text go to the chat's drop target, which attaches them, instead of being
    /// inserted as paths.
    override var acceptableDragTypes: [NSPasteboard.PasteboardType] {
        super.acceptableDragTypes.filter { $0 != .fileURL && $0 != NSPasteboard.PasteboardType("NSFilenamesPboardType") }
    }

    private func isCommandReturn(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        return (event.keyCode == 36 || event.keyCode == 76) && flags.contains(.command)
            && !flags.contains(.shift) && !flags.contains(.option) && !flags.contains(.control)
    }

    override func keyDown(with event: NSEvent) {
        if isCommandReturn(event), onCommandReturn?() == true { return }
        super.keyDown(with: event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.type == .keyDown, window?.firstResponder === self, isCommandReturn(event),
           onCommandReturn?() == true {
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    override func becomeFirstResponder() -> Bool {
        let ok = super.becomeFirstResponder()
        if ok { onFocusChange?(true) }
        return ok
    }

    override func resignFirstResponder() -> Bool {
        let ok = super.resignFirstResponder()
        if ok { onFocusChange?(false) }
        return ok
    }
}

/// Shown in the composer while it listens (PRD 7.21): a level meter, "Listening…" and the keys.
struct DictationBar: View {
    let level: Float
    let phase: SpeechModel.Phase
    var compact = false

    var body: some View {
        HStack(spacing: 8) {
            LevelMeter(level: phase == .listening ? level : 0)
            Text(status).font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.accent)
            Spacer(minLength: 6)
            if !compact {
                Text("Return to stop · Esc to cancel").font(.system(size: 11)).foregroundStyle(Theme.faint)
            }
        }
        .padding(.horizontal, 8)
        .padding(.top, 4)
        .accessibilityElement(children: .combine)
    }

    private var status: String {
        switch phase {
        case .starting: String(localized: "Starting…")
        case .finishing: String(localized: "Finishing…")
        default: String(localized: "Listening…")
        }
    }
}

/// Five bars that follow the microphone's level.
struct LevelMeter: View {
    let level: Float
    var barWidth: CGFloat = 3
    var maxHeight: CGFloat = 14
    var color: Color = Theme.accent
    private static let weights: [Float] = [0.55, 0.85, 1, 0.8, 0.5]

    var body: some View {
        HStack(alignment: .center, spacing: 2) {
            ForEach(Array(Self.weights.enumerated()), id: \.offset) { _, weight in
                Capsule()
                    .fill(color)
                    .frame(width: barWidth, height: max(barWidth, maxHeight * CGFloat(min(1, level * weight * 1.3))))
            }
        }
        .frame(height: maxHeight)
        .animation(.easeOut(duration: 0.08), value: level)
        .accessibilityHidden(true)
    }
}

/// Why dictation couldn't start, with Open System Settings when a permission is off.
private struct DictationFailureBar: View {
    @Environment(AppModel.self) private var model
    let failure: SpeechModel.Failure

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "mic.slash").font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.error)
                .padding(.top, 2)
            Text(failure.message).font(.system(size: 12)).foregroundStyle(Theme.error)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 6)
            if failure.permission {
                Button(String(localized: "Open System Settings")) {
                    model.speech.openSystemSettings(model.speech.microphone.isDenied ? .microphone : .speech)
                }
                .buttonStyle(.cb(.secondary, .small))
            }
            Button { model.speech.dismissFailure() } label: {
                Image(systemName: "xmark").font(.system(size: 9, weight: .bold))
            }
            .buttonStyle(CBIconButtonStyle(size: 20))
            .accessibilityLabel("Dismiss")
        }
        .padding(.horizontal, 8)
        .padding(.top, 4)
    }
}

/// A file waiting to be sent, or one sent with a message.
struct AttachmentChip: View {
    let name: String
    var remove: (() -> Void)?

    var body: some View {
        CBChip {
            Image(systemName: "doc").font(.system(size: 10)).foregroundStyle(Theme.muted)
            Text(name).foregroundStyle(Theme.text).lineLimit(1).truncationMode(.middle).frame(maxWidth: 180)
            if let remove {
                Button(action: remove) {
                    Image(systemName: "xmark").font(.system(size: 8, weight: .bold)).foregroundStyle(Theme.muted)
                }
                .buttonStyle(.plain)
                .focusEffectDisabled()
                .accessibilityLabel("Remove \(name)")
            }
        }
        .frame(height: 24)
    }
}

/// A pending image in the composer (PRD 7.25): a thumbnail with its number (the text's `[Image #N]`) and ✕ at
/// its top right; a click shows it large.
struct ComposerThumbnail: View {
    let url: URL
    var number: Int?
    var open: (() -> Void)?
    let remove: () -> Void
    @State private var image: NSImage?
    @State private var hovering = false

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
            } else {
                Theme.cardRaised
            }
        }
        .frame(width: 56, height: 44)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
            .strokeBorder(hovering && open != nil ? Theme.accent : Theme.lineStrong))
        .overlay(alignment: .bottomLeading) {
            if let number {
                Text("#\(number)")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(Theme.text)
                    .padding(.horizontal, 4)
                    .padding(.vertical, 1)
                    .background(Capsule().fill(Theme.panel.opacity(0.85)))
                    .padding(3)
                    .allowsHitTesting(false)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { open?() }
        .overlay(alignment: .topTrailing) {
            Button(action: remove) {
                Image(systemName: "xmark").font(.system(size: 7.5, weight: .bold)).foregroundStyle(Theme.text)
                    .frame(width: 16, height: 16)
                    .background(Circle().fill(Theme.lineStrong))
                    .overlay(Circle().strokeBorder(Theme.card, lineWidth: 1.5))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .focusEffectDisabled()
            .offset(x: 6, y: -6)
            .help("Remove Image")
            .accessibilityLabel(number.map { String(localized: "Remove Image \($0)") } ?? String(localized: "Remove \(url.lastPathComponent)"))
        }
        .onHover { hovering = $0 }
        .help(open != nil ? String(localized: "Click to enlarge") : url.lastPathComponent)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(number.map { String(localized: "Image \($0)") } ?? url.lastPathComponent)
        .accessibilityAddTraits(open != nil ? .isButton : [])
        .accessibilityAction { open?() }
        .task(id: url) { image = await ImageStore.loadLocal(url, maxSize: 160) }
    }
}

/// A plain menu row's hover look, for rows with custom content.
struct CBMenuRowButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { Styled(configuration: configuration) }

    private struct Styled: View {
        let configuration: ButtonStyleConfiguration
        @State private var hovering = false

        var body: some View {
            configuration.label
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(hovering ? Theme.cardRaised : .clear))
                .onHover { hovering = $0 }
                .focusEffectDisabled()
        }
    }
}

extension NSImage {
    /// PNG data of the image's best bitmap.
    func pngData() -> Data? {
        guard let tiff = tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) else { return nil }
        return rep.representation(using: .png, properties: [:])
    }
}

/// A suggested next prompt in an empty composer (PRD 7.24): faint text and a small Tab key.
struct NextPromptGhost: View {
    let text: String

    var body: some View {
        HStack(spacing: 8) {
            Text(text)
                .font(.system(size: 14))
                .foregroundStyle(Theme.faint)
                .lineLimit(1)
                .truncationMode(.tail)
            Text("Tab")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(Theme.faint)
                .padding(.horizontal, 5)
                .padding(.vertical, 1)
                .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous).strokeBorder(Theme.line))
                .fixedSize()
        }
        .accessibilityHidden(true)
    }
}
