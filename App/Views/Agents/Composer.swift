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
    /// Messages waiting in Queue mode, and how to drop one.
    var queued: [String] = []
    var removeQueued: ((Int) -> Void)?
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
    private var busy: Bool { config.busy ?? model.isThreadBusy(config.threadId) }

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
                    ForEach(Array(config.queued.enumerated()), id: \.offset) { index, text in
                        HStack(spacing: 7) {
                            Image(systemName: "clock").font(.system(size: 10, weight: .semibold)).foregroundStyle(Theme.faint)
                            Text("Queued").font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.muted)
                            Text(text.replacingOccurrences(of: "\n", with: " ")).font(.system(size: 12)).foregroundStyle(Theme.text)
                                .lineLimit(1).truncationMode(.tail)
                            Spacer(minLength: 4)
                            if let remove = config.removeQueued {
                                Button { remove(index) } label: {
                                    Image(systemName: "xmark").font(.system(size: 9, weight: .bold))
                                }
                                .buttonStyle(CBIconButtonStyle(size: 20))
                                .help("Remove from Queue")
                                .accessibilityLabel("Remove Queued Message")
                            }
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.cardRaised))
                    }
                }
            }
            let files = allowsAttachments ? attachmentKey.flatMap { model.pendingAttachments[$0] } ?? [] : []
            if !files.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(files, id: \.self) { url in
                            AttachmentChip(name: url.lastPathComponent) {
                                if let key = attachmentKey { model.removeAttachment(url, agentId: key) }
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack(alignment: .bottom, spacing: 6) {
                if allowsAttachments {
                    Button(action: model.chooseAttachments) {
                        Image(systemName: "paperclip").font(.system(size: 15))
                    }
                    .buttonStyle(CBIconButtonStyle(size: 32))
                    .help("Attach Files")
                    .accessibilityLabel("Attach Files")
                }
                ZStack(alignment: .topLeading) {
                    if text.isEmpty {
                        Text(config.placeholder ?? String(localized: "Message \(name)"))
                            .font(.system(size: 14))
                            .foregroundStyle(Theme.faint)
                            .lineLimit(1)
                            .padding(.top, 2)
                            .allowsHitTesting(false)
                    }
                    ComposerTextView(text: $text, height: $height, focused: $focused, focusToken: config.focusToken,
                                     onCommandSubmit: config.sendInBackground == nil ? nil : { submitInBackground() },
                                     onTab: config.onTab, onArrow: config.onArrow) {
                        submit()
                    }
                    .frame(height: height)
                    .accessibilityLabel(config.placeholder ?? String(localized: "Message \(name)"))
                }
                .padding(.vertical, 6)
                .padding(.leading, allowsAttachments ? 0 : 6)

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
                    let empty = text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && files.isEmpty
                    Button(action: submit) {
                        Image(systemName: "arrow.up")
                            .font(.system(size: 14, weight: .bold))
                            .foregroundStyle(Theme.accentInk)
                            .frame(width: 34, height: 34)
                            .background(Circle().fill(Theme.accent))
                            .opacity(empty ? 0.45 : 1)
                    }
                    .buttonStyle(.plain)
                    .focusEffectDisabled()
                    .disabled(empty)
                    .help("Send")
                    .accessibilityLabel("Send")
                }
            }
            .padding(.leading, 6)
            .padding(.trailing, 8)
            .padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous).fill(Theme.card))
            .overlay(RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous)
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
        .frame(maxWidth: 760)
        .padding(.horizontal, config.compact ? 12 : 24)
        .padding(.bottom, config.compact ? 12 : 18)
        .padding(.top, 4)
        .frame(maxWidth: .infinity)
    }

    private func submit() {
        guard !busy || config.sendsWhileBusy else { return }
        let value = text
        let hasFiles = allowsAttachments && !(attachmentKey.flatMap { model.pendingAttachments[$0] } ?? []).isEmpty
        guard !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || hasFiles else { return }
        text = ""
        config.send(value)
    }

    /// ⌘Return: hand the text off as a background task. Returns false when there is nothing to send.
    private func submitInBackground() -> Bool {
        guard let sendInBackground = config.sendInBackground else { return false }
        let value = text
        guard !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return true }
        text = ""
        sendInBackground(value)
        return true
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
    var onArrow: ((Bool) -> Bool)?
    var onSubmit: () -> Void

    static let minHeight: CGFloat = 22
    static let maxHeight: CGFloat = 180

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let textView = FocusTextView()
        textView.onFocusChange = { [weak coordinator = context.coordinator] in coordinator?.setFocused($0) }
        textView.onCommandReturn = { [weak coordinator = context.coordinator] in
            coordinator?.parent.onCommandSubmit?() ?? false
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
            if selector == #selector(NSResponder.insertTab(_:)) { return parent.onTab?() ?? false }
            if selector == #selector(NSResponder.moveUp(_:)) { return parent.onArrow?(true) ?? false }
            if selector == #selector(NSResponder.moveDown(_:)) { return parent.onArrow?(false) ?? false }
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
