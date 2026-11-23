import CrewbaseCore
import AppKit
import SwiftUI

// MARK: - Floating popover

enum CBPopoverEdge {
    case below, above, trailing
}

/// Presents SwiftUI content in a borderless panel attached to the anchor view, so menus and popovers
/// use the app's panel look instead of the system popover or menu chrome. Closes on Escape, on a click
/// outside, or when `isPresented` turns false.
private struct PopoverAnchor<Popup: View>: NSViewRepresentable {
    @Binding var isPresented: Bool
    var edge: CBPopoverEdge
    /// Menus take keyboard focus; hover popovers don't.
    var takesFocus: Bool
    var popup: Popup

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        context.coordinator.anchor = view
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        let coordinator = context.coordinator
        coordinator.dismiss = { isPresented = false }
        if isPresented {
            coordinator.show(AnyView(popup), edge: edge, takesFocus: takesFocus)
        } else {
            coordinator.close()
        }
    }

    static func dismantleNSView(_ view: NSView, coordinator: Coordinator) {
        coordinator.close()
    }

    @MainActor
    final class Coordinator {
        weak var anchor: NSView?
        var dismiss: () -> Void = {}
        private var panel: PopoverPanel?
        private var host: NSHostingView<AnyView>?
        private var monitors: [Any] = []

        func show(_ content: AnyView, edge: CBPopoverEdge, takesFocus: Bool) {
            guard let anchor, let window = anchor.window else { return }
            let root = AnyView(content
                .background(RoundedRectangle(cornerRadius: Theme.menuRadius, style: .continuous).fill(Theme.panel))
                .overlay(RoundedRectangle(cornerRadius: Theme.menuRadius, style: .continuous).strokeBorder(Theme.lineStrong))
                .clipShape(RoundedRectangle(cornerRadius: Theme.menuRadius, style: .continuous))
                .environment(\.cbDismissPopover, CBDismissAction { [weak self] in self?.dismiss() }))
            if let host {
                host.rootView = root
            } else {
                let host = NSHostingView(rootView: root)
                let panel = PopoverPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                                         backing: .buffered, defer: false)
                panel.isOpaque = false
                panel.backgroundColor = .clear
                panel.hasShadow = true
                panel.level = .popUpMenu
                panel.acceptsKey = takesFocus
                panel.contentView = host
                panel.appearance = window.effectiveAppearance
                self.host = host
                self.panel = panel
                window.addChildWindow(panel, ordered: .above)
                installMonitors()
            }
            guard let host, let panel else { return }
            let size = host.fittingSize
            let rect = anchor.convert(anchor.bounds, to: nil)
            let screenRect = window.convertToScreen(rect)
            var origin: NSPoint
            switch edge {
            case .below:
                origin = NSPoint(x: screenRect.minX, y: screenRect.minY - 6 - size.height)
            case .above:
                origin = NSPoint(x: screenRect.minX, y: screenRect.maxY + 6)
            case .trailing:
                origin = NSPoint(x: screenRect.maxX + 8, y: screenRect.midY - size.height / 2)
            }
            if let screen = window.screen?.visibleFrame {
                origin.x = min(max(origin.x, screen.minX + 8), screen.maxX - size.width - 8)
                origin.y = min(max(origin.y, screen.minY + 8), screen.maxY - size.height - 8)
            }
            panel.setFrame(NSRect(origin: origin, size: size), display: true)
            if !panel.isVisible { panel.orderFront(nil) }
            if takesFocus { panel.makeKey() }
        }

        private func installMonitors() {
            let mouse = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
                guard let self, let panel = self.panel else { return event }
                if let anchor = self.anchor, event.window === anchor.window,
                   anchor.bounds.contains(anchor.convert(event.locationInWindow, from: nil)) {
                    // The anchor's own click toggles the popover.
                    return event
                }
                if event.window !== panel {
                    // Clicking the anchor again toggles; let that click through to the anchor.
                    self.dismiss()
                }
                return event
            }
            let keys = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, event.keyCode == 53 else { return event } // Escape
                self.dismiss()
                return nil
            }
            let outside = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
                Task { @MainActor in self?.dismiss() }
            }
            monitors = [mouse, keys, outside].compactMap { $0 }
        }

        func close() {
            for monitor in monitors { NSEvent.removeMonitor(monitor) }
            monitors = []
            if let panel {
                panel.parent?.removeChildWindow(panel)
                panel.orderOut(nil)
            }
            panel = nil
            host = nil
        }
    }
}

