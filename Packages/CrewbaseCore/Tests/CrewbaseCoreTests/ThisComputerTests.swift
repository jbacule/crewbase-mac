import CoreGraphics
import GRDB
import XCTest
@testable import CrewbaseCore

/// Phase 13 (PRD 7.16): This Computer — hold to quit, keep awake, the island, dock placement and
/// Computer Use.
final class ThisComputerTests: XCTestCase {
    var tempDir: URL!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("p13-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tempDir)
    }

    private var paths: AppPaths {
        AppPaths(supportDir: tempDir.appendingPathComponent("Support"), workspaceRoot: tempDir.appendingPathComponent("Crewbase"))
    }

    private func makeDB() throws -> AppDatabase { try AppDatabase.inMemory(paths: paths) }

    // MARK: Hold ⌘Q to Quit

    func testRequiresHoldFollowsTheMode() {
        XCTAssertTrue(HoldToQuit.requiresHold(mode: .always, runsActive: false))
        XCTAssertFalse(HoldToQuit.requiresHold(mode: .never, runsActive: true))
        XCTAssertTrue(HoldToQuit.requiresHold(mode: .whileAgentsWork, runsActive: true))
        XCTAssertFalse(HoldToQuit.requiresHold(mode: .whileAgentsWork, runsActive: false))
    }

    func testSinglePressQuitsWhenNoHoldIsNeeded() {
        var hold = HoldToQuit()
        XCTAssertEqual(hold.keyDown(at: 10, isRepeat: false, mode: .whileAgentsWork, runsActive: false), .quit)
        XCTAssertEqual(hold.keyDown(at: 20, isRepeat: false, mode: .never, runsActive: true), .quit)
    }

    func testSinglePressShowsTheOverlayWhileAgentsWork() {
        var hold = HoldToQuit()
        XCTAssertEqual(hold.keyDown(at: 10, isRepeat: false, mode: .whileAgentsWork, runsActive: true),
                       .showOverlay(checkAt: 11))
        hold.keyUp()
        // Released before the hold time: the timer does nothing.
        XCTAssertEqual(hold.check(at: 11, stillHeld: false), .none)
    }

    func testHoldingForASecondQuits() {
        var hold = HoldToQuit()
        _ = hold.keyDown(at: 10, isRepeat: false, mode: .always, runsActive: false)
        XCTAssertEqual(hold.check(at: 11, stillHeld: true), .quit)
    }

    func testKeyRepeatsQuitOnlyAfterTheHoldTime() {
        var hold = HoldToQuit()
        _ = hold.keyDown(at: 10, isRepeat: false, mode: .always, runsActive: false)
        XCTAssertEqual(hold.keyDown(at: 10.5, isRepeat: true, mode: .always, runsActive: false), .none)
        XCTAssertEqual(hold.keyDown(at: 11.05, isRepeat: true, mode: .always, runsActive: false), .quit)
    }

    func testTimerForAReleasedThenReheldKeyDoesNotQuitEarly() {
        var hold = HoldToQuit()
        _ = hold.keyDown(at: 10, isRepeat: false, mode: .always, runsActive: false)
        hold.keyUp()
        // A press 3 s later starts a new hold; the old timer at 11 finds the key released.
        XCTAssertEqual(hold.check(at: 11, stillHeld: false), .none)
        XCTAssertEqual(hold.keyDown(at: 13, isRepeat: false, mode: .always, runsActive: false), .showOverlay(checkAt: 14))
        XCTAssertEqual(hold.check(at: 13.5, stillHeld: true), .none)
        XCTAssertEqual(hold.check(at: 14, stillHeld: true), .quit)
    }

    func testDoublePressWithinTheWindowQuits() {
        var hold = HoldToQuit()
        _ = hold.keyDown(at: 10, isRepeat: false, mode: .always, runsActive: false)
        hold.keyUp()
        XCTAssertEqual(hold.keyDown(at: 11.4, isRepeat: false, mode: .always, runsActive: false), .quit)
    }

    func testSecondPressAfterTheWindowShowsTheOverlayAgain() {
        var hold = HoldToQuit()
        _ = hold.keyDown(at: 10, isRepeat: false, mode: .always, runsActive: false)
        hold.keyUp()
        XCTAssertEqual(hold.keyDown(at: 11.6, isRepeat: false, mode: .always, runsActive: false), .showOverlay(checkAt: 12.6))
    }

