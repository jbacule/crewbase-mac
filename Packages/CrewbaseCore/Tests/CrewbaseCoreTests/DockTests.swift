import CoreGraphics
import XCTest
@testable import CrewbaseCore

/// Phase 4: dock geometry, settings, pinned order, background tasks and menu bar data.
final class DockTests: XCTestCase {
    let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)

    // MARK: Layout

    func testTabHugsTheChosenEdge() {
        let size = CGSize(width: 56, height: 300)
        let right = DockLayout.tabFrame(size: size, in: screen, edge: .right, position: 0.5)
        XCTAssertEqual(right.maxX, screen.maxX)
        XCTAssertEqual(right.midY, screen.midY)
        let left = DockLayout.tabFrame(size: size, in: screen, edge: .left, position: 0.5)
        XCTAssertEqual(left.minX, screen.minX)
    }

    func testTabPositionEndsStayOnScreen() {
        let size = CGSize(width: 56, height: 300)
        XCTAssertEqual(DockLayout.tabFrame(size: size, in: screen, edge: .right, position: 0).minY, 0)
        XCTAssertEqual(DockLayout.tabFrame(size: size, in: screen, edge: .right, position: 1).maxY, 900)
        XCTAssertEqual(DockLayout.tabFrame(size: size, in: screen, edge: .right, position: 7).maxY, 900)
        XCTAssertEqual(DockLayout.tabFrame(size: size, in: screen, edge: .right, position: -2).minY, 0)
    }

    func testTabOnASecondScreenUsesThatScreensOrigin() {
        let second = CGRect(x: 1440, y: -200, width: 1920, height: 1080)
        let frame = DockLayout.tabFrame(size: CGSize(width: 56, height: 200), in: second, edge: .right, position: 0.25)
        XCTAssertEqual(frame.maxX, second.maxX)
        XCTAssertEqual(frame.minY, -200 + (1080 - 200) * 0.25, accuracy: 0.001)
    }

    func testPositionRoundTripsThroughOrigin() {
        let size = CGSize(width: 56, height: 240)
        for position in [0.0, 0.2, 0.5, 0.8, 1.0] {
            let frame = DockLayout.tabFrame(size: size, in: screen, edge: .left, position: position)
            XCTAssertEqual(DockLayout.position(forOriginY: frame.minY, height: size.height, in: screen), position,
                           accuracy: 0.0001)
        }
        XCTAssertEqual(DockLayout.position(forOriginY: 5000, height: 240, in: screen), 1)
        XCTAssertEqual(DockLayout.position(forOriginY: 10, height: 2000, in: screen), 0.5)
    }

    func testDragFollowsThePointerAndClamps() {
        let y = DockLayout.draggedOriginY(start: 300, pointerStart: 400, pointerNow: 450, height: 200, in: screen)
        XCTAssertEqual(y, 350)
        XCTAssertEqual(DockLayout.draggedOriginY(start: 300, pointerStart: 400, pointerNow: 2000, height: 200, in: screen), 700)
        XCTAssertEqual(DockLayout.draggedOriginY(start: 300, pointerStart: 400, pointerNow: -900, height: 200, in: screen), 0)
    }

    func testPanelSitsBesideTheTabOnTheInnerSide() {
        let size = CGSize(width: 380, height: 520)
        let tab = DockLayout.tabFrame(size: CGSize(width: 56, height: 200), in: screen, edge: .right, position: 0.5)
        let panel = DockLayout.panelFrame(size: size, beside: tab, in: screen, edge: .right)
        XCTAssertEqual(panel.maxX, tab.minX - DockLayout.panelGap)
        XCTAssertEqual(panel.midY, tab.midY)
        let leftTab = DockLayout.tabFrame(size: CGSize(width: 56, height: 200), in: screen, edge: .left, position: 0.5)
        let leftPanel = DockLayout.panelFrame(size: size, beside: leftTab, in: screen, edge: .left)
        XCTAssertEqual(leftPanel.minX, leftTab.maxX + DockLayout.panelGap)
    }

    func testPanelStaysOnScreenNearTheTopAndOnShortScreens() {
        let size = CGSize(width: 380, height: 520)
        let tab = DockLayout.tabFrame(size: CGSize(width: 56, height: 120), in: screen, edge: .right, position: 1)
        let panel = DockLayout.panelFrame(size: size, beside: tab, in: screen, edge: .right)
        XCTAssertEqual(panel.maxY, screen.maxY - DockLayout.screenInset)
        let short = CGRect(x: 0, y: 0, width: 800, height: 400)
        let small = DockLayout.panelFrame(size: size, beside: CGRect(x: 744, y: 100, width: 56, height: 100),
                                          in: short, edge: .right)
        XCTAssertEqual(small.height, 400 - DockLayout.screenInset * 2)
        XCTAssertEqual(small.minY, DockLayout.screenInset)
    }

    func testSlideStartsFromTheEdge() {
        let frame = CGRect(x: 100, y: 100, width: 380, height: 520)
        XCTAssertEqual(DockLayout.slideStart(for: frame, edge: .right).minX, 124)
        XCTAssertEqual(DockLayout.slideStart(for: frame, edge: .left).minX, 76)
    }

    func testScreenWithThePointer() {
        let frames = [screen, CGRect(x: 1440, y: 0, width: 1920, height: 1080)]
        XCTAssertEqual(DockLayout.screenIndex(containing: CGPoint(x: 2000, y: 500), frames: frames), 1)
        XCTAssertEqual(DockLayout.screenIndex(containing: CGPoint(x: 10, y: 10), frames: frames), 0)
        // The far right boundary isn't inside any frame; the nearest screen wins.
        XCTAssertEqual(DockLayout.screenIndex(containing: CGPoint(x: 3360, y: 500), frames: frames), 1)
        XCTAssertNil(DockLayout.screenIndex(containing: .zero, frames: []))
    }

    func testHiddenTabLeavesOnlyAStripOnScreen() {
        let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let right = DockLayout.tabFrame(size: CGSize(width: 60, height: 300), in: screen, edge: .right, position: 0.5)
        let hiddenRight = DockLayout.hiddenTabFrame(right, edge: .right, strip: 3, innerInset: 4)
        XCTAssertEqual(hiddenRight.minX, screen.maxX - 7)
        XCTAssertEqual(hiddenRight.intersection(screen).width, 7)
        XCTAssertEqual(hiddenRight.minY, right.minY)

        let left = DockLayout.tabFrame(size: CGSize(width: 60, height: 300), in: screen, edge: .left, position: 0.5)
        let hiddenLeft = DockLayout.hiddenTabFrame(left, edge: .left, strip: 3, innerInset: 4)
        XCTAssertEqual(hiddenLeft.maxX, screen.minX + 7)
        // A tab narrower than the strip doesn't move the wrong way.
        let tiny = CGRect(x: 1438, y: 0, width: 2, height: 10)
        XCTAssertEqual(DockLayout.hiddenTabFrame(tiny, edge: .right, strip: 3, innerInset: 4), tiny)
    }

    // MARK: Settings and order

    func testDockSettingsDecodeMissingKeysAsDefaults() throws {
        let decoded = try JSONDecoder().decode(DockSettings.self, from: Data(#"{"edge":"left"}"#.utf8))
        XCTAssertEqual(decoded, DockSettings(showDock: true, edge: .left, order: [], position: 0.5))
        // Settings saved before auto-hide existed turn it on.
        XCTAssertTrue(decoded.autoHide)
        let off = try JSONDecoder().decode(DockSettings.self, from: Data(#"{"autoHide":false}"#.utf8))
        XCTAssertFalse(off.autoHide)
        let bad = try JSONDecoder().decode(DockSettings.self, from: Data(#"{"edge":"top","position":3}"#.utf8))
        XCTAssertEqual(bad.edge, .right)
        XCTAssertEqual(bad.position, 1)
    }

    func testDockSettingsRoundTripThroughTheSettingTable() throws {
        let db = try AppDatabase.inMemory(paths: paths)
        let value = DockSettings(showDock: false, autoHide: false, edge: .left, order: ["b", "a"], position: 0.3)
        try db.setSetting(DockSettings.key, value)
        XCTAssertEqual(try db.setting(DockSettings.key, as: DockSettings.self), value)
    }

    func testPinnedOrderFollowsArrangementThenCreation() {
        XCTAssertEqual(DockOrder.ordered(pinned: ["a", "b", "c", "d"], order: ["c", "x", "a"]), ["c", "a", "b", "d"])
        XCTAssertEqual(DockOrder.ordered(pinned: ["a", "b"], order: ["b", "b", "a"]), ["b", "a"])
        let many = (1...9).map { "agent\($0)" }
        XCTAssertEqual(DockOrder.visible(pinned: many, order: ["agent9"]).count, DockSettings.maxPinned)
        XCTAssertEqual(DockOrder.visible(pinned: many, order: ["agent9"]).first, "agent9")
    }

    func testMovingAPinnedAgent() {
        XCTAssertEqual(DockOrder.move("c", to: 0, in: ["a", "b", "c"]), ["c", "a", "b"])
        XCTAssertEqual(DockOrder.move("a", to: 2, in: ["a", "b", "c"]), ["b", "c", "a"])
        XCTAssertEqual(DockOrder.move("a", to: 99, in: ["a", "b", "c"]), ["b", "c", "a"])
        XCTAssertEqual(DockOrder.move("z", to: 0, in: ["a", "b"]), ["a", "b"])
    }

    func testShortModelNamesDropTheProviderName() {
        XCTAssertEqual(ProviderID.claude.info.shortModelName("claude-sonnet-5-5"), "Sonnet 5.5")
        XCTAssertEqual(ProviderID.codex.info.shortModelName("gpt-6-luna"), "GPT-6-Luna")
        XCTAssertEqual(ProviderID.claude.info.shortModelName("custom-model"), "custom-model")
    }

    // MARK: Tasks and menu bar data

    var tempDir: URL!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("crewbase-dock-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tempDir)
    }

    var paths: AppPaths {
        AppPaths(supportDir: tempDir.appendingPathComponent("Support"), workspaceRoot: tempDir.appendingPathComponent("Crewbase"))
    }

    func testCreatingATaskMakesATaskThread() throws {
        let db = try AppDatabase.inMemory(paths: paths)
        let agent = try db.createAgent(name: "Helper")
        let task = try db.createTask(agentId: agent.id, prompt: "Summarize the inbox\nand flag anything urgent")
        XCTAssertEqual(task.status, .waiting)
        let thread = try XCTUnwrap(try db.thread(id: XCTUnwrap(task.threadId)))
        XCTAssertEqual(thread.source, .task)
        XCTAssertEqual(thread.title, "Summarize the inbox and flag anything urgent")
        XCTAssertEqual(try db.task(threadId: thread.id)?.id, task.id)
    }

    func testTaskStatusFollowsTheRun() throws {
        let db = try AppDatabase.inMemory(paths: paths)
        let agent = try db.createAgent(name: "Helper")
        let task = try db.createTask(agentId: agent.id, prompt: "Check the build")
        try db.updateTask(id: task.id, status: .working)
        try db.updateTask(id: task.id, status: TaskStatus(finished: .done), summary: "All green.")
        let stored = try XCTUnwrap(try db.task(id: task.id))
        XCTAssertEqual(stored.status, .needsYou)
        XCTAssertEqual(stored.summary, "All green.")
        XCTAssertEqual(try db.tasks(statuses: [.needsYou]).map(\.id), [task.id])
        XCTAssertTrue(try db.tasks(statuses: [.failed]).isEmpty)
        XCTAssertEqual(TaskStatus(finished: .error), .failed)
        XCTAssertEqual(TaskStatus(finished: .stopped), .stopped)
        XCTAssertEqual(TaskStatus.needsYou.rawValue, "needs_you")
    }

    func testTaskSummaryStripsMarkdownAndTruncates() {
        XCTAssertEqual(TaskRecord.summarize("## Done\n\n- **Fixed** the [build](https://x.y)\n- `ran` tests"),
                       "Done Fixed the build ran tests")
        let long = String(repeating: "word ", count: 80)
        let summary = TaskRecord.summarize(long)
        XCTAssertEqual(summary.count, TaskRecord.summaryLength)
        XCTAssertTrue(summary.hasSuffix("…"))
    }

    func testRecentRepliesSkipStreamingAndTestThreads() throws {
        let db = try AppDatabase.inMemory(paths: paths)
        let agent = try db.createAgent(name: "Helper")
        let chat = try db.createThread(agentId: agent.id)
        let test = try db.createThread(agentId: agent.id, source: .test)
        try db.writer.write { d in
            try ChatMessage(threadId: chat.id, role: .assistant, content: "**Hello** there", createdAt: 1000).insert(d)
            try ChatMessage(threadId: chat.id, role: .assistant, content: "still typing",
                            meta: MessageMeta(streaming: true), createdAt: 2000).insert(d)
            try ChatMessage(threadId: test.id, role: .assistant, content: "OK", createdAt: 3000).insert(d)
            try ChatMessage(threadId: chat.id, role: .user, content: "hi", createdAt: 4000).insert(d)
        }
        let replies = try db.recentReplies()
        XCTAssertEqual(replies.map(\.preview), ["Hello there"])
        XCTAssertEqual(replies.first?.agentId, agent.id)
        XCTAssertTrue(try db.recentReplies(since: 1500).isEmpty)
    }

    func testNextRoutineIsNilWithoutRoutinesAndPicksTheEarliestActiveOne() throws {
        let db = try AppDatabase.inMemory(paths: paths)
        XCTAssertNil(try db.nextRoutine())
        let agent = try db.createAgent(name: "Helper")
        try db.writer.write { d in
            for (name, next, active) in [("Later", 9000, true), ("Paused", 100, false), ("Soon", 5000, true)] {
                try d.execute(sql: """
                    INSERT INTO routine (id, agentId, name, instruction, active, nextRun, createdAt)
                    VALUES (?, ?, ?, '', ?, ?, 0)
                    """, arguments: [newID(), agent.id, name, active, next])
            }
        }
        XCTAssertEqual(try db.nextRoutine()?.name, "Soon")
    }
}
