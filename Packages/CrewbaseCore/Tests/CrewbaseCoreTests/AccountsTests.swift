import GRDB
import XCTest
@testable import CrewbaseCore

private func tempPaths() -> AppPaths {
    let base = FileManager.default.temporaryDirectory.appendingPathComponent("crewbase-tests-\(UUID().uuidString)")
    return AppPaths(supportDir: base.appendingPathComponent("support"), workspaceRoot: base.appendingPathComponent("agents"))
}

private func snapshot(fiveHour: Double?, sevenDay: Double? = nil, resets: Int64?) -> RateLimitSnapshot {
    var windows: [String: RateLimitWindow] = [:]
    if let fiveHour { windows["five_hour"] = RateLimitWindow(utilization: fiveHour, resetsAt: resets) }
    if let sevenDay { windows["seven_day"] = RateLimitWindow(utilization: sevenDay, resetsAt: resets.map { $0 + 100_000 }) }
    return RateLimitSnapshot(windows: windows, recordedAt: 0)
}

final class RunEnvironmentTests: XCTestCase {
    let base = ["PATH": "/usr/bin", "HOME": "/Users/me", "CLAUDECODE": "1"]

    func testSystemAccountSetsNoFolder() {
        let system = Account(provider: .claude, label: Account.systemLabel, isDefault: true)
        let env = RunEnvironment.assemble(base: base, provider: .claude, account: system, apiKey: nil, agentId: "A1")
        XCTAssertNil(env["CLAUDE_CONFIG_DIR"])
        XCTAssertNil(env["ANTHROPIC_API_KEY"])
        XCTAssertNil(env["CLAUDECODE"])
        XCTAssertEqual(env["CREWBASE_AGENT_ID"], "A1")
        XCTAssertEqual(env["PATH"], "/usr/bin")
    }

    func testAddedAccountsPointAtTheirFolder() {
        let claude = Account(provider: .claude, label: "Work", configDir: "/x/accounts/c1")
        let env = RunEnvironment.assemble(base: base.merging(["CLAUDE_CONFIG_DIR": "/inherited"]) { $1 },
                                          provider: .claude, account: claude, apiKey: nil, agentId: nil)
        XCTAssertEqual(env["CLAUDE_CONFIG_DIR"], "/x/accounts/c1")
        XCTAssertNil(env["CODEX_HOME"])
        XCTAssertNil(env["CREWBASE_AGENT_ID"])

        let codex = Account(provider: .codex, label: "Side", configDir: "/x/accounts/o1")
        let env2 = RunEnvironment.assemble(base: base, provider: .codex, account: codex, apiKey: nil, agentId: "A")
        XCTAssertEqual(env2["CODEX_HOME"], "/x/accounts/o1")
        XCTAssertNil(env2["CLAUDE_CONFIG_DIR"])
    }

    func testAPIKeysAndVault() {
        let env = RunEnvironment.assemble(base: base, provider: .codex, account: nil, apiKey: "  sk-test  ",
                                          agentId: "A", vault: ["github token": "t1", "Jira-Key": "t2"])
        XCTAssertEqual(env["OPENAI_API_KEY"], "sk-test")
        XCTAssertEqual(env["CREWBASE_SECRET_GITHUB_TOKEN"], "t1")
        XCTAssertEqual(env["CREWBASE_SECRET_JIRA_KEY"], "t2")
        let gemini = RunEnvironment.assemble(base: base, provider: .gemini, account: nil, apiKey: "g", agentId: nil)
        XCTAssertEqual(gemini["GEMINI_API_KEY"], "g")
        let claude = RunEnvironment.assemble(base: base, provider: .claude, account: nil, apiKey: "", agentId: nil)
        XCTAssertNil(claude["ANTHROPIC_API_KEY"], "An empty key is not passed")
        let opencode = RunEnvironment.assemble(base: base, provider: .opencode, account: nil, apiKey: "k", agentId: nil)
        XCTAssertNil(opencode["OPENAI_API_KEY"])
    }

