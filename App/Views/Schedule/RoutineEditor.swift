import CrewbaseCore
import SwiftUI

/// The Create Routine / edit routine sheet (PRD 7.6).
struct RoutineEditorSheet: View {
    @Environment(AppModel.self) private var model
    let routineId: String?
    @State private var draft = Routine(agentId: "", name: "", instruction: "")
    @State private var loaded = false
    @State private var runs: [RoutineRun] = []
    @State private var error: String?

    private var isNew: Bool { routineId == nil }

    var body: some View {
        CBSheetPanel(title: isNew ? String(localized: "Create Routine") : String(localized: "Edit Routine"), width: 560,
                     close: close) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) { form }
                    .padding(.trailing, 4)
            }
            .frame(maxHeight: 560)
            .fixedSize(horizontal: false, vertical: true)
        } footer: {
            if !isNew {
                Button("Delete…") { model.mainSheet = .deleteRoutine(draft.id) }
                    .buttonStyle(.cb(.danger, .small))
                Button {
                    testRun()
                } label: {
                    Label(model.runningRoutineIds.contains(draft.id) ? "Running…" : "Test Run", systemImage: "play.fill")
                }
                .buttonStyle(.cb(.secondary, .small))
                .disabled(!isValid || model.runningRoutineIds.contains(draft.id))
                Spacer().frame(width: 12)
            }
            Button("Cancel", action: close).buttonStyle(.cbGhost)
            Button(isNew ? "Create Routine" : "Save") { save(thenClose: true) }
                .buttonStyle(.cbPrimary)
                .disabled(!isValid)
                .keyboardShortcut(.defaultAction)
        }
        .onAppear(perform: load)
        .task(id: routineId) {
            guard let routineId, let db = model.database else { return }
            do {
                for try await value in db.observeRoutineRuns(routineId: routineId, limit: 6) { runs = value }
            } catch {
                log.error("Routine runs observation failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    @ViewBuilder private var form: some View {
        let calendar = model.scheduleCalendar
        HStack(alignment: .top, spacing: 12) {
            CBFieldLabel(title: String(localized: "Name")) {
                CBTextField(placeholder: String(localized: "e.g. Morning Brief"), text: $draft.name)
            }
            CBFieldLabel(title: String(localized: "Agent")) {
                CBSelect(label: String(localized: "Agent"), selection: $draft.agentId,
                         options: model.visibleAgents.map { ($0.id, $0.agent.name) }, width: 200)
            }
        }
        HStack(alignment: .top, spacing: 12) {
            CBFieldLabel(title: String(localized: "Frequency")) {
                CBSelect(label: String(localized: "Frequency"), selection: $draft.freq,
                         options: RoutineFrequency.allCases.map { ($0, $0.title) }, width: 170)
            }
            if draft.freq == .weekly {
                CBFieldLabel(title: String(localized: "Weekday")) {
                    CBSelect(label: String(localized: "Weekday"),
                             selection: Binding(get: { draft.weekday ?? 1 }, set: { draft.weekday = $0 }),
                             options: (0..<7).map { ($0, RoutineText.weekdayName($0)) }, width: 150)
                }
            }
            if draft.freq == .monthly {
                CBFieldLabel(title: String(localized: "Day")) {
                    CBSelect(label: String(localized: "Day of the Month"),
                             selection: Binding(get: { draft.monthday ?? 1 }, set: { draft.monthday = $0 }),
                             options: (1...RoutineSchedule.maxMonthday).map { ($0, RoutineText.ordinal($0)) }, width: 110)
                }
            }
            CBFieldLabel(title: draft.freq == .hourly ? String(localized: "Minute") : String(localized: "Time")) {
                TimeFields(time: $draft.time, minuteOnly: draft.freq == .hourly)
            }
            Spacer(minLength: 0)
        }
        CBFieldLabel(title: String(localized: "Instruction")) {
            CBTextEditor(placeholder: String(localized: "What should the agent do each time? e.g. Summarize my unread email and today's meetings."),
                         text: $draft.instruction, minHeight: 90, maxHeight: 200)
        }
        CBCard {
            CBSettingsRow(title: String(localized: "Stay Silent When Nothing's New"),
                          subtitle: String(localized: "The agent may reply \(RoutineRunOutcome.silentToken) and the run is noted as “Nothing to report.”")) {
                Toggle(String(localized: "Stay Silent When Nothing's New"), isOn: $draft.silentToken)
                    .toggleStyle(.cb).labelsHidden()
            }
            CBDivider()
            CBSettingsRow(title: String(localized: "Active"),
                          subtitle: activeSubtitle(calendar: calendar)) {
                Toggle(String(localized: "Active"), isOn: $draft.active).toggleStyle(.cb).labelsHidden()
            }
        }
        if let error {
            Text(error).font(.system(size: 12)).foregroundStyle(Theme.error)
        }
        if !isNew {
            CBSectionLabel(String(localized: "Last Runs"), narrow: true).padding(.top, 4)
            if runs.isEmpty {
                Text("No runs yet. Test Run sends the instruction now without changing the schedule.")
                    .font(.system(size: 12.5)).foregroundStyle(Theme.muted)
            } else {
                CBCard {
                    ForEach(Array(runs.enumerated()), id: \.element.id) { index, run in
                        if index > 0 { CBDivider() }
                        RunRow(run: run, agentId: draft.agentId, calendar: calendar)
                    }
                }
            }
        }
    }

    private func activeSubtitle(calendar: Calendar) -> String {
        guard draft.active else { return String(localized: "Paused. It won't run until you turn it back on.") }
        let next = draft.schedule.nextRun(after: nowMillis(), calendar: calendar)
        guard let next else { return String(localized: "Runs on schedule while Crewbase is open.") }
        let date = Date(timeIntervalSince1970: TimeInterval(next) / 1000)
        let formatted = date.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened, timeZone: calendar.timeZone))
        return String(localized: "Next run \(formatted). Runs while Crewbase is open, even with the window closed.")
    }

    private var isValid: Bool {
        !draft.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !draft.instruction.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && model.agent(id: draft.agentId) != nil
    }

    private func load() {
        guard !loaded else { return }
        loaded = true
        if let routineId, let routine = try? model.database?.routine(id: routineId) {
            draft = routine
        } else {
            let agents = model.agents(in: model.scheduleSpaceFilter)
            let agentId = model.scheduleAgentId ?? (agents.contains { $0.id == model.selectedAgentId } ? model.selectedAgentId : nil)
            draft.agentId = agentId ?? agents.first?.id ?? model.visibleAgents.first?.id ?? ""
            draft.weekday = 1
            draft.monthday = 1
        }
    }

    @discardableResult
    private func save(thenClose: Bool) -> Routine? {
        var next = draft
        next.name = next.name.trimmingCharacters(in: .whitespacesAndNewlines)
        next.instruction = next.instruction.trimmingCharacters(in: .whitespacesAndNewlines)
        if next.freq != .weekly { next.weekday = next.weekday ?? 1 }
        guard let saved = model.saveRoutine(next, isNew: isNew) else {
            error = model.sendError ?? String(localized: "The routine couldn't be saved.")
            return nil
        }
        draft = saved
        if thenClose { close() }
        return saved
    }

    /// Saves, then runs the routine once now. A new routine is created first and the sheet switches to it.
    private func testRun() {
        guard let saved = save(thenClose: false) else { return }
        if isNew { model.mainSheet = .routine(id: saved.id) }
        model.runRoutine(id: saved.id)
    }

    private func close() { model.mainSheet = nil }
}

