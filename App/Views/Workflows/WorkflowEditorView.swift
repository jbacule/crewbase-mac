import AppKit
import CrewbaseCore
import SwiftUI

/// The workflow editor: header, canvas with a floating toolbar, and the inspector or runs panel.
struct WorkflowEditorView: View {
    @Environment(AppModel.self) private var model
    @Bindable var editor: WorkflowEditor

    var body: some View {
        VStack(spacing: 0) {
            WorkflowHeader(editor: editor)
            Rectangle().fill(Theme.line).frame(height: 1)
            HStack(spacing: 0) {
                ZStack(alignment: .bottom) {
                    WorkflowCanvas(editor: editor)
                    WorkflowToolbar(editor: editor).padding(.bottom, 16)
                }
                if editor.showRuns {
                    Rectangle().fill(Theme.line).frame(width: 1)
                    WorkflowRunsPanel(editor: editor).frame(width: 320)
                } else if let node = editor.selectedNode {
                    Rectangle().fill(Theme.line).frame(width: 1)
                    WorkflowInspector(editor: editor, node: node).frame(width: 300)
                        .id(node.id)
                }
            }
        }
        .onDisappear { editor.flush() }
    }
}

// MARK: - Header

private struct WorkflowHeader: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(AppModel.self) private var model
    @Bindable var editor: WorkflowEditor
    @FocusState private var nameFocused: Bool

    var body: some View {
        HStack(spacing: 10) {
            Button {
                model.closeWorkflow()
            } label: {
                Image(systemName: "chevron.left")
            }
            .buttonStyle(.cbIcon)
            .accessibilityLabel("All Workflows")
            .help("All Workflows")
            TextField("", text: $editor.name, prompt: Text("Workflow Name").foregroundStyle(Theme.faint))
                .textFieldStyle(.plain)
                .font(.system(size: 16, weight: .semibold))
                .focused($nameFocused)
                .focusEffectDisabled()
                .frame(minWidth: 120, maxWidth: 320)
                .fixedSize(horizontal: true, vertical: false)
                .onSubmit { nameFocused = false }
                .accessibilityLabel("Workflow Name")
            SpaceChip(editor: editor)
            if let schedule = editor.graph.schedule {
                ScheduleChip(schedule: schedule, workflowId: editor.workflowId)
            } else if editor.graph.hasWebhookTrigger {
                CBChip {
                    Image(systemName: "link").font(.system(size: 10, weight: .semibold)).foregroundStyle(Theme.muted)
                    Text("Webhook").foregroundStyle(Theme.muted)
                }
            }
            Spacer(minLength: 12)
            if let error = editor.error {
                Text(error).font(.system(size: 12)).foregroundStyle(Theme.error).lineLimit(1)
                    .transition(.opacity)
            }
            Button {
                editor.showRuns.toggle()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "clock.arrow.circlepath").font(.system(size: 12))
                    Text("Runs")
                    let waiting = editor.runs.filter { $0.status == .waitingApproval }.count
                    if waiting > 0 {
                        Text("\(waiting)").font(.system(size: 10, weight: .bold)).foregroundStyle(Theme.accentInk)
                            .padding(.horizontal, 5).padding(.vertical, 1)
                            .background(Capsule().fill(Theme.waiting))
                    }
                }
            }
            .buttonStyle(.cb(.secondary, .small, selected: editor.showRuns))
            .accessibilityLabel("Runs")
            Button {
                editor.run()
            } label: {
                Label("Run Workflow", systemImage: "play.fill")
            }
            .buttonStyle(.cb(.primary, .small))
            .disabled(editor.graph.trigger == nil)
            .keyboardShortcut("r", modifiers: .command)
        }
        .padding(.leading, 14)
        .padding(.trailing, 16)
        .frame(height: 56)
        .background(Theme.pane)
        .animation(Theme.motion(reduceMotion), value: editor.error)
    }
}

/// The workflow's optional space, for filtering.
private struct SpaceChip: View {
    @Environment(AppModel.self) private var model
    let editor: WorkflowEditor

