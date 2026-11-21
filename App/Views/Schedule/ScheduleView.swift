import AppKit
import CrewbaseCore
import SwiftUI

/// Schedule (PRD 7.6): a month calendar with each routine's upcoming runs and past runs with their notes.
struct ScheduleView: View {
    @Environment(AppModel.self) private var model
    @State private var runs: [RoutineRun] = []
    @State private var now = Date()

    var body: some View {
        let calendar = model.scheduleCalendar
        let grid = MonthGrid(month: model.scheduleMonth, calendar: calendar)
        let routines = model.filteredRoutines
        let shownIds = Set(routines.map(\.id))
        let byId = Dictionary(uniqueKeysWithValues: model.routines.map { ($0.id, $0.routine) })
        let events = ScheduleEvent.build(grid: grid, runs: runs.filter { shownIds.contains($0.routineId) }, routines: routines,
                                         byId: byId, now: Int64(now.timeIntervalSince1970 * 1000), calendar: calendar)
        VStack(alignment: .leading, spacing: 12) {
            header(grid: grid, calendar: calendar)
            pills(routines)
            MonthGridView(grid: grid, events: events, calendar: calendar, today: now)
                .overlay {
                    if routines.isEmpty, events.isEmpty { ScheduleEmptyOverlay() }
                }
        }
        .padding(.horizontal, 22)
        .padding(.top, 16)
        .padding(.bottom, 18)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .task(id: grid.start) {
            guard let db = model.database else { return }
            do {
                for try await value in db.observeRoutineRuns(from: grid.startMs, to: grid.endMs) { runs = value }
            } catch {
                log.error("Routine run observation failed: \(error.localizedDescription, privacy: .public)")
            }
        }
        .task {
            // Upcoming runs slide into the past as time goes by.
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(30))
                now = Date()
            }
        }
    }

    private func header(grid: MonthGrid, calendar: Calendar) -> some View {
        HStack(spacing: 10) {
            Text(grid.title(calendar: calendar))
                .font(.system(size: 22, weight: .semibold))
                .accessibilityAddTraits(.isHeader)
                .frame(minWidth: 190, alignment: .leading)
            Button { shiftMonth(-1, calendar) } label: { Image(systemName: "chevron.left") }
                .buttonStyle(CBIconButtonStyle(size: 30))
                .accessibilityLabel("Previous Month")
                .help("Previous Month")
            Button("Today") {
                model.scheduleMonth = Date()
                now = Date()
            }
            .buttonStyle(.cb(.ghost, .small))
            Button { shiftMonth(1, calendar) } label: { Image(systemName: "chevron.right") }
                .buttonStyle(CBIconButtonStyle(size: 30))
                .accessibilityLabel("Next Month")
                .help("Next Month")
            if let agentId = model.scheduleAgentId, let agent = model.agent(id: agentId) {
                Button {
                    model.scheduleAgentId = nil
                } label: {
                    CBChip {
                        AgentAvatar(emoji: agent.avatar, color: agent.color, size: 16)
                        Text(agent.name).foregroundStyle(Theme.text)
                        Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).foregroundStyle(Theme.muted)
                    }
                }
                .buttonStyle(.plain)
                .focusEffectDisabled()
                .padding(.leading, 6)
                .help("Show All Agents")
                .accessibilityLabel("Showing \(agent.name)'s routines. Show all agents")
            }
            Spacer()
            Text("Times in \(calendar.timeZone.identifier)")
                .font(.system(size: 12)).foregroundStyle(Theme.muted)
            CBSelect(label: String(localized: "Space"),
                     selection: Binding(get: { model.scheduleSpaceFilter.rawValue },
                                        set: { model.scheduleSpaceFilter = SpaceFilter(rawValue: $0) }),
                     options: model.spaceFilterOptions, width: 160)
            Button {
                model.mainSheet = .routine(id: nil)
            } label: {
                Label("Create Routine", systemImage: "plus")
            }
            .buttonStyle(.cbPrimary)
            .keyboardShortcut("n", modifiers: [.command, .option])
        }
    }

    @ViewBuilder private func pills(_ routines: [RoutineInfo]) -> some View {
        if !routines.isEmpty {
            ScrollView(.horizontal) {
                HStack(spacing: 8) {
                    ForEach(routines) { info in
                        RoutinePill(routine: info.routine, running: model.runningRoutineIds.contains(info.id))
                    }
                }
                .padding(.vertical, 1)
            }
            .scrollIndicators(.never)
        }
    }

    private func shiftMonth(_ delta: Int, _ calendar: Calendar) {
        if let next = calendar.date(byAdding: .month, value: delta, to: model.scheduleMonth) { model.scheduleMonth = next }
    }
}

