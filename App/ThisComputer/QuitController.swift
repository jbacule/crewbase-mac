import AppKit
import CrewbaseCore
import SwiftUI

/// Hold ⌘Q to Quit (PRD 7.16). A local event monitor sees ⌘Q before the menu does: when a hold is
/// needed it shows a small "Hold ⌘Q to Quit" overlay and quits only on a hold of about a second or a
/// second press within 1.5 seconds. Quit from the menu bar, the app menu with the mouse, and system
/// restart or shutdown never pass through here, so they quit at once.
@MainActor
final class QuitController {
    /// kVK_ANSI_Q.
    static let qKeyCode: UInt16 = 12

    private unowned let model: AppModel
    private var tracker = HoldToQuit()
    private var monitor: Any?
    private var overlay: NSPanel?
    private var hideWork: DispatchWorkItem?
    #if DEBUG
    /// Debug automation: stands in for the physical key state of synthetic presses.
    var debugHeld: Bool?
    /// Debug automation: records what happened instead of quitting, when set.
    var debugOnQuit: (() -> Void)?
    #endif

    init(model: AppModel) {
        self.model = model
    }

    func install() {
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp, .flagsChanged]) { [weak self] event in
            guard let self else { return event }
            return self.handle(event)
        }
    }

    private static func isCommandQ(_ event: NSEvent) -> Bool {
        event.keyCode == qKeyCode && event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            .subtracting([.capsLock, .numericPad, .function]) == .command
    }

    func handle(_ event: NSEvent) -> NSEvent? {
        switch event.type {
        case .keyDown:
            guard Self.isCommandQ(event) else { return event }
            let action = tracker.keyDown(at: ProcessInfo.processInfo.systemUptime, isRepeat: event.isARepeat,
                                         mode: model.appBehavior.quitHold, runsActive: model.runsActive)
            perform(action)
            return nil
        case .keyUp:
            if event.keyCode == Self.qKeyCode { tracker.keyUp() }
            return event
        case .flagsChanged:
            if !event.modifierFlags.contains(.command) { tracker.keyUp() }
            return event
        default:
            return event
        }
    }

    private func perform(_ action: HoldToQuit.Action) {
        switch action {
        case .none:
            break
        case .quit:
            quit()
        case .showOverlay(let checkAt):
            log.info("Hold ⌘Q: overlay shown (runs active: \(self.model.runsActive))")
            showOverlay()
            let delay = max(0, checkAt - ProcessInfo.processInfo.systemUptime)
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    let result = self.tracker.check(at: ProcessInfo.processInfo.systemUptime, stillHeld: self.isHeld())
                    self.perform(result)
                }
            }
        }
    }

    /// Q and ⌘ are still down (the physical keys).
    private func isHeld() -> Bool {
        #if DEBUG
        if let debugHeld { return debugHeld }
        #endif
        return CGEventSource.keyState(.combinedSessionState, key: CGKeyCode(Self.qKeyCode))
            && NSEvent.modifierFlags.contains(.command)
    }

    private func quit() {
        hideOverlay()
        log.info("Hold ⌘Q: quitting")
        #if DEBUG
        if let debugOnQuit {
            debugOnQuit()
            return
        }
        #endif
        NSApp.terminate(nil)
    }

    // MARK: Overlay

    var overlayVisible: Bool { overlay?.isVisible == true }

    private func showOverlay() {
        let panel = overlay ?? makeOverlay()
        overlay = panel
        (panel.contentView as? NSHostingView<QuitOverlayView>)?.rootView = QuitOverlayView(working: model.runsActive)
        let screen = model.mainWindow?.screen ?? NSScreen.main ?? NSScreen.screens.first
        if let frame = screen?.frame {
            let size = panel.contentView?.fittingSize ?? CGSize(width: 260, height: 64)
            panel.setFrame(CGRect(x: frame.midX - size.width / 2, y: frame.minY + frame.height * 0.22,
                                  width: size.width, height: size.height), display: true)
        }
        panel.alphaValue = 1
        panel.orderFrontRegardless()
        hideWork?.cancel()
        let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.hideOverlay() } }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + HoldToQuit.doublePressWindow, execute: work)
    }

    private func hideOverlay() {
        hideWork?.cancel()
        hideWork = nil
        overlay?.orderOut(nil)
    }

    private func makeOverlay() -> NSPanel {
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.ignoresMouseEvents = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.appearance = NSAppearance(named: .darkAqua)
        let host = NSHostingView(rootView: QuitOverlayView(working: model.runsActive))
        host.sizingOptions = [.intrinsicContentSize]
        panel.contentView = host
        panel.identifier = NSUserInterfaceItemIdentifier("quitOverlay")
        return panel
    }

    #if DEBUG
    var debugOverlayWindow: NSWindow? { overlay }
    #endif
}

/// "Hold ⌘Q to Quit": a small dark card in the lower middle of the screen.
private struct QuitOverlayView: View {
    let working: Bool

    var body: some View {
        HStack(spacing: 12) {
            Text("⌘Q")
                .font(.system(size: 15, weight: .semibold, design: .rounded))
                .foregroundStyle(Theme.accentInk)
                .padding(.horizontal, 9)
                .frame(height: 30)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.accent))
            VStack(alignment: .leading, spacing: 2) {
                Text("Hold ⌘Q to Quit").font(.system(size: 14, weight: .semibold))
                Text(working ? "Agents are working. Hold or press twice to quit." : "Hold or press twice to quit.")
                    .font(.system(size: 12)).foregroundStyle(Theme.muted)
            }
        }
        .foregroundStyle(Theme.text)
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color(hex: 0x181B1F).opacity(0.97)))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color(hex: 0x323840)))
        .fixedSize()
        .padding(10)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Hold Command Q to quit")
    }
}
