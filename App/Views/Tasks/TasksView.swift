import CrewbaseCore
import SwiftUI

/// Tasks (PRD 7.5): hand a job to an agent, then find the answer waiting here.
struct TasksView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                HStack {
                    Spacer()
                    CBSelect(label: String(localized: "Space"),
                             selection: Binding(get: { model.tasksSpaceFilter.rawValue },
                                                set: { model.tasksSpaceFilter = SpaceFilter(rawValue: $0) }),
                             options: model.spaceFilterOptions, width: 180)
                }
                .padding(.top, 16)
                VStack(spacing: 8) {
                    Text("Hand off the work.")
                        .font(.system(size: 34, weight: .bold))
                        .tracking(-0.68)
                        .accessibilityAddTraits(.isHeader)
                    Text("Agents work side by side. Each answer waits here for you.")
                        .font(.system(size: 14))
                        .foregroundStyle(Theme.muted)
                }
                .padding(.top, 26)
                .padding(.bottom, 26)
                TaskBox()
                TaskGroupsList()
                    .padding(.top, 8)
            }
            .frame(maxWidth: 780)
            .padding(.horizontal, 28)
            .padding(.bottom, 40)
            .frame(maxWidth: .infinity)
        }
        .scrollIndicators(.automatic)
    }
}

/// The agent picker, the "What do you want done?" field and the send button.
private struct TaskBox: View {
    @Environment(AppModel.self) private var model
    @State private var text = ""
    @State private var agentId: String?
    @State private var pickerOpen = false
    @State private var error: String?
    @FocusState private var focused: Bool

    var body: some View {
        let agents = model.agents(in: model.tasksSpaceFilter)
        let agent = agents.first { $0.id == agentId } ?? agents.first { $0.id == model.selectedAgentId } ?? agents.first
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Button {
                    pickerOpen.toggle()
                } label: {
                    HStack(spacing: 6) {
                        if let agent {
                            AgentAvatar(emoji: agent.avatar, color: agent.color, size: 20,
                                        spaceColor: model.spaceColor(for: agent))
                            Text(agent.name).font(.system(size: 13, weight: .medium)).lineLimit(1)
                        } else {
                            Text("No Agents").font(.system(size: 13)).foregroundStyle(Theme.muted)
                        }
                        Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(Theme.muted)
                    }
                    .padding(.horizontal, 10)
                    .frame(height: 32)
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.cardRaised))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .focusEffectDisabled()
                .disabled(agents.isEmpty)
                .accessibilityLabel("Agent")
                .accessibilityValue(agent?.name ?? "")
                .cbPopover(isPresented: $pickerOpen) {
                    AgentPickerMenu(agents: agents, selected: agent?.id) { agentId = $0 }
                }
                TextField("", text: $text, prompt: Text("What do you want done?").foregroundStyle(Theme.faint))
                    .textFieldStyle(.plain)
                    .font(.system(size: 14))
                    .focused($focused)
                    .focusEffectDisabled()
                    .onSubmit { start(agent) }
                    .accessibilityLabel("Task")
                Button {
                    start(agent)
                } label: {
                    Image(systemName: "arrow.up")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(Theme.accentInk)
                        .frame(width: 34, height: 34)
                        .background(Circle().fill(Theme.accent))
                }
                .buttonStyle(.plain)
                .focusEffectDisabled()
                .opacity(canStart(agent) ? 1 : 0.45)
                .disabled(!canStart(agent))
                .accessibilityLabel("Start Task")
            }
            .padding(7)
            .padding(.leading, 1)
            .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Theme.card))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(focused ? Theme.accent : Theme.lineStrong))
            if let error {
                Text(error).font(.system(size: 12)).foregroundStyle(Theme.error).padding(.leading, 8)
            }
        }
        .onAppear { focused = true }
    }

    private func canStart(_ agent: Agent?) -> Bool {
        agent != nil && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func start(_ agent: Agent?) {
        guard let agent, canStart(agent) else { return }
        error = nil
        if model.startTask(agentId: agent.id, prompt: text) != nil {
            text = ""
        } else {
            error = model.sendError ?? String(localized: "The task couldn't be started.")
        }
    }
}

/// A menu of agents with avatars.
struct AgentPickerMenu: View {
    let agents: [Agent]
    let selected: String?
    let pick: (String) -> Void
    @Environment(AppModel.self) private var model

    var body: some View {
        CBMenu(width: 240) {
            CBMenuGroupLabel(String(localized: "Agent"))
            ForEach(agents) { agent in
                AgentMenuRow(agent: agent, spaceName: model.space(for: agent)?.name, checked: agent.id == selected) {
                    pick(agent.id)
                }
            }
        }
    }
}

private struct AgentMenuRow: View {
    let agent: Agent
    let spaceName: String?
    let checked: Bool
    let action: () -> Void
    @Environment(\.cbDismissPopover) private var dismiss
    @State private var hovering = false