/// The 6 × 7 days shown for a month, starting on the Sunday on or before the 1st.
struct MonthGrid: Equatable {
    let monthStart: Date
    let start: Date
    let days: [Date]

    init(month: Date, calendar: Calendar) {
        let first = calendar.dateInterval(of: .month, for: month)?.start ?? calendar.startOfDay(for: month)
        monthStart = first
        let offset = calendar.component(.weekday, from: first) - calendar.firstWeekday
        let start = calendar.date(byAdding: .day, value: -((offset + 7) % 7), to: first) ?? first
        self.start = start
        days = (0..<42).compactMap { calendar.date(byAdding: .day, value: $0, to: start) }
    }

    var startMs: Int64 { Int64(start.timeIntervalSince1970 * 1000) }
    var endMs: Int64 {
        guard let last = days.last else { return startMs }
        return Int64(last.timeIntervalSince1970 * 1000) + 86_400_000 + 3_600_000
    }

    func title(calendar: Calendar) -> String {
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.setLocalizedDateFormatFromTemplate("MMMMyyyy")
        return formatter.string(from: monthStart)
    }
}

/// One card on the calendar: a past run (with its note) or an upcoming run.
struct ScheduleEvent: Identifiable, Hashable {
    enum Kind: Hashable { case past(RoutineRun), upcoming }
    let id: String
    let routine: Routine
    let at: Int64
    let kind: Kind

    var run: RoutineRun? {
        if case .past(let run) = kind { return run }
        return nil
    }

    /// Events by start-of-day, each day sorted by time.
    static func build(grid: MonthGrid, runs: [RoutineRun], routines: [RoutineInfo], byId: [String: Routine], now: Int64,
                      calendar: Calendar) -> [Date: [ScheduleEvent]] {
        var out: [ScheduleEvent] = runs.compactMap { run in
            byId[run.routineId].map { ScheduleEvent(id: run.id, routine: $0, at: run.at, kind: .past(run)) }
        }
        let from = max(now, grid.startMs)
        for info in routines where info.routine.active {
            for at in info.routine.schedule.occurrences(from: from, to: grid.endMs, calendar: calendar, limit: 800) {
                out.append(ScheduleEvent(id: "\(info.id)-\(at)", routine: info.routine, at: at, kind: .upcoming))
            }
        }
        var byDay: [Date: [ScheduleEvent]] = [:]
        for event in out {
            let day = calendar.startOfDay(for: Date(timeIntervalSince1970: TimeInterval(event.at) / 1000))
            byDay[day, default: []].append(event)
        }
        return byDay.mapValues { $0.sorted { $0.at < $1.at } }
    }
}

private struct MonthGridView: View {
    let grid: MonthGrid
    let events: [Date: [ScheduleEvent]]
    let calendar: Calendar
    let today: Date

    var body: some View {
        GeometryReader { proxy in
            let headerHeight: CGFloat = 28
            let rowHeight = max((proxy.size.height - headerHeight) / 6, 40)
            VStack(spacing: 0) {
                HStack(spacing: 0) {
                    ForEach(weekdaySymbols, id: \.self) { symbol in
                        Text(symbol)
                            .font(.system(size: 12)).foregroundStyle(Theme.muted)
                            .padding(.horizontal, 10)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                    }
                }
                .frame(height: headerHeight)
                .background(Theme.pane)
                ForEach(0..<6, id: \.self) { row in
                    CBDivider()
                    HStack(spacing: 0) {
                        ForEach(0..<7, id: \.self) { column in
                            let day = grid.days[row * 7 + column]
                            if column > 0 { Rectangle().fill(Theme.line).frame(width: 1) }
                            DayCell(day: day, events: events[calendar.startOfDay(for: day)] ?? [],
                                    inMonth: calendar.isDate(day, equalTo: grid.monthStart, toGranularity: .month),
                                    isToday: calendar.isDate(day, inSameDayAs: today), calendar: calendar,
                                    height: rowHeight - 1)
                        }
                    }
                    .frame(height: rowHeight - 1)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous).strokeBorder(Theme.line))
        }
    }

