import AppKit
import CrewbaseCore
import Observation
import SwiftUI

/// The island's window: borderless, non-activating, above the menu bar, on every Space and over
/// full-screen apps. It is exactly the island's size, so the pointer only hits it over the island.
final class IslandPanel: NSPanel {
    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isFloatingPanel = true
        level = .statusBar
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        hidesOnDeactivate = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        isMovable = false
        animationBehavior = .none
        appearance = NSAppearance(named: .darkAqua)
        identifier = NSUserInterfaceItemIdentifier("island")
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// Reports hover even while another app is active, takes the first click, and collapses on a swipe up.
final class IslandHostingView<Content: View>: NSHostingView<Content> {
    var onHover: ((Bool) -> Void)?
    var onSwipeUp: (() -> Void)?
    private var area: NSTrackingArea?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let area { removeTrackingArea(area) }
        let next = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(next)
        area = next
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        onHover?(true)
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        onHover?(false)
    }

    override func scrollWheel(with event: NSEvent) {
        // Natural scrolling: a swipe up moves content up (negative delta).
        if event.scrollingDeltaY < -6 { onSwipeUp?() }
        super.scrollWheel(with: event)
    }
}

/// The Dynamic Island (PRD 7.16): a notch panel per display with what agents are doing.
@MainActor
@Observable
final class IslandController {
    private unowned let model: AppModel
    /// The display whose island is expanded.
    private(set) var expandedScreen: String?
    @ObservationIgnored private var panels: [String: (panel: IslandPanel, host: IslandHostingView<AnyView>)] = [:]
    @ObservationIgnored private var collapseWork: DispatchWorkItem?
    @ObservationIgnored private var keyMonitor: Any?

    init(model: AppModel) {
        self.model = model
    }

    func install() {
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                               object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.layout() }
        }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, event.keyCode == 53, self.expandedScreen != nil else { return event }
            self.collapse()
            return nil
        }
        track()
        // Finished work and the pill expire on their own; re-check now and then.
        let timer = Timer(timeInterval: 2, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.layout() } }
        timer.tolerance = 1
        RunLoop.main.add(timer, forMode: .common)
    }

    private func track() {
        withObservationTracking {
            _ = model.islandItems
            _ = model.islandSettings
            _ = expandedScreen
            #if DEBUG
            _ = model.debugIslandExpanded
            #endif
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.layout()
                self?.track()
            }
        }
        layout()
    }

    // MARK: Screens

    static func islandScreen(_ screen: NSScreen) -> IslandScreen {
        let number = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
        let builtIn = CGDisplayIsBuiltin(number) != 0
        return IslandScreen(id: String(number), frame: screen.frame, visibleFrame: screen.visibleFrame,
                            safeAreaTop: screen.safeAreaInsets.top, auxiliaryLeft: screen.auxiliaryTopLeftArea,
                            auxiliaryRight: screen.auxiliaryTopRightArea, isPrimary: builtIn)
    }

    private func currentScreens() -> [IslandScreen] {
        var screens = NSScreen.screens.map(Self.islandScreen)
        // No built-in display: the menu bar's display stands in as the primary one.
        if !screens.contains(where: \.isPrimary), !screens.isEmpty { screens[0].isPrimary = true }
        return screens
    }

    // MARK: Layout

    func isExpanded(_ screenId: String) -> Bool {
        #if DEBUG
        if model.debugIslandExpanded { return currentScreens().first(where: \.isPrimary)?.id == screenId }
        #endif
        return expandedScreen == screenId
    }

    func layout() {
        let settings = model.islandSettings
        let items = model.islandItems
        let shown = IslandGeometry.screens(currentScreens(), settings: settings)
        let visibleIds = Set(shown.map(\.id))
        for (id, entry) in panels where !visibleIds.contains(id) {
            entry.panel.orderOut(nil)
            panels[id] = nil
        }
        let idle = items.isEmpty
        for screen in shown {
            if idle, !settings.showIdle {
                panels[screen.id]?.panel.orderOut(nil)
                if expandedScreen == screen.id { expandedScreen = nil }
                continue
            }
            let entry = panels[screen.id] ?? makePanel(screenId: screen.id)
            panels[screen.id] = entry
            let expanded = isExpanded(screen.id)
            let rows = idle ? 1 : items.count
            let frame = expanded
                ? IslandGeometry.expandedFrame(screen, rows: rows, widthScale: settings.widthScale, heightScale: settings.heightScale)
                : IslandGeometry.collapsedFrame(screen, widthScale: settings.widthScale, heightScale: settings.heightScale)
            if entry.panel.frame != frame {
                let animate = entry.panel.isVisible && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = animate ? 0.2 : 0
                    context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                    entry.panel.animator().setFrame(frame, display: true)
                }
            }
            if !entry.panel.isVisible { entry.panel.orderFrontRegardless() }
        }
    }

    private func makePanel(screenId: String) -> (panel: IslandPanel, host: IslandHostingView<AnyView>) {
        let panel = IslandPanel()
        let host = IslandHostingView(rootView: AnyView(IslandView(island: self, screenId: screenId).environment(model)))
        host.sizingOptions = []
        host.onHover = { [weak self] inside in self?.hover(inside, screenId: screenId) }
        host.onSwipeUp = { [weak self] in self?.collapse() }
        panel.contentView = host
        return (panel, host)
    }

    // MARK: Interaction

    private func hover(_ inside: Bool, screenId: String) {
        collapseWork?.cancel()
        collapseWork = nil
        if inside {
            guard expandedScreen != screenId else { return }
            expandedScreen = screenId
            haptic()
        } else if expandedScreen == screenId {
            let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.collapse() } }
            collapseWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: work)
        }
    }

    func collapse() {
        collapseWork?.cancel()
        collapseWork = nil
        expandedScreen = nil
    }

    func open(_ item: IslandItem) {
        haptic()
        collapse()
        model.openIslandItem(item)
    }

    private func haptic() {
        guard model.islandSettings.haptics else { return }
        NSHapticFeedbackManager.defaultPerformer.perform(.generic, performanceTime: .now)
    }

    #if DEBUG
    var debugWindows: [NSWindow] { panels.values.map(\.panel).filter(\.isVisible) }
    #endif
}