    func testSignInEnvironmentDropsAPIKeyAndSetsFolder() {
        let env = SignInSession.environment(base: base.merging(["ANTHROPIC_API_KEY": "sk"]) { $1 },
                                            provider: .claude, configDir: URL(fileURLWithPath: "/x/acc"))
        XCTAssertEqual(env["CLAUDE_CONFIG_DIR"], "/x/acc")
        XCTAssertNil(env["ANTHROPIC_API_KEY"])
        let codex = SignInSession.environment(base: base, provider: .codex, configDir: URL(fileURLWithPath: "/x/o"))
        XCTAssertEqual(codex["CODEX_HOME"], "/x/o")
        XCTAssertEqual(SignInCommand.arguments(for: .claude), ["auth", "login"])
        XCTAssertEqual(SignInCommand.arguments(for: .codex), ["login"])
        XCTAssertNil(SignInCommand.arguments(for: .gemini))
    }
}

final class PoolingTests: XCTestCase {
    let now = Date(timeIntervalSince1970: 1_000_000)
    lazy var nowS = Int64(now.timeIntervalSince1970)

    func agent(_ accountId: String? = nil, provider: ProviderID = .claude) -> Agent {
        Agent(name: "A", provider: provider, accountId: accountId, workspaceDir: "/tmp")
    }

    func accounts() -> [Account] {
        [
            Account(id: "sys", provider: .claude, label: "Mine", isDefault: true,
                    rateLimit: snapshot(fiveHour: 0.95, resets: nowS + 3_000), createdAt: 1),
            Account(id: "b", provider: .claude, label: "B", configDir: "/b",
                    rateLimit: snapshot(fiveHour: 0.5, resets: nowS + 9_000), createdAt: 2),
            Account(id: "c", provider: .claude, label: "C", configDir: "/c",
                    rateLimit: snapshot(fiveHour: 0.2, resets: nowS + 1_000), createdAt: 3),
            Account(id: "d", provider: .claude, label: "D", configDir: "/d",
                    rateLimit: snapshot(fiveHour: 0.92, resets: nowS + 10), createdAt: 4),
            Account(id: "x", provider: .codex, label: "X", isDefault: true, createdAt: 5),
        ]
    }

    func testDefaultWithoutPooling() {
        XCTAssertEqual(AccountPool.select(agent: agent(), accounts: accounts(), poolingEnabled: false, now: now)?.id, "sys")
        XCTAssertEqual(AccountPool.select(agent: agent("b"), accounts: accounts(), poolingEnabled: false, now: now)?.id, "b")
        // An account of another provider is ignored.
        XCTAssertEqual(AccountPool.select(agent: agent("x"), accounts: accounts(), poolingEnabled: false, now: now)?.id, "sys")
        XCTAssertEqual(AccountPool.select(agent: agent(provider: .codex), accounts: accounts(), poolingEnabled: true, now: now)?.id, "x")
        XCTAssertNil(AccountPool.select(agent: agent(provider: .gemini), accounts: accounts(), poolingEnabled: true, now: now))
    }

    func testFullAccountMovesToSoonestResetBelowThreshold() {
        // sys is at 95%: c (20%, resets in 1000 s) beats b (50%, 9000 s); d resets sooner but is at 92%.
        XCTAssertEqual(AccountPool.select(agent: agent(), accounts: accounts(), poolingEnabled: true, now: now)?.id, "c")
    }

    func testBelowThresholdStays() {
        XCTAssertEqual(AccountPool.select(agent: agent("b"), accounts: accounts(), poolingEnabled: true, now: now)?.id, "b")
    }

    func testExactlyNinetyPercentCountsAsFull() {
        var list = accounts()
        list[1].rateLimit = snapshot(fiveHour: 0.9, resets: nowS + 50)
        XCTAssertEqual(AccountPool.select(agent: agent("b"), accounts: list, poolingEnabled: true, now: now)?.id, "c")
    }