    private var weekdaySymbols: [String] {
        let symbols = calendar.shortWeekdaySymbols
        let first = calendar.firstWeekday - 1
        return Array(symbols[first...] + symbols[..<first])
    }
}

private struct DayCell: View {
    let day: Date
    let events: [ScheduleEvent]
    let inMonth: Bool
    let isToday: Bool
    let calendar: Calendar
    let height: CGFloat
    @State private var moreOpen = false

    var body: some View {
        let number = calendar.component(.day, from: day)
        let noteLines = height > 130 ? 2 : 1
        let compact = height < 120
        let shown = Self.fitting(events, height: height, noteLines: noteLines, compact: compact)
        VStack(alignment: .leading, spacing: Self.spacing) {
            Text("\(number)")
                .font(.system(size: 12.5, weight: isToday ? .bold : .regular))
                .foregroundStyle(isToday ? Theme.accentInk : (inMonth ? Theme.muted : Theme.groupLabel))
                .frame(width: 22, height: 22)
                .background(Circle().fill(isToday ? Theme.accent : .clear))
                .accessibilityLabel(day.formatted(date: .complete, time: .omitted) + (isToday ? ", today" : ""))
            ForEach(shown) { event in
                EventCard(event: event, calendar: calendar, noteLines: noteLines, compact: compact)
            }
            if shown.count < events.count {
                Button("+\(events.count - shown.count) More") { moreOpen.toggle() }
                    .buttonStyle(CBLinkButtonStyle())
                    .frame(height: Self.moreHeight)
                    .padding(.leading, 2)
                    .cbPopover(isPresented: $moreOpen) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(day.formatted(date: .abbreviated, time: .omitted))
                                .font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.muted)
                            ForEach(events) { EventCard(event: $0, calendar: calendar) }
                        }
                        .padding(10)
                        .frame(width: 220)
                    }
            }
        }
        .padding(6)
        .frame(maxWidth: .infinity, minHeight: height, maxHeight: height, alignment: .topLeading)
        .background(inMonth ? Color.clear : Color.black.opacity(0.18))
        .clipped()
    }

    static let spacing: CGFloat = 3
    static let moreHeight: CGFloat = 15

    /// The events that fit in the cell, keeping room for "+N More" as the last line when some don't.
    /// Heights match `EventCard`'s layouts: compact cards put the time and name on one line.
    static func fitting(_ events: [ScheduleEvent], height: CGFloat, noteLines: Int, compact: Bool) -> [ScheduleEvent] {
        let available = height - 12 - 22
        let more = spacing + moreHeight
        func cost(_ event: ScheduleEvent) -> CGFloat {
            let header: CGFloat = compact ? 19 : 35
            let note: CGFloat = event.run == nil ? 0 : (compact ? 16 : 17 * CGFloat(noteLines))
            return spacing + header + note
        }
        var used: CGFloat = 0
        var out: [ScheduleEvent] = []
        for (index, event) in events.enumerated() {
            let isLast = index == events.count - 1
            let needed = used + cost(event) + (isLast ? 0 : more)
            guard needed <= available else { break }
            used += cost(event)
            out.append(event)
        }
        return out
    }
}

/// A routine run on the calendar. Past runs show a check, the time, the name and the note in a
/// handwritten font, and open their chat; upcoming runs are muted and open the routine.
private struct EventCard: View {
    @Environment(AppModel.self) private var model
    let event: ScheduleEvent
    let calendar: Calendar
    var noteLines = 2
    /// Time and name on one line, for short cells.
    var compact = false
    @State private var hovering = false

