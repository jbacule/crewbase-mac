import AppKit
import CrewbaseCore
import Observation
import SwiftUI

/// A borderless panel that floats over every Space and full-screen app without activating Crewbase.
/// It can still become key, so the quick-chat composer takes typing while another app stays in front.
final class DockPanel: NSPanel {
    var onCancel: (() -> Void)?

    init(keyOnlyIfNeeded: Bool) {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isFloatingPanel = true
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = keyOnlyIfNeeded
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isMovable = false
        animationBehavior = .none
        // The dock follows the design's dark edge tab in either system appearance.
        appearance = NSAppearance(named: .darkAqua)
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func cancelOperation(_ sender: Any?) {
        onCancel?()
    }
}

/// Hosts SwiftUI in a dock panel: reports hover even while another app is active, takes the first
/// click, and lets the tab be dragged along the screen edge.
final class DockHostingView<Content: View>: NSHostingView<Content> {
    var onHover: ((Bool) -> Void)?
    var onDragBegan: (() -> Void)?
    var onDragMoved: (() -> Void)?
    var onDragEnded: (() -> Void)?
    private var hoverArea: NSTrackingArea?
    private var pressLocation: NSPoint?
    private var dragging = false

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverArea { removeTrackingArea(hoverArea) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        hoverArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        onHover?(true)
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        onHover?(false)
    }

    override func mouseDown(with event: NSEvent) {
        pressLocation = NSEvent.mouseLocation
        dragging = false
        super.mouseDown(with: event)
    }

    override func mouseDragged(with event: NSEvent) {
        if let start = pressLocation, onDragMoved != nil {
            let now = NSEvent.mouseLocation
            if !dragging, hypot(now.x - start.x, now.y - start.y) > 3 {
                dragging = true
                onDragBegan?()
            }
            if dragging {
                onDragMoved?()
                return
            }
        }
        super.mouseDragged(with: event)
    }

    override func mouseUp(with event: NSEvent) {
        if dragging { onDragEnded?() }
        dragging = false
        pressLocation = nil
        super.mouseUp(with: event)
    }
}

/// The screen-edge dock (PRD 7.12): a tab of pinned agents on the edge of the screen with the pointer,
/// and a quick-chat panel that slides out beside it.
@MainActor
@Observable
final class DockController {
    static let panelSize = CGSize(width: 380, height: 520)

    private unowned let model: AppModel
    private(set) var isExpanded = false
    /// The agent shown in the quick-chat panel (the last one, while a channel shows).
    private(set) var agentId: String?
    /// The channel shown in the quick-chat panel; nil shows `agentId` (PRD 7.17: channels open in the dock).
    private(set) var channelId: String?
    /// The open chat; nil is a new chat.
    private(set) var threadId: String?
    /// "+" was pressed: the panel shows the agent picker.
    private(set) var picking = false
    var hovering = false
    var draft = ""
    var error: String?
    /// A one-line confirmation, e.g. after ⌘Return started a background task.
    var notice: String?
    var focusToken = 0
    /// What the tab's hidden edge shows: nothing, a plain strip, or the teal wash while an agent asks.
    private(set) var strip: DockPlacement.Strip = .none
    /// In the Crewbase Window and hidden: the tab draws only its strip (it can't slide past the window).
    private(set) var stripOnly = false
    /// Hide When Not in Use has the tab tucked away right now.
    private(set) var isHidden = false
    /// Show Finished Work: the card beside the dock.
    private(set) var finishedCard: FinishedWork?

    /// The agent whose chat the open panel shows: nil while picking, on a channel, or collapsed.
    var shownAgentId: String? { isExpanded && !picking && channelId == nil ? agentId : nil }
    /// The channel the open panel shows.
    var shownChannelId: String? { isExpanded && !picking ? channelId : nil }