    func testWeeklyLimitAlsoCounts() {
        var list = accounts()
        list[1].rateLimit = snapshot(fiveHour: 0.1, sevenDay: 0.97, resets: nowS + 50)
        XCTAssertEqual(AccountPool.select(agent: agent("b"), accounts: list, poolingEnabled: true, now: now)?.id, "c")
    }

    func testExpiredWindowCountsAsZero() {
        var list = accounts()
        list[0].rateLimit = snapshot(fiveHour: 0.99, resets: nowS - 1)
        XCTAssertEqual(AccountPool.select(agent: agent(), accounts: list, poolingEnabled: true, now: now)?.id, "sys")
    }

    func testUnknownUsageIsAvailableButSortsAfterKnownResets() {
        var list = accounts()
        list[2].rateLimit = nil // c: unknown
        XCTAssertEqual(AccountPool.select(agent: agent(), accounts: list, poolingEnabled: true, now: now)?.id, "b")
        list[1].rateLimit = nil // b and c unknown: earliest added wins
        XCTAssertEqual(AccountPool.select(agent: agent(), accounts: list, poolingEnabled: true, now: now)?.id, "b")
    }

    func testEverythingFullKeepsChosen() {
        let list = accounts().map { a -> Account in
            var a = a
            if a.provider == .claude { a.rateLimit = snapshot(fiveHour: 0.99, resets: nowS + 100) }
            return a
        }
        XCTAssertEqual(AccountPool.select(agent: agent(), accounts: list, poolingEnabled: true, now: now)?.id, "sys")
    }
}

final class RateLimitTests: XCTestCase {
    func testParsesUnifiedWindows() {
        let line = #"{"type":"rate_limit_event","rate_limit_info":{"status":"allowed","resetsAt":1795285200,"unifiedWindows":{"five_hour":{"utilization":0.05,"resetsAt":1795285200,"status":"allowed"},"seven_day":{"utilization":0.03,"resetsAt":1795726800}}}}"#
        var state = RunState()
        _ = ClaudeStreamParser().consume(line, into: &state)
        XCTAssertEqual(state.rateLimit?.fiveHourWindow, RateLimitWindow(utilization: 0.05, resetsAt: 1_795_285_200))
        XCTAssertEqual(state.rateLimit?.sevenDayWindow?.utilization, 0.03)
    }