    var body: some View {
        Button(action: open) {
            VStack(alignment: .leading, spacing: compact ? 0 : 1) {
                HStack(spacing: 3) {
                    if let run = event.run {
                        Image(systemName: icon(run.status)).font(.system(size: 8.5, weight: .bold))
                            .foregroundStyle(edge)
                    }
                    Text(RoutineText.time(event.at, calendar: calendar))
                        .font(.system(size: 11)).foregroundStyle(Theme.muted)
                    if compact { name }
                }
                .lineLimit(1)
                if !compact { name }
                if let run = event.run {
                    Text(run.status == .running ? String(localized: "working on it…") : (run.note ?? ""))
                        .font(Handwriting.font(size: compact ? 12.5 : 13.5))
                        .foregroundStyle(run.status == .error ? Theme.error : Handwriting.color)
                        .lineLimit(compact ? 1 : noteLines)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.leading, 8)
            .padding(.trailing, 6)
            .padding(.vertical, compact ? 2 : 3)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(hovering ? Theme.cardRaised : Theme.card))
            .overlay(alignment: .leading) {
                UnevenRoundedRectangle(topLeadingRadius: 6, bottomLeadingRadius: 6, style: .continuous)
                    .fill(edge).frame(width: 3)
            }
            .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Theme.line))
            .opacity(event.run == nil ? 0.8 : 1)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .onHover { hovering = $0 }
        .help(event.run == nil ? "Edit Routine" : "Open Chat")
        .accessibilityLabel(accessibility)
    }

    private var name: some View {
        Text(event.routine.name)
            .font(.system(size: 11.5, weight: .semibold))
            .foregroundStyle(event.run == nil ? Theme.muted : Theme.text)
            .lineLimit(1)
    }

    private var edge: Color {
        guard let run = event.run else { return Theme.idle }
        switch run.status {
        case .done: return Theme.accent
        case .silent: return Theme.accent.opacity(0.5)
        case .running: return Theme.working
        case .error: return Theme.error
        }
    }

    private func icon(_ status: RoutineRunStatus) -> String {
        switch status {
        case .done, .silent: "checkmark"
        case .running: "ellipsis"
        case .error: "exclamationmark"
        }
    }

    private var accessibility: String {
        let time = RoutineText.time(event.at, calendar: calendar)
        if let run = event.run { return "\(event.routine.name), \(time), \(run.note ?? "")" }
        return "\(event.routine.name), upcoming at \(time)"
    }

    private func open() {
        if let threadId = event.run?.threadId, model.agent(id: event.routine.agentId) != nil {
            model.openThread(threadId, agentId: event.routine.agentId)
        } else {
            model.mainSheet = .routine(id: event.routine.id)
        }
    }
}

private struct RoutinePill: View {
    @Environment(AppModel.self) private var model
    let routine: Routine
    let running: Bool
    @State private var hovering = false