/// Hour and minute pickers for an "HH:mm" time; only the minute for hourly routines.
private struct TimeFields: View {
    @Binding var time: String
    let minuteOnly: Bool

    var body: some View {
        let (hour, minute) = RoutineSchedule(time: time).hourMinute
        HStack(spacing: 4) {
            if !minuteOnly {
                CBSelect(label: String(localized: "Hour"),
                         selection: Binding(get: { hour }, set: { time = Self.format($0, minute) }),
                         options: (0..<24).map { ($0, String(format: "%02d", $0)) }, width: 72)
                Text(":").foregroundStyle(Theme.muted)
            }
            CBSelect(label: String(localized: "Minute"),
                     selection: Binding(get: { minute }, set: { time = Self.format(hour, $0) }),
                     options: minuteOptions(current: minute).map { ($0, minuteOnly ? String(format: ":%02d", $0) : String(format: "%02d", $0)) },
                     width: 72)
        }
    }

    /// Every five minutes, plus the current minute when it's in between.
    private func minuteOptions(current: Int) -> [Int] {
        Array(Set(stride(from: 0, to: 60, by: 5)).union([current])).sorted()
    }

    static func format(_ hour: Int, _ minute: Int) -> String { String(format: "%02d:%02d", hour, minute) }
}

private struct RunRow: View {
    @Environment(AppModel.self) private var model
    let run: RoutineRun
    let agentId: String
    let calendar: Calendar
    @State private var hovering = false