    func testLaterEventsMergeAndIgnoreEmptyOnes() {
        var state = RunState()
        let parser = ClaudeStreamParser()
        _ = parser.consume(#"{"type":"rate_limit_event","rate_limit_info":{"unifiedWindows":{"five_hour":{"utilization":0.1,"resetsAt":10},"seven_day":{"utilization":0.2,"resetsAt":20}}}}"#, into: &state)
        _ = parser.consume(#"{"type":"rate_limit_event","rate_limit_info":{"unifiedWindows":{"five_hour":{"utilization":0.3,"resetsAt":10}}}}"#, into: &state)
        _ = parser.consume(#"{"type":"rate_limit_event","rate_limit_info":{"status":"allowed"}}"#, into: &state)
        _ = parser.consume(#"{"type":"rate_limit_event","rate_limit_info":{"unifiedWindows":{}}}"#, into: &state)
        XCTAssertEqual(state.rateLimit?.fiveHourWindow?.utilization, 0.3)
        XCTAssertEqual(state.rateLimit?.sevenDayWindow?.utilization, 0.2)
    }

    func testEffectiveUtilization() {
        let now = Date(timeIntervalSince1970: 100)
        XCTAssertEqual(RateLimitWindow(utilization: 0.8, resetsAt: 99).effectiveUtilization(now: now), 0)
        XCTAssertEqual(RateLimitWindow(utilization: 0.8, resetsAt: 101).effectiveUtilization(now: now), 0.8)
        XCTAssertEqual(RateLimitWindow(utilization: 1.4, resetsAt: nil).effectiveUtilization(now: now), 1)
        let snap = snapshot(fiveHour: 0.4, sevenDay: 0.6, resets: 200)
        XCTAssertEqual(snap.peakUtilization(now: now), 0.6)
        XCTAssertEqual(snap.nextReset(now: now), 200)
    }

    func testRecordedFixtureRateLimit() throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "claude-2.1.330-hi", withExtension: "jsonl",
                                                  subdirectory: "Fixtures"))
        var state = RunState()
        _ = ClaudeStreamParser().consumeAll(try String(contentsOf: url, encoding: .utf8), into: &state)
        XCTAssertEqual(state.rateLimit?.fiveHourWindow?.resetsAt, 1_795_285_200)
        XCTAssertNotNil(state.rateLimit?.sevenDayWindow)
    }

    func testCodexFixturesReportNoRateLimits() throws {
        for name in ["codex-0.167.0-new", "codex-0.167.0-resume"] {
            let url = try XCTUnwrap(Bundle.module.url(forResource: name, withExtension: "jsonl", subdirectory: "Fixtures"))
            var state = RunState()
            _ = CodexEventParser().consumeAll(try String(contentsOf: url, encoding: .utf8), into: &state)
            XCTAssertNil(state.rateLimit)
        }
        XCTAssertFalse(ProviderID.codex.info.reportsRateLimits)
        XCTAssertTrue(ProviderID.claude.info.reportsRateLimits)
    }
}

final class SignInStatusTests: XCTestCase {
    func testClaudeSignedIn() {
        let out = """
        {
          "loggedIn": true,
          "authMethod": "claude.ai",
          "apiProvider": "firstParty",
          "email": "person@example.com",
          "subscriptionType": "max"
        }
        """
        let s = SignInStatusParser.parse(provider: .claude, stdout: out, stderr: "", exitCode: 0)
        XCTAssertEqual(s, SignInStatus(state: .signedIn, method: "claude.ai", email: "person@example.com", plan: "max"))
    }

    func testClaudeSignedOut() {
        let out = #"{"loggedIn": false, "authMethod": "none", "apiProvider": "firstParty", "loginExpiresAt": null}"#
        let s = SignInStatusParser.parse(provider: .claude, stdout: out, stderr: "", exitCode: 1)
        XCTAssertEqual(s.state, .signedOut)
        XCTAssertNil(s.method)
        XCTAssertNil(s.email)
        let text = SignInStatusParser.parse(provider: .claude, stdout: "Not logged in. Run claude auth login to authenticate.",
                                            stderr: "", exitCode: 1)
        XCTAssertEqual(text.state, .signedOut)
        let weird = SignInStatusParser.parse(provider: .claude, stdout: "", stderr: "boom\nunexpected failure", exitCode: 2)
        XCTAssertEqual(weird, SignInStatus(state: .unknown, detail: "unexpected failure"))
    }

    func testClaudeAPIKeyWithoutEmail() {
        let out = #"{"loggedIn": true, "authMethod": "api_key", "email": ""}"#
        let s = SignInStatusParser.parse(provider: .claude, stdout: out, stderr: "", exitCode: 0)
        XCTAssertTrue(s.isSignedIn)
        XCTAssertNil(s.email)
        XCTAssertEqual(s.method, "api_key")
    }

