import CrewbaseCore
import SwiftUI
import UniformTypeIdentifiers

/// Settings › This Computer › Agent Dock (PRD 7.16; replaces Settings › Dock).
struct AgentDockSettingsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let settings = model.dockSettings
        SettingsPage(title: String(localized: "Agent Dock"),
                     subtitle: String(localized: "A tab on the edge of your screen for quick chats with your agents.")) {
            CBCard {
                toggleRow(String(localized: "Show the Agent Dock"), String(localized: "When off, the hotkey still opens it."), \.showDock)
                CBDivider()
                CBSettingsRow(title: String(localized: "Position"), subtitle: positionSubtitle(settings.placement)) {
                    CBSelect(label: String(localized: "Position"),
                             selection: binding(\.placement),
                             options: [(DockPlacementMode.aboveOtherApps, String(localized: "Above Other Apps")),
                                       (DockPlacementMode.inWindow, String(localized: "In the Crewbase Window"))],
                             width: 250)
                }
                CBDivider()
                CBSettingsRow(title: String(localized: "Display"), subtitle: displaySubtitle(settings)) {
                    CBSelect(label: String(localized: "Display"), selection: binding(\.display), options: displayOptions, width: 250)
                        .disabled(settings.placement == .inWindow)
                }
                CBDivider()
                CBSettingsRow(title: String(localized: "Screen Edge"),
                              subtitle: String(localized: "Drag the dock along the edge to move it.")) {
                    CBSegmented(selection: binding(\.edge),
                                options: [(DockEdge.left, String(localized: "Left")), (DockEdge.right, String(localized: "Right"))])
                }
                CBDivider()
                HStack(spacing: 14) {
                    Text("Dock Size").font(.system(size: 14, weight: .medium)).frame(width: 90, alignment: .leading)
                    CBSlider(label: String(localized: "Dock Size"), value: binding(\.sizeScale), range: DockSettings.sizeRange)
                    Text("\(Int((settings.sizeScale * 100).rounded()))%")
                        .font(.system(size: 12.5).monospacedDigit()).foregroundStyle(Theme.muted)
                        .frame(width: 44, alignment: .trailing)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                CBDivider()
                CBSettingsRow(title: String(localized: "Toggle Dock"),
                              subtitle: String(localized: "Opens or closes the quick chat from any app. Click the field and press a new shortcut.")) {
                    CBShortcutRecorder(shortcut: settings.hotKey,
                                       record: { model.setDockHotKey($0) },
                                       onRecordingChange: { model.suspendHotKey($0) })
                }
                HotKeyHint()
            }

            CBCard {
                toggleRow(String(localized: "Hide When Not in Use"),
                          String(localized: "The dock slides away until the pointer touches that edge."), \.autoHide)
                CBDivider()
                CBSettingsRow(title: String(localized: "Show a Strip at the Edge"),
                              subtitle: String(localized: "A teal wash runs up the strip when an agent asks you something. Off, the hidden dock leaves nothing visible but still opens at the edge.")) {
                    HStack(spacing: 12) {
                        toggle(String(localized: "Show a Strip at the Edge"), \.showStrip)
                        DockWash(edge: settings.edge)
                            .frame(width: 4, height: 44)
                            .opacity(settings.showStrip ? 1 : 0.3)
                    }
                }
                .disabled(!settings.autoHide)
                CBDivider()
                toggleRow(String(localized: "Show Finished Work"),
                          String(localized: "A card beside the dock for a few seconds when an agent finishes: the agent, the first line and Open."),
                          \.showFinished)
                CBDivider()
                toggleRow(String(localized: "Show Agents with New Messages"),
                          String(localized: "An agent or channel that isn't on the dock joins it while it has an unread reply or waits for you."),
                          \.showAttention)
            }

            HStack(alignment: .firstTextBaseline) {
                CBSectionLabel(String(localized: "Agents on the Dock"))
                Spacer()
                Text("Drag to reorder · the tab shows the first \(DockSettings.maxPinned)")
                    .font(.system(size: 12)).foregroundStyle(Theme.faint)
            }
            .padding(.top, 4)
            DockItemsList()
        }
    }

    private func binding<T>(_ key: WritableKeyPath<DockSettings, T>) -> Binding<T> {
        Binding(get: { model.dockSettings[keyPath: key] }, set: { value in model.updateDockSettings { $0[keyPath: key] = value } })
    }

    private func toggle(_ title: String, _ key: WritableKeyPath<DockSettings, Bool>) -> some View {
        Toggle(title, isOn: binding(key)).toggleStyle(.cb).labelsHidden()
    }

    private func toggleRow(_ title: String, _ subtitle: String, _ key: WritableKeyPath<DockSettings, Bool>) -> some View {
        CBSettingsRow(title: title, subtitle: subtitle) { toggle(title, key) }
    }

    private var displayOptions: [(value: DockDisplayChoice, title: String)] {
        var options: [(value: DockDisplayChoice, title: String)] = [
            (.withWindow, String(localized: "With the Crewbase Window")),
            (.main, String(localized: "Main Display")),
            (.all, String(localized: "All Displays")),
        ]
        var names = NSScreen.screens.map(\.localizedName)
        if case .named(let saved) = model.dockSettings.display, !names.contains(saved) { names.append(saved) }
        options += names.map { (.named($0), $0) }
        return options
    }

    private func positionSubtitle(_ placement: DockPlacementMode) -> String {
        switch placement {
        case .aboveOtherApps: String(localized: "Floats on the screen edge over every app and Space.")
        case .inWindow: String(localized: "A strip inside the main window's edge, shown only while the window is open.")
        }
    }

    private func displaySubtitle(_ settings: DockSettings) -> String {
        if settings.placement == .inWindow { return String(localized: "The dock stays in the Crewbase window.") }
        if case .named(let name) = settings.display, !NSScreen.screens.contains(where: { $0.localizedName == name }) {
            return String(localized: "\(name) isn't connected, so the dock is on the window's display.")
        }
        switch settings.display {
        case .all: return String(localized: "Follows the pointer to whichever display it's on.")
        case .main: return String(localized: "The display with the menu bar.")
        default: return String(localized: "Where the dock goes. A display that isn't connected falls back to the window's.")
        }
    }
}

