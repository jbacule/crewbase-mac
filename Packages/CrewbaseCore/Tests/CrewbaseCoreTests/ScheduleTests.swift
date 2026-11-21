import XCTest
@testable import CrewbaseCore

/// Phase 5: routine schedules, the scheduler's tick, routine notes and task statuses.
final class ScheduleTests: XCTestCase {
    let ny = Calendar.scheduling(TimeZone(identifier: "America/New_York")!)
    let manila = Calendar.scheduling(TimeZone(identifier: "Asia/Manila")!)

    /// Unix ms for a wall-clock time in `calendar`.
    func ms(_ y: Int, _ mo: Int, _ d: Int, _ h: Int = 0, _ mi: Int = 0, _ calendar: Calendar) -> Int64 {
        let date = calendar.date(from: DateComponents(year: y, month: mo, day: d, hour: h, minute: mi))!
        return Int64(date.timeIntervalSince1970 * 1000)
    }

    func parts(_ t: Int64?, _ calendar: Calendar) -> [Int] {
        guard let t else { return [] }
        let c = calendar.dateComponents([.year, .month, .day, .hour, .minute, .weekday],
                                        from: Date(timeIntervalSince1970: TimeInterval(t) / 1000))
        return [c.year!, c.month!, c.day!, c.hour!, c.minute!]
    }

    // MARK: nextRun, every frequency

    func testHourlyRunsAtTheMinuteOfTheNextHour() {
        let s = RoutineSchedule(freq: .hourly, time: "00:15")
        XCTAssertEqual(parts(s.nextRun(after: ms(2026, 11, 21, 10, 5, manila), calendar: manila), manila), [2026, 11, 21, 10, 15])
        XCTAssertEqual(parts(s.nextRun(after: ms(2026, 11, 21, 10, 15, manila), calendar: manila), manila), [2026, 11, 21, 11, 15])
        XCTAssertEqual(parts(s.nextRun(after: ms(2026, 11, 21, 23, 40, manila), calendar: manila), manila), [2026, 11, 22, 0, 15])
    }

    func testDailyIsStrictlyAfterFrom() {
        let s = RoutineSchedule(freq: .daily, time: "09:00")
        XCTAssertEqual(parts(s.nextRun(after: ms(2026, 11, 21, 8, 59, manila), calendar: manila), manila), [2026, 11, 21, 9, 0])
        XCTAssertEqual(parts(s.nextRun(after: ms(2026, 11, 21, 9, 0, manila), calendar: manila), manila), [2026, 11, 22, 9, 0])
    }

    func testWeekdaysSkipTheWeekend() {
        let s = RoutineSchedule(freq: .weekdays, time: "07:00")
        // 2026-11-21 is a Saturday.
        XCTAssertEqual(parts(s.nextRun(after: ms(2026, 11, 21, 6, 0, manila), calendar: manila), manila), [2026, 11, 23, 7, 0])
        // Friday after 07:00 → Monday.
        XCTAssertEqual(parts(s.nextRun(after: ms(2026, 11, 27, 8, 0, manila), calendar: manila), manila), [2026, 11, 30, 7, 0])
        XCTAssertEqual(parts(s.nextRun(after: ms(2026, 11, 24, 6, 0, manila), calendar: manila), manila), [2026, 11, 24, 7, 0])
    }

    func testWeeklyUsesSundayZeroWeekdays() {
        let monday = RoutineSchedule(freq: .weekly, time: "17:30", weekday: 1)
        XCTAssertEqual(parts(monday.nextRun(after: ms(2026, 11, 21, 12, 0, manila), calendar: manila), manila), [2026, 11, 23, 17, 30])
        let sunday = RoutineSchedule(freq: .weekly, time: "08:00", weekday: 0)
        XCTAssertEqual(parts(sunday.nextRun(after: ms(2026, 11, 21, 12, 0, manila), calendar: manila), manila), [2026, 11, 22, 8, 0])
        let saturday = RoutineSchedule(freq: .weekly, time: "08:00", weekday: 6)
        XCTAssertEqual(parts(saturday.nextRun(after: ms(2026, 11, 21, 12, 0, manila), calendar: manila), manila), [2026, 11, 28, 8, 0])
    }

