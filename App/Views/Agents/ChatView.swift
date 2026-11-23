import AppKit
import CrewbaseCore
import SwiftUI

struct ChatView: View {
    @Environment(AppModel.self) private var model
    let agentId: String
    @State private var threads: [ChatThread] = []
    @State private var openTabs: [String] = []
    @State private var messages: [ChatMessage] = []
    @State private var draft = ""
    @State private var dropTargeted = false
    @State private var extras = ThreadExtras()
    @State private var skillHighlight = 0

    var body: some View {
        if let agent = model.agent(id: agentId) {
            let threadId = model.threadId(for: agent.id)
            let skillList = skillSuggestions
            HStack(spacing: 0) {
            VStack(spacing: 0) {
                ChatHeader(agent: agent, threads: threads, openTabs: openTabs, extras: extras, messages: messages)
                Rectangle().fill(Theme.line).frame(height: 1)
                if let coding = threads.first(where: { $0.id == threadId && $0.isCoding }) {
                    CodingBar(thread: coding)
                }
                // A fresh scroll view per thread: a short thread must not inherit a long one's offset.
                MessagesList(agent: agent, messages: messages,
                             newAfter: model.newDividerAfter[agent.id], extras: extras)
                    .id(threadId ?? "draft-\(agent.id)")
                VStack(spacing: 0) {
                    if !skillList.isEmpty {
                        SkillSuggestionList(skills: skillList, highlighted: min(skillHighlight, skillList.count - 1),
                                            assigned: assignedSkillIds(agent)) { pickSkill($0) }
                            .frame(maxWidth: 760)
                            .padding(.horizontal, 24)
                    }
                    if let reply = model.replyTo[agent.id], reply.threadId == threadId {
                        ChatReplyBar(ref: reply.ref) { model.replyTo[agent.id] = nil }
                            .frame(maxWidth: 760)
                            .padding(.horizontal, 24)
                    }
                    Composer(agent: agent, text: $draft, config: composerConfig(agent, threadId: threadId))
                }
            }
            .background(Theme.ground)
            if let pane = model.sidePanes[agent.id], !pane.tabs.isEmpty {
                Rectangle().fill(Theme.line).frame(width: 1)
                ChatSidePane(agent: agent, chatThreadId: threadId, state: pane)
                    .frame(width: 380)
                    .transition(.move(edge: .trailing))
            }
            }
            .background(Theme.ground)
            .onChange(of: draft) { skillHighlight = 0 }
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
            .task(id: agent.id) { await observeTabs(agent.id) }
            .task(id: threadId) { await observeMessages(threadId) }
            .task(id: threadId) { await observeExtras(threadId) }
        } else {
            ContentUnavailableView("No Agent Selected", systemImage: "person.crop.circle.badge.questionmark",
                                   description: Text("Pick an agent on the left, or create one with +."))
        }
    }

    private var skillSuggestions: [Skill] {
        #if DEBUG
        if model.debugSkillPicker, draft.isEmpty { return Array(model.skills.prefix(6)) }
        #endif
        guard let query = SkillMentions.currentQuery(draft) else { return [] }
        return Array(SkillMentions.matches(query, skills: model.skills).prefix(8))
    }

    private func assignedSkillIds(_ agent: Agent) -> Set<String> {
        Set(((try? model.database?.assignedSkills(agentId: agent.id)) ?? []).map(\.id))
    }

    private func pickSkill(_ skill: Skill) {
        draft = SkillMentions.insert(skill.slug, into: draft)
        skillHighlight = 0
        model.composerFocusToken += 1
    }

