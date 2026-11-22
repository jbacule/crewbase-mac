import CoreGraphics
import XCTest
@testable import CrewbaseCore

/// Phase 14: the agent dock check and fixes (PRD 7.17), plus the Phase 12 preview and pie fixes.
final class DockCheckTests: XCTestCase {
    private var tempDir: URL!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("p14-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tempDir)
    }

    private func makeDB() throws -> AppDatabase {
        try AppDatabase.inMemory(paths: AppPaths(supportDir: tempDir.appendingPathComponent("Support"),
                                                 workspaceRoot: tempDir.appendingPathComponent("Crewbase")))
    }
    // MARK: Plain previews (chat list rows, dock header, cards)

    func testPreviewStripsHeadingsAndTablePipes() {
        let reply = """
        # Planets at a Glance

        | Planet | Diameter | Moons |
        |:-------|---------:|:-----:|
        | Mars   | 6,779 km | 2     |
        """
        XCTAssertEqual(PlainPreview.of(reply), "Planets at a Glance Planet · Diameter · Moons Mars · 6,779 km · 2")
    }

    func testPreviewStripsCodeFencesImagesLinksAndMath() {
        let reply = """
        ## Result
        ```swift
        let x = 1
        ```
        ![Mars](https://example.com/mars.png) See [the docs](https://example.com) or <https://a.example>.
        Energy is $E = mc^2$ and $$a^2 + b^2$$ and \\(x\\).
        ```mermaid
        pie title Pets
          "Dogs" : 10
        ```
        """
        XCTAssertEqual(PlainPreview.of(reply, limit: 400),
                       "Result let x = 1 Mars See the docs or https://a.example. Energy is E = mc^2 and a^2 + b^2 and x. Diagram")
    }

    func testPreviewStripsEmphasisListsQuotesAndCollapsesWhitespace() {
        XCTAssertEqual(PlainPreview.of("> **Bold**   and *it*\n\n- [x] done\n1. `code` ~~old~~\n---\n"),
                       "Bold and it done code old")
        // snake_case and prices stay as written.
        XCTAssertEqual(PlainPreview.of("Set max_retries to 3 for $5 and $6"), "Set max_retries to 3 for $5 and $6")
        XCTAssertEqual(PlainPreview.of(""), "")
    }

    func testPreviewCutsWithAnEllipsis() {
        let preview = PlainPreview.of(String(repeating: "word ", count: 60), limit: 20)
        XCTAssertEqual(preview.count, 20)
        XCTAssertTrue(preview.hasSuffix("…"))
    }

    func testDisplayMathBlockKeepsItsContent() {
        XCTAssertEqual(PlainPreview.of("$$\n\\int_0^1 x\\,dx\n$$\nDone"), "\\int_0^1 x\\,dx Done")
    }

    func testFirstLineUsesThePlainPreview() {
        XCTAssertEqual(FirstLine.of("| A | B |\n|---|---|\n| 1 | 2 |"), "A · B")
        XCTAssertEqual(FirstLine.of("![chart](chart.png)\nNext"), "chart")
    }

    func testAgentSummaryPreviewIsPlainText() throws {
        let db = try makeDB()
        let agent = try db.createAgent(name: "Pip", provider: .claude, model: "claude-haiku-5-5", effort: "low",
                                       avatar: "🧪", color: "#A78BFA", summary: "")
        let thread = try db.createThread(agentId: agent.id)
        try db.writer.write { db in
            try ChatMessage(threadId: thread.id, role: .assistant,
                            content: "# Planets at a Glance\n\n| Planet | Diameter |\n|---|---|\n| Mars | 6,779 km |").insert(db)
        }
        let summary = try db.writer.read { try AppDatabase.fetchAgentSummaries($0) }.first { $0.id == agent.id }
        XCTAssertEqual(summary?.lastMessage, "Planets at a Glance Planet · Diameter Mars · 6,779 km")
    }

    // MARK: Mermaid pie

    func testPieSlicesParseAndSmallOnesGetTheirShareInTheLegend() {
        let code = """
        pie title Fleet
            "Cars" : 80
            "Bikes" : 17.6
            "Scooters" : 2.4
        """
        XCTAssertEqual(MermaidPie.slices(code)?.map(\.label), ["Cars", "Bikes", "Scooters"])
        XCTAssertEqual(MermaidPie.prepared(code), """
        pie title Fleet
            "Cars" : 80
            "Bikes" : 17.6
            "Scooters (2.4%)" : 2.4
        """)
    }