    @ObservationIgnored private var tabPanel: DockPanel?
    @ObservationIgnored private var chatPanel: DockPanel?
    /// The quick chat's window, for push to talk.
    var panelWindow: NSWindow? { chatPanel }
    @ObservationIgnored private var tabHost: DockHostingView<AnyView>?
    @ObservationIgnored private var monitors: [Any] = []
    @ObservationIgnored private var screenTimer: Timer?
    @ObservationIgnored private var screenFrame: CGRect?
    @ObservationIgnored private var dragStart: (origin: CGFloat, pointer: CGFloat)?
    @ObservationIgnored private var suppressTapUntil = Date.distantPast
    @ObservationIgnored private var lastLayout: (size: CGSize, frame: CGRect)?
    /// Auto-hide: the pointer is on the tab (or just left it), so it's slid out.
    @ObservationIgnored private var revealed = false
    @ObservationIgnored private var hideWork: DispatchWorkItem?
    /// Whether the last layout pushed the tab off the edge, to animate the change.
    @ObservationIgnored private var laidOutHidden: Bool?
    @ObservationIgnored private var cardPanel: DockPanel?
    @ObservationIgnored private var cardWork: DispatchWorkItem?
    /// The window the panels are attached to (In the Crewbase Window).
    @ObservationIgnored private weak var parentWindow: NSWindow?
    /// The tab's frame when shown (also while hidden), for placing the panels beside it.
    @ObservationIgnored private var shownFrame: CGRect?
    /// The full tab's size from its last layout, for placing the panels while an in-window tab draws only
    /// its strip.
    @ObservationIgnored private var fullTabSize: CGSize?
    /// A modal (the Attach Files panel) opened from the quick chat: clicks in it don't collapse the dock.
    @ObservationIgnored private var outsidePress = false
    @ObservationIgnored private var holdOpen = false
    /// The displays' frames at the last screen change, to skip notifications that change nothing.
    @ObservationIgnored private var screenSignature: [String] = []
    #if DEBUG
    /// Layout passes and follow-pointer ticks, for the idle and streaming checks (PRD 7.17).
    @ObservationIgnored private(set) var layoutCount = 0
    @ObservationIgnored private(set) var pointerTicks = 0
    /// Layouts started by the main window's notifications and by observed changes.
    @ObservationIgnored private(set) var windowLayouts = 0
    @ObservationIgnored private(set) var trackedLayouts = 0
    @ObservationIgnored private(set) var screenLayouts = 0
    var pointerTimerRunning: Bool { screenTimer != nil }
    #endif

    init(model: AppModel) {
        self.model = model
    }

    // MARK: Setup

