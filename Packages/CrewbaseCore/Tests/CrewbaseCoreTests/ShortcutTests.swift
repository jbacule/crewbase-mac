import XCTest
@testable import CrewbaseCore

final class ShortcutTests: XCTestCase {
    func testBindingsRoundTrip() throws {
        var shortcuts = GlobalShortcuts()
        shortcuts[.openCrewbase] = HotKeySpec(keyCode: 31, key: "O", command: true, option: true, shift: true)
        let data = try JSONEncoder().encode(shortcuts)
        let back = try JSONDecoder().decode(GlobalShortcuts.self, from: data)
        XCTAssertEqual(back[.openCrewbase]?.display, "⌥⇧⌘O")
        XCTAssertNil(back[.stopAllRuns])
    }

    func testConflicts() {
        let dock = HotKeySpec(keyCode: 8, key: "C", command: true, option: true, shift: true)
        XCTAssertEqual(ShortcutConflicts.duplicate(dock, for: .quickAsk, in: [.toggleDock: dock]), .toggleDock)
        XCTAssertNil(ShortcutConflicts.duplicate(dock, for: .toggleDock, in: [.toggleDock: dock]))
        XCTAssertEqual(ShortcutConflicts.inApp(HotKeySpec(keyCode: 45, key: "N", command: true, shift: true))?.title, "New Agent")
        XCTAssertEqual(ShortcutConflicts.inApp(HotKeySpec(keyCode: 21, key: "4", command: true))?.title, "Switch Areas")
        XCTAssertNil(ShortcutConflicts.inApp(dock))
        XCTAssertTrue(ShortcutConflicts.takesOverAppKeys(HotKeySpec(keyCode: 8, key: "C", command: true)))
        XCTAssertFalse(ShortcutConflicts.takesOverAppKeys(dock))
    }
}