    var body: some View {
        let space = model.space(id: editor.spaceId)
        CBMenuButton(accessibilityLabel: String(localized: "Space")) {
            CBChip {
                Circle().fill(space.map { Color(hexString: $0.color) } ?? Theme.idle).frame(width: 7, height: 7)
                Text(space?.name ?? String(localized: "No Space")).foregroundStyle(space == nil ? Theme.muted : Theme.text)
                Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold)).foregroundStyle(Theme.faint)
            }
        } menu: {
            CBMenu(width: 220) {
                CBMenuGroupLabel(String(localized: "Space"))
                CBMenuRow(title: String(localized: "No Space"), checked: editor.spaceId == nil) { editor.setSpace(nil) }
                ForEach(model.activeSpaces) { space in
                    CBMenuRow(title: space.name, checked: editor.spaceId == space.id) { editor.setSpace(space.id) }
                }
            }
        }
    }
}

private struct ScheduleChip: View {
    @Environment(AppModel.self) private var model
    let schedule: RoutineSchedule
    let workflowId: String

    var body: some View {
        let summary = model.workflows.first { $0.id == workflowId }
        CBChip {
            Image(systemName: "calendar").font(.system(size: 10, weight: .semibold)).foregroundStyle(Theme.muted)
            Text(WorkflowNode.scheduleSummary(schedule))
            if summary?.paused == true {
                Text("· Paused").foregroundStyle(Theme.waiting)
            } else if let next = summary?.workflow.nextRun {
                Text("· Next \(WorkflowFormat.when(next, calendar: model.scheduleCalendar))").foregroundStyle(Theme.muted)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

enum WorkflowFormat {
    static func when(_ ms: Int64, calendar: Calendar) -> String {
        let date = Date(timeIntervalSince1970: TimeInterval(ms) / 1000)
        var style = Date.FormatStyle(date: .omitted, time: .shortened, timeZone: calendar.timeZone)
        if !calendar.isDate(date, inSameDayAs: Date()) {
            style = Date.FormatStyle(timeZone: calendar.timeZone).weekday(.abbreviated).month(.abbreviated).day()
                .hour().minute()
        }
        return date.formatted(style)
    }
}

// MARK: - Floating toolbar

private struct WorkflowToolbar: View {
    @Bindable var editor: WorkflowEditor
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 4) {
            Button {
                editor.addMenuOpen.toggle()
            } label: {
                Label("Add Node", systemImage: "plus")
            }
            .buttonStyle(.cb(.primary, .small))
            .cbPopover(isPresented: $editor.addMenuOpen, edge: .above) {
                AddNodeMenu(editor: editor)
            }
            Rectangle().fill(Theme.line).frame(width: 1, height: 20).padding(.horizontal, 4)
            Button(action: editor.zoomOut) { Image(systemName: "minus") }
                .buttonStyle(CBIconButtonStyle(size: 28))
                .accessibilityLabel("Zoom Out")
                .help("Zoom Out (⌘-)")
            Button {
                editor.setZoom(1)
            } label: {
                Text("\(Int((editor.zoom * 100).rounded()))%")
                    .font(.system(size: 12, weight: .medium).monospacedDigit())
                    .foregroundStyle(Theme.muted)
                    .frame(width: 44, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .focusEffectDisabled()
            .accessibilityLabel("Zoom")
            .accessibilityValue("\(Int((editor.zoom * 100).rounded())) percent")
            .help("Reset to 100%")
            Button(action: editor.zoomIn) { Image(systemName: "plus") }
                .buttonStyle(CBIconButtonStyle(size: 28))
                .accessibilityLabel("Zoom In")
                .help("Zoom In (⌘+)")
            Button(action: editor.fit) { Image(systemName: "arrow.up.left.and.arrow.down.right") }
                .buttonStyle(CBIconButtonStyle(size: 28))
                .accessibilityLabel("Fit to Content")
                .help("Fit to Content (⌘0)")
        }
        .padding(6)
        .background(RoundedRectangle(cornerRadius: Theme.menuRadius, style: .continuous).fill(Theme.panel))
        .overlay(RoundedRectangle(cornerRadius: Theme.menuRadius, style: .continuous).strokeBorder(Theme.lineStrong))
        .shadow(color: .black.opacity(0.45), radius: 16, y: 8)
    }
}

/// The Add Node menu: Inputs, Steps and Flow.
private struct AddNodeMenu: View {
    @Environment(AppModel.self) private var model
    let editor: WorkflowEditor

    var body: some View {
        CBMenu(width: 280) {
            ForEach(Array(WorkflowNodeType.Group.allCases.enumerated()), id: \.element) { index, group in
                if index > 0 { CBMenuSeparator() }
                CBMenuGroupLabel(group.rawValue)
                ForEach(WorkflowNodeType.allCases.filter { $0.group == group }, id: \.self) { type in
                    let taken = type == .trigger && editor.graph.trigger != nil
                    AddNodeRow(type: type, subtitle: taken ? String(localized: "One per workflow") : type.blurb) {
                        editor.add(type, agentId: type == .agent ? model.selectedAgentId ?? model.agents.first?.id : nil)
                    }
                    .disabled(taken)
                }
            }
        }
    }
}

private struct AddNodeRow: View {
    let type: WorkflowNodeType
    let subtitle: String
    let action: () -> Void
    @Environment(\.cbDismissPopover) private var dismiss
    @Environment(\.isEnabled) private var enabled
    @State private var hovering = false

    var body: some View {
        Button {
            dismiss()
            action()
        } label: {
            HStack(spacing: 10) {
                NodeTypeTile(type: type, size: 26)
                VStack(alignment: .leading, spacing: 1) {
                    Text(type.label).font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.text)
                    Text(subtitle).font(.system(size: 11)).foregroundStyle(Theme.faint)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(hovering ? Theme.cardRaised : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .opacity(enabled ? 1 : 0.45)
        .onHover { hovering = enabled && $0 }
        .accessibilityLabel("Add \(type.label)")
    }
}

struct NodeTypeTile: View {
    let type: WorkflowNodeType
    var size: CGFloat = 28

    var body: some View {
        let color = WorkflowColors.type(type)
        Image(systemName: type.symbol)
            .font(.system(size: size * 0.46, weight: .semibold))
            .foregroundStyle(color)
            .frame(width: size, height: size)
            .background(RoundedRectangle(cornerRadius: size * 0.28, style: .continuous).fill(color.opacity(0.16)))
            .accessibilityHidden(true)
    }
}

// MARK: - Inspector

private struct WorkflowInspector: View {
    @Environment(AppModel.self) private var model
    let editor: WorkflowEditor
    let node: WorkflowNode

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                NodeTypeTile(type: node.type, size: 28)
                Text(node.type.label).font(.system(size: 15, weight: .semibold)).accessibilityAddTraits(.isHeader)
                Spacer()
                Button {
                    editor.select(.node(node.id))
                    editor.deleteSelection()
                } label: {
                    Image(systemName: "trash")
                }
                .buttonStyle(.cbIcon)
                .accessibilityLabel("Delete Step")
                .help("Delete Step")
                Button {
                    editor.select(nil)
                } label: {
                    Image(systemName: "xmark")
                }
                .buttonStyle(.cbIcon)
                .accessibilityLabel("Close Inspector")
            }
            .padding(.horizontal, 14)
            .frame(height: 52)
            CBDivider()
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    CBFieldLabel(title: String(localized: "Label")) {
                        CBTextField(placeholder: node.type.label, text: binding(\.label, ""))
                    }
                    fields
                    ConnectionsSection(editor: editor, node: node)
                    LastRunSection(editor: editor, node: node)
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .background(Theme.pane)
    }

    private func binding<T>(_ key: WritableKeyPath<WorkflowNodeData, T?>, _ fallback: T) -> Binding<T> {
        let id = node.id
        return Binding(get: { editor.graph.node(id)?.data[keyPath: key] ?? fallback },
                       set: { value in editor.updateData(id) { $0[keyPath: key] = value } })
    }

    @ViewBuilder private var fields: some View {
        switch node.type {
        case .trigger: TriggerFields(editor: editor, node: node)
        case .prompt:
            CBFieldLabel(title: String(localized: "Text")) {
                CBTextEditor(placeholder: String(localized: "e.g. Summarize this for the team: {{trigger}}"),
                             text: binding(\.text, ""), minHeight: 110, maxHeight: 260)
            }
            Hint("Use {{input}} for the previous step's output and {{trigger}} for the trigger's payload.")
        case .llm:
            CBFieldLabel(title: String(localized: "Model")) {
                CBSelect(label: String(localized: "Model"), selection: binding(\.model, WorkflowNodeData.defaultLLMModel),
                         options: ProviderID.claude.info.models.map { ($0.id, $0.name) })
            }
            CBFieldLabel(title: String(localized: "Prompt")) {
                CBTextEditor(placeholder: "{{input}}", text: binding(\.prompt, ""), minHeight: 110, maxHeight: 260)
            }
            Hint("One Claude call through your Claude sign-in, with no tools. Use {{input}} and {{trigger}}.")
        case .agent:
            let agents = model.visibleAgents.map(\.agent)
            CBFieldLabel(title: String(localized: "Agent")) {
                CBSelect(label: String(localized: "Agent"), selection: binding(\.agentId, ""),
                         options: [("", String(localized: "Pick an Agent"))] + agents.map { ($0.id, "\($0.avatar) \($0.name)") })
            }
            CBFieldLabel(title: String(localized: "Message")) {
                CBTextEditor(placeholder: "{{input}}", text: binding(\.prompt, ""), minHeight: 110, maxHeight: 260)
            }
            Hint("Runs in a new chat with the agent's tools, skills, memories and connected apps.")
        case .condition:
            let mode = binding(\.mode, WorkflowConditionMode.contains)
            CBFieldLabel(title: String(localized: "Check")) {
                CBSelect(label: String(localized: "Check"), selection: mode,
                         options: [(.contains, String(localized: "Text Contains")),
                                   (.notContains, String(localized: "Text Does Not Contain")),
                                   (.empty, String(localized: "Text Is Empty"))])
            }
            if mode.wrappedValue != .empty {
                CBFieldLabel(title: String(localized: "Value")) {
                    CBTextField(placeholder: String(localized: "e.g. urgent"), text: binding(\.value, ""))
                }
            }
            Hint("Case-insensitive. Connect the Yes and No ports to the steps for each answer.")
        case .approval:
            CBFieldLabel(title: String(localized: "Question")) {
                CBTextField(placeholder: WorkflowNodeData.defaultApproval, text: binding(\.message, ""))
            }
            Hint("The run pauses here until you approve or reject it in Runs or from the notification.")
        case .output:
            Hint("Collects the text that reaches it. The run's log keeps it.")
        }
    }
}

private struct Hint: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text).font(.system(size: 12)).foregroundStyle(Theme.faint).fixedSize(horizontal: false, vertical: true)
    }
}

private struct TriggerFields: View {
    @Environment(AppModel.self) private var model
    let editor: WorkflowEditor
    let node: WorkflowNode
    @State private var copied = false

    var body: some View {
        let data = editor.graph.node(node.id)?.data ?? node.data
        let kind = data.kind ?? .manual
        CBFieldLabel(title: String(localized: "Starts When")) {
            CBSelect(label: String(localized: "Starts When"),
                     selection: Binding(get: { kind }, set: { v in editor.updateData(node.id) { $0.kind = v } }),
                     options: [(.manual, String(localized: "I Click Run")), (.schedule, String(localized: "On a Schedule")),
                               (.webhook, String(localized: "A Webhook Is Called"))])
        }
        switch kind {
        case .manual:
            Hint("Runs when you click Run Workflow.")
        case .schedule:
            let freq = data.freq ?? .daily
            CBFieldLabel(title: String(localized: "Repeat")) {
                CBSelect(label: String(localized: "Repeat"),
                         selection: Binding(get: { freq }, set: { v in editor.updateData(node.id) { $0.freq = v } }),
                         options: [(.hourly, String(localized: "Every Hour")), (.daily, String(localized: "Every Day")),
                                   (.weekdays, String(localized: "Weekdays")), (.weekly, String(localized: "Every Week")),
                                   (.monthly, String(localized: "Every Month"))])
            }
            if freq == .weekly {
                CBFieldLabel(title: String(localized: "Day")) {
                    CBSelect(label: String(localized: "Day"),
                             selection: Binding(get: { data.weekday ?? 1 }, set: { v in editor.updateData(node.id) { $0.weekday = v } }),
                             options: Calendar.scheduling(.current).weekdaySymbols.enumerated().map { ($0.offset, $0.element) })
                }
            } else if freq == .monthly {
                CBFieldLabel(title: String(localized: "Day of Month")) {
                    CBSelect(label: String(localized: "Day of Month"),
                             selection: Binding(get: { data.monthday ?? 1 }, set: { v in editor.updateData(node.id) { $0.monthday = v } }),
                             options: (1...RoutineSchedule.maxMonthday).map { ($0, "\($0)") })
                }
            }
            CBFieldLabel(title: freq == .hourly ? String(localized: "Minute") : String(localized: "Time")) {
                TimeFields(time: Binding(get: { data.time ?? "09:00" }, set: { v in editor.updateData(node.id) { $0.time = v } }),
                           minuteOnly: freq == .hourly)
            }
            let summary = model.workflows.first { $0.id == editor.workflowId }
            if summary?.paused == true {
                Hint("Paused while this workflow's space is archived.")
            } else if let next = summary?.workflow.nextRun {
                Hint("Next run \(WorkflowFormat.when(next, calendar: model.scheduleCalendar)), while Crewbase is running.")
            } else {
                Hint("Runs while Crewbase is running, including in the menu bar.")
            }
        case .webhook:
            let url = model.webhookURL(for: editor.workflowId)
            CBFieldLabel(title: String(localized: "Webhook URL")) {
                HStack(spacing: 6) {
                    Text(url)
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundStyle(Theme.text)
                        .lineLimit(2)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(url, forType: .string)
                        copied = true
                        Task {
                            try? await Task.sleep(for: .seconds(1.5))
                            copied = false
                        }
                    } label: {
                        Image(systemName: copied ? "checkmark" : "doc.on.doc")
                    }
                    .buttonStyle(CBIconButtonStyle(size: 28))
                    .accessibilityLabel(copied ? "Copied" : "Copy Webhook URL")
                }
                .padding(.vertical, 6)
                .modifier(CBFieldChrome(focused: false, height: nil))
            }
            Hint("POST JSON here; the body becomes {{trigger}} and the first step's input. Only reachable from this Mac.")
            switch model.webhookState {
            case .failed(let message):
                Text("The webhook listener couldn't start: \(message)")
                    .font(.system(size: 12)).foregroundStyle(Theme.error).fixedSize(horizontal: false, vertical: true)
            case .addressInUse(let port):
                Text("Port \(String(port)) is in use by another app. Change it in Settings › General › Webhooks.")
                    .font(.system(size: 12)).foregroundStyle(Theme.error).fixedSize(horizontal: false, vertical: true)
            case .ready: EmptyView()
            default:
                Hint("The webhook listener is starting.")
            }
        }
    }
}

/// Outgoing connections of the selected step, with "Connect To…" menus: the keyboard (and
/// VoiceOver) way to add and remove connectors without dragging ports.
private struct ConnectionsSection: View {
    let editor: WorkflowEditor
    let node: WorkflowNode