    func install() {
        let tab = DockPanel(keyOnlyIfNeeded: true)
        tab.hasShadow = false
        let host = DockHostingView(rootView: AnyView(DockTabView(dock: self).environment(model)))
        // The tab reports its ideal size; layout() sizes and places the window from it.
        host.sizingOptions = [.intrinsicContentSize]
        host.onHover = { [weak self] value in self?.hoverChanged(value) }
        host.onDragBegan = { [weak self] in self?.dragBegan() }
        host.onDragMoved = { [weak self] in self?.dragMoved() }
        host.onDragEnded = { [weak self] in self?.dragEnded() }
        tab.contentView = host
        tab.onCancel = { [weak self] in self?.collapse() }
        tabPanel = tab
        tabHost = host

        let chat = DockPanel(keyOnlyIfNeeded: false)
        let chatHost = DockHostingView(rootView: AnyView(DockChatPanel(dock: self).environment(model)))
        chatHost.sizingOptions = []
        chat.contentView = chatHost
        chat.onCancel = { [weak self] in self?.collapse() }
        chatPanel = chat

        let card = DockPanel(keyOnlyIfNeeded: true)
        let cardHost = DockHostingView(rootView: AnyView(DockFinishedCardView(dock: self).environment(model)))
        cardHost.sizingOptions = []
        card.contentView = cardHost
        cardPanel = card

        // In the Crewbase Window follows the main window as it moves, resizes, closes or minimizes.
        for name in [NSWindow.didMoveNotification, NSWindow.didResizeNotification, NSWindow.willCloseNotification,
                     NSWindow.didMiniaturizeNotification, NSWindow.didDeminiaturizeNotification,
                     NSWindow.didBecomeKeyNotification, NSWindow.didChangeScreenNotification] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                // Delivered on the main queue.
                nonisolated(unsafe) let object = note.object
                MainActor.assumeIsolated {
                    guard let self, let window = object as? NSWindow, AppModel.isMainWindow(window) else { return }
                    #if DEBUG
                    self.windowLayouts += 1
                    #endif
                    // willClose fires before the window is gone; look again on the next turn.
                    DispatchQueue.main.async { MainActor.assumeIsolated { self.layout() } }
                }
            }
        }

        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                               object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.screensChanged() }
        }
        track()
    }

    /// Re-lays out the tab whenever what it shows changes. `track()` lays out once itself, so the change
    /// handler only re-arms it (one layout per change, not two).
    private func track() {
        withObservationTracking {
            _ = model.dockEntries.pinned.map(\.id)
            _ = model.dockEntries.extra.map(\.id)
            _ = model.dockSettings
            _ = model.agentAsks
            _ = isExpanded
            _ = stripOnly
        } onChange: { [weak self] in
            Task { @MainActor in
                #if DEBUG
                self?.trackedLayouts += 1
                #endif
                self?.track()
            }
        }
        layout()
    }

    /// Screen parameters changed. macOS can post this in bursts (dozens a second while the main window
    /// first draws), so the dock lays out only when a display's frame or usable area really changed.
    private func screensChanged() {
        let signature = NSScreen.screens.map { "\(NSStringFromRect($0.frame))|\(NSStringFromRect($0.visibleFrame))" }
        guard signature != screenSignature else { return }
        screenSignature = signature
        #if DEBUG
        screenLayouts += 1
        #endif
        layout()
    }

    /// Follows the pointer to another screen while collapsed, once a second, only while that can matter
    /// (Above Other Apps on All Displays, shown and collapsed). Otherwise no timer runs at all.
    private func updatePointerTimer() {
        let settings = model.dockSettings
        let needed = DockPlacement.needsPointerTimer(placement: settings.placement, display: settings.display,
                                                     showDock: settings.showDock, expanded: isExpanded)
        if needed, screenTimer == nil {
            let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.followPointer() }
            }
            timer.tolerance = 0.5
            RunLoop.main.add(timer, forMode: .common)
            screenTimer = timer
        } else if !needed, let timer = screenTimer {
            timer.invalidate()
            screenTimer = nil
        }
    }

    private var edge: DockEdge { model.dockSettings.edge }

    /// The usable area of the display the dock uses (Agent Dock › Display).
    private func currentScreen() -> NSScreen? {
        let screens = NSScreen.screens
        let pointer = DockLayout.screenIndex(containing: NSEvent.mouseLocation, frames: screens.map(\.frame))
        let window = model.mainWindow.flatMap { w in w.isVisible && !w.isMiniaturized ? w.screen : nil }
            .flatMap { screen in screens.firstIndex { $0 === screen } }
        let index = DockPlacement.screenIndex(for: model.dockSettings.display,
                                              screens: screens.map { DockScreen(name: $0.localizedName, visibleFrame: $0.visibleFrame) },
                                              windowScreen: window, pointerScreen: pointer)
        return index.map { screens[$0] } ?? NSScreen.main
    }

    /// The main window's content below its title strip, when it's open (In the Crewbase Window).
    private func windowContent() -> (NSWindow, CGRect)? {
        guard let window = model.mainWindow, window.isVisible, !window.isMiniaturized else { return nil }
        var frame = window.frame
        frame.size.height -= Theme.titleBarHeight
        return (window, frame)
    }

    private var inWindow: Bool { model.dockSettings.placement == .inWindow }

    /// The area the tab hugs, and the window to attach to when it's in the Crewbase window.
    private func container() -> (frame: CGRect, window: NSWindow?)? {
        if inWindow {
            guard let (window, content) = windowContent(),
                  let frame = DockPlacement.container(placement: .inWindow, screen: nil, windowContent: content) else { return nil }
            return (frame, window)
        }
        return currentScreen().map { ($0.visibleFrame, nil) }
    }

    private func followPointer() {
        #if DEBUG
        pointerTicks += 1
        #endif
        guard !inWindow, model.dockSettings.display == .all, !isExpanded, dragStart == nil,
              let frame = currentScreen()?.visibleFrame, frame != screenFrame else { return }
        layout()
    }

    /// Puts the dock's panels in the main window (child windows at its level) or above other apps.
    private func attach(to window: NSWindow?) {
        let panels = [tabPanel, chatPanel, cardPanel].compactMap { $0 }
        if let window {
            for panel in panels {
                panel.level = .normal
                panel.collectionBehavior = [.ignoresCycle, .fullScreenAuxiliary]
                if panel.parent !== window {
                    panel.parent?.removeChildWindow(panel)
                    if panel.isVisible { window.addChildWindow(panel, ordered: .above) }
                }
            }
        } else {
            for panel in panels {
                panel.parent?.removeChildWindow(panel)
                panel.level = .floating
                panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
            }
        }
        parentWindow = window
    }

    private func orderFront(_ panel: NSPanel, key: Bool = false) {
        if let parentWindow, panel.parent !== parentWindow { parentWindow.addChildWindow(panel, ordered: .above) }
        if key { panel.makeKeyAndOrderFront(nil) } else { panel.orderFrontRegardless() }
    }

    // MARK: Auto-hide

    /// Auto-hide keeps the tab off the edge unless the pointer is on it, it's open, or it's being dragged.
    private var shouldHide: Bool {
        model.dockSettings.autoHide && !isExpanded && !revealed && dragStart == nil
    }

    private func hoverChanged(_ inside: Bool) {
        hovering = inside
        hideWork?.cancel()
        hideWork = nil
        if inside {
            guard !revealed else { return }
            revealed = true
            layout()
        } else if revealed {
            // A short grace period, so brushing past the edge or reaching for an avatar doesn't flicker.
            let work = DispatchWorkItem { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, !self.hovering else { return }
                    self.revealed = false
                    self.layout()
                }
            }
            hideWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: work)
        }
    }

    // MARK: Layout

    /// Sizes the tab to its content and places it on the chosen edge of the pointer's screen.
    func layout() {
        guard let tab = tabPanel, let host = tabHost else { return }
        #if DEBUG
        layoutCount += 1
        #endif
        defer { updatePointerTimer() }
        let visible = model.dockSettings.showDock || isExpanded
        guard visible, let (screen, window) = container() else {
            tab.orderOut(nil)
            // Nothing of the dock stays up: Show the Agent Dock turned off, or (in the window) the window
            // closed or minimized. The next show starts without a slide.
            if finishedCard != nil { hideFinished() }
            laidOutHidden = nil
            if inWindow, isExpanded { collapse() }
            return
        }
        if parentWindow !== window || (window == nil && tab.level != .floating) { attach(to: window) }
        screenFrame = screen
        let hideNow = shouldHide
        let nextStrip = DockPlacement.strip(showStrip: model.dockSettings.showStrip, hidden: hideNow, agentAsks: model.agentAsks)
        if strip != nextStrip { strip = nextStrip }
        let nextStripOnly = hideNow && window != nil
        if stripOnly != nextStripOnly { stripOnly = nextStripOnly }
        if isHidden != hideNow { isHidden = hideNow }
        host.layoutSubtreeIfNeeded()
        let size = host.intrinsicContentSize
        guard size.width >= 1, size.height >= 1, size.width < 400, size.height < 2000 else {
            log.error("Dock tab has no size yet: \(NSStringFromSize(size), privacy: .public)")
            return
        }
        var frame = DockLayout.tabFrame(size: size, in: screen, edge: edge, position: model.dockSettings.position)
        let hide = hideNow
        if !nextStripOnly {
            fullTabSize = size
            shownFrame = frame
        } else {
            // The strip is narrower than the tab; place the panels as if the tab were out.
            let full = fullTabSize ?? CGSize(width: DockLayout.tabWidth(scale: model.dockSettings.sizeScale,
                                                                        innerInset: DockStyle.innerInset),
                                             height: size.height)
            shownFrame = DockLayout.tabFrame(size: full, in: screen, edge: edge, position: model.dockSettings.position)
        }
        // A hidden tab slides past the screen edge; in the window it draws only its strip instead.
        if hide, window == nil { frame = DockLayout.hiddenTabFrame(frame, edge: edge, innerInset: DockStyle.innerInset) }
        if lastLayout?.frame != frame || tab.frame != frame {
            let slide = laidOutHidden != nil && laidOutHidden != hide && tab.isVisible
                && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            // Always through the animator: a zero-length animation replaces a slide still running toward an
            // older frame (a plain setFrame would let a hide slide finish after the dock opened).
            NSAnimationContext.runAnimationGroup { context in
                context.duration = slide ? 0.18 : 0
                context.timingFunction = CAMediaTimingFunction(name: hide ? .easeIn : .easeOut)
                tab.animator().setFrame(frame, display: true)
            }
            lastLayout = (size, frame)
        }
        laidOutHidden = hide
        if !tab.isVisible || (parentWindow != nil && tab.parent !== parentWindow) { orderFront(tab) }
        if isExpanded { placeChatPanel(animated: false) }
        if finishedCard != nil { placeCard() }
    }

    private func chatFrame() -> CGRect? {
        // The frame layout placed the tab at: the window's own frame can lag while SwiftUI re-renders it.
        guard let tab = lastLayout?.frame ?? tabPanel?.frame, let screen = screenFrame else { return nil }
        return DockLayout.panelFrame(size: Self.panelSize, beside: tab, in: screen, edge: edge)
    }

    private func placeChatPanel(animated: Bool) {
        guard let panel = chatPanel, let frame = chatFrame() else { return }
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if animated, !reduceMotion, !panel.isVisible {
            panel.setFrame(DockLayout.slideStart(for: frame, edge: edge), display: false)
            panel.alphaValue = 0
            orderFront(panel, key: true)
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.18
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                panel.animator().setFrame(frame, display: true)
                panel.animator().alphaValue = 1
            }
        } else {
            // A zero-length animation replaces any slide still running toward an older frame.
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0
                panel.animator().setFrame(frame, display: true)
                panel.animator().alphaValue = 1
            }
            if !panel.isVisible { orderFront(panel, key: true) }
        }
    }

    // MARK: Finished work card

    static let cardSize = CGSize(width: 290, height: 84)
    /// Show Finished Work keeps the card up this long.
    static let cardDuration: TimeInterval = 6

    /// A small card beside the dock when an agent finishes (Show Finished Work).
    func showFinished(_ work: FinishedWork) {
        guard model.dockSettings.showDock, model.dockSettings.showFinished, !isExpanded else { return }
        if inWindow, windowContent() == nil { return }
        finishedCard = work
        placeCard()
        cardWork?.cancel()
        let item = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.hideFinished() } }
        cardWork = item
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.cardDuration, execute: item)
    }

    func hideFinished() {
        cardWork?.cancel()
        cardWork = nil
        finishedCard = nil
        cardPanel?.orderOut(nil)
    }

    private func placeCard() {
        guard let panel = cardPanel, let tab = shownFrame ?? lastLayout?.frame, let screen = screenFrame else { return }
        let frame = DockLayout.panelFrame(size: Self.cardSize, beside: tab, in: screen, edge: edge)
        panel.setFrame(frame, display: true)
        if !panel.isVisible { orderFront(panel) }
    }

    func openFinished() {
        guard let work = finishedCard else { return }
        hideFinished()
        if work.isChannel {
            openChannel(work.chatId)
        } else {
            open(agentId: work.chatId, threadId: work.threadId)
        }
    }

    // MARK: Expand and collapse

    /// In the Crewbase Window with the window closed or minimized, the dock can't show: chats open in the
    /// main window instead of doing nothing (PRD 7.17).
    private var opensInMainWindow: Bool {
        DockPlacement.openTarget(placement: model.dockSettings.placement, windowOpen: windowContent() != nil) == .mainWindow
    }

    /// Opens the quick chat on an agent's most recent chat.
    func open(agentId id: String, threadId thread: String? = nil) {
        guard model.agent(id: id) != nil else { return }
        if opensInMainWindow {
            model.openInMainWindow(agentId: id, threadId: thread)
            return
        }
        if let thread {
            if agentId != id || threadId != thread { draft = "" }
            agentId = id
            threadId = thread
        } else if let waiting = model.needsYouTasks.first(where: { $0.agentId == id })?.threadId {
            // A finished background task is what the avatar's dot points at: show it.
            if agentId != id || threadId != waiting { draft = "" }
            agentId = id
            threadId = waiting
        } else if agentId != id || threadId == nil || picking || channelId != nil {
            if agentId != id { draft = "" }
            agentId = id
            // The most recent chat; tasks, side questions and routines are not chats to continue here.
            threadId = model.database.flatMap { try? $0.threads(agentId: id).first { $0.source == .chat }?.id }
        }
        channelId = nil
        picking = false
        notice = nil
        error = nil
        model.markSeen(id)
        model.markTaskOpened(threadId: threadId)
        expand()
    }

    /// Opens the quick chat on a channel (PRD 7.17).
    func openChannel(_ id: String) {
        guard model.channel(id: id) != nil else { return }
        if opensInMainWindow {
            model.selectChannel(id)
            model.area = .agents
            model.showMainWindow()
            return
        }
        if channelId != id { draft = "" }
        channelId = id
        picking = false
        notice = nil
        error = nil
        try? model.database?.markChannelRead(id: id)
        expand()
    }

    /// "+": the panel with an agent picker; picking an agent starts a new chat.
    func openPicker() {
        if opensInMainWindow {
            model.showMainWindow()
            return
        }
        picking = true
        notice = nil
        error = nil
        expand()
    }

    func startNewChat(agentId id: String) {
        if agentId != id { draft = "" }
        agentId = id
        channelId = nil
        threadId = nil
        picking = false
        notice = nil
        error = nil
        focusToken += 1
    }

    func newChat() {
        threadId = nil
        notice = nil
        error = nil
        focusToken += 1
    }

    private func expand() {
        let wasExpanded = isExpanded
        // The finished-work card sits where the panel opens.
        if finishedCard != nil { hideFinished() }
        hideWork?.cancel()
        hideWork = nil
        revealed = true
        isExpanded = true
        layout()
        placeChatPanel(animated: !wasExpanded)
        chatPanel?.makeKey()
        focusToken += 1
        installMonitors()
    }

    func collapse() {
        guard isExpanded else { return }
        log.info("Dock collapse")
        isExpanded = false
        // Closed from outside the tab: auto-hide slides it away; with the pointer on it, it stays.
        revealed = hovering
        removeMonitors()
        chatPanel?.orderOut(nil)
        layout()
    }

    /// The hotkey: collapse when open, otherwise open the last chat (agent or channel), else the first agent
    /// on the dock, else "+".
    func toggle() {
        log.info("Dock toggle expanded=\(self.isExpanded) agent=\(self.agentId ?? "-", privacy: .public) channel=\(self.channelId ?? "-", privacy: .public)")
        if isExpanded {
            collapse()
        } else if let id = channelId, model.channel(id: id) != nil {
            openChannel(id)
        } else if let id = agentId ?? model.dockAgents.first?.id, model.agent(id: id) != nil {
            open(agentId: id)
        } else {
            openPicker()
        }
    }

    /// Avatar clicks; ignored right after a drag.
    func tapAvatar(_ id: String) {
        guard Date() >= suppressTapUntil else { return }
        if shownAgentId == id {
            collapse()
        } else {
            open(agentId: id)
        }
    }

    /// A channel on the dock opens in the quick chat, like an agent (PRD 7.17).
    func tapChannel(_ id: String) {
        guard Date() >= suppressTapUntil else { return }
        if shownChannelId == id {
            collapse()
        } else {
            openChannel(id)
        }
    }

    func tapPlus() {
        guard Date() >= suppressTapUntil else { return }
        if isExpanded, picking { collapse() } else { openPicker() }
    }

    /// Clicks outside the dock collapse it: in other apps (global monitor) and in Crewbase's own windows.
    /// A left click collapses it on mouse-up, so a press that turns into a drag (a file from Finder on its
    /// way to the composer) leaves it open.
    private func installMonitors() {
        guard monitors.isEmpty else { return }
        let global = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp,
                                                                   .rightMouseDown]) { [weak self] event in
            let type = event.type
            Task { @MainActor in
                guard let self, !self.holdOpen else { return }
                self.outsideMouse(type)
            }
        }
        let local = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp,
                                                                 .rightMouseDown]) { [weak self] event in
            guard let self, !self.holdOpen else { return event }
            let window = event.window
            let inDock = window === self.tabPanel || window === self.chatPanel || window === self.cardPanel
                || (window != nil && window?.parent === self.chatPanel)
            if !inDock || event.type != .leftMouseDown { self.outsideMouse(event.type, inDock: inDock) }
            return event
        }
        monitors = [global, local].compactMap { $0 }
    }

    /// Mouse events outside the dock: right-click collapses now; a left click collapses on mouse-up
    /// unless it became a drag.
    private func outsideMouse(_ type: NSEvent.EventType, inDock: Bool = false) {
        switch type {
        case .leftMouseDown:
            outsidePress = true
        case .leftMouseDragged:
            outsidePress = false
        case .leftMouseUp:
            if outsidePress, !inDock { collapse() }
            outsidePress = false
        default:
            if !inDock { collapse() }
        }
    }

    private func removeMonitors() {
        for monitor in monitors { NSEvent.removeMonitor(monitor) }
        monitors = []
        outsidePress = false
    }

    // MARK: Dragging the tab

    private func dragBegan() {
        guard let tab = tabPanel else { return }
        dragStart = (tab.frame.minY, NSEvent.mouseLocation.y)
    }

    private func dragMoved() {
        guard let tab = tabPanel, let start = dragStart, let screen = screenFrame else { return }
        let y = DockLayout.draggedOriginY(start: start.origin, pointerStart: start.pointer,
                                          pointerNow: NSEvent.mouseLocation.y, height: tab.frame.height, in: screen)
        tab.setFrameOrigin(NSPoint(x: tab.frame.minX, y: y))
        lastLayout = lastLayout.map { ($0.size, CGRect(origin: CGPoint(x: $0.frame.minX, y: y), size: $0.frame.size)) }
        if isExpanded { placeChatPanel(animated: false) }
    }

    private func dragEnded() {
        suppressTapUntil = Date().addingTimeInterval(0.3)
        guard let tab = tabPanel, let screen = screenFrame else {
            dragStart = nil
            return
        }
        let frame = lastLayout?.frame ?? tab.frame
        let position = DockLayout.position(forOriginY: frame.minY, height: frame.height, in: screen)
        dragStart = nil
        model.updateDockSettings { $0.position = position }
    }

    // MARK: Sending

    func send(_ text: String) {
        error = nil
        notice = nil
        if let channel = shownChannelId {
            // Errors show from model.channelError, as in the main window's channel.
            model.sendToChannel(text, channelId: channel)
            return
        }
        guard let id = agentId else { return }
        if let thread = model.send(text, agentId: id, threadId: threadId, onError: { [weak self] in self?.error = $0 }) {
            threadId = thread
        }
    }

    /// ⌘Return: the message runs as a background task in its own thread; the panel stays on this chat.
    func sendInBackground(_ text: String) {
        guard shownChannelId == nil, let id = agentId, let agent = model.agent(id: id) else { return }
        error = nil
        if model.startTask(agentId: id, prompt: text, withAttachments: true) != nil {
            notice = String(localized: "Started a background task for \(agent.name).")
        } else {
            error = model.sendError ?? String(localized: "Couldn't start the task.")
        }
    }

    func stop() {
        if let channel = shownChannelId {
            model.stopChannel(channel)
        } else if let threadId {
            model.stop(threadId: threadId)
        }
    }

    /// Opens what the panel shows in the main window, and closes the panel.
    func openInCrewbase() {
        if let channel = shownChannelId {
            collapse()
            model.selectChannel(channel)
            model.area = .agents
            model.showMainWindow()
            return
        }
        guard let id = agentId else { return }
        let thread = threadId
        collapse()
        model.openInMainWindow(agentId: id, threadId: thread)
    }

    /// Runs a modal (the Attach Files panel) without the click-outside monitors closing the dock, then gives
    /// the panel its focus back.
    func keepingOpen(_ body: () -> Void) {
        holdOpen = true
        body()
        holdOpen = false
        if isExpanded {
            chatPanel?.makeKey()
            focusToken += 1
        }
    }

    #if DEBUG
    /// The dock's windows, for debug snapshots.
    var debugWindows: [NSWindow] { [tabPanel, chatPanel, cardPanel].compactMap { $0 }.filter(\.isVisible) }

    /// Debug automation: keeps the tab hidden (as if the pointer left), to show the strip.
    func debugHide() {
        revealed = false
        hovering = false
        layout()
    }

    /// Debug automation: the pointer entering or leaving the tab, through the real hover handler.
    func debugHover(_ inside: Bool) { hoverChanged(inside) }

    var debugCardVisible: Bool { cardPanel?.isVisible == true }
    var debugTabFrame: CGRect? { tabPanel?.isVisible == true ? tabPanel?.frame : nil }
    var debugChatFrame: CGRect? { chatPanel?.isVisible == true ? chatPanel?.frame : nil }
    var debugCardFrame: CGRect? { cardPanel?.isVisible == true ? cardPanel?.frame : nil }
    var debugChatPanel: NSWindow? { chatPanel }
    var debugTabWindow: NSWindow? { tabPanel?.isVisible == true ? tabPanel : nil }
    #endif
}