    func testCodex() {
        XCTAssertEqual(SignInStatusParser.parse(provider: .codex, stdout: "Logged in using ChatGPT\n", stderr: "", exitCode: 0),
                       SignInStatus(state: .signedIn, method: "ChatGPT"))
        XCTAssertEqual(SignInStatusParser.parse(provider: .codex, stdout: "", stderr: "Logged in using an API key - sk-proj-***ABCD",
                                                exitCode: 0).method, "API key")
        XCTAssertEqual(SignInStatusParser.parse(provider: .codex, stdout: "", stderr: "Not logged in\n", exitCode: 1).state, .signedOut)
        XCTAssertEqual(SignInStatusParser.parse(provider: .codex, stdout: "", stderr: "", exitCode: 1).state, .signedOut)
        XCTAssertEqual(SignInStatusParser.parse(provider: .gemini, stdout: "x", stderr: "", exitCode: 0), .unknown)
        XCTAssertEqual(SignInStatusParser.statusArguments(for: .claude), ["auth", "status", "--json"])
        XCTAssertEqual(SignInStatusParser.statusArguments(for: .codex), ["login", "status"])
    }
}

final class SignInOutputTests: XCTestCase {
    func testClaudeBrowserFlowWithFallbackURL() {
        var p = SignInOutputParser()
        XCTAssertEqual(p.consume("\u{1B}[2mIf the browser did not open, visit:\u{1B}[0m"), [.browserOpened])
        XCTAssertEqual(p.consume("https://claude.ai/oauth/authorize?code=true&client_id=abc&state=xyz"),
                       [.url(URL(string: "https://claude.ai/oauth/authorize?code=true&client_id=abc&state=xyz")!)])
        XCTAssertEqual(p.consume("Login successful."), [.succeeded])
        XCTAssertTrue(p.browserOpened)
        XCTAssertFalse(p.wantsCode)
    }

    func testPrintedURLAndPastedCode() {
        var p = SignInOutputParser()
        let events = p.consume("Visit https://claude.ai/oauth/authorize?x=1. and sign in")
        XCTAssertEqual(events, [.url(URL(string: "https://claude.ai/oauth/authorize?x=1")!)])
        XCTAssertEqual(p.consume("Paste code here if prompted > "), [.needsCode])
        XCTAssertEqual(p.consume("Paste code here if prompted > "), [.message("Paste code here if prompted >")],
                       "The code prompt is reported once")
        XCTAssertTrue(p.wantsCode)
        XCTAssertFalse(p.browserOpened)
        XCTAssertEqual(p.consume("Error: Invalid code"), [.failed("Error: Invalid code")])

        var q = SignInOutputParser()
        XCTAssertEqual(q.consumePartial("Paste code here if prompted > "), [.needsCode])
        XCTAssertEqual(q.consumePartial("Paste code here if prompted > "), [])
        var r = SignInOutputParser()
        XCTAssertEqual(r.consumePartial("https://claude.ai/oauth/auth"), [],
                       "Unfinished lines never yield URLs")
    }

    func testCodexLocalServerFlow() {
        var p = SignInOutputParser()
        let events = p.consume("Starting local login server on http://localhost:1455.")
        XCTAssertEqual(events, [.message("Starting local login server on http://localhost:1455.")],
                       "Local callback URLs are not pages to open")
        let url = "https://auth.openai.com/oauth/authorize?response_type=code&client_id=app_x&redirect_uri=http%3A%2F%2Flocalhost%3A1455%2Fauth%2Fcallback"
        XCTAssertEqual(p.consume("If your browser did not open, navigate to this URL to authenticate:"), [.browserOpened])
        XCTAssertEqual(p.consume(url), [.url(URL(string: url)!)])
        XCTAssertEqual(p.consume("Successfully logged in"), [.succeeded])
        XCTAssertEqual(p.seenURLs.count, 1)
    }

    func testDeviceCode() {
        var p = SignInOutputParser()
        _ = p.consume("Follow these steps to sign in with ChatGPT using device code authorization:")
        let events = p.consume("2. Enter this one-time code \u{1B}[1mABCD-12345\u{1B}[0m")
        XCTAssertEqual(events, [.deviceCode("ABCD-12345")])
        XCTAssertFalse(p.wantsCode, "A device code is typed on the web page, not into stdin")
    }