    func testNonPieCodeIsUnchanged() {
        let flow = "graph TD; A-->B"
        XCTAssertNil(MermaidPie.slices(flow))
        XCTAssertEqual(MermaidPie.prepared(flow), flow)
        XCTAssertEqual(MermaidPie.prepared("pie\n"), "pie\n")
    }

    func testPieShareFormatting() {
        XCTAssertEqual(MermaidPie.format(2.43), "2.4%")
        XCTAssertEqual(MermaidPie.format(3), "3%")
        XCTAssertEqual(MermaidPie.format(0.04), "<0.1%")
        XCTAssertEqual(MermaidPie.format(42.4), "42%")
        XCTAssertEqual(MermaidPie.percents([.init(label: "a", value: 0), .init(label: "b", value: 0)]), [0, 0])
    }

    // MARK: Dock roster and order

    func testAChatPastTheFirstSixStillJoinsWithNews() {
        let onDock: [DockItemRef] = (1...8).map { .agent("a\($0)") }
        let shown = DockRoster.visible(onDock: onDock, attention: [.agent("a8"), .agent("a2")], showAttention: true)
        XCTAssertEqual(shown.pinned.count, DockSettings.maxPinned)
        XCTAssertEqual(shown.extra, [.agent("a8")])
    }

    func testMovingByVisibleIndexKeepsHiddenEntriesInPlace() {
        // "h" is hidden (an archived space, a hidden channel, or a delete waiting for Undo).
        let stored: [DockItemRef] = [.agent("a"), .agent("h"), .agent("b"), .channel("c")]
        let visible: [DockItemRef] = [.agent("a"), .agent("b"), .channel("c")]
        // "Move Down" on the first visible row lands it second among the visible rows.
        XCTAssertEqual(DockRoster.move(.agent("a"), toVisibleIndex: 1, in: stored, visible: visible),
                       [.agent("b"), .agent("h"), .agent("a"), .channel("c")])
        XCTAssertEqual(DockRoster.move(.channel("c"), toVisibleIndex: 0, in: stored, visible: visible),
                       [.channel("c"), .agent("h"), .agent("a"), .agent("b")])
        // Out of range clamps; unknown or hidden items leave the list alone.
        XCTAssertEqual(DockRoster.move(.agent("a"), toVisibleIndex: 99, in: stored, visible: visible),
                       [.agent("b"), .agent("h"), .channel("c"), .agent("a")])
        XCTAssertEqual(DockRoster.move(.agent("h"), toVisibleIndex: 0, in: stored, visible: visible), stored)
        XCTAssertEqual(DockRoster.move(.agent("x"), toVisibleIndex: 0, in: stored, visible: visible), stored)
    }

    func testDeletedChatsLeaveTheDockList() throws {
        let db = try makeDB()
        let a = try db.createAgent(name: "A", provider: .claude, model: "claude-haiku-5-5", effort: "low",
                                   avatar: "🧪", color: "#A78BFA", summary: "")
        let b = try db.createAgent(name: "B", provider: .codex, model: "gpt-6-luna", effort: "low",
                                   avatar: "🧪", color: "#60A5FA", summary: "")
        try db.setDockItems([.agent(a.id), .agent(b.id)])
        try db.deleteAgent(id: a.id)
        XCTAssertEqual(try db.dockItems(), [.agent(b.id)])
    }

    // MARK: Timer, open target and geometry

    func testPointerTimerRunsOnlyWhenItCanMatter() {
        XCTAssertTrue(DockPlacement.needsPointerTimer(placement: .aboveOtherApps, display: .all, showDock: true, expanded: false))
        XCTAssertFalse(DockPlacement.needsPointerTimer(placement: .aboveOtherApps, display: .withWindow, showDock: true,
                                                       expanded: false))
        XCTAssertFalse(DockPlacement.needsPointerTimer(placement: .aboveOtherApps, display: .main, showDock: true, expanded: false))
        XCTAssertFalse(DockPlacement.needsPointerTimer(placement: .inWindow, display: .all, showDock: true, expanded: false))
        XCTAssertFalse(DockPlacement.needsPointerTimer(placement: .aboveOtherApps, display: .all, showDock: false, expanded: false))
        XCTAssertFalse(DockPlacement.needsPointerTimer(placement: .aboveOtherApps, display: .all, showDock: true, expanded: true))
    }