    func testMonthlyCrossesMonthAndYearEnds() {
        let s = RoutineSchedule(freq: .monthly, time: "10:00", monthday: 28)
        // February 2027 has 28 days: the 28th still exists.
        XCTAssertEqual(parts(s.nextRun(after: ms(2027, 2, 1, 0, 0, manila), calendar: manila), manila), [2027, 2, 28, 10, 0])
        XCTAssertEqual(parts(s.nextRun(after: ms(2027, 2, 28, 11, 0, manila), calendar: manila), manila), [2027, 3, 28, 10, 0])
        let first = RoutineSchedule(freq: .monthly, time: "06:00", monthday: 1)
        XCTAssertEqual(parts(first.nextRun(after: ms(2026, 12, 31, 23, 0, manila), calendar: manila), manila), [2027, 1, 1, 6, 0])
    }

    func testMonthdayIsClampedTo28() {
        let s = RoutineSchedule(freq: .monthly, time: "10:00", monthday: 31)
        XCTAssertEqual(parts(s.nextRun(after: ms(2026, 11, 1, 0, 0, manila), calendar: manila), manila), [2026, 11, 28, 10, 0])
    }

    func testBadTimeReadsAsMidnight() {
        let s = RoutineSchedule(freq: .daily, time: "nope")
        XCTAssertEqual(parts(s.nextRun(after: ms(2026, 11, 21, 12, 0, manila), calendar: manila), manila), [2026, 11, 22, 0, 0])
    }

    // MARK: DST

    func testDailyKeepsWallClockTimeAcrossDST() {
        let s = RoutineSchedule(freq: .daily, time: "09:00")
        // US DST ends 2026-11-01 and starts 2027-03-14.
        let runs = s.occurrences(from: ms(2026, 10, 30, 0, 0, ny), to: ms(2026, 11, 3, 0, 0, ny), calendar: ny)
        XCTAssertEqual(runs.map { parts($0, ny)[3] }, [9, 9, 9, 9])
        XCTAssertEqual(runs[2] - runs[1], 25 * 3_600_000) // the fall-back day is 25 hours long
        let spring = s.occurrences(from: ms(2027, 3, 13, 0, 0, ny), to: ms(2027, 3, 16, 0, 0, ny), calendar: ny)
        XCTAssertEqual(spring.map { parts($0, ny)[3] }, [9, 9, 9])
        XCTAssertEqual(spring[1] - spring[0], 23 * 3_600_000)
    }

    func testSkippedTimeMovesForwardOnSpringForward() {
        let s = RoutineSchedule(freq: .daily, time: "02:30")
        let run = s.nextRun(after: ms(2027, 3, 14, 0, 0, ny), calendar: ny)
        XCTAssertEqual(parts(run, ny)[2], 14)
        XCTAssertEqual(parts(run, ny)[3], 3) // 02:30 doesn't exist that day
        // The day after is back to 02:30.
        XCTAssertEqual(parts(s.nextRun(after: run!, calendar: ny), ny), [2027, 3, 15, 2, 30])
    }

    func testRepeatedTimeRunsOnceOnFallBack() {
        let s = RoutineSchedule(freq: .daily, time: "01:30")
        let runs = s.occurrences(from: ms(2026, 11, 1, 0, 0, ny), to: ms(2026, 11, 2, 0, 0, ny), calendar: ny)
        XCTAssertEqual(runs.count, 1)
    }

    func testHourlyDoesNotDoubleOrSkipOnDST() {
        let s = RoutineSchedule(freq: .hourly, time: "00:00")
        let day = s.occurrences(from: ms(2026, 11, 1, 0, 0, ny), to: ms(2026, 11, 2, 0, 0, ny), calendar: ny)
        XCTAssertEqual(day.count, 25)
        XCTAssertTrue(zip(day, day.dropFirst()).allSatisfy { $1 - $0 == 3_600_000 })
        let spring = s.occurrences(from: ms(2027, 3, 14, 0, 0, ny), to: ms(2027, 3, 15, 0, 0, ny), calendar: ny)
        XCTAssertEqual(spring.count, 23)
    }

