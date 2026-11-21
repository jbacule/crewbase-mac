import CrewbaseCore
import SwiftUI
import UniformTypeIdentifiers

/// Settings › Dock: show the dock, its edge, the pinned agents' order and the hotkey.
struct DockSettingsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        SettingsPage(title: String(localized: "Dock"),
                     subtitle: String(localized: "A tab on the edge of your screen for quick chats with pinned agents.")) {
            CBCard {
                CBSettingsRow(title: String(localized: "Show Dock"),
                              subtitle: String(localized: "When off, the hotkey still opens it.")) {
                    Toggle(String(localized: "Show Dock"), isOn: Binding(
                        get: { model.dockSettings.showDock },
                        set: { value in model.updateDockSettings { $0.showDock = value } }))
                        .toggleStyle(.cb)
                        .labelsHidden()
                }
                CBDivider()
                CBSettingsRow(title: String(localized: "Screen Edge"),
                              subtitle: String(localized: "The dock sits on this edge of the screen with the pointer.")) {
                    CBSegmented(selection: Binding(
                        get: { model.dockSettings.edge },
                        set: { value in model.updateDockSettings { $0.edge = value } }),
                                options: [(DockEdge.left, String(localized: "Left")),
                                          (DockEdge.right, String(localized: "Right"))])
                }
                CBDivider()
                CBSettingsRow(title: String(localized: "Toggle Dock"),
                              subtitle: String(localized: "Opens or closes the quick chat from any app. Changing it arrives later.")) {
                    CBChip {
                        Text(DockSettings.defaultHotKey).font(.system(size: 12, weight: .medium, design: .rounded))
                            .foregroundStyle(Theme.text)
                    }
                    .frame(height: 26)
                    .accessibilityLabel("Option Command Space")
                }
            }

            HStack(alignment: .firstTextBaseline) {
                CBSectionLabel(String(localized: "Pinned Agents"))
                Spacer()
                Text("Drag to reorder · the tab shows the first \(DockSettings.maxPinned)")
                    .font(.system(size: 12)).foregroundStyle(Theme.faint)
            }
            .padding(.top, 4)
            PinnedAgentsList()
        }
    }
}

private struct PinnedAgentsList: View {
    @Environment(AppModel.self) private var model
    @State private var dragging: String?

    var body: some View {
        let pinned = model.pinnedAgents
        CBCard {
            if pinned.isEmpty {
                BrandEmptyState(title: String(localized: "No Pinned Agents"),
                                message: String(localized: "Turn on Pin to Dock in an agent's settings to add it here."),
                                markSize: 40)
            } else {
                ForEach(Array(pinned.enumerated()), id: \.element.id) { index, agent in
                    if index > 0 { CBDivider() }
                    PinnedAgentRow(agent: agent, index: index, dragging: dragging == agent.id)
                        .onDrag {
                            dragging = agent.id
                            return NSItemProvider(object: agent.id as NSString)
                        }
                        .onDrop(of: [UTType.text], delegate: PinnedDropDelegate(target: agent.id, index: index,
                                                                                 dragging: $dragging, model: model))
                }
            }
        }
    }
}

private struct PinnedAgentRow: View {
    @Environment(AppModel.self) private var model
    let agent: Agent
    let index: Int
    let dragging: Bool

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "line.3.horizontal")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Theme.faint)
                .frame(width: 16)
                .accessibilityHidden(true)
            AgentAvatar(emoji: agent.avatar, color: agent.color, size: 30, spaceColor: model.spaceColor(for: agent))
            VStack(alignment: .leading, spacing: 2) {
                Text(agent.name).font(.system(size: 14, weight: .medium)).lineLimit(1)
                Text(model.space(for: agent)?.name ?? String(localized: "Personal"))
                    .font(.system(size: 12)).foregroundStyle(Theme.muted)
            }
            Spacer()
            if index >= DockSettings.maxPinned {
                CBBadge(text: String(localized: "Not Shown"), tone: .neutral)
            }
            Button { model.moveDockAgent(agent.id, to: index - 1) } label: { Image(systemName: "chevron.up") }
                .buttonStyle(CBIconButtonStyle(size: 28))
                .disabled(index == 0)
                .help("Move Up")
                .accessibilityLabel("Move \(agent.name) Up")
            Button { model.moveDockAgent(agent.id, to: index + 1) } label: { Image(systemName: "chevron.down") }
                .buttonStyle(CBIconButtonStyle(size: 28))
                .disabled(index == model.pinnedAgents.count - 1)
                .help("Move Down")
                .accessibilityLabel("Move \(agent.name) Down")
            Button { model.setPinned(false, agentId: agent.id) } label: { Image(systemName: "pin.slash") }
                .buttonStyle(CBIconButtonStyle(size: 28))
                .help("Unpin")
                .accessibilityLabel("Unpin \(agent.name)")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(dragging ? Theme.cardRaised : .clear)
        .contentShape(Rectangle())
        .accessibilityElement(children: .contain)
    }
}

/// Moves the dragged agent into the hovered row's slot as the pointer passes over it.
private struct PinnedDropDelegate: DropDelegate {
    let target: String
    let index: Int
    @Binding var dragging: String?
    let model: AppModel

    func dropEntered(info: DropInfo) {
        guard let dragging, dragging != target else { return }
        MainActor.assumeIsolated { model.moveDockAgent(dragging, to: index) }
    }

    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .move) }

    func performDrop(info: DropInfo) -> Bool {
        dragging = nil
        return true
    }
}