    var body: some View {
        if node.type.hasOutput {
            VStack(alignment: .leading, spacing: 8) {
                CBDivider().padding(.vertical, 4)
                CBSectionLabel(String(localized: "Connections"), narrow: true)
                let outgoing = editor.graph.edges.filter { $0.source == node.id }
                ForEach(outgoing) { edge in
                    HStack(spacing: 7) {
                        Image(systemName: "arrow.right").font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(Theme.faint).accessibilityHidden(true)
                        if let handle = edge.sourceHandle, let branch = WorkflowBranch(rawValue: handle) {
                            CBBadge(text: branch.label, tone: .neutral)
                        }
                        Text(title(edge.target)).font(.system(size: 13)).lineLimit(1)
                        Spacer()
                        Button {
                            editor.graph.removeEdge(edge.id)
                        } label: {
                            Image(systemName: "xmark")
                        }
                        .buttonStyle(CBIconButtonStyle(size: 24))
                        .accessibilityLabel(String(localized: "Remove Connection to \(title(edge.target))"))
                        .help(String(localized: "Remove Connection"))
                    }
                    .accessibilityElement(children: .contain)
                }
                if node.type == .condition {
                    connectMenu(handle: WorkflowBranch.yes.rawValue,
                                label: String(localized: "Connect Yes To…"))
                    connectMenu(handle: WorkflowBranch.no.rawValue,
                                label: String(localized: "Connect No To…"))
                } else {
                    connectMenu(handle: nil, label: String(localized: "Connect To…"))
                }
            }
        }
    }