    private func composerConfig(_ agent: Agent, threadId: String?) -> ComposerConfig {
        var config = ComposerConfig(
            threadId: threadId, focusToken: model.composerFocusToken, error: model.sendError,
            send: { model.send($0, agentId: agent.id) }, stop: { model.stop(agentId: agent.id) },
            placeholder: placeholder(agent),
            onTab: {
                let list = skillSuggestions
                guard !list.isEmpty else { return false }
                pickSkill(list[min(skillHighlight, list.count - 1)])
                return true
            },
            onArrow: { up in
                let list = skillSuggestions
                guard !list.isEmpty else { return false }
                skillHighlight = (min(skillHighlight, list.count - 1) + (up ? list.count - 1 : 1)) % list.count
                return true
            })
        config.nextPromptKey = threadId.map(NextPromptKey.thread)
        let onMain = !model.isOnSideThread(agent.id)
        config.plusMenu = ComposerPlusMenu(
            useSkill: {
                if !draft.isEmpty, !draft.hasSuffix(" "), !draft.hasSuffix("\n") { draft += " " }
                draft += "$"
                model.composerFocusToken += 1
            },
            sideQuestion: threadId == nil ? nil : { model.openSidePane(.sideQuestion, agentId: agent.id) },
            newChat: onMain && threadId != nil ? { model.startNewChat(agentId: agent.id) } : nil)
        config.sendsWhileBusy = true
        config.busyHelper = agent.whileWorking.resolved(appDefault: model.whileWorkingDefault) == .steer
            ? String(localized: "Return stops this reply and sends your message now.")
            : String(localized: "Return queues your message until this reply is done.")
        if let threadId {
            config.queued = model.queuedMessages[threadId] ?? []
            config.removeQueued = { model.removeQueued(threadId: threadId, at: $0) }
        }
        return config
    }

    private func placeholder(_ agent: Agent) -> String? {
        if model.draftThreadAgents.contains(agent.id) { return String(localized: "New thread with \(agent.name)") }
        if model.selectedThreadByAgent[agent.id] != nil { return String(localized: "Message \(agent.name) in this thread") }
        return nil
    }

    private func observeThreads(_ agentId: String) async {
        guard let db = model.database else { return }
        threads = []
        do {
            for try await value in db.observeThreads(agentId: agentId) {
                threads = value
                model.refreshMainThread(agentId)
            }
        } catch {}
    }

    private func observeTabs(_ agentId: String) async {
        guard let db = model.database else { return }
        openTabs = []
        do {
            for try await value in db.observeOpenTabs(agentId: agentId) { openTabs = value }
        } catch {}
    }

    private func observeExtras(_ threadId: String?) async {
        extras = ThreadExtras()
        guard let db = model.database, let threadId else { return }
        do {
            for try await value in db.observeThreadExtras(threadId: threadId) { extras = value }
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

/// The agent's main chat tab, its open side-thread tabs (a draft "New Thread" tab too), "+" and ▾.
private struct ChatHeader: View {
    @Environment(AppModel.self) private var model
    let agent: Agent
    let threads: [ChatThread]
    let openTabs: [String]
    var extras = ThreadExtras()
    var messages: [ChatMessage] = []

    var body: some View {
        let onSide = model.isOnSideThread(agent.id)
        HStack(spacing: 6) {
            Button {
                model.openThread(nil, agentId: agent.id)
            } label: {
                HStack(spacing: 8) {
                    AgentAvatar(name: agent.name, color: agent.color, size: 26, spaceColor: model.spaceColor(for: agent))
                    Text(agent.name).font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.text)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(maxWidth: 170, alignment: .leading)
                        .fixedSize(horizontal: true, vertical: false)
                }
                .padding(.leading, 4)
                .padding(.trailing, 10)
                .frame(height: 34)
                .background(RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(onSide ? .clear : Theme.card))
                .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(onSide ? .clear : Theme.lineStrong))
                .contentShape(Rectangle())
            }
            .buttonStyle(CBPlainFocusStyle(radius: 9))
            .focusEffectDisabled()
            .help(model.space(for: agent).map { "\(agent.name) · \($0.name)" } ?? agent.name)
            .layoutPriority(3)
            .accessibilityLabel("\(agent.name), main chat")
            .accessibilityAddTraits(onSide ? [] : [.isSelected])

            Rectangle().fill(Theme.line).frame(width: 1, height: 20).padding(.horizontal, 2)

            ThreadTabStrip(agent: agent, threads: threads, openTabs: openTabs)
                .frame(maxWidth: .infinity, alignment: .leading)
                .layoutPriority(1)

            if !extras.pins.isEmpty {
                PinnedMessagesButton(agent: agent, pins: extras.pins, messages: messages)
                    .layoutPriority(2)
            }

            // The full chip when it fits, else provider mark + short model name.
            ViewThatFits(in: .horizontal) {
                ModelChip(agent: agent, providers: model.providers).fixedSize()
                ModelChip(agent: agent, providers: model.providers, compact: true).fixedSize()
            }
            .layoutPriority(2)

            Button {
                model.selectAgent(agent.id)
                model.inspectorPage = .main
                model.inspectorOpen.toggle()
            } label: { Image(systemName: "slider.horizontal.3") }
                .buttonStyle(CBIconButtonStyle(on: model.inspectorOpen && model.selectedAgentId == agent.id, bordered: true))
                .help("Agent Settings")
                .accessibilityLabel("Agent Settings")
        }
        .padding(.leading, 12)
        .padding(.trailing, 14)
        .frame(height: 52)
        .background(Theme.ground)
    }
}

/// Open side threads as tabs. Tabs that don't fit are hidden (they stay in ▾); the active tab always shows.
private struct ThreadTabStrip: View {
    @Environment(AppModel.self) private var model
    let agent: Agent
    let threads: [ChatThread]
    let openTabs: [String]