    // MARK: occurrences

    func testOccurrencesForAMonthGrid() {
        let weekdays = RoutineSchedule(freq: .weekdays, time: "07:00")
        // November 2026 has 21 weekdays.
        let runs = weekdays.occurrences(from: ms(2026, 11, 1, 0, 0, manila), to: ms(2026, 12, 1, 0, 0, manila), calendar: manila)
        XCTAssertEqual(runs.count, 21)
        XCTAssertEqual(runs, runs.sorted())
        let monthly = RoutineSchedule(freq: .monthly, time: "07:00", monthday: 15)
        let grid = monthly.occurrences(from: ms(2026, 10, 25, 0, 0, manila), to: ms(2026, 12, 6, 0, 0, manila), calendar: manila)
        XCTAssertEqual(grid.map { parts($0, manila)[1] }, [11])
    }

    func testOccurrencesIncludeStartAndExcludeEnd() {
        let s = RoutineSchedule(freq: .daily, time: "00:00")
        let start = ms(2026, 11, 1, 0, 0, manila)
        let runs = s.occurrences(from: start, to: ms(2026, 11, 3, 0, 0, manila), calendar: manila)
        XCTAssertEqual(runs.first, start)
        XCTAssertEqual(runs.count, 2)
    }

    func testOccurrencesRespectTheLimit() {
        let s = RoutineSchedule(freq: .hourly, time: "00:00")
        XCTAssertEqual(s.occurrences(from: 0, to: 365 * 86_400_000, calendar: manila, limit: 50).count, 50)
    }

    // MARK: Scheduler tick

    func routine(_ id: String, next: Int64?, active: Bool = true) -> Routine {
        Routine(id: id, agentId: "a", name: id, instruction: "Do it", freq: .daily, time: "09:00", active: active,
                nextRun: next)
    }

    func testNewRoutinesGetANextRunWithoutRunning() {
        let now = ms(2026, 11, 21, 12, 0, manila)
        let actions = SchedulerPlan.actions(for: [routine("r", next: nil)], now: now, calendar: manila)
        XCTAssertEqual(actions, [.reschedule(routineId: "r", nextRun: ms(2026, 11, 22, 9, 0, manila))])
    }

    func testDueRoutineRunsAndMovesItsNextRunFirst() {
        let now = ms(2026, 11, 21, 9, 0, manila) + 20_000
        let actions = SchedulerPlan.actions(for: [routine("r", next: ms(2026, 11, 21, 9, 0, manila))], now: now,
                                            calendar: manila)
        XCTAssertEqual(actions, [.run(routineId: "r", nextRun: ms(2026, 11, 22, 9, 0, manila))])
    }

    func testStaleSlotIsSkippedAndRescheduled() {
        let slot = ms(2026, 11, 21, 9, 0, manila)
        let now = slot + SchedulerPlan.staleAfterMs + 1
        XCTAssertEqual(SchedulerPlan.actions(for: [routine("r", next: slot)], now: now, calendar: manila),
                       [.reschedule(routineId: "r", nextRun: ms(2026, 11, 22, 9, 0, manila))])
        // Exactly an hour late still runs.
        let onTheEdge = SchedulerPlan.actions(for: [routine("r", next: slot)], now: slot + SchedulerPlan.staleAfterMs,
                                              calendar: manila)
        XCTAssertEqual(onTheEdge.count, 1)
        if case .run = onTheEdge[0] {} else { XCTFail("expected a run") }
    }

    func testFutureInactiveAndPausedRoutines() {
        let now = ms(2026, 11, 21, 9, 30, manila)
        let routines = [routine("future", next: now + 60_000), routine("off", next: now - 60_000, active: false),
                        routine("paused", next: now - 60_000)]
        let actions = SchedulerPlan.actions(for: routines, paused: ["paused"], now: now, calendar: manila)
        XCTAssertEqual(actions, [.reschedule(routineId: "paused", nextRun: ms(2026, 11, 22, 9, 0, manila))])
    }

