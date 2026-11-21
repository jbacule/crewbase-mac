import AppKit
import CrewbaseCore
import SwiftUI

struct Composer: View {
    @Environment(AppModel.self) private var model
    let agent: Agent
    @Binding var text: String
    @State private var height: CGFloat = 22
    @State private var focused = false

    private var busy: Bool { model.isThreadBusy(model.selectedThreadId) }

    var body: some View {
        VStack(spacing: 6) {
            if let error = model.sendError {
                Text(error)
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.error)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack(alignment: .bottom, spacing: 10) {
                ZStack(alignment: .topLeading) {
                    if text.isEmpty {
                        Text("Message \(agent.name)")
                            .font(.system(size: 14))
                            .foregroundStyle(Theme.faint)
                            .padding(.top, 2)
                            .allowsHitTesting(false)
                    }
                    ComposerTextView(text: $text, height: $height, focused: $focused, focusToken: model.composerFocusToken) {
                        submit()
                    }
                    .frame(height: height)
                    .accessibilityLabel("Message \(agent.name)")
                }
                .padding(.vertical, 6)

                if busy {
                    Button(action: model.stop) {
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
                    let empty = text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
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
            .padding(.leading, 14)
            .padding(.trailing, 8)
            .padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous).fill(Theme.card))
            .overlay(RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous)
                .strokeBorder(focused ? Theme.accent : Theme.lineStrong))
        }
        .frame(maxWidth: 760)
        .padding(.horizontal, 24)
        .padding(.bottom, 18)
        .padding(.top, 4)
        .frame(maxWidth: .infinity)
    }

    private func submit() {
        guard !busy else { return }
        let value = text
        guard !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        text = ""
        model.send(value)
    }
}

/// An auto-growing plain-text editor. Return sends; Shift-Return inserts a new line.
struct ComposerTextView: NSViewRepresentable {
    @Binding var text: String
    @Binding var height: CGFloat
    @Binding var focused: Bool
    var focusToken: Int
    var onSubmit: () -> Void

    static let minHeight: CGFloat = 22
    static let maxHeight: CGFloat = 180

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let textView = FocusTextView()
        textView.onFocusChange = { [weak coordinator = context.coordinator] in coordinator?.setFocused($0) }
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
            guard selector == #selector(NSResponder.insertNewline(_:)) else { return false }
            let flags = NSApp.currentEvent?.modifierFlags ?? []
            if flags.contains(.shift) || flags.contains(.option) {
                textView.insertNewlineIgnoringFieldEditor(nil)
                return true
            }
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
