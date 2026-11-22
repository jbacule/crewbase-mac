import AppKit
import CrewbaseCore
import Foundation

/// Phase 5: routines, the scheduler, and the Tasks and Schedule filters.
extension AppModel {
    // MARK: Startup

    /// Cleans up runs a quit interrupted, watches routines, and starts the 20-second scheduler. Runs while
    /// the main window is closed, since the app keeps running in the menu bar.
    func startScheduler(_ db: AppDatabase) {
        try? db.failInterruptedRoutineRuns()
        try? db.stopInterruptedTasks()
        Task { [weak self] in
            do {
                for try await routines in db.observeRoutines() {
                    guard let self else { return }
                    self.routines = routines
                    self.upcomingRoutine = try? db.nextRoutine()
                }
            } catch {
                log.error("Routine observation failed: \(error.localizedDescription, privacy: .public)")
            }
        }
        schedulerTask?.cancel()
        schedulerTask = Task { [weak self] in
            while !Task.isCancelled {
                self?.schedulerTick()
                try? await Task.sleep(for: SchedulerPlan.tickInterval)
            }
        }
        log.info("Scheduler started tick=\(SchedulerPlan.tickInterval.components.seconds)s tz=\(self.scheduleTimeZone.identifier, privacy: .public)")
    }

    /// The time zone routines use: Settings' time zone, or the Mac's.
    var scheduleTimeZone: TimeZone {
        (try? database?.setting(SettingKey.timezone, as: String.self)).flatMap { $0 }.flatMap(TimeZone.init(identifier:))
            ?? .current
    }

    var scheduleCalendar: Calendar { Calendar.scheduling(scheduleTimeZone) }

    /// One scheduler pass, reading routines fresh from the database so a slot is never run twice.
    func schedulerTick(now: Int64 = nowMillis()) {
        guard let db = database, let infos = try? db.routines() else { return }
        let paused = Set(infos.filter(\.paused).map(\.id))
        for action in SchedulerPlan.actions(for: infos.map(\.routine), paused: paused, now: now, calendar: scheduleCalendar) {
            switch action {
            case let .reschedule(id, next):
                try? db.setRoutineNextRun(id: id, nextRun: next)
                log.info("Routine \(id, privacy: .public) rescheduled next=\(next ?? 0)")
            case let .run(id, next):
                log.info("Routine \(id, privacy: .public) due; next=\(next ?? 0)")
                runRoutine(id: id, scheduledNext: .some(next))
            }
        }
        upcomingRoutine = try? db.nextRoutine()
        workflowSchedulerTick(now: now)
    }

    // MARK: Running

    /// Runs a routine in a new thread (source `routine`) and records the run's note. `scheduledNext` is
    /// the slot to store before starting (scheduled runs); nil for Test Run, which keeps the schedule.
    @discardableResult
    func runRoutine(id: String, scheduledNext: Int64?? = nil) -> String? {
        guard let db = database, let queue, let routine = try? db.routine(id: id),
              agent(id: routine.agentId) != nil else { return nil }
        if runningRoutineIds.contains(id) {
            // Still running from the last slot: move the schedule on and skip this one.
            if let next = scheduledNext { try? db.setRoutineNextRun(id: id, nextRun: next) }
            return nil
        }
        do {
            let thread = try db.createThread(agentId: routine.agentId, title: "Routine: \(routine.name)", source: .routine)
            let run = try db.startRoutineRun(routineId: id, threadId: thread.id, nextRun: scheduledNext)
            runningRoutineIds.insert(id)
            routineThreads.insert(thread.id)
            busyThreads[thread.id] = routine.agentId
            log.info("Routine \(routine.name, privacy: .public) started run=\(run.id, privacy: .public) thread=\(thread.id, privacy: .public) manual=\(scheduledNext == nil)")
            Task { [weak self] in
                var outcome: RoutineRunOutcome
                do {
                    let result = try await queue.send(agentId: routine.agentId, threadId: thread.id, text: routine.prompt,
                                                      source: .routine)
                    outcome = RoutineRunOutcome(runStatus: result.status, text: result.text, error: result.error,
                                                silentAllowed: routine.silentToken)
                } catch RunQueueError.stopped {
                    outcome = RoutineRunOutcome(runStatus: .stopped, text: "", error: nil, silentAllowed: false)
                } catch {
                    outcome = RoutineRunOutcome(runStatus: .error, text: "", error: error.localizedDescription,
                                                silentAllowed: false)
                    self?.busyThreads[thread.id] = nil
                }
                try? db.finishRoutineRun(id: run.id, outcome: outcome)
                self?.runningRoutineIds.remove(id)
                log.info("Routine \(routine.name, privacy: .public) ended status=\(outcome.status.rawValue, privacy: .public) note=\(outcome.note.prefix(80), privacy: .public)")
                if outcome.status == .error,
                   let level = self?.agent(id: routine.agentId)?.notifyLevel, NotifyPolicy.shouldNotify(level, .routineFailed) {
                    self?.notifier?.post(title: String(localized: "Routine “\(routine.name)” failed"), body: outcome.note,
                                         target: .init(kind: .routineFailed, agentId: routine.agentId,
                                                       threadId: thread.id, routineId: id))
                }
            }
            return thread.id
        } catch {
            sendError = error.localizedDescription
            return nil
        }
    }