final class PopoverPanel: NSPanel {
    var acceptsKey = true
    override var canBecomeKey: Bool { acceptsKey }
    override var canBecomeMain: Bool { false }
}

struct CBDismissAction: Sendable {
    let action: @MainActor @Sendable () -> Void
    @MainActor func callAsFunction() { action() }
}

private struct DismissPopoverKey: EnvironmentKey {
    static let defaultValue = CBDismissAction {}
}

extension EnvironmentValues {
    /// Closes the enclosing `cbPopover`.
    var cbDismissPopover: CBDismissAction {
        get { self[DismissPopoverKey.self] }
        set { self[DismissPopoverKey.self] = newValue }
    }
}

/// Carries the app model into the popover's own hosting view.
private struct PopoverModifier<Popup: View>: ViewModifier {
    @Binding var isPresented: Bool
    var edge: CBPopoverEdge
    var takesFocus: Bool
    var popup: Popup
    @Environment(AppModel.self) private var model: AppModel?
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        content.background(PopoverAnchor(isPresented: $isPresented, edge: edge, takesFocus: takesFocus,
                                         popup: popup.environment(model).environment(\.colorScheme, colorScheme)))
    }
}

extension View {
    /// Shows `content` in a custom panel next to this view.
    func cbPopover<Popup: View>(isPresented: Binding<Bool>, edge: CBPopoverEdge = .below, takesFocus: Bool = true,
                                @ViewBuilder content: () -> Popup) -> some View {
        modifier(PopoverModifier(isPresented: isPresented, edge: edge, takesFocus: takesFocus, popup: content()))
    }
}

// MARK: - Menus

/// The body of a custom menu: padding 6 inside the panel.
struct CBMenu<Content: View>: View {
    var width: CGFloat = 240
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 1, content: content)
            .padding(6)
            .frame(width: width, alignment: .leading)
    }
}

struct CBMenuGroupLabel: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text.uppercased())
            .font(.system(size: 11, weight: .semibold))
            .tracking(0.6)
            .foregroundStyle(Theme.groupLabel)
            .padding(.horizontal, 9)
            .padding(.top, 6)
            .padding(.bottom, 3)
            .accessibilityAddTraits(.isHeader)
    }
}

struct CBMenuSeparator: View {
    var body: some View { Rectangle().fill(Theme.line).frame(height: 1).padding(.vertical, 4) }
}

/// A menu row: hover fill, check when selected; closes the menu after its action.
/// The name and color a menu row draws as a space tile.
struct SpaceTile {
    let name: String
    let color: String

    init(_ space: Space?) {
        name = space?.name ?? String(localized: "Personal")
        color = space?.color ?? SpaceIcon.personalColor
    }
}

struct CBMenuRow: View {
    let title: String
    var subtitle: String?
    var symbol: String?
    /// A space tile drawn in place of `symbol`.
    var space: SpaceTile?
    var checked = false
    var destructive = false
    let action: () -> Void
    @Environment(\.cbDismissPopover) private var dismiss
    @Environment(\.isEnabled) private var enabled
    @State private var hovering = false

