import AppKit
import CrewbaseCore
import SwiftUI

struct ChatView: View {
    @Environment(AppModel.self) private var model
    @State private var threads: [ChatThread] = []
    @State private var messages: [ChatMessage] = []
    @State private var draft = ""

    var body: some View {
        if let agent = model.selectedAgent {
            VStack(spacing: 0) {
                ChatHeader(agent: agent, threads: threads)
                Rectangle().fill(Theme.line).frame(height: 1)
                MessagesList(agent: agent, messages: messages)
                Composer(agent: agent, text: $draft)
            }
            .background(Theme.ground)
            .task(id: agent.id) { await observeThreads(agent.id) }
            .task(id: model.selectedThreadId) { await observeMessages(model.selectedThreadId) }
        } else {
            ContentUnavailableView("No Agent Selected", systemImage: "person.crop.circle.badge.questionmark",
                                   description: Text("Pick an agent on the left, or create one with +."))
        }
    }

    private func observeThreads(_ agentId: String) async {
        guard let db = model.database else { return }
        threads = []
        do {
            for try await value in db.observeThreads(agentId: agentId) { threads = value }
        } catch {}
    }

    private func observeMessages(_ threadId: String?) async {
        messages = []
        guard let db = model.database, let threadId else { return }
        do {
            for try await value in db.observeMessages(threadId: threadId) { messages = value }
        } catch {}
    }
}

// MARK: - Header

private struct ChatHeader: View {
    @Environment(AppModel.self) private var model
    let agent: Agent
    let threads: [ChatThread]

    var currentThread: ChatThread? {
        threads.first { $0.id == model.selectedThreadId }
    }

    var body: some View {
        HStack(spacing: 10) {
            MenuChip {
                Button("Reveal Workspace in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: agent.workspaceDir)])
                }
            } label: {
                HStack(spacing: 8) {
                    AgentAvatar(emoji: agent.avatar, color: agent.color, size: 26)
                    Text(agent.name).font(.system(size: 14, weight: .semibold))
                }
            }
            .accessibilityLabel("Agent \(agent.name)")

            Text("/").foregroundStyle(Theme.faint)

            Menu {
                Button("New Chat") { model.newChat() }
                if !threads.isEmpty { Divider() }
                ForEach(threads) { thread in
                    Button {
                        model.openThread(thread.id, agentId: agent.id)
                    } label: {
                        let tag = thread.source == .chat ? "" : "  [\(thread.source.rawValue.capitalized)]"
                        Text(thread.title + tag + "  ·  " + RelativeTime.string(fromMillis: thread.updatedAt))
                    }
                }
            } label: {
                Text(currentThread?.title ?? String(localized: "New Chat"))
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.muted)
                    .lineLimit(1)
            }
            .menuStyle(.borderlessButton)
            .frame(maxWidth: 320, alignment: .leading)
            .fixedSize(horizontal: true, vertical: false)
            .help("Chats")
            .accessibilityLabel("Chats")

            Spacer()

            ModelChip(agent: agent, providers: model.providers)

            HeaderButton(symbol: "square.and.pencil", label: String(localized: "New Chat")) { model.newChat() }
            HeaderButton(symbol: "slider.horizontal.3", label: String(localized: "Agent Settings (coming in a later phase)")) {}
                .disabled(true)
        }
        .padding(.leading, 18)
        .padding(.trailing, 14)
        .frame(height: 52)
        .background(Theme.ground)
    }
}

private struct HeaderButton: View {
    let symbol: String
    let label: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 14))
                .frame(width: 30, height: 28)
                .background(RoundedRectangle(cornerRadius: Theme.buttonRadius).fill(Theme.card))
                .overlay(RoundedRectangle(cornerRadius: Theme.buttonRadius).strokeBorder(Theme.line))
        }
        .buttonStyle(.plain)
        .foregroundStyle(Theme.muted)
        .help(label)
        .accessibilityLabel(label)
    }
}

/// Shows the agent's model; its menu switches provider, model and effort.
struct ModelChip: View {
    @Environment(AppModel.self) private var model
    let agent: Agent
    let providers: [ProviderID: ProviderStatus]