    private func title(_ id: String) -> String {
        editor.graph.node(id)?.title ?? String(localized: "Missing Step")
    }

    private func connectMenu(handle: String?, label: String) -> some View {
        let targets = editor.graph.connectableTargets(from: node.id, handle: handle)
        return CBMenuButton(accessibilityLabel: label) {
            CBChip {
                Image(systemName: "plus").font(.system(size: 9, weight: .bold)).foregroundStyle(Theme.faint)
                Text(label)
            }
        } menu: {
            CBMenu(width: 240) {
                CBMenuGroupLabel(String(localized: "Steps"))
                if targets.isEmpty {
                    Text("No other steps can take this connection.")
                        .font(.system(size: 12)).foregroundStyle(Theme.muted)
                        .padding(.horizontal, 9).padding(.vertical, 6)
                }
                ForEach(targets) { target in
                    CBMenuRow(title: target.title, subtitle: target.type.label, symbol: target.type.symbol) {
                        editor.connect(source: node.id, handle: handle, target: target.id)
                    }
                }
            }
        }
    }
}

/// The selected node's step in the latest run, with Approve and Reject when it waits.
private struct LastRunSection: View {
    @Environment(AppModel.self) private var model
    let editor: WorkflowEditor
    let node: WorkflowNode

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            CBDivider().padding(.vertical, 4)
            CBSectionLabel(String(localized: "Last Run"), narrow: true)
            if let run = editor.latestRun, let entry = run.latestEntry(for: node.id) {
                HStack(spacing: 7) {
                    CBStatusDot(status: WorkflowStatusStyle.dot(entry.status), size: 8)
                    Text(WorkflowStatusStyle.label(entry.status)).font(.system(size: 13, weight: .medium))
                    Text(RelativeTime.string(fromMillis: entry.at)).font(.system(size: 12)).foregroundStyle(Theme.faint)
                }
                if !entry.output.isEmpty {
                    ExpandableOutput(text: entry.output, limit: 600)
                }
                if let threadId = entry.threadId, let agentId = entry.agentId {
                    Button("Open Chat") { model.openWorkflowChat(agentId: agentId, threadId: threadId) }
                        .buttonStyle(CBLinkButtonStyle())
                }
                if run.status == .waitingApproval, run.waitingNode == node.id {
                    ApprovalButtons(runId: run.id)
                }
            } else {
                Text("This step hasn't run yet.").font(.system(size: 12.5)).foregroundStyle(Theme.muted)
            }
        }
    }
}