    var body: some View {
        Button {
            dismiss()
            action()
        } label: {
            HStack(spacing: 8) {
                if let space {
                    SpaceIcon(name: space.name, color: space.color, size: 16)
                } else if let symbol {
                    Image(systemName: symbol).frame(width: 16).foregroundStyle(destructive ? Theme.error : Theme.muted)
                }
                // Rows never wrap: long titles shrink a little, then truncate (PRD 7.3.5).
                VStack(alignment: .leading, spacing: 1) {
                    // Full size whenever it fits (a bare minimumScaleFactor shrank short titles too).
                    ViewThatFits(in: .horizontal) {
                        Text(title).fixedSize()
                        Text(title).lineLimit(1).truncationMode(.tail).minimumScaleFactor(0.85)
                    }
                    .font(.system(size: 13)).foregroundStyle(destructive ? Theme.error : Theme.text)
                    if let subtitle {
                        Text(subtitle).font(.system(size: 11)).foregroundStyle(Theme.faint)
                            .lineLimit(1).truncationMode(.tail)
                    }
                }
                .layoutPriority(1)
                Spacer(minLength: 10)
                if checked {
                    Image(systemName: "checkmark").font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.accentText)
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 7)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(hovering ? Theme.cardRaised : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(CBPlainFocusStyle(radius: 7))
        .focusEffectDisabled()
        .opacity(enabled ? 1 : 0.45)
        .onHover { hovering = enabled && $0 }
        .accessibilityAddTraits(checked ? .isSelected : [])
    }
}

/// A menu row that opens a page inside the same menu (the design system has no submenus): a trailing
/// "›", and it doesn't close the menu.
struct CBMenuPageRow: View {
    let title: String
    var symbol: String?
    let action: () -> Void
    @Environment(\.isEnabled) private var enabled
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if let symbol { Image(systemName: symbol).frame(width: 16).foregroundStyle(Theme.muted) }
                Text(title).font(.system(size: 13)).foregroundStyle(Theme.text).lineLimit(1).fixedSize()
                Spacer(minLength: 10)
                Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold)).foregroundStyle(Theme.groupLabel)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 7)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(hovering ? Theme.cardRaised : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(CBPlainFocusStyle(radius: 7))
        .focusEffectDisabled()
        .opacity(enabled ? 1 : 0.45)
        .onHover { hovering = enabled && $0 }
    }
}

/// The back row at the top of a menu page: "‹ Title".
struct CBMenuBackRow: View {
    let title: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: "chevron.left").font(.system(size: 10, weight: .semibold)).foregroundStyle(Theme.muted)
                Text(title).font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.muted)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(hovering ? Theme.cardRaised : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(CBPlainFocusStyle(radius: 7))
        .focusEffectDisabled()
        .onHover { hovering = $0 }
        .accessibilityLabel(String(localized: "Back"))
    }
}

/// Any view that opens a custom menu when clicked.
struct CBMenuButton<Label: View, Menu: View>: View {
    var edge: CBPopoverEdge = .below
    var accessibilityLabel: String
    @ViewBuilder var label: () -> Label
    @ViewBuilder var menu: () -> Menu
    @State private var open = false

    var body: some View {
        Button {
            open.toggle()
        } label: {
            label()
        }
        .buttonStyle(CBPlainFocusStyle())
        .focusEffectDisabled()
        .cbPopover(isPresented: $open, edge: edge) { menu() }
        .accessibilityLabel(accessibilityLabel)
    }
}

// MARK: - Select

/// A field-styled pill with the value and a chevron; opens a custom menu of options.
struct CBSelect<Value: Hashable>: View {
    let label: String
    @Binding var selection: Value
    let options: [(value: Value, title: String)]
    var width: CGFloat?
    @State private var open = false

    var body: some View {
        let current = options.first { $0.value == selection }?.title ?? ""
        Button {
            open.toggle()
        } label: {
            HStack(spacing: 8) {
                Text(current).font(.system(size: 13)).foregroundStyle(Theme.text).lineLimit(1)
                Spacer(minLength: 6)
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(Theme.muted)
            }
            .modifier(CBFieldChrome(focused: open))
            .frame(width: width)
            .contentShape(Rectangle())
        }
        .buttonStyle(CBPlainFocusStyle(radius: Theme.fieldRadius))
        .focusEffectDisabled()
        .cbPopover(isPresented: $open) {
            CBMenu(width: max(width ?? 200, 200)) {
                // Long lists (languages) scroll.
                if options.count > 14 {
                    ScrollView {
                        VStack(spacing: 0) { rows }
                    }
                    .frame(height: 340)
                } else {
                    rows
                }
            }
        }
        .accessibilityLabel(label)
        .accessibilityValue(current)
    }

    private var rows: some View {
        ForEach(options, id: \.value) { option in
            CBMenuRow(title: option.title, checked: option.value == selection) { selection = option.value }
        }
    }
}

