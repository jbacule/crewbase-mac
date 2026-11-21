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
            CBMenuButton(accessibilityLabel: String(localized: "Agent \(agent.name)")) {
                HStack(spacing: 8) {
                    AgentAvatar(emoji: agent.avatar, color: agent.color, size: 26)
                    Text(agent.name).font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.text)
                }
                .contentShape(Rectangle())
            } menu: {
                CBMenu {
                    CBMenuRow(title: String(localized: "Reveal Workspace in Finder"), symbol: "folder") {
                        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: agent.workspaceDir)])
                    }
                }
            }

            Text("/").foregroundStyle(Theme.faint)

            CBMenuButton(accessibilityLabel: String(localized: "Chats")) {
                HStack(spacing: 5) {
                    Text(currentThread?.title ?? String(localized: "New Chat"))
                        .font(.system(size: 13))
                        .foregroundStyle(Theme.muted)
                        .lineLimit(1)
                    Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold)).foregroundStyle(Theme.faint)
                }
                .frame(maxWidth: 320, alignment: .leading)
                .contentShape(Rectangle())
            } menu: {
                CBMenu(width: 340) {
                    CBMenuRow(title: String(localized: "New Chat"), symbol: "square.and.pencil") { model.newChat() }
                    if !threads.isEmpty {
                        CBMenuSeparator()
                        CBMenuGroupLabel(String(localized: "Recent Chats"))
                        ScrollView {
                            VStack(spacing: 1) {
                                ForEach(threads) { thread in
                                    let tag = thread.source == .chat ? "" : " · \(thread.source.rawValue.capitalized)"
                                    CBMenuRow(title: thread.title,
                                              subtitle: RelativeTime.string(fromMillis: thread.updatedAt) + tag,
                                              checked: thread.id == model.selectedThreadId) {
                                        model.openThread(thread.id, agentId: agent.id)
                                    }
                                }
                            }
                        }
                        .frame(maxHeight: 360)
                        .fixedSize(horizontal: false, vertical: threads.count < 8)
                    }
                }
            }
            .help("Chats")

            Spacer()

            ModelChip(agent: agent, providers: model.providers)

            Button { model.newChat() } label: { Image(systemName: "square.and.pencil") }
                .buttonStyle(CBIconButtonStyle(bordered: true))
                .help("New Chat")
                .accessibilityLabel("New Chat")
            Button {} label: { Image(systemName: "slider.horizontal.3") }
                .buttonStyle(CBIconButtonStyle(bordered: true))
                .disabled(true)
                .help("Agent Settings (coming in a later phase)")
                .accessibilityLabel("Agent Settings")
        }
        .padding(.leading, 18)
        .padding(.trailing, 14)
        .frame(height: 52)
        .background(Theme.ground)
    }
}

/// Shows the agent's model; its menu switches provider, model, effort and account.
struct ModelChip: View {
    @Environment(AppModel.self) private var model
    let agent: Agent
    let providers: [ProviderID: ProviderStatus]

    var body: some View {
        let info = agent.provider.info
        let account = model.account(for: agent)
        CBMenuButton(accessibilityLabel: String(localized: "Model: \(info.name), \(info.modelName(agent.model)), account \(account?.displayName ?? "")")) {
            CBChip {
                CBStatusDot(status: .done, size: 6)
                Text(info.modelName(agent.model)).foregroundStyle(Theme.text).fontWeight(.medium)
                if let effort = agent.effort {
                    Text(effort.capitalized).foregroundStyle(Theme.faint)
                }
                if agent.accountId != nil, let account {
                    Text("·").foregroundStyle(Theme.faint)
                    Text(account.displayName).foregroundStyle(Theme.muted).lineLimit(1).frame(maxWidth: 140)
                }
                Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold)).foregroundStyle(Theme.faint)
            }
            .frame(height: 30)
            .contentShape(Rectangle())
        } menu: {
            CBMenu(width: 270) {
                CBMenuGroupLabel(String(localized: "Provider"))
                ForEach(ProviderID.allCases) { id in
                    let installed = providers[id]?.installed ?? false
                    CBMenuRow(title: id.info.name, subtitle: installed ? nil : String(localized: "Not installed"),
                              checked: id == agent.provider) {
                        model.setModel(agentId: agent.id, provider: id, model: model.providerSettings.defaultModel(id),
                                       effort: agent.effort)
                    }
                    .disabled(!installed && id != agent.provider)
                }
                CBMenuSeparator()
                CBMenuGroupLabel(String(localized: "Model"))
                ForEach(model.providerSettings.visibleModels(agent.provider, keeping: agent.model)) { option in
                    CBMenuRow(title: option.name, checked: option.id == agent.model) {
                        model.setModel(agentId: agent.id, provider: agent.provider, model: option.id, effort: agent.effort)
                    }
                }
                if !info.efforts.isEmpty {
                    CBMenuSeparator()
                    CBMenuGroupLabel(String(localized: "Effort"))
                    ForEach(info.efforts, id: \.self) { effort in
                        CBMenuRow(title: effort.capitalized, checked: effort == agent.effort) {
                            model.setModel(agentId: agent.id, provider: agent.provider, model: agent.model, effort: effort)
                        }
                    }
                }
                if agent.provider.supportsAccounts {
                    CBMenuSeparator()
                    CBMenuGroupLabel(String(localized: "Account"))
                    let fallback = model.defaultAccount(for: agent.provider)
                    CBMenuRow(title: String(localized: "Default"), subtitle: fallback?.displayName,
                              checked: agent.accountId == nil) {
                        model.setAgentAccount(agentId: agent.id, accountId: nil)
                    }
                    ForEach(model.accounts(for: agent.provider)) { option in
                        CBMenuRow(title: option.displayName, checked: agent.accountId == option.id) {
                            model.setAgentAccount(agentId: agent.id, accountId: option.id)
                        }
                    }
                    CBMenuRow(title: String(localized: "Manage Accounts…"), symbol: "person.2") {
                        model.openSettings(.providers, provider: agent.provider)
                    }
                }
            }
        }
        .help("\(info.name) · \(info.modelName(agent.model)) · \(account?.displayName ?? "")")
    }
}