    func testASlotNeverRunsTwice() throws {
        let db = try makeDB()
        let agent = try db.createAgent(name: "Briefer")
        let created = try db.createRoutine(routine("r", next: nil).with(agent: agent.id), now: ms(2026, 11, 21, 8, 0, manila),
                                           calendar: manila)
        let slot = try XCTUnwrap(created.nextRun)
        XCTAssertEqual(slot, ms(2026, 11, 21, 9, 0, manila))
        let now = slot + 5_000
        let first = SchedulerPlan.actions(for: try db.routines().map(\.routine), now: now, calendar: manila)
        guard case let .run(id, next) = first.first else { return XCTFail("expected a run") }
        try db.startRoutineRun(routineId: id, threadId: try db.createThread(agentId: agent.id, source: .routine).id,
                               nextRun: .some(next), at: now)
        // The next tick, 20 seconds later, sees the moved slot and does nothing.
        XCTAssertEqual(SchedulerPlan.actions(for: try db.routines().map(\.routine), now: now + 20_000, calendar: manila), [])
        XCTAssertEqual(try db.routineRuns(routineId: id).count, 1)
    }

    func testArchivedSpacePausesRoutines() throws {
        let db = try makeDB()
        let space = try db.createSpace(name: "Acme")
        let agent = try db.createAgent(name: "Acme Bot", spaceId: space.id)
        try db.createRoutine(routine("r", next: nil).with(agent: agent.id), calendar: manila)
        XCTAssertEqual(try db.routines().map(\.paused), [false])
        XCTAssertNotNil(try db.nextRoutine())
        try db.setSpaceArchived(true, spaceId: space.id)
        XCTAssertEqual(try db.routines().map(\.paused), [true])
        XCTAssertNil(try db.nextRoutine())
    }

    func testEditingTheScheduleRecomputesNextRun() throws {
        let db = try makeDB()
        let agent = try db.createAgent(name: "Briefer")
        var r = try db.createRoutine(routine("r", next: nil).with(agent: agent.id), now: ms(2026, 11, 21, 8, 0, manila),
                                     calendar: manila)
        r.time = "10:30"
        r = try db.updateRoutine(r, now: ms(2026, 11, 21, 8, 0, manila), calendar: manila)
        XCTAssertEqual(r.nextRun, ms(2026, 11, 21, 10, 30, manila))
        r.active = false
        r = try db.updateRoutine(r, calendar: manila)
        XCTAssertNil(r.nextRun)
        XCTAssertNil(try db.nextRoutine())
    }

    // MARK: Notes and the silent token

    func testSilentTokenMarksTheRunSilent() {
        let outcome = RoutineRunOutcome(runStatus: .done, text: "  [[no-update]]\n", error: nil, silentAllowed: true)
        XCTAssertEqual(outcome, RoutineRunOutcome(status: .silent, note: "Nothing to report."))
        XCTAssertEqual(RoutineRunOutcome(runStatus: .done, text: "`[[no-update]]`", error: nil, silentAllowed: true).status,
                       .silent)
    }

    func testSilentTokenIsIgnoredWhenNotAllowedOrNotAlone() {
        let notAllowed = RoutineRunOutcome(runStatus: .done, text: "[[no-update]]", error: nil, silentAllowed: false)
        XCTAssertEqual(notAllowed.status, .done)
        let mixed = RoutineRunOutcome(runStatus: .done, text: "Two new PRs. [[no-update]]", error: nil, silentAllowed: true)
        XCTAssertEqual(mixed.status, .done)
        XCTAssertTrue(mixed.note.hasPrefix("Two new PRs."))
    }

    func testNoteStripsMarkdownAndClipsTo160() {
        let text = "## Morning brief\n\n- **Three** meetings, one `urgent`\n- [Northwind](https://x.test) replied\n\n"
            + String(repeating: "word ", count: 80)
        let outcome = RoutineRunOutcome(runStatus: .done, text: text, error: nil, silentAllowed: true)
        XCTAssertEqual(outcome.status, .done)
        XCTAssertTrue(outcome.note.hasPrefix("Morning brief Three meetings, one urgent Northwind replied word"))
        XCTAssertEqual(outcome.note.count, 160)
        XCTAssertFalse(outcome.note.contains("*"))
        XCTAssertFalse(outcome.note.contains("#"))
    }

