import AppKit
import CrewbaseCore
import SwiftUI

struct ChatView: View {
    @Environment(AppModel.self) private var model
    @State private var threads: [ChatThread] = []
    @State private var messages: [ChatMessage] = []
    @State private var draft = ""
    @State private var dropTargeted = false

    var body: some View {
        if let agent = model.selectedAgent {
            VStack(spacing: 0) {
                ChatHeader(agent: agent, threads: threads)
                Rectangle().fill(Theme.line).frame(height: 1)
                MessagesList(agent: agent, messages: messages)
                Composer(agent: agent, text: $draft, config: ComposerConfig(
                    threadId: model.selectedThreadId, focusToken: model.composerFocusToken, error: model.sendError,
                    send: { model.send($0) }, stop: { model.stop() }))
            }
            .background(Theme.ground)
            .overlay {
                if dropTargeted {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(Theme.accent, style: StrokeStyle(lineWidth: 2, dash: [6, 5]))
                        .background(Theme.accent.opacity(0.06))
                        .overlay(Text("Drop to attach to your next message").font(.system(size: 13, weight: .medium))
                            .foregroundStyle(Theme.accentText))
                        .padding(10)
                        .allowsHitTesting(false)
                }
            }
            .dropDestination(for: URL.self) { urls, _ in
                let files = urls.filter(\.isFileURL)
                guard !files.isEmpty else { return false }
                model.attach(files, agentId: agent.id)
                return true
            } isTargeted: { dropTargeted = $0 }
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
            Button {
                model.inspectorPage = .main
                model.inspectorOpen.toggle()
            } label: {
                HStack(spacing: 8) {
                    AgentAvatar(emoji: agent.avatar, color: agent.color, size: 26, spaceColor: model.spaceColor(for: agent))
                    // One line always: the name truncates only after the thread title and model chip gave way.
                    Text(agent.name).font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.text)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(minWidth: 110, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .focusEffectDisabled()
            .help(model.space(for: agent).map { "\(agent.name) · \($0.name)" } ?? agent.name)
            .layoutPriority(3)
            .accessibilityLabel("Agent \(agent.name), open settings")

            Text("/").foregroundStyle(Theme.faint)

            CBMenuButton(accessibilityLabel: String(localized: "Chats")) {
                HStack(spacing: 5) {
                    Text(currentThread?.title ?? String(localized: "New Chat"))
                        .font(.system(size: 13))
                        .foregroundStyle(Theme.muted)
                        .lineLimit(1)
                    Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold)).foregroundStyle(Theme.faint)
                }
                .frame(minWidth: 44, maxWidth: 320, alignment: .leading)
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

            Spacer(minLength: 6)

            // The full chip when it fits, else provider mark + short model name.
            ViewThatFits(in: .horizontal) {
                ModelChip(agent: agent, providers: model.providers).fixedSize()
                ModelChip(agent: agent, providers: model.providers, compact: true).fixedSize()
            }
            .layoutPriority(2)

            Button { model.newChat() } label: { Image(systemName: "square.and.pencil") }
                .buttonStyle(CBIconButtonStyle(bordered: true))
                .help("New Chat")
                .accessibilityLabel("New Chat")
            Button {
                model.inspectorPage = .main
                model.inspectorOpen.toggle()
            } label: { Image(systemName: "slider.horizontal.3") }
                .buttonStyle(CBIconButtonStyle(on: model.inspectorOpen, bordered: true))
                .help("Agent Settings")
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
    /// Provider mark and short model name only, for a narrow header.
    var compact = false

    var body: some View {
        let info = agent.provider.info
        let account = model.account(for: agent)
        CBMenuButton(accessibilityLabel: String(localized: "Model: \(info.name), \(info.modelName(agent.model)), account \(account?.displayName ?? "")")) {
            CBChip {
                if compact {
                    Image(systemName: agent.provider.symbol)
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Theme.accentText)
                    Text(info.shortModelName(agent.model)).foregroundStyle(Theme.text).fontWeight(.medium)
                        .lineLimit(1)
                } else {
                    CBStatusDot(status: .done, size: 6)
                    Text(info.modelName(agent.model)).foregroundStyle(Theme.text).fontWeight(.medium)
                    if let effort = agent.effort {
                        Text(effort.capitalized).foregroundStyle(Theme.faint)
                    }
                    if agent.accountId != nil, let account {
                        Text("·").foregroundStyle(Theme.faint)
                        Text(account.displayName).foregroundStyle(Theme.muted).lineLimit(1).frame(maxWidth: 140)
                    }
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
                    let fallback = model.fallbackAccount(for: agent)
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
