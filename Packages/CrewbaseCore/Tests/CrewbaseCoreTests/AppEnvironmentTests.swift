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

    func testInstanceNames() {
        XCTAssertEqual(AppInstance.sanitized("phase-22-send-now-9206a3"), "phase-22-send-now-9206a3")
        XCTAssertEqual(AppInstance.sanitized("My_Feature.Branch"), "my-feature-branch")
        XCTAssertEqual(AppInstance.sanitized("--a  b--"), "a-b")
        XCTAssertNil(AppInstance.sanitized(""))
        XCTAssertNil(AppInstance.sanitized("$(CREWBASE_INSTANCE_ID)"))
        XCTAssertNil(AppInstance.sanitized("../"))
        XCTAssertEqual(AppInstance.sanitized(String(repeating: "a", count: 90))?.count, 60)
        // Only Dev builds can be named; stable and an empty name stay as before.
        XCTAssertNil(AppInstance(environment: .stable, name: "x").name)
        XCTAssertNil(AppInstance(environment: .dev, name: "").name)
        XCTAssertEqual(AppInstance.current, AppInstance(environment: .stable, name: nil))
    }

    func testInstanceNamespacing() {
        let a = AppInstance(environment: .dev, name: "worktree-a")
        XCTAssertEqual(a.namespaced("app.crewbase.mac"), "app.crewbase.mac.dev.worktree-a")
        XCTAssertEqual(a.namespaced("app.crewbase.mac.command-request"), "app.crewbase.mac.dev.worktree-a.command-request")
        XCTAssertEqual(a.namespaced("com.example.other"), "com.example.other")
        XCTAssertEqual(AppInstance(environment: .dev, name: nil).namespaced("app.crewbase.mac"), "app.crewbase.mac.dev")
        XCTAssertEqual(a.displayName, "Crewbase Dev (worktree-a)")
        XCTAssertEqual(a.workspaceDisplayPath, "~/Crewbase Dev Instances/worktree-a")
        XCTAssertEqual(AppInstance(environment: .dev, name: nil).workspaceDisplayPath, "~/Crewbase Dev")
    }

    func testInstancePathsAreSeparate() {
        let dev = AppPaths.standard(for: .dev)
        let a = AppPaths.standard(for: AppInstance(environment: .dev, name: "worktree-a"))
        let b = AppPaths.standard(for: AppInstance(environment: .dev, name: "worktree-b"))
        XCTAssertEqual(a.supportDir.lastPathComponent, "worktree-a")
        XCTAssertEqual(a.supportDir.deletingLastPathComponent().lastPathComponent, "Crewbase Dev Instances")
        XCTAssertEqual(a.workspaceRoot.deletingLastPathComponent().lastPathComponent, "Crewbase Dev Instances")
        XCTAssertNotEqual(a.databaseURL, b.databaseURL)
        XCTAssertNotEqual(a.databaseURL, dev.databaseURL)
        // Not inside the default Dev folders, where a space slug could clash with an instance name.
        XCTAssertFalse(a.supportDir.path.hasPrefix(dev.supportDir.path + "/"))
        XCTAssertFalse(a.workspaceRoot.path.hasPrefix(dev.workspaceRoot.path + "/"))
        XCTAssertEqual(AppPaths.standard(for: AppInstance(environment: .dev, name: nil)).databaseURL, dev.databaseURL)
    }
}