    func testErrorsBecomeFailedNotes() {
        let outcome = RoutineRunOutcome(runStatus: .error, text: "", error: "Not signed in", silentAllowed: true)
        XCTAssertEqual(outcome, RoutineRunOutcome(status: .error, note: "Failed: Not signed in"))
        XCTAssertEqual(RoutineRunOutcome(runStatus: .stopped, text: "", error: nil, silentAllowed: true).status, .error)
    }

    func testPromptMentionsTheTokenOnlyWhenSilentIsOn() {
        var r = routine("Morning Brief", next: nil)
        XCTAssertTrue(r.prompt.contains("[[no-update]]"))
        XCTAssertTrue(r.prompt.hasPrefix("Do it\n\n(This is the scheduled routine \"Morning Brief\"."))
        r.silentToken = false
        XCTAssertFalse(r.prompt.contains("[[no-update]]"))
    }

    func testRunRecordsNoteAndLastSix() throws {
        let db = try makeDB()
        let agent = try db.createAgent(name: "Briefer")
        let r = try db.createRoutine(routine("r", next: nil).with(agent: agent.id), calendar: manila)
        for i in 0..<8 {
            let thread = try db.createThread(agentId: agent.id, source: .routine)
            let run = try db.startRoutineRun(routineId: r.id, threadId: thread.id, nextRun: nil, at: Int64(1000 + i))
            try db.finishRoutineRun(id: run.id, outcome: RoutineRunOutcome(status: .done, note: "n\(i)"))
        }
        let last = try db.routineRuns(routineId: r.id)
        XCTAssertEqual(last.map(\.note), ["n7", "n6", "n5", "n4", "n3", "n2"])
        XCTAssertEqual(try db.routine(id: r.id)?.lastRun, 1007)
        XCTAssertEqual(try db.routine(id: r.id)?.nextRun, r.nextRun) // manual runs keep the slot
        try db.deleteAgent(id: agent.id)
        XCTAssertNil(try db.routine(id: r.id))
    }

    func testInterruptedRunsAreMarkedFailed() throws {
        let db = try makeDB()
        let agent = try db.createAgent(name: "Briefer")
        let r = try db.createRoutine(routine("r", next: nil).with(agent: agent.id), calendar: manila)
        try db.startRoutineRun(routineId: r.id, threadId: "t", nextRun: nil)
        try db.failInterruptedRoutineRuns()
        XCTAssertEqual(try db.routineRuns(routineId: r.id).first?.status, .error)
    }

    // MARK: Tasks

    func testTaskStatusTransitions() {
        XCTAssertEqual(TaskStatus(finished: .done), .needsYou)
        XCTAssertEqual(TaskStatus(finished: .error), .failed)
        XCTAssertEqual(TaskStatus(finished: .stopped), .stopped)
        XCTAssertEqual(TaskStatus.needsYou.opened, .done)
        for status in [TaskStatus.waiting, .working, .failed, .stopped, .done] {
            XCTAssertEqual(status.opened, status)
        }
        XCTAssertTrue(TaskStatus.waiting.isActive)
        XCTAssertTrue(TaskStatus.working.isActive)
        XCTAssertFalse(TaskStatus.needsYou.isActive)
    }

    func testTaskLifecycleInTheDatabase() throws {
        let db = try makeDB()
        let agent = try db.createAgent(name: "Researcher")
        let task = try db.createTask(agentId: agent.id, prompt: "Compare three CRMs")
        XCTAssertEqual(task.status, .waiting)
        try db.updateTask(id: task.id, status: .working)
        try db.updateTask(id: task.id, status: TaskStatus(finished: .done), summary: "Pick Folk.")
        XCTAssertEqual(try db.task(id: task.id)?.status, .needsYou)
        try db.markTaskOpened(id: task.id)
        XCTAssertEqual(try db.task(id: task.id)?.status, .done)
        XCTAssertEqual(try db.task(id: task.id)?.summary, "Pick Folk.")
        try db.deleteTask(id: task.id)
        XCTAssertNil(try db.task(id: task.id))
        XCTAssertNotNil(try db.thread(id: task.threadId ?? "")) // the chat stays
    }