// MARK: - Sheet

/// A dialog drawn inside the window: dimmed backdrop, panel with header, body and footer.
struct CBSheetPanel<Content: View, Footer: View>: View {
    let title: String
    var width: CGFloat = 480
    let close: () -> Void
    @ViewBuilder var content: () -> Content
    @ViewBuilder var footer: () -> Footer

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(title).font(.system(size: 16, weight: .semibold)).accessibilityAddTraits(.isHeader)
                Spacer()
                Button(action: close) { Image(systemName: "xmark") }
                    .buttonStyle(CBIconButtonStyle(size: 28))
                    .accessibilityLabel("Close")
                    .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 20)
            .padding(.top, 16)
            .padding(.bottom, 12)
            VStack(alignment: .leading, spacing: 14, content: content)
                .padding(.horizontal, 20)
                .padding(.bottom, 18)
            CBDivider()
            HStack(spacing: 8) {
                Spacer()
                footer()
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
        }
        .frame(width: width)
        .foregroundStyle(Theme.text)
        .background(RoundedRectangle(cornerRadius: Theme.sheetRadius, style: .continuous).fill(Theme.panel))
        .overlay(RoundedRectangle(cornerRadius: Theme.sheetRadius, style: .continuous).strokeBorder(Theme.lineStrong))
        .shadow(color: .black.opacity(0.5), radius: 20, y: 12)
    }
}

extension View {
    /// Presents a `CBSheetPanel` over this view with a 60% black backdrop.
    func cbSheet<Sheet: View>(isPresented: Bool, @ViewBuilder sheet: () -> Sheet) -> some View {
        overlay {
            if isPresented {
                ZStack {
                    Color.black.opacity(0.6).ignoresSafeArea()
                        .contentShape(Rectangle())
                        .onTapGesture {}
                        .accessibilityHidden(true)
                    // VoiceOver stays inside the dialog while it's open.
                    sheet().accessibilityAddTraits(.isModal)
                }
                .transition(.opacity)
            }
        }
    }
}

// MARK: - Toast

/// A short message at the bottom of the window, with an optional action (e.g. Undo).
struct CBToastMessage: Identifiable {
    let id = UUID()
    let text: String
    var actionTitle: String?
    var action: (@MainActor () -> Void)?
    /// Seconds before it goes away on its own.
    var duration: Double = 6
    /// Runs when the toast goes away without its action (timed out, closed, or replaced).
    var onExpire: (@MainActor () -> Void)?
}

struct CBToast: View {
    let message: CBToastMessage
    /// `expired` is false when the action was used.
    let dismiss: (_ expired: Bool) -> Void

    var body: some View {
        HStack(spacing: 12) {
            Text(message.text).font(.system(size: 13)).foregroundStyle(Theme.text).lineLimit(1)
            if let title = message.actionTitle, let action = message.action {
                Button(title) {
                    action()
                    dismiss(false)
                }
                .buttonStyle(CBLinkButtonStyle())
            }
            Button { dismiss(true) } label: { Image(systemName: "xmark").font(.system(size: 9, weight: .bold)) }
                .buttonStyle(CBIconButtonStyle(size: 22))
                .accessibilityLabel("Dismiss")
        }
        .padding(.leading, 14)
        .padding(.trailing, 6)
        .padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: Theme.menuRadius, style: .continuous).fill(Theme.panel))
        .overlay(RoundedRectangle(cornerRadius: Theme.menuRadius, style: .continuous).strokeBorder(Theme.lineStrong))
        .shadow(color: .black.opacity(0.4), radius: 14, y: 8)
        .task(id: message.id) {
            try? await Task.sleep(for: .seconds(message.duration))
            if !Task.isCancelled { dismiss(true) }
        }
        .accessibilityElement(children: .contain)
    }
}

extension View {
    /// Shows `message` as a toast at the bottom of this view.
    func cbToast(_ message: CBToastMessage?, dismiss: @escaping (_ expired: Bool) -> Void) -> some View {
        overlay(alignment: .bottom) {
            if let message {
                CBToast(message: message, dismiss: dismiss)
                    .padding(.bottom, 22)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
    }
}
