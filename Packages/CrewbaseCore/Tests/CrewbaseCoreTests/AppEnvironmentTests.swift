import XCTest
@testable import CrewbaseCore

final class AppEnvironmentTests: XCTestCase {
    func testInfoValueParsing() {
        XCTAssertEqual(AppEnvironment.from(infoValue: "dev"), .dev)
        XCTAssertEqual(AppEnvironment.from(infoValue: "DEV"), .dev)
        XCTAssertEqual(AppEnvironment.from(infoValue: "stable"), .stable)
        // Missing or unexpected values are stable, so a build without the key never lands in Dev's data.
        XCTAssertEqual(AppEnvironment.from(infoValue: nil), .stable)
        XCTAssertEqual(AppEnvironment.from(infoValue: "$(CREWBASE_ENVIRONMENT)"), .stable)
        XCTAssertEqual(AppEnvironment.from(infoValue: 1), .stable)
    }

    func testTestsRunAsStable() {
        XCTAssertEqual(AppEnvironment.current, .stable)
        XCTAssertEqual(KeychainStore.service, "app.crewbase.mac")
    }

    func testNamespacing() {
        XCTAssertEqual(AppEnvironment.stable.namespaced("app.crewbase.mac"), "app.crewbase.mac")
        XCTAssertEqual(AppEnvironment.dev.namespaced("app.crewbase.mac"), "app.crewbase.mac.dev")
        XCTAssertEqual(AppEnvironment.dev.namespaced("app.crewbase.mac.gmail-access-tokens"),
                       "app.crewbase.mac.dev.gmail-access-tokens")
        XCTAssertEqual(AppEnvironment.dev.namespaced("app.crewbase.mac.command-request"),
                       "app.crewbase.mac.dev.command-request")
        XCTAssertEqual(AppEnvironment.dev.namespaced("com.example.other"), "com.example.other")
    }

    func testPathsAreSeparate() {
        let stable = AppPaths.standard(for: .stable)
        let dev = AppPaths.standard(for: .dev)
        XCTAssertEqual(stable.supportDir.lastPathComponent, "Crewbase")
        XCTAssertEqual(dev.supportDir.lastPathComponent, "Crewbase Dev")
        XCTAssertEqual(stable.workspaceRoot.lastPathComponent, "Crewbase")
        XCTAssertEqual(dev.workspaceRoot.lastPathComponent, "Crewbase Dev")
        XCTAssertNotEqual(stable.databaseURL, dev.databaseURL)
        XCTAssertFalse(dev.workspaceRoot.path.hasPrefix(stable.workspaceRoot.path + "/"))
    }
}