    // MARK: Editing

    @discardableResult
    func saveRoutine(_ routine: Routine, isNew: Bool) -> Routine? {
        guard let db = database else { return nil }
        do {
            let saved = isNew ? try db.createRoutine(routine, calendar: scheduleCalendar)
                              : try db.updateRoutine(routine, calendar: scheduleCalendar)
            upcomingRoutine = try? db.nextRoutine()
            return saved
        } catch {
            sendError = error.localizedDescription
            return nil
        }
    }

    func deleteRoutine(id: String) {
        try? database?.deleteRoutine(id: id)
        upcomingRoutine = try? database?.nextRoutine()
    }

    // MARK: Filters

    /// Tasks' and Schedule's space filter: the agents list's choice until changed on that screen.
    var tasksSpaceFilter: SpaceFilter {
        get { tasksSpaceOverride ?? spaceFilter }
        set { tasksSpaceOverride = newValue }
    }

    var scheduleSpaceFilter: SpaceFilter {
        get { scheduleSpaceOverride ?? spaceFilter }
        set { scheduleSpaceOverride = newValue }
    }

    /// Space filter options shared by Tasks and Schedule.
    var spaceFilterOptions: [(value: String, title: String)] {
        [("all", String(localized: "All Spaces"))] + activeSpaces.map { ("space:\($0.id)", $0.name) }
            + [("personal", String(localized: "Personal"))]
    }

    /// Visible agents (archived spaces hidden) in a space filter.
    func agents(in filter: SpaceFilter) -> [Agent] {
        visibleAgents.map(\.agent).filter { filter.includes($0) }
    }

    /// Tasks whose agent is in the Tasks space filter.
    var filteredTasks: [TaskRecord] {
        let ids = Set(agents(in: tasksSpaceFilter).map(\.id))
        return tasks.filter { ids.contains($0.agentId) }
    }

    /// Routines shown on Schedule: space filter, agent filter, archived spaces hidden.
    var filteredRoutines: [RoutineInfo] {
        let ids = Set(agents(in: scheduleSpaceFilter).map(\.id))
        return routines.filter { info in
            !info.paused && ids.contains(info.routine.agentId)
                && (scheduleAgentId == nil || info.routine.agentId == scheduleAgentId)
        }
    }

    /// The agent inspector's Routines row: Schedule showing that agent's routines.
    func openSchedule(agentId: String?) {
        scheduleAgentId = agentId
        if let agentId, let agent = agent(id: agentId), !scheduleSpaceFilter.includes(agent) {
            scheduleSpaceOverride = .all
        }
        area = .schedule
    }

    func routineCount(agentId: String) -> Int {
        routines.filter { $0.routine.agentId == agentId && $0.routine.active }.count
    }

    // MARK: Tasks

    /// Removes a task from the list, stopping its run first if it is still going.
    func removeTask(_ task: TaskRecord) {
        if task.status.isActive, let threadId = task.threadId { stop(threadId: threadId) }
        try? database?.deleteTask(id: task.id)
    }

    /// Opens a task's chat; a Needs You task becomes done.
    func openTask(_ task: TaskRecord) {
        try? database?.markTaskOpened(id: task.id)
        openThread(task.threadId, agentId: task.agentId)
    }

    /// The Needs You count for the sidebar badge and the Dock tile.
    var tasksBadgeCount: Int { TaskGroup.badgeCount(tasks) }

    func updateDockTileBadge() {
        let label = TaskGroup.badgeLabel(tasks)
        if NSApp.dockTile.badgeLabel != label { NSApp.dockTile.badgeLabel = label }
    }
}