    var body: some View {
        Button {
            guard let threadId = run.threadId else { return }
            model.mainSheet = nil
            model.openThread(threadId, agentId: agentId)
        } label: {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: symbol).font(.system(size: 11, weight: .bold)).foregroundStyle(color)
                    .frame(width: 16, height: 18)
                VStack(alignment: .leading, spacing: 2) {
                    Text(Date(timeIntervalSince1970: TimeInterval(run.at) / 1000)
                        .formatted(Date.FormatStyle(date: .abbreviated, time: .shortened, timeZone: calendar.timeZone)))
                        .font(.system(size: 12)).foregroundStyle(Theme.muted)
                    Text(run.status == .running ? String(localized: "working on it…") : (run.note ?? ""))
                        .font(Handwriting.font(size: 14))
                        .foregroundStyle(run.status == .error ? Theme.error : Handwriting.color)
                        .lineLimit(2)
                }
                Spacer(minLength: 6)
                Image(systemName: "arrow.up.right").font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(hovering ? Theme.text : Theme.faint)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(hovering ? Theme.cardRaised : .clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .onHover { hovering = $0 }
        .disabled(run.threadId == nil)
        .help("Open Chat")
        .accessibilityLabel("\(run.status.rawValue): \(run.note ?? "")")
    }

    private var symbol: String {
        switch run.status {
        case .done, .silent: "checkmark"
        case .running: "ellipsis"
        case .error: "exclamationmark.triangle"
        }
    }

    private var color: Color {
        switch run.status {
        case .done: Theme.accent
        case .silent: Theme.muted
        case .running: Theme.working
        case .error: Theme.error
        }
    }
}

/// Confirms deleting a routine and its run history.
struct DeleteRoutineSheet: View {
    @Environment(AppModel.self) private var model
    let routineId: String

    var body: some View {
        let routine = model.routines.first { $0.id == routineId }?.routine
        CBSheetPanel(title: String(localized: "Delete Routine"), width: 420,
                     close: { model.mainSheet = .routine(id: routineId) }) {
            Text("Delete “\(routine?.name ?? String(localized: "this routine"))”?").font(.system(size: 14, weight: .medium))
            Text("Its schedule and calendar notes are removed. Chats from past runs stay with the agent.")
                .font(.system(size: 12.5)).foregroundStyle(Theme.muted)
                .fixedSize(horizontal: false, vertical: true)
        } footer: {
            Button("Cancel") { model.mainSheet = .routine(id: routineId) }.buttonStyle(.cbGhost)
            Button("Delete Routine") {
                model.deleteRoutine(id: routineId)
                model.mainSheet = nil
            }
            .buttonStyle(.cbDanger)
        }
    }
}

extension RoutineFrequency {
    var title: String {
        switch self {
        case .hourly: String(localized: "Every Hour")
        case .daily: String(localized: "Every Day")
        case .weekdays: String(localized: "Weekdays")
        case .weekly: String(localized: "Every Week")
        case .monthly: String(localized: "Every Month")
        }
    }
}
