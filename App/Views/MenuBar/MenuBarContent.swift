import AppKit
import CrewbaseCore
import SwiftUI

/// The menu bar extra's window (PRD 7.15): running agents, what needs you, the next routine and the
/// app's main actions.
struct MenuBarContent: View {
    @Environment(AppModel.self) private var model
    @State private var window: NSWindow?

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            header
            CBMenuSeparator()
            runningSection
            CBMenuSeparator()
            needsYouSection
            CBMenuSeparator()
            CBMenuGroupLabel(String(localized: "Next Routine"))
            Group {
                if let next = model.upcomingRoutine {
                    let date = Date(timeIntervalSince1970: TimeInterval(next.nextRun) / 1000)
                    let agentName = model.agent(id: next.agentId)?.name
                    MenuActionRow(symbol: "calendar", title: next.name,
                                  detail: [agentName, date.formatted(date: .abbreviated, time: .shortened)]
                                    .compactMap { $0 }.joined(separator: " · ")) {
                        model.openSchedule(agentId: nil)
                        model.showMainWindow()
                    }
                } else {
                    MenuActionRow(symbol: "calendar", title: String(localized: "No routines scheduled"),
                                  detail: String(localized: "Create one in Schedule"), muted: true) {
                        model.openSchedule(agentId: nil)
                        model.showMainWindow()
                    }
                }
            }
            CBMenuSeparator()
            CBMenuRow(title: String(localized: "New Chat"), symbol: "square.and.pencil") {
                model.newChat()
                model.showMainWindow()
            }
            CBMenuRow(title: String(localized: "Open Crewbase"), symbol: "macwindow") { model.showMainWindow() }
            // A click here already collapses an open dock (it's outside the dock), so decide from the
            // state the row was drawn with.
            let dockOpen = model.dock?.isExpanded == true
            CBMenuRow(title: dockOpen ? String(localized: "Hide Dock") : String(localized: "Open Dock"),
                      subtitle: model.dockSettings.hotKey.display, symbol: "dock.rectangle") {
                if dockOpen { model.dock?.collapse() } else { model.dock?.toggle() }
            }
            CBMenuSeparator()
            CBMenuRow(title: String(localized: "Quit Crewbase"), symbol: "power") { NSApp.terminate(nil) }
        }
        .padding(6)
        .frame(width: 300, alignment: .leading)
        .background(Theme.panel)
        .foregroundStyle(Theme.text)
        .background(WindowReader(window: $window))
        .environment(\.cbDismissPopover, CBDismissAction { [window] in window?.close() })
        .onAppear { model.upcomingRoutine = try? model.database?.nextRoutine() }
    }

    private var header: some View {
        HStack(spacing: 9) {
            BrandMark(size: 22).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 0) {
                Text("Crewbase").font(.system(size: 13, weight: .semibold))
                Text(model.displayWorkspaceName).font(.system(size: 11)).foregroundStyle(Theme.faint).lineLimit(1)
            }
            Spacer()
            if model.needsYouCount > 0 {
                CBBadge(text: String(localized: "\(model.needsYouCount) Needs You"), tone: .accent)
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 6)
    }

    @ViewBuilder private var runningSection: some View {
        CBMenuGroupLabel(String(localized: "Running"))
        let running = model.runningAgents
        if running.isEmpty {
            MenuInfoRow(symbol: "moon.zzz", title: String(localized: "No agents running"), muted: true)
        } else {
            ForEach(running) { agent in
                MenuAgentRow(agent: agent, detail: String(localized: "Working…"), status: .working) {
                    let thread = model.busyThreads.first { $0.value == agent.id }?.key
                    model.openInMainWindow(agentId: agent.id, threadId: thread)
                }
            }
        }
    }

    /// Needs You: finished background tasks, then agents whose reply nobody has seen. Below it, the
    /// latest replies.
    @ViewBuilder private var needsYouSection: some View {
        CBMenuGroupLabel(String(localized: "Needs You"))
        let tasks = Array(model.needsYouTasks.prefix(3))
        let unseen = model.unseenReplies.sorted { $0.value > $1.value }.compactMap { model.agent(id: $0.key) }
        let approvals = Array(model.waitingApprovals.prefix(3))
        if tasks.isEmpty, unseen.isEmpty, approvals.isEmpty {
            MenuInfoRow(symbol: "checkmark.circle", title: String(localized: "Nothing needs you"), muted: true)
        }
        ForEach(approvals) { approval in
            MenuActionRow(symbol: "checkmark.seal", title: String(localized: "Approve “\(approval.workflowName)”"),
                          detail: approval.message) {
                model.openWorkflow(id: approval.workflowId, showRuns: true)
                model.showMainWindow()
            }
        }
        ForEach(tasks) { task in
            if let agent = model.agent(id: task.agentId) {
                MenuAgentRow(agent: agent, detail: task.summary.isEmpty ? task.prompt : task.summary,
                             time: task.updatedAt, status: .done) {
                    try? model.database?.updateTask(id: task.id, status: .done)
                    model.openInMainWindow(agentId: agent.id, threadId: task.threadId)
                }
            }
        }
        ForEach(unseen.prefix(3)) { agent in
            let reply = model.recentReplies.first { $0.agentId == agent.id }
            MenuAgentRow(agent: agent, detail: reply?.preview ?? String(localized: "New reply"), time: reply?.createdAt,
                         status: .done) {
                model.openInMainWindow(agentId: agent.id, threadId: reply?.threadId)
            }
        }
        let shown = Set(unseen.map(\.id))
        let recent = model.recentReplies.filter { !shown.contains($0.agentId) }.prefix(3)
        if !recent.isEmpty {
            CBMenuSeparator()
            CBMenuGroupLabel(String(localized: "Recent Replies"))
            ForEach(Array(recent)) { reply in
                if let agent = model.agent(id: reply.agentId) {
                    MenuAgentRow(agent: agent, detail: reply.preview, time: reply.createdAt) {
                        model.openInMainWindow(agentId: agent.id, threadId: reply.threadId)
                    }
                }
            }
        }
    }
}