    var body: some View {
        Button {
            dismiss()
            action()
        } label: {
            HStack(spacing: 8) {
                AgentAvatar(emoji: agent.avatar, color: agent.color, size: 20)
                VStack(alignment: .leading, spacing: 0) {
                    Text(agent.name).font(.system(size: 13)).foregroundStyle(Theme.text).lineLimit(1)
                    Text(spaceName ?? String(localized: "Personal")).font(.system(size: 11)).foregroundStyle(Theme.faint)
                }
                Spacer(minLength: 8)
                if checked {
                    Image(systemName: "checkmark").font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.accentText)
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(hovering ? Theme.cardRaised : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .onHover { hovering = $0 }
        .accessibilityAddTraits(checked ? .isSelected : [])
    }
}

private struct TaskGroupsList: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let groups = TaskGroup.grouped(model.filteredTasks)
        if groups.isEmpty {
            BrandEmptyState(title: String(localized: "No Tasks Yet"),
                            message: String(localized: "Give an agent a job above. It works in the background, and the answer waits here."),
                            markSize: 44)
                .padding(.top, 40)
        } else {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(groups, id: \.group) { entry in
                    HStack(spacing: 6) {
                        CBSectionLabel(entry.group.title)
                        Text("\(entry.tasks.count)").font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.faint)
                    }
                    .padding(.top, 18)
                    .padding(.bottom, 8)
                    .padding(.leading, 12)
                    ForEach(entry.tasks) { task in
                        TaskRow(task: task)
                    }
                }
            }
        }
    }
}

extension TaskGroup {
    var title: String {
        switch self {
        case .needsYou: String(localized: "Needs You")
        case .working: String(localized: "Working")
        case .waiting: String(localized: "Waiting")
        case .failedOrStopped: String(localized: "Failed or Stopped")
        case .done: String(localized: "Done")
        }
    }
}

private struct TaskRow: View {
    @Environment(AppModel.self) private var model
    let task: TaskRecord
    @State private var hovering = false

    var body: some View {
        let agent = model.agent(id: task.agentId)
        HStack(spacing: 12) {
            Button {
                model.openTask(task)
            } label: {
                HStack(spacing: 12) {
                    CBStatusDot(status: dot)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(task.prompt.replacingOccurrences(of: "\n", with: " "))
                            .font(.system(size: 14)).foregroundStyle(Theme.text).lineLimit(1)
                        Text(summary).font(.system(size: 12.5)).foregroundStyle(Theme.muted).lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    Text(meta).font(.system(size: 12)).foregroundStyle(metaColor).lineLimit(1)
                    if let agent {
                        AgentAvatar(emoji: agent.avatar, color: agent.color, size: 24, spaceColor: model.spaceColor(for: agent))
                            .help(agent.name)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .focusEffectDisabled()
            .accessibilityLabel("\(task.prompt). \(summary). \(agent?.name ?? "")")
            .accessibilityHint("Opens the chat")
            Button {
                model.removeTask(task)
            } label: {
                Image(systemName: "xmark").font(.system(size: 11, weight: .semibold))
            }
            .buttonStyle(CBIconButtonStyle(size: 26))
            .opacity(hovering ? 1 : 0)
            .help(task.status.isActive ? "Stop and Remove" : "Remove")
            .accessibilityLabel(task.status.isActive ? "Stop and Remove Task" : "Remove Task")
        }
        .padding(.leading, 12)
        .padding(.trailing, 6)
        .padding(.vertical, 9)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous)
            .fill(hovering ? Theme.cardRaised : (task.status == .needsYou ? Theme.pane : .clear)))
        .onHover { hovering = $0 }
    }

    private var dot: CBStatusDot.Status {
        switch task.status {
        case .needsYou: .done
        case .working: .working
        case .waiting: .waiting
        case .failed: .error
        case .stopped, .done: .idle
        }
    }

    private var summary: String {
        if !task.summary.isEmpty { return task.summary }
        switch task.status {
        case .waiting: return String(localized: "Starts when a run slot is free")
        case .working: return String(localized: "Working on it…")
        case .stopped: return String(localized: "Stopped")
        case .failed: return String(localized: "The run failed")
        default: return String(localized: "No reply text")
        }
    }

    private var meta: String {
        switch task.status {
        case .working: String(localized: "Working…")
        case .waiting: String(localized: "Queued")
        default: Self.time(task.updatedAt)
        }
    }

    private var metaColor: Color {
        switch task.status {
        case .needsYou: Theme.accentText
        case .working: Theme.working
        case .failed: Theme.error
        default: Theme.faint
        }
    }

    /// "4m" today, "Yesterday", then "Nov 18".
    static func time(_ ms: Int64) -> String {
        let date = Date(timeIntervalSince1970: TimeInterval(ms) / 1000)
        let calendar = Calendar.current
        if calendar.isDateInToday(date) { return RelativeTime.string(fromMillis: ms) }
        if calendar.isDateInYesterday(date) { return String(localized: "Yesterday") }
        return date.formatted(.dateTime.month(.abbreviated).day())
    }
}