    struct Tab: Identifiable, Equatable {
        /// A thread id, or "draft".
        var id: String
        var title: String
        var isDraft: Bool
    }

    static let draftId = "draft"

    var tabs: [Tab] {
        var list = openTabs.compactMap { id in
            threads.first { $0.id == id }.map { Tab(id: id, title: $0.title, isDraft: false) }
        }
        if model.draftThreadAgents.contains(agent.id) {
            list.append(Tab(id: Self.draftId, title: String(localized: "New Thread"), isDraft: true))
        }
        return list
    }

    var activeId: String? {
        if model.draftThreadAgents.contains(agent.id) { return Self.draftId }
        return model.selectedThreadByAgent[agent.id]
    }

    var body: some View {
        GeometryReader { geometry in
            let tabs = self.tabs
            let widths = tabs.map { Self.width(ThreadTabTitle.short($0.title)) + 6 }
            let active = tabs.firstIndex { $0.id == activeId }
            // "+" and ▾ need about 62 points.
            let shown = ThreadTabLayout.visible(widths, active: active, available: Double(geometry.size.width) - 62)
            HStack(spacing: 6) {
                ForEach(shown, id: \.self) { index in
                    ThreadTabView(agent: agent, tab: tabs[index], active: tabs[index].id == activeId)
                }
                if agent.projectPath != nil {
                    // A coding agent: + offers New Coding Chat beside New Thread (PRD 7.18).
                    CBMenuButton(accessibilityLabel: String(localized: "New")) {
                        Image(systemName: "plus").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.muted)
                            .frame(width: 28, height: 28)
                            .contentShape(Rectangle())
                    } menu: {
                        CBMenu(width: 260) {
                            CBMenuRow(title: String(localized: "New Thread"), subtitle: String(localized: "A side thread with \(agent.name)"),
                                      symbol: "plus") { model.newThread(agentId: agent.id) }
                            CBMenuRow(title: String(localized: "New Coding Chat…"),
                                      subtitle: URL(fileURLWithPath: agent.projectPath ?? "").lastPathComponent
                                        + " · " + (agent.worktreeByDefault ? String(localized: "New Worktree") : String(localized: "Checkout")),
                                      symbol: "arrow.triangle.branch") { model.mainSheet = .newCodingChat(agentId: agent.id) }
                        }
                    }
                    .help("New Thread or Coding Chat")
                } else {
                    Button { model.newThread(agentId: agent.id) } label: {
                        Image(systemName: "plus").font(.system(size: 13, weight: .semibold))
                    }
                    .buttonStyle(CBIconButtonStyle(size: 28))
                    .help("New Thread (⌘T)")
                    .accessibilityLabel("New Thread")
                }
                ThreadPickerButton(agent: agent, threads: threads)
            }
            .frame(maxHeight: .infinity, alignment: .center)
        }
        .frame(height: 34)
        .frame(minWidth: 70)
    }

