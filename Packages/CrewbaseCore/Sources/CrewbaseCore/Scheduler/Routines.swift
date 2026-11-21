import Foundation
import GRDB

/// A routine: an instruction an agent runs on a schedule (PRD 6, 7.6).
public struct Routine: Codable, Sendable, Hashable, Identifiable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "routine"

    public var id: String
    public var agentId: String
    public var name: String
    public var instruction: String
    public var freq: RoutineFrequency
    public var weekday: Int?
    public var monthday: Int?
    public var time: String
    public var active: Bool
    /// "Stay Silent When Nothing's New": the agent may reply `[[no-update]]`.
    public var silentToken: Bool
    public var nextRun: Int64?
    public var lastRun: Int64?
    public var createdAt: Int64

    public init(id: String = newID(), agentId: String, name: String, instruction: String,
                freq: RoutineFrequency = .daily, weekday: Int? = nil, monthday: Int? = nil, time: String = "09:00",
                active: Bool = true, silentToken: Bool = true, nextRun: Int64? = nil, lastRun: Int64? = nil,
                createdAt: Int64 = nowMillis()) {
        self.id = id
        self.agentId = agentId
        self.name = name
        self.instruction = instruction
        self.freq = freq
        self.weekday = weekday
        self.monthday = monthday
        self.time = time
        self.active = active
        self.silentToken = silentToken
        self.nextRun = nextRun
        self.lastRun = lastRun
        self.createdAt = createdAt
    }

    public var schedule: RoutineSchedule {
        RoutineSchedule(freq: freq, time: time, weekday: weekday ?? 1, monthday: monthday ?? 1)
    }

    /// The prompt a run sends: the instruction plus a note naming the routine and, when allowed, the
    /// silent token.
    public var prompt: String {
        var note = "(This is the scheduled routine \"\(name)\"."
        if silentToken { note += " If there is nothing worth reporting, reply with exactly \(RoutineRunOutcome.silentToken)." }
        return instruction + "\n\n" + note + ")"
    }
}

public enum RoutineRunStatus: String, Codable, Sendable {
    case running, done, silent, error
}

/// One run of a routine, with the note shown on the calendar.
public struct RoutineRun: Codable, Sendable, Hashable, Identifiable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "routineRun"

    public var id: String
    public var routineId: String
    public var threadId: String?
    public var status: RoutineRunStatus
    public var note: String?
    public var at: Int64

    public init(id: String = newID(), routineId: String, threadId: String?, status: RoutineRunStatus = .running,
                note: String? = nil, at: Int64 = nowMillis()) {
        self.id = id
        self.routineId = routineId
        self.threadId = threadId
        self.status = status
        self.note = note
        self.at = at
    }
}

/// How a finished routine run is recorded: its status and calendar note (PRD 7.6).
public struct RoutineRunOutcome: Sendable, Equatable {
    public static let silentToken = "[[no-update]]"
    public static let noteLength = 160
    public static let silentNote = "Nothing to report."

    public var status: RoutineRunStatus
    public var note: String

    public init(status: RoutineRunStatus, note: String) {
        self.status = status
        self.note = note
    }

    /// The outcome of a run that ended with `status`, `text` and `error`. A reply of exactly the silent
    /// token (ignoring surrounding whitespace and code marks) counts only when the routine allows it.
    public init(runStatus: RunStatus, text: String, error: String?, silentAllowed: Bool) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "`"))
        switch runStatus {
        case .error:
            self.init(status: .error, note: Self.clip("Failed: " + (error ?? "the run failed")))
        case .stopped:
            self.init(status: .error, note: "Failed: stopped")
        default:
            if silentAllowed, trimmed == Self.silentToken {
                self.init(status: .silent, note: Self.silentNote)
            } else {
                let note = Self.clip(Self.stripMarkdown(text))
                self.init(status: .done, note: note.isEmpty ? Self.silentNote : note)
            }
        }
    }

    /// Markdown marks removed and whitespace collapsed.
    public static func stripMarkdown(_ text: String) -> String {
        var out = text.replacingOccurrences(of: "```[^\\n]*", with: " ", options: .regularExpression)
        out = out.replacingOccurrences(of: "\\[([^\\]]*)\\]\\([^)]*\\)", with: "$1", options: .regularExpression)
        out = out.replacingOccurrences(of: "(?m)^\\s{0,3}(#{1,6}|>|[-*+]|\\d+\\.)\\s+", with: "", options: .regularExpression)
        out = out.replacingOccurrences(of: "[#*_`>~]", with: "", options: .regularExpression)
        return out.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    static func clip(_ text: String) -> String {
        String(text.prefix(noteLength))
    }
}

/// What one scheduler tick should do (PRD 7.6): give new routines a next run, skip slots more than an
/// hour stale (the app was closed), and start due routines after moving their next run forward so a
/// slot never runs twice.
public enum SchedulerPlan {
    public static let tickInterval: Duration = .seconds(20)
    /// Slots further in the past than this are skipped, not run.
    public static let staleAfterMs: Int64 = 3_600_000

    public enum Action: Sendable, Equatable {
        /// Store a new next run without running (new routine or stale slot).
        case reschedule(routineId: String, nextRun: Int64?)
        /// Store `nextRun`, then start the routine.
        case run(routineId: String, nextRun: Int64?)
    }