    func testInterruptedTasksStop() throws {
        let db = try makeDB()
        let agent = try db.createAgent(name: "Researcher")
        let a = try db.createTask(agentId: agent.id, prompt: "a")
        let b = try db.createTask(agentId: agent.id, prompt: "b")
        try db.updateTask(id: b.id, status: .needsYou)
        try db.stopInterruptedTasks()
        XCTAssertEqual(try db.task(id: a.id)?.status, .stopped)
        XCTAssertEqual(try db.task(id: b.id)?.status, .needsYou)
    }

    func testGroupsAndBadgeCounts() {
        func t(_ status: TaskStatus, _ at: Int64) -> TaskRecord {
            TaskRecord(agentId: "a", threadId: nil, prompt: "\(status)", status: status, updatedAt: at)
        }
        let tasks = [t(.done, 1), t(.needsYou, 2), t(.failed, 3), t(.working, 4), t(.needsYou, 5), t(.stopped, 6),
                     t(.waiting, 7)]
        let groups = TaskGroup.grouped(tasks)
        XCTAssertEqual(groups.map(\.group), [.needsYou, .working, .waiting, .failedOrStopped, .done])
        XCTAssertEqual(groups[0].tasks.map(\.updatedAt), [5, 2])
        XCTAssertEqual(groups[3].tasks.map(\.status), [.stopped, .failed])
        XCTAssertEqual(TaskGroup.badgeCount(tasks), 2)
        XCTAssertEqual(TaskGroup.badgeLabel(tasks), "2")
        XCTAssertNil(TaskGroup.badgeLabel([t(.done, 1)]))
        XCTAssertTrue(TaskGroup.grouped([]).isEmpty)
    }

    func makeDB() throws -> AppDatabase {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("crewbase-sched-\(UUID().uuidString)")
        return try AppDatabase.inMemory(paths: AppPaths(supportDir: root.appendingPathComponent("support"),
                                                        workspaceRoot: root.appendingPathComponent("ws")))
    }
}

private extension Routine {
    func with(agent: String) -> Routine {
        var copy = self
        copy.agentId = agent
        return copy
    }
}

/// Phase 5: the recordable dock shortcut.
final class HotKeySpecTests: XCTestCase {
    func testDefaultIsOptionCommandSpace() {
        XCTAssertEqual(HotKeySpec.default.display, "⌥⌘Space")
        XCTAssertEqual(DockSettings().hotKey, .default)
        XCTAssertEqual(DockSettings.defaultHotKey, "⌥⌘Space")
    }

    func testDisplayOrderAndValidity() {
        let spec = HotKeySpec(keyCode: 40, key: "K", command: true, option: true, control: true, shift: true)
        XCTAssertEqual(spec.display, "⌃⌥⇧⌘K")
        XCTAssertTrue(spec.isValid)
        XCTAssertFalse(HotKeySpec(keyCode: 40, key: "K", shift: true).isValid)
        XCTAssertFalse(HotKeySpec(keyCode: 40, key: "K").isValid)
    }

    func testStoredShortcutRoundTripsAndOldValuesDecode() throws {
        let custom = DockSettings(hotKey: HotKeySpec(keyCode: 2, key: "D", option: true, control: true))
        let data = try JSONEncoder().encode(custom)
        XCTAssertEqual(try JSONDecoder().decode(DockSettings.self, from: data).hotKey.display, "⌃⌥D")
        let old = Data(#"{"showDock":true,"edge":"left"}"#.utf8)
        XCTAssertEqual(try JSONDecoder().decode(DockSettings.self, from: old).hotKey, .default)
        let invalid = Data(#"{"hotKey":{"keyCode":2,"key":"D","command":false,"option":false,"control":false,"shift":true}}"#.utf8)
        XCTAssertEqual(try JSONDecoder().decode(DockSettings.self, from: invalid).hotKey, .default)
    }
}