    var body: some View {
        let agent = model.agent(id: routine.agentId)
        Button {
            model.mainSheet = .routine(id: routine.id)
        } label: {
            HStack(spacing: 8) {
                if let agent {
                    AgentAvatar(emoji: agent.avatar, color: agent.color, size: 20, spaceColor: model.spaceColor(for: agent))
                }
                Text(routine.name).font(.system(size: 13)).foregroundStyle(Theme.text).lineLimit(1)
                Text(routine.active ? RoutineText.frequency(routine, calendar: model.scheduleCalendar)
                                    : String(localized: "Off"))
                    .font(.system(size: 12)).foregroundStyle(Theme.muted).lineLimit(1)
                if running { CBStatusDot(status: .working, size: 7) }
            }
            .padding(.leading, 5)
            .padding(.trailing, 12)
            .padding(.vertical, 5)
            .background(Capsule().fill(hovering ? Theme.cardRaised : Theme.card))
            .overlay(Capsule().strokeBorder(Theme.line))
            .opacity(routine.active ? 1 : 0.6)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .onHover { hovering = $0 }
        .accessibilityLabel("\(routine.name), \(RoutineText.frequency(routine, calendar: model.scheduleCalendar))")
        .accessibilityHint("Edit Routine")
    }
}

/// Shown over an empty calendar.
private struct ScheduleEmptyOverlay: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        ZStack {
            Theme.ground.opacity(0.72)
            VStack(spacing: 14) {
                BrandMark(size: 56).accessibilityHidden(true)
                VStack(spacing: 2) {
                    Text("Set it once.")
                    Text("Wake up to it done.").foregroundStyle(Theme.accentText)
                }
                .font(.system(size: 28, weight: .bold))
                .tracking(-0.5)
                .multilineTextAlignment(.center)
                Text("A routine gives an agent the same job on a schedule: a morning brief, a weekly report, a check every hour. Its notes land on this calendar.")
                    .font(.system(size: 13)).foregroundStyle(Theme.muted)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 380)
                    .fixedSize(horizontal: false, vertical: true)
                Button {
                    model.mainSheet = .routine(id: nil)
                } label: {
                    Label("Create Routine", systemImage: "plus")
                }
                .buttonStyle(.cbPrimary)
                .padding(.top, 4)
            }
            .padding(32)
            .background(RoundedRectangle(cornerRadius: Theme.sheetRadius, style: .continuous).fill(Theme.panel))
            .overlay(RoundedRectangle(cornerRadius: Theme.sheetRadius, style: .continuous).strokeBorder(Theme.lineStrong))
            .shadow(color: .black.opacity(0.4), radius: 24, y: 12)
        }
        .clipShape(RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
    }
}

/// The handwritten accent font for routine notes (DESIGN.md › Tokens).
enum Handwriting {
    static let name: String = ["Bradley Hand", "Marker Felt"].first { NSFont(name: $0, size: 13) != nil } ?? "Bradley Hand"

    static func font(size: CGFloat) -> Font { .custom(name, size: size) }

    static let color = Color.dynamic(dark: 0x5EEAD4, light: 0x0F8F80)
}

/// Words for routine schedules.
enum RoutineText {
    /// "7:00 AM" (or "07:00" in a 24-hour locale) for a moment, in the schedule's time zone.
    static func time(_ ms: Int64, calendar: Calendar) -> String {
        let formatter = DateFormatter()
        formatter.timeZone = calendar.timeZone
        formatter.timeStyle = .short
        formatter.dateStyle = .none
        return formatter.string(from: Date(timeIntervalSince1970: TimeInterval(ms) / 1000))
    }

    /// An "HH:mm" time of day in the person's time format.
    static func clock(_ time: String, calendar: Calendar) -> String {
        let (hour, minute) = RoutineSchedule(time: time).hourMinute
        var components = DateComponents()
        components.hour = hour
        components.minute = minute
        components.year = 2026
        components.month = 1
        components.day = 15
        guard let date = calendar.date(from: components) else { return time }
        return Self.time(Int64(date.timeIntervalSince1970 * 1000), calendar: calendar)
    }

    static func weekdayName(_ index: Int) -> String {
        let symbols = Calendar.current.weekdaySymbols
        return symbols[((index % 7) + 7) % 7]
    }

    static func ordinal(_ n: Int) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .ordinal
        return formatter.string(from: NSNumber(value: n)) ?? "\(n)"
    }

    /// "weekdays · 7:00 AM", "every Monday · 5:30 PM", "every hour at :15".
    static func frequency(_ routine: Routine, calendar: Calendar) -> String {
        let clock = clock(routine.time, calendar: calendar)
        switch routine.freq {
        case .hourly:
            let minute = RoutineSchedule(time: routine.time).hourMinute.minute
            return String(localized: "every hour at :\(String(format: "%02d", minute))")
        case .daily: return String(localized: "every day · \(clock)")
        case .weekdays: return String(localized: "weekdays · \(clock)")
        case .weekly: return String(localized: "every \(weekdayName(routine.weekday ?? 1)) · \(clock)")
        case .monthly: return String(localized: "monthly on the \(ordinal(routine.monthday ?? 1)) · \(clock)")
        }
    }
}