    /// `paused` holds routine ids that must not run now (their space is archived).
    public static func actions(for routines: [Routine], paused: Set<String> = [], now: Int64,
                               calendar: Calendar) -> [Action] {
        var out: [Action] = []
        for routine in routines where routine.active {
            let next = routine.schedule.nextRun(after: now, calendar: calendar)
            guard let slot = routine.nextRun else {
                out.append(.reschedule(routineId: routine.id, nextRun: next))
                continue
            }
            guard slot <= now else { continue }
            if now - slot > staleAfterMs || paused.contains(routine.id) {
                out.append(.reschedule(routineId: routine.id, nextRun: next))
            } else {
                out.append(.run(routineId: routine.id, nextRun: next))
            }
        }
        return out
    }
}

/// A routine with what the Schedule screen and the scheduler need about its agent.
public struct RoutineInfo: Sendable, Hashable, Identifiable {
    public var routine: Routine
    /// True when the agent's space is archived: the routine is paused.
    public var paused: Bool
    public var id: String { routine.id }
}

extension AppDatabase {
    @discardableResult
    public func createRoutine(_ routine: Routine, now: Int64 = nowMillis(), calendar: Calendar) throws -> Routine {
        var next = routine
        next.nextRun = routine.active ? routine.schedule.nextRun(after: now, calendar: calendar) : nil
        try writer.write { db in try next.insert(db) }
        return next
    }

    /// Saves edits; a schedule or Active change recomputes the next run.
    @discardableResult
    public func updateRoutine(_ routine: Routine, now: Int64 = nowMillis(), calendar: Calendar) throws -> Routine {
        try writer.write { db in
            var next = routine
            let old = try Routine.fetchOne(db, key: routine.id)
            if old?.schedule != routine.schedule || old?.active != routine.active || routine.nextRun == nil {
                next.nextRun = routine.active ? routine.schedule.nextRun(after: now, calendar: calendar) : nil
            }
            try next.update(db)
            return next
        }
    }

    public func deleteRoutine(id: String) throws {
        _ = try writer.write { db in try Routine.deleteOne(db, key: id) }
    }

    public func routine(id: String) throws -> Routine? {
        try writer.read { try Routine.fetchOne($0, key: id) }
    }

    public func routines() throws -> [RoutineInfo] {
        try writer.read { try Self.fetchRoutineInfos($0) }
    }

    public func observeRoutines() -> AsyncThrowingStream<[RoutineInfo], Error> {
        observeValue { try Self.fetchRoutineInfos($0) }
    }

    static func fetchRoutineInfos(_ db: Database) throws -> [RoutineInfo] {
        let archived = Set(try String.fetchAll(db, sql: """
            SELECT r.id FROM routine r JOIN agent a ON a.id = r.agentId JOIN space s ON s.id = a.spaceId
            WHERE s.archived = 1
            """))
        return try Routine.order(Column("createdAt")).fetchAll(db).map {
            RoutineInfo(routine: $0, paused: archived.contains($0.id))
        }
    }

    public func setRoutineNextRun(id: String, nextRun: Int64?) throws {
        try writer.write { db in
            try db.execute(sql: "UPDATE routine SET nextRun = ? WHERE id = ?", arguments: [nextRun, id])
        }
    }

    /// Records the start of a run: a `running` routine run, `lastRun`, and (for scheduled runs) the next
    /// slot, in one transaction.
    @discardableResult
    public func startRoutineRun(routineId: String, threadId: String, nextRun: Int64??, at: Int64 = nowMillis()) throws
        -> RoutineRun {
        try writer.write { db in
            let run = RoutineRun(routineId: routineId, threadId: threadId, at: at)
            try run.insert(db)
            if let nextRun {
                try db.execute(sql: "UPDATE routine SET lastRun = ?, nextRun = ? WHERE id = ?",
                               arguments: [at, nextRun, routineId])
            } else {
                try db.execute(sql: "UPDATE routine SET lastRun = ? WHERE id = ?", arguments: [at, routineId])
            }
            return run
        }
    }

    public func finishRoutineRun(id: String, outcome: RoutineRunOutcome) throws {
        try writer.write { db in
            try db.execute(sql: "UPDATE routineRun SET status = ?, note = ? WHERE id = ?",
                           arguments: [outcome.status.rawValue, outcome.note, id])
        }
    }

    /// A routine's newest runs first.
    public func routineRuns(routineId: String, limit: Int = 6) throws -> [RoutineRun] {
        try writer.read { db in
            try RoutineRun.filter(Column("routineId") == routineId).order(Column("at").desc).limit(limit).fetchAll(db)
        }
    }

    /// Runs in `[start, end)`, oldest first, for the calendar.
    public func observeRoutineRuns(from start: Int64, to end: Int64) -> AsyncThrowingStream<[RoutineRun], Error> {
        observeValue { db in
            try RoutineRun.filter(Column("at") >= start && Column("at") < end).order(Column("at")).fetchAll(db)
        }
    }

    public func observeRoutineRuns(routineId: String, limit: Int = 6) -> AsyncThrowingStream<[RoutineRun], Error> {
        observeValue { db in
            try RoutineRun.filter(Column("routineId") == routineId).order(Column("at").desc).limit(limit).fetchAll(db)
        }
    }

    /// Marks runs left `running` by a quit or crash as failed.
    public func failInterruptedRoutineRuns() throws {
        try writer.write { db in
            try db.execute(sql: "UPDATE routineRun SET status = 'error', note = 'Failed: Crewbase quit during the run' WHERE status = 'running'")
        }
    }
}
