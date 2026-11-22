import CrewbaseCore
import SwiftUI

/// Dialogs over the main window.
struct MainSheetView: View {
    @Environment(AppModel.self) private var model
    let sheet: MainSheet

    var body: some View {
        switch sheet {
        case let .moveAgent(agentId, spaceId):
            MoveAgentSheet(agentId: agentId, spaceId: spaceId)
        case .deleteAgent(let agentId):
            DeleteAgentSheet(agentId: agentId)
        case .newCodingChat(let agentId):
            NewCodingChatSheet(agentId: agentId)
        case .newSpace:
            NewSpaceSheet { model.mainSheet = nil } created: { space in
                model.spaceFilter = .space(space.id)
            }
        case .routine(let id):
            RoutineEditorSheet(routineId: id)
        case .deleteRoutine(let id):
            DeleteRoutineSheet(routineId: id)
        case let .connectApp(app, spaceId):
            ConnectAppSheet(app: app, spaceId: spaceId) { model.mainSheet = nil }
        case .disconnectApp(let connection):
            DisconnectAppSheet(connection: connection) { model.mainSheet = nil }
        case .addSkill(let slug):
            AddSkillSheet(slug: slug)
        case .editSkill(let id):
            SkillEditorSheet(skillId: id)
        case .deleteSkill(let id):
            DeleteSkillSheet(skillId: id)
        case .deleteWorkflow(let id):
            DeleteWorkflowSheet(workflowId: id)
        case .keyboardShortcuts:
            KeyboardShortcutsSheet { model.mainSheet = nil }
        case .viewer(let item):
            ViewerSheet(item: item)
        case let .sendToChannel(message, agentId, channelId):
            SendToChannelSheet(message: message, agentId: agentId, channelId: channelId)
        case .newChannel(let spaceId):
            NewChannelSheet(spaceId: spaceId)
        case .deleteChannel(let id):
            let name = model.channel(id: id)?.channel.name ?? String(localized: "this channel")
            CBSheetPanel(title: String(localized: "Delete Channel"), width: 440, close: { model.mainSheet = nil }) {
                Text("Delete \(name)?").font(.system(size: 14, weight: .medium))
                Text("This deletes the channel's messages, its memories and its members' channel threads. The agents stay.")
                    .font(.system(size: 12.5)).foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            } footer: {
                Button("Cancel") { model.mainSheet = nil }.buttonStyle(.cbGhost)
                Button("Delete Channel") {
                    model.mainSheet = nil
                    model.requestDelete(id: id, kind: .channel)
                }
                .buttonStyle(.cbDanger)
            }
        case .deleteChannelHistory(let id):
            CBSheetPanel(title: String(localized: "Delete History"), width: 440, close: { model.mainSheet = nil }) {
                Text("Delete this channel's messages?").font(.system(size: 14, weight: .medium))
                Text("The messages go, and the members forget them. The channel setup stays.")
                    .font(.system(size: 12.5)).foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            } footer: {
                Button("Cancel") { model.mainSheet = nil }.buttonStyle(.cbGhost)
                Button("Delete") {
                    try? model.database?.deleteChannelHistory(channelId: id)
                    model.mainSheet = nil
                }
                .buttonStyle(.cbDanger)
            }
        case .deleteAgentHistory(let id):
            CBSheetPanel(title: String(localized: "Delete History"), width: 440, close: { model.mainSheet = nil }) {
                Text("Delete \(model.agent(id: id)?.name ?? String(localized: "this agent"))'s chat?")
                    .font(.system(size: 14, weight: .medium))
                Text("The messages of this chat go, and the agent forgets them. Its setup stays. This can't be undone.")
                    .font(.system(size: 12.5)).foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            } footer: {
                Button("Cancel") { model.mainSheet = nil }.buttonStyle(.cbGhost)
                Button("Delete") {
                    model.deleteAgentHistory(agentId: id)
                    model.mainSheet = nil
                }
                .buttonStyle(.cbDanger)
            }
        case .deleteFile(let file):
            CBSheetPanel(title: String(localized: "Move to Trash"), width: 420, close: { model.mainSheet = nil }) {
                Text("Move “\(file.name)” to the Trash?").font(.system(size: 14, weight: .medium))
                Text("You can put it back from the Trash in Finder.")
                    .font(.system(size: 12.5)).foregroundStyle(Theme.muted)
            } footer: {
                Button("Cancel") { model.mainSheet = nil }.buttonStyle(.cbGhost)
                Button("Move to Trash") {
                    model.trashFile(file)
                    model.mainSheet = nil
                }
                .buttonStyle(.cbDanger)
            }
        }
    }
}

private struct MoveAgentSheet: View {
    @Environment(AppModel.self) private var model
    let agentId: String
    let spaceId: String?
    @State private var error: String?