    func testAppBehaviorDefaultsAndOlderValues() throws {
        let decoded = try JSONDecoder().decode(AppBehaviorSettings.self, from: Data(#"{"quitHold":"bogus"}"#.utf8))
        XCTAssertEqual(decoded, AppBehaviorSettings())
        XCTAssertEqual(decoded.quitHold, .whileAgentsWork)
        XCTAssertTrue(decoded.restoreWorkspace)
        XCTAssertFalse(decoded.keepAwakeOnBattery)
    }

    // MARK: Keep This Computer Awake

    private func awake(enabled: Bool = true, battery: Bool = false, power: PowerSource = .ac, routineIn: Int64? = nil,
                       run: Bool = false) -> KeepAwakePolicy.Reason? {
        let now: Int64 = 1_000_000_000
        return KeepAwakePolicy.reason(.init(enabled: enabled, alsoOnBattery: battery, power: power,
                                            nextRoutineAt: routineIn.map { now + $0 }, runActive: run, now: now))
    }

    func testKeepAwakeOnPowerWithARoutineWithinADay() {
        XCTAssertEqual(awake(routineIn: 3_600_000), .routine)
        XCTAssertEqual(awake(routineIn: 24 * 3_600_000), .routine)
        XCTAssertNil(awake(routineIn: 24 * 3_600_000 + 1))
        XCTAssertNil(awake(routineIn: nil))
    }

    func testKeepAwakeWhileARunIsActive() {
        XCTAssertEqual(awake(run: true), .run)
        XCTAssertEqual(awake(routineIn: 60_000, run: true), .run)
    }

    func testKeepAwakeOffHoldsNothing() {
        XCTAssertNil(awake(enabled: false, routineIn: 60_000, run: true))
    }

    func testBatteryNeedsAlsoOnBattery() {
        XCTAssertNil(awake(power: .battery, run: true))
        XCTAssertEqual(awake(battery: true, power: .battery, run: true), .run)
        XCTAssertEqual(awake(battery: true, power: .battery, routineIn: 60_000), .routine)
        // Unknown power counts as power.
        XCTAssertEqual(awake(power: .unknown, run: true), .run)
    }

    func testOverdueRoutineStillKeepsAwake() {
        XCTAssertEqual(awake(routineIn: -60_000), .routine)
    }

    // MARK: Restore the Last Workspace

    func testWorkspaceSnapshotDropsDeletedChats() {
        let snapshot = WorkspaceSnapshot(area: "tasks", agentId: "a1", channelId: "c9",
                                         chatWindows: ["agent:a1", "agent:gone", "channel:c1", "bogus"])
        let pruned = snapshot.pruned(agentIds: ["a1"], channelIds: ["c1"])
        XCTAssertEqual(pruned.agentId, "a1")
        XCTAssertNil(pruned.channelId)
        XCTAssertEqual(pruned.chatWindows, ["agent:a1", "channel:c1"])
        XCTAssertEqual(pruned.area, "tasks")
    }

    // MARK: Island items

    private let chats = [
        IslandChat(id: "a", name: "Alpha"),
        IslandChat(id: "b", name: "Bravo"),
        IslandChat(id: "c", name: "Charlie", notifyLevel: .needsMe),
        IslandChat(id: "d", name: "Delta", notifyLevel: .nothing),
        IslandChat(id: "e", name: "Echo", muted: true),
        IslandChat(id: "ch", isChannel: true, name: "Launch"),
    ]

    func testIslandShowsWorkingNeedsYouFinishedAndUnreadInOrder() {
        let now: Int64 = 100_000
        let items = IslandItems.derive(.init(
            chats: chats,
            working: [IslandSignal(chatId: "a", at: now - 5000)],
            needsYou: [IslandSignal(chatId: "b", text: "Which file should I use?", at: now - 1000)],
            finished: [IslandSignal(chatId: "ch", text: "## Done\nAll good", at: now - 2000)],
            unread: [IslandSignal(chatId: "a", at: now - 100)],
            now: now))
        XCTAssertEqual(items.map(\.kind), [.needsYou, .working, .finished])
        XCTAssertEqual(items.map(\.chatId), ["b", "a", "ch"])
        XCTAssertEqual(items[0].detail, "Which file should I use?")
        XCTAssertEqual(items[2].detail, "Done")
        XCTAssertTrue(items[2].isChannel)
    }

    func testIslandUnreadShowsWhenNothingElseIs() {
        let items = IslandItems.derive(.init(chats: chats, unread: [IslandSignal(chatId: "a", text: "Here you go", at: 5)],
                                             now: 10))
        XCTAssertEqual(items.map(\.kind), [.unread])
    }

    func testFinishedWorkShowsForAFewSeconds() {
        let finished = [IslandSignal(chatId: "a", text: "Report ready", at: 0)]
        XCTAssertEqual(IslandItems.derive(.init(chats: chats, finished: finished, now: 7_000)).count, 1)
        XCTAssertEqual(IslandItems.derive(.init(chats: chats, finished: finished, now: 9_000)).count, 0)
    }

    func testNothingAndMuteHideAnAgentsItems() {
        let now: Int64 = 50_000
        let input = IslandItems.Input(
            chats: chats,
            working: [IslandSignal(chatId: "d", at: now), IslandSignal(chatId: "e", at: now)],
            needsYou: [IslandSignal(chatId: "d", text: "?", at: now), IslandSignal(chatId: "e", text: "?", at: now)],
            finished: [IslandSignal(chatId: "d", at: now)],
            unread: [IslandSignal(chatId: "e", at: now)],
            now: now)
        XCTAssertTrue(IslandItems.derive(input).isEmpty)
    }

    func testNeedsMeShowsOnlyWorkingAndNeedsYou() {
        let now: Int64 = 50_000
        let finishedOnly = IslandItems.derive(.init(chats: chats, finished: [IslandSignal(chatId: "c", at: now)],
                                                    unread: [IslandSignal(chatId: "c", at: now)], now: now))
        XCTAssertTrue(finishedOnly.isEmpty)
        let asking = IslandItems.derive(.init(chats: chats, needsYou: [IslandSignal(chatId: "c", text: "Ok?", at: now)],
                                              now: now))
        XCTAssertEqual(asking.map(\.kind), [.needsYou])
        let working = IslandItems.derive(.init(chats: chats, working: [IslandSignal(chatId: "c", at: now)], now: now))
        XCTAssertEqual(working.map(\.kind), [.working])
    }

    func testComputerUsePillShowsEvenWhenMuted() {
        let items = IslandItems.derive(.init(chats: chats, working: [IslandSignal(chatId: "e", at: 1)],
                                             usingComputer: [IslandSignal(chatId: "e", at: 2)], now: 3))
        XCTAssertEqual(items.map(\.kind), [.computerUse])
    }

    func testUnknownChatsAreIgnoredAndWorkingSortsLongestFirst() {
        let items = IslandItems.derive(.init(chats: chats, working: [
            IslandSignal(chatId: "b", at: 30), IslandSignal(chatId: "a", at: 10), IslandSignal(chatId: "zzz", at: 5),
        ], now: 40))
        XCTAssertEqual(items.map(\.chatId), ["a", "b"])
    }

    func testFirstLineStripsMarkdown() {
        XCTAssertEqual(FirstLine.of("\n\n# **Summary**\nrest"), "Summary")
        XCTAssertEqual(FirstLine.of("- `item` one"), "item one")
        XCTAssertEqual(FirstLine.of(String(repeating: "a", count: 200), limit: 10), "aaaaaaaaa…")
        XCTAssertEqual(FirstLine.of(""), "")
    }

    // MARK: Island geometry

    private let notched = IslandScreen(
        id: "built-in", frame: CGRect(x: 0, y: 0, width: 1512, height: 982),
        visibleFrame: CGRect(x: 0, y: 0, width: 1512, height: 944), safeAreaTop: 38,
        auxiliaryLeft: CGRect(x: 0, y: 944, width: 662, height: 38),
        auxiliaryRight: CGRect(x: 850, y: 944, width: 662, height: 38), isPrimary: true)
    private let external = IslandScreen(id: "external", frame: CGRect(x: 1512, y: 0, width: 2560, height: 1440),
                                        visibleFrame: CGRect(x: 1512, y: 0, width: 2560, height: 1415))

    func testNotchComesFromTheAuxiliaryAreas() throws {
        let notch = try XCTUnwrap(IslandGeometry.notchRect(notched))
        XCTAssertEqual(notch, CGRect(x: 662, y: 944, width: 188, height: 38))
        XCTAssertNil(IslandGeometry.notchRect(external))
        XCTAssertFalse(external.hasNotch)
    }

    func testCollapsedIslandCentersOnTheNotchAndNeverShrinksBelowIt() {
        let frame = IslandGeometry.collapsedFrame(notched, widthScale: 1, heightScale: 1)
        XCTAssertEqual(frame.midX, 756)
        XCTAssertEqual(frame.maxY, 982)
        XCTAssertEqual(frame.width, 188 + 128)
        XCTAssertEqual(frame.height, 38)
        let small = IslandGeometry.collapsedFrame(notched, widthScale: 0.6, heightScale: 0.6)
        XCTAssertGreaterThanOrEqual(small.width, 188)
        XCTAssertEqual(small.height, 38)
        let big = IslandGeometry.collapsedFrame(notched, widthScale: 1.4, heightScale: 1.4)
        XCTAssertEqual(big.width, (188 + 128) * 1.4, accuracy: 0.01)
        XCTAssertEqual(big.height, 38 * 1.4, accuracy: 0.01)
        // Out-of-range scales are clamped.
        XCTAssertEqual(IslandGeometry.collapsedFrame(notched, widthScale: 9, heightScale: 9), big)
    }

    func testPillFallbackSitsUnderTheMenuBar() {
        let frame = IslandGeometry.collapsedFrame(external, widthScale: 1, heightScale: 1)
        XCTAssertEqual(frame.midX, external.frame.midX)
        XCTAssertEqual(frame.maxY, external.visibleFrame.maxY - IslandGeometry.pillTopGap)
        XCTAssertEqual(frame.size, IslandGeometry.pillSize)
    }

    func testExpandedIslandGrowsDownFromTheTop() {
        let expanded = IslandGeometry.expandedFrame(notched, rows: 3, widthScale: 1, heightScale: 1)
        XCTAssertEqual(expanded.maxY, 982)
        XCTAssertEqual(expanded.width, IslandGeometry.expandedWidth)
        XCTAssertEqual(expanded.height, 38 + 8 + 3 * IslandGeometry.rowHeight + 10)
        let capped = IslandGeometry.expandedFrame(notched, rows: 40, widthScale: 1, heightScale: 1)
        XCTAssertEqual(capped.height, 38 + 8 + CGFloat(IslandGeometry.maxRows) * IslandGeometry.rowHeight + 10)
    }

    func testIslandDisplaysFollowTheSettings() {
        let screens = [notched, external]
        XCTAssertEqual(IslandGeometry.screens(screens, settings: IslandSettings()).map(\.id), ["built-in"])
        XCTAssertEqual(IslandGeometry.screens(screens, settings: IslandSettings(additionalDisplays: true)).map(\.id),
                       ["built-in", "external"])
        XCTAssertEqual(IslandGeometry.screens(screens, settings: IslandSettings(showInNotch: false, additionalDisplays: true))
            .map(\.id), ["external"])
        // A Mac without a primary marked: the first display stands in.
        XCTAssertEqual(IslandGeometry.screens([external], settings: IslandSettings()).map(\.id), ["external"])
    }

    func testIslandSettingsClampScales() throws {
        let decoded = try JSONDecoder().decode(IslandSettings.self, from: Data(#"{"widthScale":3,"heightScale":0.1}"#.utf8))
        XCTAssertEqual(decoded.widthScale, 1.4)
        XCTAssertEqual(decoded.heightScale, 0.6)
        XCTAssertTrue(decoded.showInNotch)
        XCTAssertFalse(decoded.showIdle)
        XCTAssertTrue(IslandSettings().isDefaultSize)
    }

    // MARK: Dock display and position

    private let dockScreens = [
        DockScreen(name: "Built-in Retina Display", visibleFrame: CGRect(x: 0, y: 0, width: 1512, height: 944)),
        DockScreen(name: "Studio Display", visibleFrame: CGRect(x: 1512, y: 0, width: 2560, height: 1415)),
    ]

    func testDisplayChoiceResolvesToAScreen() {
        XCTAssertEqual(DockPlacement.screenIndex(for: .withWindow, screens: dockScreens, windowScreen: 1, pointerScreen: 0), 1)
        XCTAssertEqual(DockPlacement.screenIndex(for: .withWindow, screens: dockScreens, windowScreen: nil, pointerScreen: 1), 0)
        XCTAssertEqual(DockPlacement.screenIndex(for: .main, screens: dockScreens, windowScreen: 1, pointerScreen: 1), 0)
        XCTAssertEqual(DockPlacement.screenIndex(for: .all, screens: dockScreens, windowScreen: 0, pointerScreen: 1), 1)
        XCTAssertEqual(DockPlacement.screenIndex(for: .named("Studio Display"), screens: dockScreens, windowScreen: 0,
                                                 pointerScreen: 0), 1)
        XCTAssertNil(DockPlacement.screenIndex(for: .main, screens: [], windowScreen: nil, pointerScreen: nil))
    }

    func testMissingNamedDisplayFallsBackToTheWindowsDisplay() {
        XCTAssertEqual(DockPlacement.screenIndex(for: .named("Projector"), screens: dockScreens, windowScreen: 1,
                                                 pointerScreen: 0), 1)
        XCTAssertEqual(DockPlacement.screenIndex(for: .named("Projector"), screens: dockScreens, windowScreen: 7,
                                                 pointerScreen: 0), 0)
    }

    func testPositionPicksTheContainer() {
        let screen = CGRect(x: 0, y: 0, width: 1512, height: 944)
        let window = CGRect(x: 100, y: 100, width: 1180, height: 722)
        XCTAssertEqual(DockPlacement.container(placement: .aboveOtherApps, screen: screen, windowContent: window), screen)
        XCTAssertEqual(DockPlacement.container(placement: .inWindow, screen: screen, windowContent: window), window)
        // In the Crewbase Window shows nothing while the window is closed.
        XCTAssertNil(DockPlacement.container(placement: .inWindow, screen: screen, windowContent: nil))
        // The tab hugs the window's edge like a screen's.
        let tab = DockLayout.tabFrame(size: CGSize(width: 56, height: 200), in: window, edge: .right, position: 0.5)
        XCTAssertEqual(tab.maxX, window.maxX)
        XCTAssertEqual(tab.midY, window.midY)
    }

    func testDisplayChoiceRoundTrips() throws {
        for choice in [DockDisplayChoice.withWindow, .main, .all, .named("Studio Display")] {
            XCTAssertEqual(DockDisplayChoice(storageValue: choice.storageValue), choice)
        }
        let settings = DockSettings(placement: .inWindow, display: .named("LG"), sizeScale: 5, showStrip: false)
        let decoded = try JSONDecoder().decode(DockSettings.self, from: JSONEncoder().encode(settings))
        XCTAssertEqual(decoded.placement, .inWindow)
        XCTAssertEqual(decoded.display, .named("LG"))
        XCTAssertEqual(decoded.sizeScale, 1.2)
        XCTAssertFalse(decoded.showStrip)
        // A Phase 10 value decodes with the new defaults.
        let old = try JSONDecoder().decode(DockSettings.self, from: Data(#"{"showDock":true,"autoHide":false,"edge":"left"}"#.utf8))
        XCTAssertEqual(old.placement, .aboveOtherApps)
        XCTAssertEqual(old.display, .withWindow)
        XCTAssertEqual(old.sizeScale, 1)
        XCTAssertTrue(old.showFinished)
        XCTAssertTrue(old.showAttention)
        XCTAssertFalse(old.autoHide)
    }

    func testStripWashOnlyWhileHiddenAndAnAgentAsks() {
        XCTAssertEqual(DockPlacement.strip(showStrip: true, hidden: true, agentAsks: true), .wash)
        XCTAssertEqual(DockPlacement.strip(showStrip: true, hidden: true, agentAsks: false), .plain)
        XCTAssertEqual(DockPlacement.strip(showStrip: false, hidden: true, agentAsks: true), .none)
        XCTAssertEqual(DockPlacement.strip(showStrip: true, hidden: false, agentAsks: true), .none)
    }

    func testRosterAddsChatsWithNewsAfterTheDock() {
        let onDock: [DockItemRef] = (1...8).map { .agent("a\($0)") }
        let attention: [DockItemRef] = [.agent("a2"), .channel("c1"), .agent("x"), .channel("c1"), .agent("y"), .agent("z")]
        let shown = DockRoster.visible(onDock: onDock, attention: attention, showAttention: true)
        XCTAssertEqual(shown.pinned.count, DockSettings.maxPinned)
        XCTAssertEqual(shown.extra, [.channel("c1"), .agent("x"), .agent("y")])
        XCTAssertTrue(DockRoster.visible(onDock: onDock, attention: attention, showAttention: false).extra.isEmpty)
        let moved = DockRoster.move(.agent("a3"), to: 0, in: Array(onDock.prefix(3)))
        XCTAssertEqual(moved, [.agent("a3"), .agent("a1"), .agent("a2")])
        XCTAssertEqual(DockRoster.move(.agent("nope"), to: 0, in: moved), moved)
    }

    // MARK: Migration and the dock list

    func testMigrationMovesPinToDockIntoTheDockListInOrder() throws {
        let queue = try DatabaseQueue()
        try AppDatabase.migrator.migrate(queue, upTo: "v10-rich-messages")
        try queue.write { db in
            for (id, pinned, created) in [("first", true, 1), ("second", true, 2), ("third", false, 3), ("fourth", true, 4)] {
                try db.execute(sql: """
                    INSERT INTO agent (id, name, provider, model, workspaceDir, pinnedToDock, createdAt, updatedAt)
                    VALUES (?, ?, 'claude', 'claude-haiku-5-5', ?, ?, ?, ?)
                    """, arguments: [id, id, "/tmp/\(id)", pinned, created, created])
            }
            let dock = String(decoding: try JSONEncoder().encode(DockSettings(order: ["fourth", "first"])), as: UTF8.self)
            try db.execute(sql: "INSERT INTO setting (key, value) VALUES (?, ?)", arguments: [DockSettings.key, dock])
        }
        let db = try AppDatabase(writer: queue, paths: paths)
        XCTAssertEqual(try db.dockItems(), [.agent("fourth"), .agent("first"), .agent("second")])
        let agent = try XCTUnwrap(db.agent(id: "first"))
        XCTAssertFalse(agent.computerUse)
        XCTAssertTrue(try queue.read { try $0.tableExists("computerRequest") })
    }

    func testDockListKeepsPinToDockInStep() throws {
        let db = try makeDB()
        let a = try db.createAgent(name: "Ana")
        let b = try db.createAgent(name: "Ben")
        try db.setOnDock(.agent(a.id), true)
        try db.setOnDock(.channel("chan"), true)
        try db.setOnDock(.agent(b.id), true)
        try db.setOnDock(.agent(b.id), true)
        XCTAssertEqual(try db.dockItems(), [.agent(a.id), .channel("chan"), .agent(b.id)])
        XCTAssertTrue(try XCTUnwrap(db.agent(id: b.id)).pinnedToDock)
        try db.setDockItems(DockRoster.move(.agent(b.id), to: 0, in: try db.dockItems()))
        XCTAssertEqual(try db.dockItems().first, .agent(b.id))
        try db.setOnDock(.agent(a.id), false)
        XCTAssertFalse(try XCTUnwrap(db.agent(id: a.id)).pinnedToDock)
        XCTAssertEqual(try db.dockItems(), [.agent(b.id), .channel("chan")])
    }

    // MARK: Computer Use gating

    private let granted = ComputerPermissions(screenRecording: true, accessibility: true)

    func testGateRefusesWhenTheAgentHasItOffOrIsNotClaude() {
        XCTAssertEqual(ComputerUseGate.decide(.screenshot, agentEnabled: false, provider: .claude, permissions: granted,
                                              allow: .allowed), .refuse(ComputerUseGate.disabledMessage))
        XCTAssertEqual(ComputerUseGate.decide(.screenshot, agentEnabled: true, provider: .codex, permissions: granted,
                                              allow: .allowed), .refuse(ComputerUseGate.providerMessage))
    }

    func testGateRefusesWithoutThePermissionEachToolNeeds() {
        let noScreen = ComputerPermissions(screenRecording: false, accessibility: true)
        let noAX = ComputerPermissions(screenRecording: true, accessibility: false)
        XCTAssertEqual(ComputerUseGate.decide(.screenshot, agentEnabled: true, provider: .claude, permissions: noScreen,
                                              allow: .allowed), .refuse(ComputerUseGate.screenRecordingMessage))
        XCTAssertEqual(ComputerUseGate.decide(.click, agentEnabled: true, provider: .claude, permissions: noAX,
                                              allow: .allowed), .refuse(ComputerUseGate.accessibilityMessage))
        XCTAssertEqual(ComputerUseGate.decide(.type, agentEnabled: true, provider: .claude, permissions: noAX,
                                              allow: .unasked), .refuse(ComputerUseGate.accessibilityMessage))
        // Listing apps needs neither.
        XCTAssertEqual(ComputerUseGate.decide(.listApps, agentEnabled: true, provider: .claude,
                                              permissions: ComputerPermissions(screenRecording: false, accessibility: false),
                                              allow: .unasked), .proceed)
    }

    func testActionsAskOncePerRunAndLookingDoesNot() {
        XCTAssertEqual(ComputerUseGate.decide(.screenshot, agentEnabled: true, provider: .claude, permissions: granted,
                                              allow: .unasked), .proceed)
        for tool in [ComputerTool.click, .type, .key, .scroll, .openApp] {
            XCTAssertEqual(ComputerUseGate.decide(tool, agentEnabled: true, provider: .claude, permissions: granted,
                                                  allow: .unasked), .askFirst, tool.rawValue)
            XCTAssertEqual(ComputerUseGate.decide(tool, agentEnabled: true, provider: .claude, permissions: granted,
                                                  allow: .allowed), .proceed)
            XCTAssertEqual(ComputerUseGate.decide(tool, agentEnabled: true, provider: .claude, permissions: granted,
                                                  allow: .denied), .refuse(ComputerUseGate.deniedMessage))
        }
    }

    func testAllowLedgerPerRunWithTimeoutAsDeny() {
        var ledger = ComputerAllowLedger()
        XCTAssertEqual(ledger.state("run1", now: 0), .unasked)
        ledger.ask("run1", now: 10)
        ledger.ask("run1", now: 40)
        XCTAssertEqual(ledger.state("run1", now: 69), .pending)
        XCTAssertEqual(ledger.pending(now: 69), ["run1"])
        XCTAssertEqual(ledger.state("run1", now: 70), .denied)
        XCTAssertEqual(ledger.pending(now: 70), [])
        ledger.ask("run2", now: 0)
        ledger.answer("run2", allow: true)
        XCTAssertEqual(ledger.state("run2", now: 1000), .allowed)
        // Another run asks again.
        XCTAssertEqual(ledger.state("run3", now: 1000), .unasked)
        ledger.answer("run3", allow: false)
        XCTAssertEqual(ledger.state("run3", now: 1000), .denied)
        ledger.forget("run2")
        XCTAssertEqual(ledger.state("run2", now: 1000), .unasked)
    }

    func testSecureFieldsAreRefusedForTypingAndKeys() {
        XCTAssertTrue(SecureFieldPolicy.refuses(.type, role: "AXTextField", subrole: "AXSecureTextField"))
        XCTAssertTrue(SecureFieldPolicy.refuses(.key, role: "AXSecureTextField", subrole: nil))
        XCTAssertFalse(SecureFieldPolicy.refuses(.type, role: "AXTextArea", subrole: nil))
        XCTAssertFalse(SecureFieldPolicy.refuses(.click, role: "AXTextField", subrole: "AXSecureTextField"))
    }

    func testScreenshotPixelsMapToScreenPoints() throws {
        let size = ScreenshotGeometry.imageSize(points: CGSize(width: 1512, height: 982), scale: 2)
        XCTAssertEqual(size.width, 1440)
        XCTAssertEqual(size.height, (1964 * 1440 / 3024).rounded())
        let geometry = ScreenshotGeometry(captureRect: CGRect(x: 0, y: 0, width: 1512, height: 982), imageSize: size)
        let center = try XCTUnwrap(geometry.screenPoint(x: Double(size.width) / 2, y: Double(size.height) / 2))
        XCTAssertEqual(center.x, 756, accuracy: 0.01)
        XCTAssertEqual(center.y, 491, accuracy: 0.01)
        XCTAssertNil(geometry.screenPoint(x: -1, y: 10))
        XCTAssertNil(geometry.screenPoint(x: 10, y: Double(size.height) + 1))
        // A window capture is offset on screen; small captures keep their pixel size.
        let window = ScreenshotGeometry(captureRect: CGRect(x: 200, y: 100, width: 400, height: 300),
                                        imageSize: ScreenshotGeometry.imageSize(points: CGSize(width: 400, height: 300), scale: 2))
        XCTAssertEqual(window.imageSize, CGSize(width: 800, height: 600))
        XCTAssertEqual(window.screenPoint(x: 400, y: 300), CGPoint(x: 400, y: 250))
    }

    func testKeyCombosParse() {
        XCTAssertEqual(KeyCombo.parse("cmd+n"), KeyCombo(keyCode: 45, command: true))
        XCTAssertEqual(KeyCombo.parse("Cmd + Shift + S"), KeyCombo(keyCode: 1, command: true, shift: true))
        XCTAssertEqual(KeyCombo.parse("return"), KeyCombo(keyCode: 36))
        XCTAssertEqual(KeyCombo.parse("ctrl+alt+f5"), KeyCombo(keyCode: 96, option: true, control: true))
        XCTAssertNil(KeyCombo.parse("hyper+a"))
        XCTAssertNil(KeyCombo.parse("cmd+"))
        XCTAssertNil(KeyCombo.parse("nosuchkey"))
        XCTAssertTrue(KeyCombo.parse("cmd+opt+x")?.flags.contains(.maskAlternate) == true)
    }

    // MARK: Tool server

    func testComputerToolsRegisterOnlyForClaudeAgentsWithItOn() throws {
        let db = try makeDB()
        let claude = try db.createAgent(name: "Claude One", provider: .claude)
        let codex = try db.createAgent(name: "Codex One", provider: .codex)
        let tools = ComputerTools(database: db, agentId: claude.id, threadId: nil, messageId: nil)
        XCTAssertTrue(tools.tools().isEmpty)
        try db.setComputerUse(true, agentId: claude.id)
        XCTAssertEqual(tools.tools().map(\.name), ["screenshot", "list_apps", "open_app", "click", "type", "key", "scroll"])
        try db.setComputerUse(true, agentId: codex.id)
        XCTAssertTrue(ComputerTools(database: db, agentId: codex.id, threadId: nil, messageId: nil).tools().isEmpty)
        XCTAssertTrue(ComputerTools.handles("click"))
        XCTAssertFalse(ComputerTools.handles("save_memory"))
    }

    func testComputerCallWaitsForTheAppsAnswerAndReturnsTheImage() async throws {
        let db = try makeDB()
        let agent = try db.createAgent(name: "Looker")
        try db.setComputerUse(true, agentId: agent.id)
        var tools = ComputerTools(database: db, agentId: agent.id, threadId: "t1", messageId: "m1")
        tools.pollInterval = 0.02
        let image = tempDir.appendingPathComponent("shot.jpg")
        try Data([0xFF, 0xD8, 0xFF]).write(to: image)
        // The "app": answers the first pending request.
        let app = Task {
            for _ in 0..<200 {
                if let request = try db.pendingComputerRequests().first, try db.claimComputerRequest(id: request.id) {
                    XCTAssertEqual(request.tool, "screenshot")
                    XCTAssertEqual(request.argumentValues["app"], "TextEdit")
                    XCTAssertEqual(request.runKey, "m1")
                    XCTAssertFalse(try db.claimComputerRequest(id: request.id))
                    try db.finishComputerRequest(id: request.id, ok: true, result: "Screenshot 10×10 px", imagePath: image.path)
                    return
                }
                try await Task.sleep(for: .milliseconds(10))
            }
        }
        let reply = await tools.call("screenshot", arguments: ["app": "TextEdit"], notify: {})
        try await app.value
        XCTAssertFalse(reply.isError)
        XCTAssertEqual(reply.text, "Screenshot 10×10 px")
        XCTAssertEqual(reply.imageBase64, Data([0xFF, 0xD8, 0xFF]).base64EncodedString())
        XCTAssertFalse(FileManager.default.fileExists(atPath: image.path))
        XCTAssertTrue(try db.pendingComputerRequests().isEmpty)
    }

    func testComputerCallRefusedWhenTheAgentHasItOffAndTimesOutWithoutTheApp() async throws {
        let db = try makeDB()
        let agent = try db.createAgent(name: "Off")
        let off = await ComputerTools(database: db, agentId: agent.id, threadId: nil, messageId: nil)
            .call("click", arguments: ["x": "1", "y": "1"], notify: {})
        XCTAssertTrue(off.isError)
        XCTAssertEqual(off.text, ComputerUseGate.disabledMessage)
        try db.setComputerUse(true, agentId: agent.id)
        var tools = ComputerTools(database: db, agentId: agent.id, threadId: nil, messageId: nil)
        tools.timeout = 0.2
        tools.pollInterval = 0.02
        let reply = await tools.call("list_apps", arguments: [:], notify: {})
        XCTAssertTrue(reply.isError)
        XCTAssertTrue(reply.text.contains("didn't answer"))
        XCTAssertTrue(try db.pendingComputerRequests().isEmpty)
    }

    func testSystemPromptMentionsComputerUseOnlyWhenOn() {
        var agent = Agent(name: "Pilot", workspaceDir: "/tmp/pilot")
        let off = SystemPromptBuilder.build(agent: agent, workspace: "/tmp/pilot", memories: [], toolServerAvailable: true)
        XCTAssertFalse(off.contains("## Computer Use"))
        agent.computerUse = true
        let on = SystemPromptBuilder.build(agent: agent, workspace: "/tmp/pilot", memories: [], toolServerAvailable: true)
        XCTAssertTrue(on.contains("## Computer Use"))
        XCTAssertTrue(on.contains("never type passwords"))
    }
}

extension ThisComputerTests {
    func testInputGoesOnlyToTheRunsAppAndNeverToALockedScreen() {
        func refusal(_ tool: ComputerTool, target: Int32?, front: Int32?, name: String?, bundle: String? = "com.example") -> String? {
            ComputerTargetPolicy.refusal(tool, targetPID: target, targetName: "TextEdit", frontmostPID: front,
                                         frontmostName: name, frontmostBundle: bundle)
        }
        XCTAssertNil(refusal(.type, target: 10, front: 10, name: "TextEdit"))
        XCTAssertEqual(refusal(.type, target: 10, front: 22, name: "Mail"), "Mail is in front, not TextEdit. Call open_app first.")
        XCTAssertEqual(refusal(.key, target: nil, front: 22, name: "Mail"), ComputerTargetPolicy.noTargetMessage)
        XCTAssertNil(refusal(.click, target: nil, front: 22, name: "Mail"))
        XCTAssertEqual(refusal(.click, target: 10, front: 99, name: "loginwindow", bundle: nil), ComputerTargetPolicy.lockedMessage)
        XCTAssertEqual(refusal(.type, target: 10, front: nil, name: nil, bundle: nil), ComputerTargetPolicy.lockedMessage)
        // Looking and opening apps aren't input.
        XCTAssertNil(refusal(.screenshot, target: nil, front: nil, name: "loginwindow", bundle: nil))
        XCTAssertNil(refusal(.openApp, target: nil, front: 22, name: "Mail"))
    }
}
