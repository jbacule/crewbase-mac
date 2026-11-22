import AppKit
import SwiftUI

extension View {
    /// Centers the window's close, minimize and zoom buttons on the main window's header row, so they
    /// line up with the search field and the chat header instead of sitting above them.
    func centersWindowButtons(onRowHeight rowHeight: CGFloat = Theme.headerHeight) -> some View {
        background(WindowButtonsPositioner(rowHeight: rowHeight).frame(width: 0, height: 0))
    }
}

private struct WindowButtonsPositioner: NSViewRepresentable {
    let rowHeight: CGFloat

    func makeNSView(context: Context) -> WindowButtonsPositionerView { WindowButtonsPositionerView(rowHeight: rowHeight) }

    func updateNSView(_ view: WindowButtonsPositionerView, context: Context) {
        view.rowHeight = rowHeight
        view.apply()
    }
}

/// AppKit puts the buttons back at the top of the title bar whenever it lays the title bar out again
/// (resizing, leaving full screen, key changes), so this moves them again after each of those.
final class WindowButtonsPositionerView: NSView {
    var rowHeight: CGFloat
    private var observers: [NSObjectProtocol] = []

    init(rowHeight: CGFloat) {
        self.rowHeight = rowHeight
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        observers.forEach { NotificationCenter.default.removeObserver($0) }
        observers = []
        guard let window else { return }
        let names: [Notification.Name] = [
            NSWindow.didResizeNotification, NSWindow.didEndLiveResizeNotification,
            NSWindow.didExitFullScreenNotification, NSWindow.didBecomeKeyNotification,
            NSWindow.didResignKeyNotification, NSWindow.didChangeScreenNotification,
        ]
        for name in names {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.apply() }
            })
        }
        DispatchQueue.main.async { [weak self] in self?.apply() }
    }

    func apply() {
        guard let window, !window.styleMask.contains(.fullScreen) else { return }
        let buttons = [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton]
            .compactMap { window.standardWindowButton($0) }
        guard let bar = buttons.first?.superview else { return }
        for button in buttons {
            let height = button.frame.height
            // The title bar is shorter than the header row; keep the buttons inside it (they'd be clipped
            // below it), which leaves them at most a point above the row's exact center.
            let top = min(((rowHeight - height) / 2).rounded(), bar.bounds.height - height)
            let y = bar.isFlipped ? top : bar.bounds.height - top - height
            if button.frame.minY != y { button.setFrameOrigin(NSPoint(x: button.frame.minX, y: y)) }
        }
    }
    // No deinit cleanup needed: viewDidMoveToWindow removes the observers when the view leaves its window.
}