/// Explains a shortcut that didn't register, or one macOS also uses.
private struct HotKeyHint: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let state = model.hotKeyState
        let spec = model.dockSettings.hotKey
        if state.failure != nil || state.conflict != nil || !state.registered {
            VStack(alignment: .leading, spacing: 8) {
                if let failure = state.failure {
                    Label(failure, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(Theme.error)
                } else if !state.registered {
                    Label(String(localized: "\(spec.display) isn't registered. Record another shortcut."),
                          systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(Theme.error)
                }
                if let conflict = state.conflict {
                    Text("macOS also uses \(spec.display) for “\(conflict)”, and it may win. Turn that off in System Settings › Keyboard › Keyboard Shortcuts, or record another shortcut here.")
                        .foregroundStyle(Theme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack(spacing: 8) {
                    if state.conflict != nil {
                        Button("Open Keyboard Shortcuts") { SystemShortcuts.openSettings() }
                            .buttonStyle(.cb(.secondary, .small))
                    }
                    if spec != .default {
                        Button("Use \(HotKeySpec.default.display)") { model.setDockHotKey(.default) }
                            .buttonStyle(.cb(.ghost, .small))
                    }
                }
            }
            .font(.system(size: 12.5))
            .padding(.horizontal, 16)
            .padding(.bottom, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// Every agent and channel with a toggle; the ones on the dock first, in dock order, draggable.
private struct DockItemsList: View {
    @Environment(AppModel.self) private var model
    @State private var dragging: DockItemRef?

    var body: some View {
        let onDock = model.onDockEntries
        let onSet = Set(onDock.map(\.ref))
        let rest: [DockEntry] = model.visibleAgents.map { DockEntry.agent($0.agent) }.filter { !onSet.contains($0.ref) }
            + model.channels.filter { !$0.channel.hidden }.map(DockEntry.channel).filter { !onSet.contains($0.ref) }
        CBCard {
            if onDock.isEmpty && rest.isEmpty {
                BrandEmptyState(title: String(localized: "No Agents Yet"),
                                message: String(localized: "Create an agent, then add it to the dock here."), markSize: 40)
            }
            ForEach(Array(onDock.enumerated()), id: \.element.id) { index, entry in
                if index > 0 { CBDivider() }
                DockItemRow(entry: entry, index: index, on: true, dragging: dragging == entry.ref)
                    .onDrag {
                        dragging = entry.ref
                        return NSItemProvider(object: entry.id as NSString)
                    }
                    .onDrop(of: [UTType.text], delegate: DockItemDropDelegate(target: entry.ref, index: index,
                                                                              dragging: $dragging, model: model))
            }
            if !onDock.isEmpty && !rest.isEmpty { CBDivider() }
            ForEach(Array(rest.enumerated()), id: \.element.id) { index, entry in
                if index > 0 { CBDivider() }
                DockItemRow(entry: entry, index: nil, on: false, dragging: false)
            }
        }
    }
}

private struct DockItemRow: View {
    @Environment(AppModel.self) private var model
    let entry: DockEntry
    /// Position on the dock, nil when off it.
    let index: Int?
    let on: Bool
    let dragging: Bool

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "line.3.horizontal")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(on ? Theme.faint : .clear)
                .frame(width: 16)
                .accessibilityHidden(true)
            avatar
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.name).font(.system(size: 14, weight: .medium)).lineLimit(1)
                Text(detail).font(.system(size: 12)).foregroundStyle(Theme.muted).lineLimit(1)
            }
            Spacer()
            if let index, index >= DockSettings.maxPinned {
                CBBadge(text: String(localized: "Not Shown"), tone: .neutral)
            }
            if let index {
                Button { model.moveDockItem(entry.ref, to: index - 1) } label: { Image(systemName: "chevron.up") }
                    .buttonStyle(CBIconButtonStyle(size: 28))
                    .disabled(index == 0)
                    .help("Move Up")
                    .accessibilityLabel("Move \(entry.name) Up")
                Button { model.moveDockItem(entry.ref, to: index + 1) } label: { Image(systemName: "chevron.down") }
                    .buttonStyle(CBIconButtonStyle(size: 28))
                    .disabled(index == model.onDockEntries.count - 1)
                    .help("Move Down")
                    .accessibilityLabel("Move \(entry.name) Down")
            }
            Toggle(String(localized: "\(entry.name) on the Dock"),
                   isOn: Binding(get: { on }, set: { model.setOnDock(entry.ref, $0) }))
                .toggleStyle(.cb)
                .labelsHidden()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(dragging ? Theme.cardRaised : .clear)
        .contentShape(Rectangle())
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder private var avatar: some View {
        switch entry {
        case .agent(let agent):
            AgentAvatar(emoji: agent.avatar, color: agent.color, size: 30, spaceColor: model.spaceColor(for: agent))
        case .channel(let summary):
            ChannelAvatarStack(members: summary.members, size: 30)
        }
    }

    private var detail: String {
        switch entry {
        case .agent(let agent):
            return model.space(for: agent)?.name ?? String(localized: "Personal")
        case .channel(let summary):
            let space = summary.channel.spaceId.flatMap { model.space(id: $0)?.name } ?? String(localized: "Personal")
            return String(localized: "Channel · \(summary.members.count) members · \(space)")
        }
    }
}

/// Moves the dragged chat into the hovered row's slot as the pointer passes over it.
private struct DockItemDropDelegate: DropDelegate {
    let target: DockItemRef
    let index: Int
    @Binding var dragging: DockItemRef?
    let model: AppModel

    func dropEntered(info: DropInfo) {
        guard let dragging, dragging != target else { return }
        MainActor.assumeIsolated { model.moveDockItem(dragging, to: index) }
    }

    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .move) }

    func performDrop(info: DropInfo) -> Bool {
        dragging = nil
        return true
    }
}