struct ApprovalButtons: View {
    @Environment(AppModel.self) private var model
    let runId: String

    var body: some View {
        let busy = model.activeWorkflowRuns.contains(runId)
        HStack(spacing: 8) {
            Button("Approve") { model.resolveApproval(runId: runId, approved: true) }
                .buttonStyle(.cb(.primary, .small))
            Button("Reject") { model.resolveApproval(runId: runId, approved: false) }
                .buttonStyle(.cb(.ghost, .small))
        }
        .disabled(busy)
    }
}

enum WorkflowStatusStyle {
    static func dot(_ status: WorkflowStepStatus) -> CBStatusDot.Status {
        switch status {
        case .done: .done
        case .running: .working
        case .waiting: .waiting
        case .error, .rejected: .error
        }
    }

    static func dot(_ status: WorkflowRunStatus) -> CBStatusDot.Status {
        switch status {
        case .done: .done
        case .running: .working
        case .waitingApproval: .waiting
        case .error, .rejected: .error
        }
    }

    static func label(_ status: WorkflowStepStatus) -> String {
        switch status {
        case .done: String(localized: "Done")
        case .running: String(localized: "Running")
        case .waiting: String(localized: "Waiting for Approval")
        case .error: String(localized: "Failed")
        case .rejected: String(localized: "Rejected")
        }
    }
}