    /// The tab's width at 13 pt: title, padding, and the leading icon or ✕.
    static func width(_ title: String) -> Double {
        let text = (title as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 13)]).width
        return Double(ceil(text)) + 20 + 19
    }
}

private struct ThreadTabView: View {
    @Environment(AppModel.self) private var model
    let agent: Agent
    let tab: ThreadTabStrip.Tab
    let active: Bool
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 6) {
            Group {
                if hovering {
                    Button {
                        model.closeTab(tab.isDraft ? nil : tab.id, agentId: agent.id)
                    } label: {
                        Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).foregroundStyle(Theme.muted)
                            .frame(width: 13, height: 13)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .focusEffectDisabled()
                    .accessibilityLabel("Close \(tab.title)")
                } else {
                    Image(systemName: tab.isDraft ? "square.and.pencil" : "arrow.triangle.branch")
                        .font(.system(size: 11, weight: .medium))
                        .frame(width: 13, height: 13)
                }
            }
            Text(ThreadTabTitle.short(tab.title)).font(.system(size: 13)).lineLimit(1).fixedSize()
        }
        .foregroundStyle(active ? Theme.text : Theme.muted)
        .padding(.horizontal, 10)
        .frame(height: 30)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
            .fill(active ? Theme.card : (hovering ? Theme.card.opacity(0.6) : .clear)))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
            .strokeBorder(active ? Theme.lineStrong : .clear))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture {
            if tab.isDraft { model.newThread(agentId: agent.id) } else { model.openThread(tab.id, agentId: agent.id) }
        }
        .help(tab.title)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(tab.title)
        .accessibilityAddTraits(active ? [.isButton, .isSelected] : [.isButton])
    }
}

/// ▾: New Thread, then every side thread newest first with its time (and a source tag for task,
/// routine and workflow threads). Choosing one opens it as a tab, or focuses its tab.
private struct ThreadPickerButton: View {
    @Environment(AppModel.self) private var model
    let agent: Agent
    let threads: [ChatThread]

    var body: some View {
        let main = model.mainThreadByAgent[agent.id]
        let side = threads.filter { $0.id != main }
        CBMenuButton(accessibilityLabel: String(localized: "All Threads")) {
            Image(systemName: "chevron.down").font(.system(size: 10, weight: .semibold)).foregroundStyle(Theme.muted)
                .frame(width: 24, height: 28)
                .contentShape(Rectangle())
        } menu: {
            CBMenu(width: 320) {
                CBMenuRow(title: String(localized: "New Thread"), symbol: "plus") { model.newThread(agentId: agent.id) }
                if !side.isEmpty {
                    CBMenuSeparator()
                    ScrollView {
                        VStack(spacing: 1) {
                            ForEach(side) { thread in
                                let tag = thread.source == .chat ? "" : " · \(UsageLabel.source(thread.source.rawValue))"
                                CBMenuRow(title: thread.title, subtitle: ThreadTime.string(thread.updatedAt) + tag,
                                          checked: thread.id == model.selectedThreadByAgent[agent.id]) {
                                    model.openThread(thread.id, agentId: agent.id)
                                }
                            }
                        }
                    }
                    .frame(maxHeight: 360)
                    .fixedSize(horizontal: false, vertical: side.count < 8)
                }
            }
        }
        .help("All Threads")
    }
}

/// "9:47 AM" today, else a short date.
enum ThreadTime {
    static func string(_ ms: Int64, now: Date = Date()) -> String {
        let date = Date(timeIntervalSince1970: TimeInterval(ms) / 1000)
        if Calendar.current.isDate(date, inSameDayAs: now) {
            return date.formatted(date: .omitted, time: .shortened)
        }
        return date.formatted(.dateTime.month(.abbreviated).day())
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
            ModelMenuContent(agent: agent, providers: providers)
        }
        .help("\(info.name) · \(info.modelName(agent.model)) · \(account?.displayName ?? "")")
    }
}

/// Provider, model, effort and account for an agent; shared by the chat header's chip and the inspector's
/// Model row.
struct ModelMenuContent: View {
    @Environment(AppModel.self) private var model
    let agent: Agent
    let providers: [ProviderID: ProviderStatus]

    var body: some View {
        let info = agent.provider.info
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
}
