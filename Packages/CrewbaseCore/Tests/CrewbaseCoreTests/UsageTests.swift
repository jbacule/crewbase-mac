import GRDB
import XCTest
@testable import CrewbaseCore

/// Phase 6: usage aggregates (PRD 7.8) with the Space filter and breakdown (7.13).
final class UsageTests: XCTestCase {
    var tempDir: URL!
    /// A fixed zone with DST, so day buckets are tested across a clock change.
    let calendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "America/New_York")!
        return c
    }()
    /// 2026-11-21 15:00 in New York.
    var now: Date {
        calendar.date(from: DateComponents(year: 2026, month: 11, day: 21, hour: 15))!
    }

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("crewbase-usage-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tempDir)
    }

    private var paths: AppPaths {
        AppPaths(supportDir: tempDir.appendingPathComponent("Support"), workspaceRoot: tempDir.appendingPathComponent("Crewbase"))
    }

    private func filter(days: Int = 30, agentId: String? = nil, space: UsageSpaceScope = .all,
                        account: UsageAccountFilter? = nil, provider: ProviderID? = nil) -> UsageFilter {
        UsageFilter(days: days, agentId: agentId, space: space, account: account, provider: provider, now: now,
                    calendar: calendar)
    }

    /// `daysAgo` local days before `now`, at `hour`.
    private func at(daysAgo: Int, hour: Int = 12) -> Int64 {
        let day = calendar.date(byAdding: .day, value: -daysAgo, to: calendar.startOfDay(for: now))!
        let date = calendar.date(bySettingHour: hour, minute: 0, second: 0, of: day)!
        return Int64(date.timeIntervalSince1970 * 1000)
    }

    @discardableResult
    private func addRun(_ db: AppDatabase, agent: Agent, daysAgo: Int = 0, hour: Int = 12, source: ThreadSource = .chat,
                        provider: ProviderID = .claude, model: String = "claude-haiku-5-5", cost: Double = 0,
                        input: Int = 0, output: Int = 0, cacheRead: Int = 0, cacheWrite: Int = 0,
                        skills: [String] = [], accountId: String? = nil, spaceId: String?? = nil) throws -> RunRecord {
        let thread = try db.createThread(agentId: agent.id)
        let run = RunRecord(agentId: agent.id, spaceId: spaceId ?? agent.spaceId, threadId: thread.id, accountId: accountId,
                            source: source, provider: provider, model: model, status: .done, costUsd: cost,
                            inputTokens: input, outputTokens: output, cacheRead: cacheRead, cacheWrite: cacheWrite,
                            skills: skills, startedAt: at(daysAgo: daysAgo, hour: hour),
                            finishedAt: at(daysAgo: daysAgo, hour: hour) + 1000, agentName: agent.name,
                            spaceName: try (spaceId ?? agent.spaceId).flatMap { try db.space(id: $0)?.name })
        try db.writer.write { try run.insert($0) }
        return run
    }

    private func sumCost(_ rows: [UsageGroup]) -> Double { rows.reduce(0) { $0 + $1.costUsd } }
    private func sumRuns(_ rows: [UsageGroup]) -> Int { rows.reduce(0) { $0 + $1.runs } }
    private func sumTokens(_ rows: [UsageGroup]) -> Int { rows.reduce(0) { $0 + $1.tokens } }

    // MARK: Totals

    func testTotalsEqualSumOfRunRowsAndOfEveryBreakdown() throws {
        let db = try AppDatabase.inMemory(paths: paths)
        let a = try db.createAgent(name: "Writer")
        let b = try db.createAgent(name: "Coder", provider: .codex, model: "gpt-6-luna")
        try addRun(db, agent: a, daysAgo: 0, cost: 0.25, input: 1000, output: 50, cacheRead: 300, cacheWrite: 40)
        try addRun(db, agent: a, daysAgo: 3, source: .task, cost: 0.5, input: 2000, output: 70, cacheRead: 10, cacheWrite: 5)
        try addRun(db, agent: b, daysAgo: 5, source: .routine, provider: .codex, model: "gpt-6-luna", input: 4000, output: 90)
        try addRun(db, agent: a, daysAgo: 1, source: .test, cost: 9, input: 9999, output: 999) // never counted
        try addRun(db, agent: a, daysAgo: 40, cost: 7, input: 7777, output: 777) // out of range

        let report = try db.usageReport(filter())
        // Direct SQL over the same window, the way the PR checks it against the app.
        let expected = try db.writer.read { db in
            try Row.fetchOne(db, sql: """
                SELECT COUNT(*) AS n, TOTAL(costUsd) AS cost, TOTAL(inputTokens) AS i, TOTAL(outputTokens) AS o,
                       TOTAL(cacheRead) AS cr, TOTAL(cacheWrite) AS cw
                FROM run WHERE source != 'test' AND startedAt >= ?
                """, arguments: [self.at(daysAgo: 29, hour: 0)])!
        }
        XCTAssertEqual(report.totals.runs, expected["n"] as Int)
        XCTAssertEqual(report.totals.runs, 3)
        XCTAssertEqual(report.totals.costUsd, expected["cost"] as Double, accuracy: 1e-9)
        XCTAssertEqual(report.totals.costUsd, 0.75, accuracy: 1e-9)
        XCTAssertEqual(report.totals.inputTokens, 7000)
        XCTAssertEqual(report.totals.outputTokens, 210)
        XCTAssertEqual(report.totals.cacheRead, 310)
        XCTAssertEqual(report.totals.cacheWrite, 45)
        XCTAssertEqual(report.totals.tokens, 7210)

        for dimension in UsageDimension.allCases where dimension != .skill {
            let rows = report.breakdown(dimension, sortedBy: .cost)
            XCTAssertEqual(sumRuns(rows), report.totals.runs, "\(dimension) runs")
            XCTAssertEqual(sumCost(rows), report.totals.costUsd, accuracy: 1e-9, "\(dimension) cost")
            XCTAssertEqual(sumTokens(rows), report.totals.tokens, "\(dimension) tokens")
        }
        XCTAssertEqual(sumRuns(report.providers), 3)
        XCTAssertEqual(report.providers.map(\.key), ["claude", "codex"])
        XCTAssertEqual(report.providers.last?.tokens, 4090)
        XCTAssertEqual(report.daily.reduce(0) { $0 + $1.runs }, 3)
        XCTAssertEqual(report.daily.reduce(0) { $0 + $1.costUsd }, 0.75, accuracy: 1e-9)
        XCTAssertEqual(Set(report.breakdown(.source, sortedBy: .cost).map(\.label)), ["Chat", "Task", "Routine"])
    }

    func testShareUsesTheChosenMetric() throws {
        let db = try AppDatabase.inMemory(paths: paths)
        let a = try db.createAgent(name: "Writer")
        let b = try db.createAgent(name: "Coder", provider: .codex, model: "gpt-6-luna")
        try addRun(db, agent: a, cost: 1, input: 100, output: 0)
        try addRun(db, agent: b, provider: .codex, model: "gpt-6-luna", input: 300, output: 0)
        let report = try db.usageReport(filter())

        let byCost = report.breakdown(.agent, sortedBy: .cost)
        XCTAssertEqual(byCost.map(\.label), ["Writer", "Coder"])
        XCTAssertEqual(byCost[0].share(.cost, of: report.totals), 1, accuracy: 1e-9)
        XCTAssertEqual(byCost[1].share(.cost, of: report.totals), 0, accuracy: 1e-9)

        let byTokens = report.breakdown(.agent, sortedBy: .tokens)
        XCTAssertEqual(byTokens.map(\.label), ["Coder", "Writer"])
        XCTAssertEqual(byTokens[0].share(.tokens, of: report.totals), 0.75, accuracy: 1e-9)
        XCTAssertEqual(byTokens[1].share(.tokens, of: report.totals), 0.25, accuracy: 1e-9)
        XCTAssertEqual(UsageGroup(key: "x", label: "x", runs: 1, costUsd: 0, tokens: 0).share(.cost, of: UsageTotals()), 0)
    }

    // MARK: Filters

    func testFiltersByRangeAgentProviderAndAccount() throws {
        let db = try AppDatabase.inMemory(paths: paths)
        let a = try db.createAgent(name: "Writer")
        let b = try db.createAgent(name: "Coder", provider: .codex, model: "gpt-6-luna")
        let system = try db.accounts().first { $0.provider == .claude && $0.isSystem } ?? db.writer.write { db in
            let account = Account(provider: .claude, label: "")
            try account.insert(db)
            return account
        }
        let second = try db.writer.write { db -> Account in
            let account = Account(provider: .claude, label: "Work", configDir: "/tmp/work")
            try account.insert(db)
            return account
        }
        try addRun(db, agent: a, daysAgo: 0, cost: 1, accountId: system.id)
        try addRun(db, agent: a, daysAgo: 2, cost: 2, accountId: second.id)
        try addRun(db, agent: a, daysAgo: 8, cost: 4) // before accounts existed: ran on this Mac's sign-in
        try addRun(db, agent: b, daysAgo: 1, provider: .codex, model: "gpt-6-luna", input: 10)

        XCTAssertEqual(try db.usageReport(filter(days: 7)).totals.runs, 3)
        XCTAssertEqual(try db.usageReport(filter(days: 30)).totals.runs, 4)
        XCTAssertEqual(try db.usageReport(filter(days: 1)).totals.runs, 1, "1 day is today only")
        XCTAssertEqual(try db.usageReport(filter(agentId: b.id)).totals.runs, 1)
        XCTAssertEqual(try db.usageReport(filter(provider: .claude)).totals.costUsd, 7, accuracy: 1e-9)
        XCTAssertEqual(try db.usageReport(filter(provider: .codex)).totals.tokens, 10)

        let work = try db.usageReport(filter(account: UsageAccountFilter(account: second)))
        XCTAssertEqual(work.totals.runs, 1)
        XCTAssertEqual(work.totals.costUsd, 2, accuracy: 1e-9)
        let mine = try db.usageReport(filter(account: UsageAccountFilter(account: system)))
        XCTAssertEqual(mine.totals.runs, 2, "the system account also owns unattributed Claude runs")
        XCTAssertEqual(mine.totals.costUsd, 5, accuracy: 1e-9)
        XCTAssertEqual(mine.providers.map(\.key), ["claude"])
        let none = try db.usageReport(filter(agentId: b.id, account: UsageAccountFilter(account: second)))
        XCTAssertEqual(none.totals.runs, 0)
        XCTAssertTrue(none.breakdown(.model, sortedBy: .cost).isEmpty)
        XCTAssertEqual(none.daily.count, 30)
    }

    func testDailySeriesIsZeroFilledInLocalDays() throws {
        let db = try AppDatabase.inMemory(paths: paths)
        let a = try db.createAgent(name: "Writer")
        try addRun(db, agent: a, daysAgo: 0, hour: 0, cost: 1) // just after local midnight today
        try addRun(db, agent: a, daysAgo: 1, hour: 23, cost: 2) // late yesterday: UTC says today
        try addRun(db, agent: a, daysAgo: 25, hour: 12, cost: 4) // before the November DST change
        let report = try db.usageReport(filter(days: 30))

        XCTAssertEqual(report.daily.count, 30)
        XCTAssertEqual(report.daily.last?.key, "2026-11-21")
        XCTAssertEqual(report.daily.first?.key, "2026-10-23")
        XCTAssertEqual(Set(report.daily.map(\.key)).count, 30, "one bucket per day, across the DST change")
        XCTAssertEqual(report.daily.last?.costUsd ?? 0, 1, accuracy: 1e-9)
        XCTAssertEqual(report.daily[28].key, "2026-11-20")
        XCTAssertEqual(report.daily[28].costUsd, 2, accuracy: 1e-9)
        XCTAssertEqual(report.daily.first { $0.key == "2026-10-27" }?.costUsd ?? 0, 4, accuracy: 1e-9)
        XCTAssertEqual(report.daily.filter { $0.runs == 0 }.count, 27)
        XCTAssertTrue(report.daily.filter { $0.runs == 0 }.allSatisfy { $0.costUsd == 0 && $0.tokens == 0 })
        XCTAssertEqual(report.breakdown(.day, sortedBy: .cost).map(\.key), ["2026-11-21", "2026-11-20", "2026-10-27"],
                       "the Day tab lists days with runs, newest first")
        XCTAssertEqual(try db.usageReport(filter(days: 7)).daily.count, 7)
        XCTAssertEqual(try db.usageReport(filter(days: 90)).daily.count, 90)
    }

    // MARK: Breakdowns

    func testSkillBreakdownCountsARunTowardEachSkill() throws {
        let db = try AppDatabase.inMemory(paths: paths)
        let a = try db.createAgent(name: "Writer")
        try addRun(db, agent: a, cost: 1, input: 10, skills: ["Code Review", "Research"])
        try addRun(db, agent: a, cost: 2, input: 20, skills: ["Research"])
        try addRun(db, agent: a, cost: 4, input: 40)
        let report = try db.usageReport(filter())
        let rows = report.breakdown(.skill, sortedBy: .cost)

        XCTAssertEqual(rows.map(\.label), ["No Skill", "Research", "Code Review"])
        XCTAssertEqual(rows.map(\.runs), [1, 2, 1])
        XCTAssertEqual(rows.map(\.costUsd), [4, 3, 1])
        XCTAssertEqual(rows.map(\.tokens), [40, 30, 10])
        XCTAssertEqual(report.totals.runs, 3, "fan-out does not change the totals")
        XCTAssertEqual(rows[1].share(.cost, of: report.totals), 3.0 / 7, accuracy: 1e-9)
    }

    func testAgentAndModelLabels() throws {
        let db = try AppDatabase.inMemory(paths: paths)
        let a = try db.createAgent(name: "Writer")
        let gone = try db.createAgent(name: "Gone")
        try addRun(db, agent: a, model: "claude-haiku-5-5", cost: 1)
        var unnamed = try addRun(db, agent: gone, model: "", cost: 2)
        unnamed.agentName = ""
        try db.writer.write { [unnamed] in try unnamed.update($0) }
        try db.deleteAgent(id: gone.id)
        let report = try db.usageReport(filter())
        let agents = report.breakdown(.agent, sortedBy: .cost)
        XCTAssertEqual(agents.map(\.label), ["Deleted Agent", "Writer"], "no recorded name falls back to the generic label")
        XCTAssertEqual(agents.map(\.isDeleted), [true, false])
        let models = report.breakdown(.model, sortedBy: .cost)
        XCTAssertEqual(models.map(\.key), ["default", "claude-haiku-5-5"])
        XCTAssertEqual(models.first?.label, "Default")
        XCTAssertEqual(models.last?.label, UsageLabel.model("claude-haiku-5-5"))
    }

    // MARK: History survives deletes

    func testDeletingAnAgentKeepsItsRunsAndLabelsThem() throws {
        let db = try AppDatabase.inMemory(paths: paths)
        let keep = try db.createAgent(name: "Writer")
        let gone = try db.createAgent(name: "Researcher")
        try addRun(db, agent: keep, cost: 1, input: 10)
        try addRun(db, agent: gone, daysAgo: 1, cost: 2, input: 20, skills: ["Research Brief"])
        try addRun(db, agent: gone, daysAgo: 0, source: .task, cost: 4, input: 40)
        let before = try db.usageReport(filter())

        try db.deleteAgent(id: gone.id)
        XCTAssertEqual(try db.writer.read { try RunRecord.fetchCount($0) }, 3, "runs outlive their agent and threads")
        let after = try db.usageReport(filter())
        XCTAssertEqual(after.totals, before.totals)
        let agents = after.breakdown(.agent, sortedBy: .cost)
        XCTAssertEqual(agents.map(\.label), ["Researcher (Deleted)", "Writer"])
        XCTAssertEqual(agents.map(\.isDeleted), [true, false])
        XCTAssertEqual(agents.first?.runs, 2)
        XCTAssertEqual(agents.first?.costUsd ?? 0, 6, accuracy: 1e-9)
        XCTAssertEqual(try db.usageReport(filter(agentId: gone.id)).totals.runs, 2, "the agent filter still finds them")
        XCTAssertEqual(after.breakdown(.skill, sortedBy: .cost).map(\.label), ["No Skill", "Research Brief"])
    }

    func testDeletingASpaceOrAccountKeepsRuns() throws {
        let db = try AppDatabase.inMemory(paths: paths)
        let acme = try db.createSpace(name: "Acme")
        let agent = try db.createAgent(name: "Analyst", spaceId: acme.id)
        let account = try db.writer.write { db -> Account in
            let account = Account(provider: .claude, label: "Client", configDir: "/tmp/client")
            try account.insert(db)
            return account
        }
        try addRun(db, agent: agent, cost: 3, accountId: account.id)
        // A space can only be deleted once it is empty: move the agent out first, as the app does.
        _ = try db.moveAgent(id: agent.id, toSpace: nil)
        try db.deleteSpace(id: acme.id)
        try db.writer.write { try $0.execute(sql: "DELETE FROM account WHERE id = ?", arguments: [account.id]) }

        let report = try db.usageReport(filter())
        XCTAssertEqual(report.totals.runs, 1)
        XCTAssertEqual(report.totals.costUsd, 3, accuracy: 1e-9)
        let spaces = report.breakdown(.space, sortedBy: .cost)
        XCTAssertEqual(spaces.map(\.label), ["Acme (Deleted)"])
        XCTAssertEqual(spaces.first?.isDeleted, true)
        XCTAssertEqual(try db.usageReport(filter(space: .space(acme.id))).totals.runs, 1)
        XCTAssertEqual(try db.usageReport(filter(account: UsageAccountFilter(accountId: account.id))).totals.runs, 1)
    }

    func testMigrationFromV3KeepsRunsAndBackfillsNames() throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "v3-schema", withExtension: "sql", subdirectory: "Fixtures"))
        let sql = try String(contentsOf: url, encoding: .utf8)
        let queue = try DatabaseQueue()
        try queue.write { try $0.execute(sql: sql) }
        let indexesBefore = try queue.read { db in
            try String.fetchSet(db, sql: "SELECT name FROM sqlite_master WHERE type = 'index' AND tbl_name = 'run'")
        }

        let db = try AppDatabase(writer: queue, paths: paths)
        try db.writer.read { db in
            let applied = try String.fetchSet(db, sql: "SELECT identifier FROM grdb_migrations")
            XCTAssertTrue(applied.contains("v4-keep-run-history"))
            XCTAssertTrue(try db.foreignKeys(on: "run").isEmpty, "run keeps ids without cascading foreign keys")
            let indexes = try String.fetchSet(db, sql: "SELECT name FROM sqlite_master WHERE type = 'index' AND tbl_name = 'run'")
            XCTAssertEqual(indexes, indexesBefore)
        }
        let runs = try db.writer.read { try RunRecord.order(Column("startedAt")).fetchAll($0) }
        XCTAssertEqual(runs.map(\.id), ["run-1", "run-2", "run-3"])
        XCTAssertEqual(runs.map(\.agentName), ["Writer", "Analyst", "Analyst"])
        XCTAssertEqual(runs.map(\.spaceName), [nil, "Acme", "Acme"])
        XCTAssertEqual(runs[1].spaceId, "space-acme")
        XCTAssertEqual(runs[1].accountId, "acct-1")
        XCTAssertEqual(runs[1].threadId, "thread-2")
        XCTAssertEqual(runs[1].skills, ["Code Review"])
        XCTAssertEqual(runs[1].costUsd, 0.5)
        XCTAssertEqual(runs[1].cacheRead, 10)
        XCTAssertEqual(runs[2].finishedAt, nil)

        // And from then on, deleting the agent keeps its runs.
        try db.deleteAgent(id: "agent-analyst")
        XCTAssertEqual(try db.writer.read { try RunRecord.fetchCount($0) }, 3)
        let report = try db.usageReport(UsageFilter(days: 7, now: Date(timeIntervalSince1970: 1_763_700_300), calendar: calendar))
        XCTAssertEqual(report.totals.runs, 2, "the test run is still excluded")
        XCTAssertEqual(report.totals.costUsd, 0.75, accuracy: 1e-9)
        XCTAssertEqual(Set(report.breakdown(.agent, sortedBy: .cost).map(\.label)), ["Writer", "Analyst (Deleted)"])
    }

    // MARK: Spaces

    func testSpaceFilterAndBreakdownUseTheSpaceRecordedOnTheRun() throws {
        let db = try AppDatabase.inMemory(paths: paths)
        let acme = try db.createSpace(name: "Acme")
        let globex = try db.createSpace(name: "Globex")
        let agent = try db.createAgent(name: "Analyst", spaceId: acme.id)
        let personal = try db.createAgent(name: "Helper")
        try addRun(db, agent: agent, daysAgo: 2, cost: 1)
        try addRun(db, agent: personal, daysAgo: 1, cost: 8)

        // Move the agent to Globex: its old run stays with Acme, the new one is Globex's.
        let moved = try db.moveAgent(id: agent.id, toSpace: globex.id)
        XCTAssertEqual(moved.spaceId, globex.id)
        try addRun(db, agent: moved, daysAgo: 0, cost: 2)

        let acmeReport = try db.usageReport(filter(space: .space(acme.id)))
        XCTAssertEqual(acmeReport.totals.runs, 1)
        XCTAssertEqual(acmeReport.totals.costUsd, 1, accuracy: 1e-9)
        XCTAssertEqual(acmeReport.breakdown(.agent, sortedBy: .cost).map(\.label), ["Analyst"])
        let globexReport = try db.usageReport(filter(space: .space(globex.id)))
        XCTAssertEqual(globexReport.totals.runs, 1)
        XCTAssertEqual(globexReport.totals.costUsd, 2, accuracy: 1e-9)
        XCTAssertEqual(try db.usageReport(filter(space: .personal)).totals.costUsd, 8, accuracy: 1e-9)

        let all = try db.usageReport(filter())
        let spaces = all.breakdown(.space, sortedBy: .cost)
        XCTAssertEqual(spaces.map(\.label), ["Personal", "Globex", "Acme"])
        XCTAssertEqual(spaces.map(\.costUsd), [8, 2, 1])
        XCTAssertEqual(spaces.first?.key, "")
        XCTAssertEqual(sumRuns(spaces), all.totals.runs)
        // Agent and space filters combine.
        XCTAssertEqual(try db.usageReport(filter(agentId: agent.id, space: .space(acme.id))).totals.runs, 1)
        XCTAssertEqual(try db.usageReport(filter(agentId: agent.id)).totals.runs, 2)
    }

    // MARK: Live updates

    func testRunActivityChangesWhenARunStartsAndFinishes() async throws {
        let db = try AppDatabase.inMemory(paths: paths)
        let a = try db.createAgent(name: "Writer")
        var iterator = db.observeRunActivity().makeAsyncIterator()
        let first = try await iterator.next()
        XCTAssertEqual(first?.runs, 0)
        let thread = try db.createThread(agentId: a.id)
        var run = RunRecord(agentId: a.id, threadId: thread.id, source: .chat, provider: .claude, model: "claude-haiku-5-5")
        try await db.writer.write { [run] in try run.insert($0) }
        let started = try await iterator.next()
        XCTAssertEqual(started?.runs, 1)
        XCTAssertEqual(started?.finished, 0)
        run.status = .done
        run.costUsd = 0.01
        run.finishedAt = nowMillis()
        try await db.writer.write { [run] in try run.update($0) }
        let finished = try await iterator.next()
        XCTAssertEqual(finished?.finished, 1)
    }
}