/// Step output, cut to a few lines with Show More.
struct ExpandableOutput: View {
    let text: String
    var limit = 280
    var lines = 4
    @State private var expanded = false

    var body: some View {
        let long = text.count > limit || text.split(separator: "\n", omittingEmptySubsequences: false).count > lines
        VStack(alignment: .leading, spacing: 4) {
            Text(expanded || !long ? text : String(text.prefix(limit)))
                .font(.system(size: 12))
                .foregroundStyle(Theme.muted)
                .lineLimit(expanded ? nil : lines)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(8)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.card))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Theme.line))
            if long {
                Button(expanded ? String(localized: "Show Less") : String(localized: "Show More")) { expanded.toggle() }
                    .buttonStyle(CBLinkButtonStyle())
            }
        }
    }
}

// MARK: - Runs panel

private struct WorkflowRunsPanel: View {
    @Environment(AppModel.self) private var model
    let editor: WorkflowEditor

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "clock.arrow.circlepath").foregroundStyle(Theme.muted)
                Text("Runs").font(.system(size: 15, weight: .semibold)).accessibilityAddTraits(.isHeader)
                Spacer()
                Button {
                    editor.showRuns = false
                } label: {
                    Image(systemName: "xmark")
                }
                .buttonStyle(.cbIcon)
                .accessibilityLabel("Close Runs")
            }
            .padding(.horizontal, 14)
            .frame(height: 52)
            CBDivider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    if editor.runs.isEmpty {
                        BrandEmptyState(title: String(localized: "No Runs Yet"),
                                        message: String(localized: "Each run's steps and outputs show here."),
                                        markSize: 40) {
                            Button(String(localized: "Run Workflow")) { editor.run() }
                                .buttonStyle(.cb(.primary, .small))
                                .disabled(editor.isRunning || editor.graph.nodes.isEmpty)
                        }
                    }
                    ForEach(editor.runs) { run in
                        RunCard(editor: editor, run: run)
                    }
                }
                .padding(14)
            }
        }
        .background(Theme.pane)
    }
}