    func testCarriageReturnsAndBlankLines() {
        var p = SignInOutputParser()
        XCTAssertEqual(p.consume("\r\n"), [])
        XCTAssertEqual(p.consume("   "), [])
        XCTAssertEqual(p.consume("\u{1B}]8;;https://example.com\u{07}link\u{1B}]8;;\u{07}"), [.message("link")])
        XCTAssertEqual(p.consume("Raw mode is not supported on the current process.stdin"),
                       [.failed("Raw mode is not supported on the current process.stdin")])
    }
}

final class AccountStoreTests: XCTestCase {
    func testMigrationSeedsSystemAccountsAndMovesRateLimit() throws {
        let queue = try DatabaseQueue()
        try AppDatabase.migrator.migrate(queue, upTo: "v1")
        let raw = #"{"windows":{"five_hour":{"resetsAt":1795285200,"utilization":0.11}},"recordedAt":1795271051345}"#
        try queue.write { db in
            try db.execute(sql: "INSERT INTO setting (key, value) VALUES ('rateLimit.claude.default', ?)", arguments: [raw])
        }
        let db = try AppDatabase(writer: queue, paths: tempPaths())
        let accounts = try db.accounts()
        XCTAssertEqual(accounts.map(\.provider), [.claude, .codex])
        XCTAssertTrue(accounts.allSatisfy { $0.isSystem && $0.isDefault && $0.label == Account.systemLabel })
        let claude = try XCTUnwrap(accounts.first { $0.provider == .claude })
        XCTAssertEqual(claude.rateLimit?.fiveHourWindow?.utilization, 0.11)
        XCTAssertNil(try db.setting("rateLimit.claude.default", as: RateLimitSnapshot.self))
    }

    func testAddRenameDefaultRemove() throws {
        let paths = tempPaths()
        let db = try AppDatabase.inMemory(paths: paths)
        let agent = try db.createAgent(name: "Helper")
        let id = newID()
        let dir = try db.makeAccountFolder(id: id)
        XCTAssertTrue(dir.path.hasPrefix(paths.accountsDir.path))
        let added = try db.insertAccount(id: id, provider: .claude, configDir: dir.path, email: "a@example.com")
        XCTAssertEqual(added.label, "a@example.com")
        let codex = try db.insertAccount(id: newID(), provider: .codex, configDir: "/tmp/o", email: nil)
        XCTAssertEqual(codex.label, "ChatGPT Account 2")
        XCTAssertThrowsError(try db.insertAccount(id: newID(), provider: .gemini, configDir: "/tmp/g", email: nil))

        try db.renameAccount(id: id, label: "  Work  ")
        XCTAssertEqual(try db.account(id: id)?.label, "Work")

        try db.setDefaultAccount(id: id)
        let claudes = try db.accounts(provider: .claude)
        XCTAssertEqual(claudes.filter(\.isDefault).map(\.id), [id])
        XCTAssertEqual(try db.resolveAccount(for: agent)?.id, id, "Agents with no account follow the default")

        try db.setAgentAccount(agentId: agent.id, accountId: id)
        try db.removeAccount(id: id)
        XCTAssertNil(try db.agent(id: agent.id)?.accountId)
        XCTAssertEqual(try db.accounts(provider: .claude).filter(\.isDefault).count, 1)
        XCTAssertTrue(try XCTUnwrap(db.resolveAccount(for: agent)).isSystem)
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.path))