    func testInWindowDockOpensChatsInTheMainWindowWhileItIsClosed() {
        XCTAssertEqual(DockPlacement.openTarget(placement: .inWindow, windowOpen: false), .mainWindow)
        XCTAssertEqual(DockPlacement.openTarget(placement: .inWindow, windowOpen: true), .quickChat)
        XCTAssertEqual(DockPlacement.openTarget(placement: .aboveOtherApps, windowOpen: false), .quickChat)
    }

    func testTabWidthFollowsDockSize() {
        XCTAssertEqual(DockLayout.tabWidth(scale: 1, innerInset: 4), 60)
        XCTAssertEqual(DockLayout.tabWidth(scale: 0.6, innerInset: 4), 37.6, accuracy: 0.001)
        XCTAssertEqual(DockLayout.tabWidth(scale: 5, innerInset: 4), 71.2, accuracy: 0.001)
    }

    // MARK: Multi-display placement with fake screens

    /// The built-in display with the menu bar, a taller one to its right, one to its left (negative x) and
    /// one stacked above.
    private let builtIn = DockScreen(name: "Built-in", visibleFrame: CGRect(x: 0, y: 0, width: 1512, height: 944))
    private let right = DockScreen(name: "Studio", visibleFrame: CGRect(x: 1512, y: -200, width: 2560, height: 1415))
    private let left = DockScreen(name: "Left", visibleFrame: CGRect(x: -1920, y: 0, width: 1920, height: 1055))
    private let above = DockScreen(name: "Above", visibleFrame: CGRect(x: 0, y: 982, width: 1920, height: 1055))

    func testPointerScreenWithScreensLeftAndAbove() {
        let frames = [builtIn, right, left, above].map(\.visibleFrame)
        XCTAssertEqual(DockLayout.screenIndex(containing: CGPoint(x: -400, y: 500), frames: frames), 2)
        XCTAssertEqual(DockLayout.screenIndex(containing: CGPoint(x: 300, y: 1500), frames: frames), 3)
        XCTAssertEqual(DockLayout.screenIndex(containing: CGPoint(x: 2000, y: -100), frames: frames), 1)
        // In the menu bar gap between the built-in display and the one above: the nearest screen.
        XCTAssertEqual(DockLayout.screenIndex(containing: CGPoint(x: 300, y: 960), frames: frames), 0)
    }

    func testEachDisplayChoicePlacesTheTabAndPanelOnThatDisplay() {
        let screens = [builtIn, right, left, above]
        let cases: [(DockDisplayChoice, Int?, Int?, Int)] = [
            (.withWindow, 2, 1, 2),          // the window's display
            (.withWindow, nil, 1, 0),        // window closed: the main display
            (.main, 2, 3, 0),
            (.all, 0, 3, 3),                 // follows the pointer
            (.named("Left"), 1, 0, 2),
            (.named("Projector"), 1, 0, 1),  // not connected: the window's display
        ]
        for (choice, window, pointer, expected) in cases {
            let index = DockPlacement.screenIndex(for: choice, screens: screens, windowScreen: window, pointerScreen: pointer)
            XCTAssertEqual(index, expected, "\(choice)")
            let screen = screens[expected].visibleFrame
            for edge in DockEdge.allCases {
                let tab = DockLayout.tabFrame(size: CGSize(width: 60, height: 230), in: screen, edge: edge, position: 0.9)
                XCTAssertTrue(screen.contains(tab), "\(choice) \(edge) tab \(tab) on \(screen)")
                let panel = DockLayout.panelFrame(size: CGSize(width: 380, height: 520), beside: tab, in: screen, edge: edge)
                XCTAssertTrue(screen.contains(panel), "\(choice) \(edge) panel \(panel) on \(screen)")
                XCTAssertFalse(panel.intersects(tab))
                let hidden = DockLayout.hiddenTabFrame(tab, edge: edge, innerInset: 4)
                let onScreen = hidden.intersection(screen)
                XCTAssertEqual(onScreen.width, DockLayout.hiddenStrip + 4, accuracy: 0.001)
            }
        }
    }
}