    var body: some View {
        let agent = model.agents.first { $0.id == agentId }?.agent
        let target = model.space(id: spaceId)
        let from = agent.flatMap { model.space(for: $0) }
        let targetName = target?.name ?? String(localized: "Personal")
        let folder = "~/Crewbase/\(target?.slug ?? WorkspacePaths.personalFolder)/"
        CBSheetPanel(title: String(localized: "Move to \(targetName)"), width: 460, close: { model.mainSheet = nil }) {
            if let agent {
                HStack(spacing: 10) {
                    AgentAvatar(emoji: agent.avatar, color: agent.color, size: 34, spaceColor: target?.color)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Move \(agent.name) to \(targetName)?").font(.system(size: 14, weight: .medium))
                        Text("From \(from?.name ?? String(localized: "Personal"))")
                            .font(.system(size: 12)).foregroundStyle(Theme.muted)
                    }
                }
                Text(moveText(agent: agent, folder: folder, from: from))
                    .font(.system(size: 12.5)).foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
                if let error {
                    Text(error).font(.system(size: 12)).foregroundStyle(Theme.error)
                }
            } else {
                Text("This agent no longer exists.").foregroundStyle(Theme.muted)
            }
        } footer: {
            Button("Cancel") { model.mainSheet = nil }.buttonStyle(.cbGhost)
            Button("Move Agent") {
                error = model.moveAgent(agentId, toSpace: spaceId)
                if error == nil { model.mainSheet = nil }
            }
            .buttonStyle(.cbPrimary)
            .disabled(agent == nil)
            .keyboardShortcut(.defaultAction)
        }
    }

    private func moveText(agent: Agent, folder: String, from: Space?) -> String {
        var text = String(localized: "Its workspace folder moves to \(folder). Chats and its own memories come along.")
        if let from {
            text += " " + String(localized: "Memories shared with \(from.name) stay with \(from.name).")
        }
        if model.space(id: spaceId) != nil {
            text += " " + String(localized: "It starts reading the client brief and shared memories of its new space.")
        }
        return text
    }
}

private struct DeleteAgentSheet: View {
    @Environment(AppModel.self) private var model
    let agentId: String

    var body: some View {
        let agent = model.agents.first { $0.id == agentId }?.agent
        CBSheetPanel(title: String(localized: "Delete Agent"), width: 440, close: { model.mainSheet = nil }) {
            Text("Delete \(agent?.name ?? String(localized: "this agent"))?").font(.system(size: 14, weight: .medium))
            Text("This removes the agent and its Crewbase chats. Its memories, routines and workspace are deleted. Usage history is kept.")
                .font(.system(size: 12.5)).foregroundStyle(Theme.muted)
                .fixedSize(horizontal: false, vertical: true)
        } footer: {
            Button("Cancel") { model.mainSheet = nil }.buttonStyle(.cbGhost)
            Button("Delete Agent") {
                model.mainSheet = nil
                model.requestDelete(id: agentId, kind: .agent)
            }
            .buttonStyle(.cbDanger)
        }
    }
}

/// Name, color and icon for a new space. The name sets the folder, so it is asked first.
struct NewSpaceSheet: View {
    @Environment(AppModel.self) private var model
    let close: () -> Void
    var created: (Space) -> Void = { _ in }
    @State private var name = ""
    @State private var color = Space.swatches[0]
    @State private var icon = Space.icons[0]

    var body: some View {
        let slug = WorkspacePaths.spaceSlug(for: name, existing: model.spaces.map(\.slug))
        CBSheetPanel(title: String(localized: "New Space"), width: 460, close: close) {
            Text("A space groups the agents for one client and holds their brief, shared memories and folder.")
                .font(.system(size: 12.5)).foregroundStyle(Theme.muted)
                .fixedSize(horizontal: false, vertical: true)
            CBFieldLabel(title: String(localized: "Client Name")) {
                CBTextField(placeholder: String(localized: "e.g. Acme Corp"), text: $name, onSubmit: create)
            }
            CBFieldLabel(title: String(localized: "Color")) {
                CBSwatchPicker(selection: $color, colors: Space.swatches)
            }
            CBFieldLabel(title: String(localized: "Icon")) {
                IconPicker(selection: $icon, color: color)
            }
            Text("Folder: ~/Crewbase/\(slug)/").font(.system(size: 12, design: .monospaced)).foregroundStyle(Theme.faint)
        } footer: {
            Button("Cancel", action: close).buttonStyle(.cbGhost)
            Button("Create Space", action: create)
                .buttonStyle(.cbPrimary)
                .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
                .keyboardShortcut(.defaultAction)
        }
        .onAppear { color = Space.swatches[model.spaces.count % Space.swatches.count] }
    }

    private func create() {
        guard !name.trimmingCharacters(in: .whitespaces).isEmpty,
              let space = model.createSpace(name: name, color: color, icon: icon) else { return }
        close()
        created(space)
    }
}

struct IconPicker: View {
    @Binding var selection: String
    let color: String

    /// A spoken name for each space icon (VoiceOver would otherwise read the symbol name).
    static func name(_ symbol: String) -> String {
        switch symbol {
        case "building.2": String(localized: "Building")
        case "briefcase": String(localized: "Briefcase")
        case "cart": String(localized: "Cart")
        case "hammer": String(localized: "Hammer")
        case "leaf": String(localized: "Leaf")
        case "heart": String(localized: "Heart")
        case "globe": String(localized: "Globe")
        case "star": String(localized: "Star")
        case "bolt": String(localized: "Bolt")
        case "paintbrush": String(localized: "Paintbrush")
        case "graduationcap": String(localized: "Graduation Cap")
        case "cross.case": String(localized: "First Aid Kit")
        default: symbol.replacingOccurrences(of: ".", with: " ").capitalized
        }
    }

    var body: some View {
        HStack(spacing: 4) {
            ForEach(Space.icons, id: \.self) { symbol in
                let on = symbol == selection
                Button {
                    selection = symbol
                } label: {
                    Image(systemName: symbol)
                        .font(.system(size: 12))
                        .foregroundStyle(on ? Color(hexString: color) : Theme.muted)
                        .frame(width: 28, height: 28)
                        .background(RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(on ? Color(hexString: color).opacity(0.15) : .clear))
                        .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .strokeBorder(on ? Color(hexString: color).opacity(0.5) : Theme.line))
                        .contentShape(Rectangle())
                }
                .buttonStyle(CBPlainFocusStyle(radius: 7))
                .focusEffectDisabled()
                .accessibilityLabel(Self.name(symbol))
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
    }
}