        let system = try XCTUnwrap(db.accounts(provider: .claude).first)
        XCTAssertThrowsError(try db.removeAccount(id: system.id))
    }

    func testRecordRateLimitMergesPerAccount() throws {
        let db = try AppDatabase.inMemory(paths: tempPaths())
        let system = try XCTUnwrap(db.accounts(provider: .claude).first)
        let other = try db.insertAccount(id: newID(), provider: .claude, configDir: "/tmp/c2", email: nil)
        try db.recordRateLimit(accountId: system.id, snapshot: snapshot(fiveHour: 0.2, sevenDay: 0.1, resets: 50))
        try db.recordRateLimit(accountId: system.id, snapshot: snapshot(fiveHour: 0.4, resets: 50))
        let stored = try XCTUnwrap(db.account(id: system.id)?.rateLimit)
        XCTAssertEqual(stored.fiveHourWindow?.utilization, 0.4)
        XCTAssertEqual(stored.sevenDayWindow?.utilization, 0.1)
        XCTAssertNil(try db.account(id: other.id)?.rateLimit)
    }

    func testPoolingSettingDrivesResolution() throws {
        let db = try AppDatabase.inMemory(paths: tempPaths())
        let agent = try db.createAgent(name: "Pooled")
        let system = try XCTUnwrap(db.accounts(provider: .claude).first)
        let spare = try db.insertAccount(id: newID(), provider: .claude, configDir: "/tmp/spare", email: nil)
        let future = Int64(Date().timeIntervalSince1970) + 3_600
        try db.recordRateLimit(accountId: system.id, snapshot: snapshot(fiveHour: 0.95, resets: future))
        XCTAssertEqual(try db.resolveAccount(for: agent)?.id, system.id)
        try db.setSetting(SettingKey.pooling(.claude), true)
        XCTAssertEqual(try db.resolveAccount(for: agent)?.id, spare.id)
    }

    func testProviderSettingsAndModelVisibility() throws {
        let db = try AppDatabase.inMemory(paths: tempPaths())
        try db.setModelHidden(true, provider: .claude, model: "claude-fable-5-2")
        try db.setSetting(SettingKey.defaultModel(.codex), "gpt-6-luna")
        try db.setSetting(SettingKey.defaultModel(.claude), "not-a-model")
        try db.setSetting(SettingKey.useMyClaudeSetup, true)
        let s = try db.providerSettings()
        XCTAssertTrue(s.useMyClaudeSetup)
        XCTAssertEqual(s.defaultModel(.codex), "gpt-6-luna")
        XCTAssertEqual(s.defaultModel(.claude), "claude-sonnet-5-5")
        XCTAssertFalse(s.visibleModels(.claude).contains { $0.id == "claude-fable-5-2" })
        XCTAssertTrue(s.visibleModels(.claude, keeping: "claude-fable-5-2").contains { $0.id == "claude-fable-5-2" })
        XCTAssertFalse(s.isPooling(.codex))
        try db.setModelHidden(false, provider: .claude, model: "claude-fable-5-2")
        XCTAssertEqual(try db.providerSettings().visibleModels(.claude).count, 4)
    }

    func testProviderChangeClearsAccount() throws {
        let db = try AppDatabase.inMemory(paths: tempPaths())
        let agent = try db.createAgent(name: "Switcher")
        let account = try db.insertAccount(id: newID(), provider: .claude, configDir: "/tmp/z", email: nil)
        try db.setAgentAccount(agentId: agent.id, accountId: account.id)
        try db.updateAgentModel(agentId: agent.id, provider: .claude, model: "claude-haiku-5-5", effort: "low")
        XCTAssertEqual(try db.agent(id: agent.id)?.accountId, account.id)
        try db.updateAgentModel(agentId: agent.id, provider: .codex, model: "gpt-6-luna", effort: "low")
        XCTAssertNil(try db.agent(id: agent.id)?.accountId)
    }

    func testMemorySecretStoreAPIKeys() throws {
        let store = MemorySecretStore()
        try store.setAPIKey("  sk-1 ", for: .claude)
        XCTAssertEqual(store.apiKey(for: .claude), "sk-1")
        XCTAssertEqual(store.secret("apiKey.claude"), "sk-1")
        try store.setAPIKey("   ", for: .claude)
        XCTAssertNil(store.apiKey(for: .claude))
    }
}

/// Drives the sign-in and Test Connection plumbing with fake CLIs; no real sign-in runs.
final class FakeCLIFlowTests: XCTestCase {
    var tempDir: URL!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("crewbase-flow-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tempDir)
    }

    private func script(_ name: String, _ body: String) throws -> String {
        let url = tempDir.appendingPathComponent(name)
        try "#!/bin/sh\n[ \"$1\" = \"--version\" ] && echo \"fake 1.0\" && exit 0\n\(body)\n"
            .write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        return url.path
    }