    var body: some View {
        let info = agent.provider.info
        MenuChip {
            Section("Provider") {
                ForEach(ProviderID.allCases) { id in
                    let installed = providers[id]?.installed ?? false
                    Button {
                        model.setModel(agentId: agent.id, provider: id, model: model.providerSettings.defaultModel(id),
                                       effort: agent.effort)
                    } label: {
                        if id == agent.provider {
                            Label(id.info.name, systemImage: "checkmark")
                        } else {
                            Text(installed ? id.info.name : "\(id.info.name) (Not Installed)")
                        }
                    }
                    .disabled(!installed && id != agent.provider)
                }
            }
            Section("Model") {
                ForEach(model.providerSettings.visibleModels(agent.provider, keeping: agent.model)) { option in
                    Button {
                        model.setModel(agentId: agent.id, provider: agent.provider, model: option.id, effort: agent.effort)
                    } label: {
                        if option.id == agent.model {
                            Label(option.name, systemImage: "checkmark")
                        } else {
                            Text(option.name)
                        }
                    }
                }
            }
            if !info.efforts.isEmpty {
                Section("Effort") {
                    ForEach(info.efforts, id: \.self) { effort in
                        Button {
                            model.setModel(agentId: agent.id, provider: agent.provider, model: agent.model, effort: effort)
                        } label: {
                            if effort == agent.effort {
                                Label(effort.capitalized, systemImage: "checkmark")
                            } else {
                                Text(effort.capitalized)
                            }
                        }
                    }
                }
            }
            if agent.provider.supportsAccounts {
                Section("Account") {
                    let fallback = model.defaultAccount(for: agent.provider)
                    Button {
                        model.setAgentAccount(agentId: agent.id, accountId: nil)
                    } label: {
                        let title = String(localized: "Default (\(fallback?.displayName ?? Account.systemLabel))")
                        if agent.accountId == nil { Label(title, systemImage: "checkmark") } else { Text(title) }
                    }
                    ForEach(model.accounts(for: agent.provider)) { account in
                        Button {
                            model.setAgentAccount(agentId: agent.id, accountId: account.id)
                        } label: {
                            if agent.accountId == account.id {
                                Label(account.displayName, systemImage: "checkmark")
                            } else {
                                Text(account.displayName)
                            }
                        }
                    }
                    Button("Manage Accounts…") { model.openSettings(.providers, provider: agent.provider) }
                }
            }
        } label: {
            HStack(spacing: 6) {
                Circle().fill(Theme.accent).frame(width: 6, height: 6)
                Text(info.modelName(agent.model))
                if let effort = agent.effort {
                    Text(effort.capitalized).foregroundStyle(Theme.faint)
                }
                if agent.accountId != nil, let account = model.account(for: agent) {
                    Text("·").foregroundStyle(Theme.faint)
                    Text(account.displayName).foregroundStyle(Theme.muted).lineLimit(1)
                        .frame(maxWidth: 140)
                }
            }
            .font(.system(size: 12, weight: .medium))
            .padding(.horizontal, 10)
            .frame(height: 28)
            .background(RoundedRectangle(cornerRadius: Theme.buttonRadius).fill(Theme.card))
            .overlay(RoundedRectangle(cornerRadius: Theme.buttonRadius).strokeBorder(Theme.line))
        }
        .help("\(info.name) · \(info.modelName(agent.model)) · \(model.account(for: agent)?.displayName ?? "")")
        .accessibilityLabel("Model: \(info.name), \(info.modelName(agent.model)), account \(model.account(for: agent)?.displayName ?? "")")
    }
}

/// A menu with a fully custom label. macOS menus reduce rich labels to a title and an icon,
/// so the label is drawn normally and an almost transparent menu button sits on top of it.
struct MenuChip<Content: View, Label: View>: View {
    @ViewBuilder var content: () -> Content
    @ViewBuilder var label: () -> Label

    var body: some View {
        label()
            .fixedSize()
            .overlay {
                Menu(content: content) {
                    Color.clear
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .opacity(0.011)
            }
    }
}