private struct RunCard: View {
    @Environment(AppModel.self) private var model
    let editor: WorkflowEditor
    let run: WorkflowRun

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 7) {
                CBStatusDot(status: WorkflowStatusStyle.dot(run.status))
                Text(run.status.label).font(.system(size: 13, weight: .semibold))
                Spacer(minLength: 4)
                Text(meta).font(.system(size: 11.5)).foregroundStyle(Theme.faint).lineLimit(1)
            }
            if run.status == .waitingApproval {
                VStack(alignment: .leading, spacing: 8) {
                    Text(run.waitingMessage ?? WorkflowNodeData.defaultApproval)
                        .font(.system(size: 12.5, weight: .medium))
                        .fixedSize(horizontal: false, vertical: true)
                    ApprovalButtons(runId: run.id)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Theme.waiting.opacity(0.1)))
                .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Theme.waiting.opacity(0.35)))
            }
            VStack(alignment: .leading, spacing: 9) {
                ForEach(Array(run.log.enumerated()), id: \.offset) { _, entry in
                    StepRow(editor: editor, entry: entry)
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous).fill(Theme.card))
        .overlay(RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous).strokeBorder(Theme.line))
    }

    private var meta: String {
        var parts = [run.trigger.label, RelativeTime.string(fromMillis: run.startedAt)]
        if let end = run.finishedAt { parts.append(RelativeTime.duration(ms: end - run.startedAt)) }
        return parts.joined(separator: " · ")
    }
}

private struct StepRow: View {
    @Environment(AppModel.self) private var model
    let editor: WorkflowEditor
    let entry: WorkflowLogEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 7) {
                CBStatusDot(status: WorkflowStatusStyle.dot(entry.status), size: 7)
                if let type = entry.type { NodeTypeTile(type: type, size: 18) }
                Text(entry.label).font(.system(size: 12.5, weight: .medium)).lineLimit(1)
                Spacer(minLength: 4)
                if let threadId = entry.threadId, let agentId = entry.agentId {
                    Button("Open Chat") { model.openWorkflowChat(agentId: agentId, threadId: threadId) }
                        .buttonStyle(CBLinkButtonStyle())
                }
            }
            .contentShape(Rectangle())
            .onTapGesture {
                if let id = entry.nodeId, editor.graph.node(id) != nil {
                    editor.select(.node(id))
                }
            }
            if !entry.output.isEmpty, entry.status != .running {
                ExpandableOutput(text: entry.output, limit: 220, lines: 3)
                    .padding(.leading, 14)
            }
        }
    }
}

// MARK: - Delete confirmation

struct DeleteWorkflowSheet: View {
    @Environment(AppModel.self) private var model
    let workflowId: String

    var body: some View {
        let name = model.workflows.first { $0.id == workflowId }?.workflow.name ?? Workflow.defaultName
        CBSheetPanel(title: String(localized: "Delete Workflow"), width: 420, close: { model.mainSheet = nil }) {
            Text("Delete “\(name)”?").font(.system(size: 14, weight: .medium))
            Text("Its steps and run history are deleted. Chats from its agent steps and usage stay.")
                .font(.system(size: 12.5)).foregroundStyle(Theme.muted)
                .fixedSize(horizontal: false, vertical: true)
        } footer: {
            Button("Cancel") { model.mainSheet = nil }.buttonStyle(.cbGhost)
            Button("Delete Workflow") {
                model.deleteWorkflow(id: workflowId)
                model.mainSheet = nil
            }
            .buttonStyle(.cbDanger)
        }
    }
}