    func testPastedCodeReachesStdinAndFolderIsSet() async throws {
        let cli = try script("claude", """
            echo "Visit https://claude.ai/oauth/authorize?state=1 to sign in"
            printf 'Paste code here if prompted > '
            read code
            if [ "$code" = "abc#123" ] && [ -n "$CLAUDE_CONFIG_DIR" ]; then echo "Login successful."; exit 0; fi
            echo "Error: Invalid code" >&2; exit 1
            """)
        let dir = tempDir.appendingPathComponent("acct", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let session = SignInSession(provider: .claude, accountId: "a1", configDir: dir)
        var updates: [SignInUpdate] = []
        for await update in try session.start(executable: cli, baseEnvironment: ProcessInfo.processInfo.environment) {
            updates.append(update)
            if update == .event(.needsCode) { session.submitCode("  abc#123 \n") }
        }
        XCTAssertTrue(updates.contains(.event(.url(URL(string: "https://claude.ai/oauth/authorize?state=1")!))))
        XCTAssertTrue(updates.contains(.event(.succeeded)))
        XCTAssertEqual(updates.last, .exited(0))
    }

    func testCancelStopsWaitingSignIn() async throws {
        let cli = try script("codex", "echo 'Starting local login server on http://localhost:1455.'\nexec sleep 30")
        let session = SignInSession(provider: .codex, accountId: "o1", configDir: tempDir)
        var last: SignInUpdate?
        for await update in try session.start(executable: cli, baseEnvironment: [:]) {
            last = update
            if case .event = update { session.cancel() }
        }
        guard case .exited(let code)? = last else { return XCTFail("expected exit") }
        XCTAssertNotEqual(code, 0)
    }

    func testConnectionTesterStoresNothing() async throws {
        let cli = try script("claude", #"""
            echo '{"type":"rate_limit_event","rate_limit_info":{"unifiedWindows":{"five_hour":{"utilization":0.25,"resetsAt":4102444800}}}}'
            echo '{"type":"stream_event","parent_tool_use_id":null,"event":{"type":"content_block_delta","delta":{"type":"text_delta","text":"OK"}}}'
            case "$*" in *claude-haiku-5-5*"Reply with exactly: OK"*|*"Reply with exactly: OK"*claude-haiku-5-5*) ;; *) echo "bad args: $*" >&2; exit 3;; esac
            echo '{"type":"result","result":"OK","usage":{}}'
            """#)
        let paths = AppPaths(supportDir: tempDir.appendingPathComponent("support"), workspaceRoot: tempDir.appendingPathComponent("agents"))
        let db = try AppDatabase.inMemory(paths: paths)
        let tester = ConnectionTester(database: db, detector: ProviderDetector(overrides: [.claude: cli]),
                                      secrets: MemorySecretStore())
        let result = await tester.test(provider: .claude)
        XCTAssertTrue(result.ok, result.error ?? "")
        XCTAssertEqual(result.reply, "OK")
        XCTAssertEqual(result.model, "claude-haiku-5-5")
        let counts = try await db.writer.read { db in
            (try Agent.fetchCount(db), try RunRecord.fetchCount(db), try ChatThread.fetchCount(db))
        }
        XCTAssertEqual(counts.0, 0)
        XCTAssertEqual(counts.1, 0)
        XCTAssertEqual(counts.2, 0)
        // The rate-limit event still updates the account's ring data.
        let system = try XCTUnwrap(db.accounts(provider: .claude).first)
        XCTAssertEqual(system.rateLimit?.fiveHourWindow?.utilization, 0.25)

        let missing = await ConnectionTester(database: db, detector: ProviderDetector(overrides: [.codex: "/nonexistent"]),
                                             secrets: MemorySecretStore()).test(provider: .codex)
        XCTAssertFalse(missing.ok)
        XCTAssertEqual(missing.model, "gpt-6-luna")
    }
}
