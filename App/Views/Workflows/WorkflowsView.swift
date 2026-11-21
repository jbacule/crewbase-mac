import CrewbaseCore
import SwiftUI

/// Workflows (PRD 7.7): the list of workflows, or the open workflow's editor.
struct WorkflowsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let editor = model.workflowEditor {
            WorkflowEditorView(editor: editor)
        } else {
            WorkflowListView()
        }
    }
}

private struct WorkflowListView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let items = model.filteredWorkflows
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .center, spacing: 10) {
                    Text("Workflows").font(.system(size: 22, weight: .semibold)).accessibilityAddTraits(.isHeader)
                    Spacer()
                    CBSelect(label: String(localized: "Space"),
                             selection: Binding(get: { model.workflowsSpaceFilter.rawValue },
                                                set: { model.workflowsSpaceFilter = SpaceFilter(rawValue: $0) }),
                             options: model.spaceFilterOptions, width: 180)
                    Button {
                        model.createWorkflow()
                    } label: {
                        Label("New Workflow", systemImage: "plus")
                    }
                    .buttonStyle(.cbPrimary)
                }
                .padding(.top, 36)
                Text("Chain a trigger, model calls, agents, conditions and approvals. Each step passes its text to the next.")
                    .font(.system(size: 14)).foregroundStyle(Theme.muted)
                    .padding(.top, 6)
                    .padding(.bottom, 22)
                if items.isEmpty {
                    emptyState(filtered: !model.workflows.isEmpty)
                } else {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 270, maximum: 420), spacing: 12)], spacing: 12) {
                        ForEach(items) { summary in
                            WorkflowCard(summary: summary)
                        }
                    }
                }
            }
            .frame(maxWidth: 980, alignment: .leading)
            .padding(.horizontal, 28)
            .padding(.bottom, 40)
            .frame(maxWidth: .infinity)
        }
    }

    private func emptyState(filtered: Bool) -> some View {
        VStack(spacing: 10) {
            BrandMark(size: 48).opacity(0.55).accessibilityHidden(true)
            Text(filtered ? "No Workflows in This Space" : "No Workflows Yet").font(.system(size: 15, weight: .semibold))
            Text(filtered ? "Pick another space, or create a workflow here."
                          : "Create one and start with a trigger: run it yourself, on a schedule, or from a webhook.")
                .font(.system(size: 13)).foregroundStyle(Theme.muted)
                .multilineTextAlignment(.center)
            Button {
                model.createWorkflow()
            } label: {
                Label("New Workflow", systemImage: "plus")
            }
            .buttonStyle(.cb(.secondary, .small))
            .padding(.top, 4)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 60)
    }
}

private struct WorkflowCard: View {
    @Environment(AppModel.self) private var model
    let summary: WorkflowSummary
    @State private var hovering = false

    var body: some View {
        let workflow = summary.workflow
        let space = model.space(id: workflow.spaceId)
        let waiting = model.waitingApprovals.filter { $0.workflowId == workflow.id }.count
        Button {
            model.openWorkflow(workflow, showRuns: waiting > 0)
        } label: {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    Image(systemName: Area.workflows.symbol)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Theme.accentText)
                        .frame(width: 32, height: 32)
                        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Theme.accent.opacity(0.13)))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(workflow.name).font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.text).lineLimit(1)
                        Text("Edited \(RelativeTime.string(fromMillis: workflow.updatedAt)) · \(stepsText(workflow))")
                            .font(.system(size: 12)).foregroundStyle(Theme.faint).lineLimit(1)
                    }
                    Spacer(minLength: 34)
                }
                HStack(spacing: 6) {
                    if let space {
                        CBChip {
                            Circle().fill(Color(hexString: space.color)).frame(width: 7, height: 7)
                            Text(space.name).lineLimit(1)
                        }
                    }
                    if waiting > 0 {
                        CBBadge(text: String(localized: "Needs Approval"), tone: .neutral)
                            .foregroundStyle(Theme.waiting)
                    }
                    if summary.paused, workflow.graph.schedule != nil {
                        CBBadge(text: String(localized: "Paused"))
                    }
                }
                CBDivider()
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 7) {
                        if let status = summary.lastRunStatus {
                            CBStatusDot(status: WorkflowStatusStyle.dot(status), size: 8)
                            Text("Last run: \(status.label)").font(.system(size: 12.5)).foregroundStyle(Theme.text)
                            if let at = summary.lastRunAt {
                                Text(RelativeTime.string(fromMillis: at)).font(.system(size: 12)).foregroundStyle(Theme.faint)
                            }
                        } else {
                            CBStatusDot(status: .idle, size: 8)
                            Text("Never run").font(.system(size: 12.5)).foregroundStyle(Theme.muted)
                        }
                    }
                    HStack(spacing: 7) {
                        Image(systemName: triggerSymbol(workflow)).font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(Theme.faint).frame(width: 8)
                        Text(triggerText(workflow)).font(.system(size: 12)).foregroundStyle(Theme.muted).lineLimit(1)
                    }
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous).fill(Theme.card))
            .overlay(RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous)
                .strokeBorder(hovering ? Theme.lineStrong : Theme.line))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .onHover { hovering = $0 }
        .overlay(alignment: .topTrailing) {
            Button {
                model.mainSheet = .deleteWorkflow(workflow.id)
            } label: {
                Image(systemName: "trash")
            }
            .buttonStyle(CBIconButtonStyle(size: 28))
            .accessibilityLabel("Delete \(workflow.name)")
            .padding(10)
            .opacity(hovering ? 1 : 0.0001)
        }
        .accessibilityElement(children: .contain)
    }

    private func stepsText(_ workflow: Workflow) -> String {
        let count = workflow.graph.nodes.count
        return count == 1 ? String(localized: "1 step") : String(localized: "\(count) steps")
    }

    private func triggerSymbol(_ workflow: Workflow) -> String {
        switch workflow.graph.trigger?.data.kind {
        case .schedule: "calendar"
        case .webhook: "link"
        case .manual: "play.fill"
        case nil: "bolt.slash"
        }
    }

    private func triggerText(_ workflow: Workflow) -> String {
        guard let trigger = workflow.graph.trigger else { return String(localized: "No trigger yet") }
        switch trigger.data.kind ?? .manual {
        case .manual: return String(localized: "Runs when you click Run")
        case .webhook: return String(localized: "Runs on webhook calls")
        case .schedule:
            if summary.paused { return String(localized: "Scheduled · paused (space archived)") }
            guard let next = workflow.nextRun else { return WorkflowNode.scheduleSummary(trigger.data.schedule) }
            return String(localized: "Next run \(WorkflowFormat.when(next, calendar: model.scheduleCalendar))")
        }
    }
}