/// Finds the hosting window, so menu rows can close it.
private struct WindowReader: NSViewRepresentable {
    @Binding var window: NSWindow?

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async { window = view.window }
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        if window !== view.window {
            DispatchQueue.main.async { window = view.window }
        }
    }
}

private struct MenuInfoRow: View {
    let symbol: String
    let title: String
    var detail: String?
    var muted = false

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: symbol).frame(width: 16).foregroundStyle(Theme.faint)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: 13)).foregroundStyle(muted ? Theme.muted : Theme.text).lineLimit(1)
                if let detail {
                    Text(detail).font(.system(size: 11)).foregroundStyle(Theme.faint).lineLimit(1)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 6)
        .accessibilityElement(children: .combine)
    }
}

/// An info row that opens something when clicked.
private struct MenuActionRow: View {
    let symbol: String
    let title: String
    var detail: String?
    var muted = false
    let action: () -> Void
    @Environment(\.cbDismissPopover) private var dismiss
    @State private var hovering = false

    var body: some View {
        Button {
            dismiss()
            action()
        } label: {
            MenuInfoRow(symbol: symbol, title: title, detail: detail, muted: muted)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(hovering ? Theme.cardRaised : .clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .onHover { hovering = $0 }
    }
}

private struct MenuAgentRow: View {
    let agent: Agent
    let detail: String
    var time: Int64?
    var status: CBStatusDot.Status?
    let action: () -> Void
    @Environment(\.cbDismissPopover) private var dismiss
    @State private var hovering = false

    var body: some View {
        Button {
            dismiss()
            action()
        } label: {
            HStack(spacing: 8) {
                AgentAvatar(emoji: agent.avatar, color: agent.color, size: 22)
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 5) {
                        Text(agent.name).font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.text).lineLimit(1)
                        if let time {
                            Text(RelativeTime.string(fromMillis: time)).font(.system(size: 11)).foregroundStyle(Theme.faint)
                        }
                    }
                    Text(detail).font(.system(size: 11.5)).foregroundStyle(Theme.muted).lineLimit(1)
                }
                Spacer(minLength: 6)
                if let status { CBStatusDot(status: status, size: 8) }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(hovering ? Theme.cardRaised : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .onHover { hovering = $0 }
        .accessibilityLabel("\(agent.name): \(detail)")
    }
}
