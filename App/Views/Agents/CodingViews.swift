import AppKit
import CrewbaseCore
import SwiftUI

extension Permission {
    var title: String {
        switch self {
        case .standard: String(localized: "Standard")
        case .developer: String(localized: "Developer")
        case .full: String(localized: "Full Access")
        }
    }

    var help: String {
        switch self {
        case .standard:
            String(localized: "The agent can read files, search the web and edit files in its workspace and added folders. Other actions are blocked.")
        case .developer:
            String(localized: "The agent runs commands in its project: builds, tests, the app and local git. Pushing, pull requests, deleting files and anything outside the project ask you first in the chat.")
        case .full:
            String(localized: "Full Access lets this agent run any command and change any file on your Mac without asking. Use it only for agents you trust.")
        }
    }
}

/// Permissions › Developer: what runs without asking, and the rules saved with Always Allow.
struct DeveloperRulesList: View {
    @Environment(AppModel.self) private var model
    let agent: Agent

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            let claude = agent.provider == .claude
            CBCard {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Auto Mode").font(.system(size: 13.5))
                        Text("Claude Code decides which actions are safe to run.").font(.system(size: 12)).foregroundStyle(Theme.muted)
                    }
                    Spacer()
                    Toggle(String(localized: "Auto Mode"),
                           isOn: Binding(get: { agent.autoMode },
                                         set: { on in model.changeAgentSettings(agent.id) { $0.autoMode = on } }))
                        .toggleStyle(.cb)
                        .labelsHidden()
                        .disabled(!claude && !agent.autoMode)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
            }
            HelpText(text: !claude
                     ? String(localized: "Auto Mode works with Claude agents only.")
                     : agent.autoMode
                     ? String(localized: "A safety check reviews each action: routine work runs, and risky actions like force pushes, downloading and running code, or deleting infrastructure are blocked. Anything it still asks about comes here as an Allow card. .env files stay off-limits.")
                     : String(localized: "Off: commands run without asking only when they're on the list below."))
                .foregroundStyle(Theme.muted)
            PageSection(title: String(localized: "Runs without Asking"))
            CBCard {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach([String(localized: "Reading the repo, building and testing"),
                             String(localized: "Running the app and dev servers"),
                             String(localized: "git status, diff, add, commit, switch"),
                             String(localized: "gh pr view, checks and status, and gh api reads"),
                             String(localized: "Shell loops and scripts in its scratchpad")], id: \.self) { line in
                        Text(line).font(.system(size: 12.5)).foregroundStyle(Theme.text)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            PageSection(title: String(localized: "Always Allowed"))
            CBCard {
                if agent.allowedCommands.isEmpty {
                    Text("Nothing yet. Always Allow on a card adds the command here.")
                        .font(.system(size: 12.5)).foregroundStyle(Theme.faint)
                        .padding(.horizontal, 12).padding(.vertical, 9)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                ForEach(agent.allowedCommands, id: \.self) { rule in
                    HStack {
                        Text(rule).font(.system(size: 12.5, design: .monospaced)).foregroundStyle(Theme.text)
                        Spacer()
                        Button {
                            model.changeAgentSettings(agent.id) { $0.allowedCommands.removeAll { $0 == rule } }
                        } label: { Image(systemName: "minus.circle") }
                            .buttonStyle(CBIconButtonStyle(size: 24))
                            .help("Remove")
                            .accessibilityLabel("Remove \(rule)")
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 5)
                    if rule != agent.allowedCommands.last { CBDivider() }
                }
            }
            PageSection(title: String(localized: "Asks First"))
            HelpText(text: String(localized: "git push, gh pr create and merge, deleting files or branches, force pushes, and anything outside the project."))
                .foregroundStyle(Theme.muted)
        }
        .padding(.top, 6)
    }
}

/// Agent Settings › Code (PRD 7.18): the project, where new coding chats start, and the local files a
/// new worktree needs.
struct CodePage: View {
    @Environment(AppModel.self) private var model
    let agent: Agent

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HelpText(text: String(localized: "Setting a project makes this a coding agent: it works in the repo, can run commands with Developer access, and gets New Coding Chat beside its tabs."))
            PageSection(title: String(localized: "Project"))
            CBCard {
                if let path = agent.projectPath {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(URL(fileURLWithPath: path).lastPathComponent).font(.system(size: 13.5, weight: .semibold))
                        Text(path).font(.system(size: 11.5, design: .monospaced)).foregroundStyle(Theme.muted)
                            .lineLimit(2).truncationMode(.middle).textSelection(.enabled)
                        if let branch = Worktree.currentBranch(path) {
                            Text("On \(branch)").font(.system(size: 12)).foregroundStyle(Theme.faint)
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    CBDivider()
                }
                HStack(spacing: 8) {
                    Button(agent.projectPath == nil ? String(localized: "Choose Project Folder…") : String(localized: "Change…")) {
                        if let path = model.chooseProjectFolder(startingAt: agent.projectPath) {
                            model.setProject(path, agentId: agent.id)
                        }
                    }
                    .buttonStyle(.cb(agent.projectPath == nil ? .primary : .secondary, .small))
                    if agent.projectPath != nil {
                        Button(String(localized: "Remove")) { model.setProject(nil, agentId: agent.id) }
                            .buttonStyle(.cb(.secondary, .small))
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
            }
            if agent.projectPath != nil {
                PageSection(title: String(localized: "New Chats Start In"))
                CBSegmented(selection: Binding(get: { agent.worktreeByDefault },
                                               set: { value in model.changeAgentSettings(agent.id) { $0.worktreeByDefault = value } }),
                            options: [(true, String(localized: "New Worktree")), (false, String(localized: "Checkout"))], compact: true)
                HelpText(text: agent.worktreeByDefault
                         ? String(localized: "Each coding chat gets its own folder beside the repo and its own branch.")
                         : String(localized: "Coding chats edit the repo folder directly, on its current branch."))
                PageSection(title: String(localized: "Copy into New Worktrees"))
                CBCard {
                    ForEach(agent.worktreeCopyFiles, id: \.self) { file in
                        HStack {
                            Text(file).font(.system(size: 12.5, design: .monospaced)).lineLimit(1).truncationMode(.middle)
                            Spacer()
                            Button {
                                model.changeAgentSettings(agent.id) { $0.worktreeCopyFiles.removeAll { $0 == file } }
                            } label: { Image(systemName: "minus.circle") }
                                .buttonStyle(CBIconButtonStyle(size: 24))
                                .accessibilityLabel("Remove \(file)")
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 5)
                        CBDivider()
                    }
                    Button(String(localized: "Add File…")) { addCopyFile() }
                        .buttonStyle(CBLinkButtonStyle())
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                }
                HelpText(text: String(localized: "Local files the build needs that git doesn't track, like signing settings. .env files are never copied."))
                if agent.permission == .standard {
                    HelpText(text: String(localized: "This agent has Standard access, so it can't run commands. Choose Developer in Permissions."))
                        .foregroundStyle(Theme.waiting)
                }
            }
        }
    }

    private func addCopyFile() {
        guard let project = agent.projectPath else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.showsHiddenFiles = true
        panel.directoryURL = URL(fileURLWithPath: project)
        panel.prompt = String(localized: "Add")
        NSApp.activate()
        guard panel.runModal() == .OK else { return }
        let root = project.hasSuffix("/") ? project : project + "/"
        let files = panel.urls.map(\.path).filter { $0.hasPrefix(root) && !Worktree.isSecretEnv($0) }
            .map { String($0.dropFirst(root.count)) }
        model.changeAgentSettings(agent.id) { agent in
            for file in files where !agent.worktreeCopyFiles.contains(file) { agent.worktreeCopyFiles.append(file) }
        }
    }
}

/// New Coding Chat (PRD 7.18): project, New Worktree or the checkout, branch, and the task.
struct NewCodingChatSheet: View {
    @Environment(AppModel.self) private var model
    let agentId: String
    @State private var project = ""
    @State private var useWorktree = true
    @State private var branch = ""
    @State private var branchEdited = false
    @State private var base = ""
    @State private var task = ""
    @State private var error: String?
    @State private var starting = false

    var body: some View {
        let agent = model.agent(id: agentId)
        let branches = project.isEmpty ? [] : Worktree.branches(project)
        CBSheetPanel(title: String(localized: "New Coding Chat"), width: 520, close: { model.mainSheet = nil }) {
            CBFieldLabel(title: String(localized: "Project")) {
                HStack(spacing: 8) {
                    Text(project.isEmpty ? String(localized: "No project") : URL(fileURLWithPath: project).lastPathComponent)
                        .font(.system(size: 13.5, weight: .semibold))
                    Text(project).font(.system(size: 11.5, design: .monospaced)).foregroundStyle(Theme.muted)
                        .lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Button(String(localized: "Change…")) {
                        if let path = model.chooseProjectFolder(startingAt: project.isEmpty ? nil : project) {
                            project = path
                            base = Worktree.currentBranch(path) ?? ""
                        }
                    }
                    .buttonStyle(.cb(.secondary, .small))
                }
            }
            CBFieldLabel(title: String(localized: "Where to Work")) {
                CBSegmented(selection: $useWorktree, options: [(true, String(localized: "New Worktree")),
                                                              (false, String(localized: "Work in the Checkout"))])
            }
            if useWorktree {
                HStack(alignment: .top, spacing: 10) {
                    CBFieldLabel(title: String(localized: "Branch")) {
                        CBTextField(placeholder: "fix/…", text: Binding(get: { branch }, set: { branch = $0; branchEdited = true }))
                    }
                    CBFieldLabel(title: String(localized: "From")) {
                        CBSelect(label: String(localized: "From"), selection: $base, options: branches.map { ($0, $0) })
                    }
                    .frame(width: 170)
                }
                if let files = agent?.worktreeCopyFiles, !files.isEmpty {
                    Text("Copied into the worktree: \(files.joined(separator: ", ")). .env files are never copied.")
                        .font(.system(size: 11.5)).foregroundStyle(Theme.faint)
                }
            } else if let current = Worktree.currentBranch(project) {
                Text("Works in the repo folder on \(current).").font(.system(size: 11.5)).foregroundStyle(Theme.faint)
            }
            CBFieldLabel(title: String(localized: "What Should \(agent?.name ?? "the Agent") Do?")) {
                CBTextEditor(placeholder: String(localized: "Describe the change, and say if you want a PR."), text: $task,
                             minHeight: 70)
            }
            if let error { Text(error).font(.system(size: 12)).foregroundStyle(Theme.error) }
        } footer: {
            Button(starting ? String(localized: "Starting…") : String(localized: "Start"), action: start)
                .buttonStyle(.cbPrimary)
                .disabled(project.isEmpty || starting || (useWorktree && (branch.isEmpty || base.isEmpty)))
                .keyboardShortcut(.defaultAction)
        }
        .onAppear {
            guard let agent else { return }
            project = agent.projectPath ?? ""
            useWorktree = agent.worktreeByDefault
            base = project.isEmpty ? "" : (Worktree.currentBranch(project) ?? "")
        }
        .onChange(of: task) {
            if !branchEdited { branch = Worktree.branchName(for: task, existing: Set(branches)) }
        }
    }

    private func start() {
        guard let agent = model.agent(id: agentId), !project.isEmpty else { return }
        starting = true
        error = nil
        let request = CodingChatRequest(agentId: agentId, projectPath: project, useWorktree: useWorktree,
                                        branch: branch.isEmpty ? Worktree.branchName(for: task) : branch,
                                        baseBranch: base, title: task, copyFiles: agent.worktreeCopyFiles)
        Task {
            switch await model.startCodingChat(request, task: task) {
            case .success: model.mainSheet = nil
            case let .failure(failure):
                error = failure.message
                starting = false
            }
        }
    }
}

/// Under the chat header in a coding chat: the project, branch and worktree, the PR, and Remove
/// Worktree.
struct CodingBar: View {
    @Environment(AppModel.self) private var model
    let thread: ChatThread
    @State private var confirmRemove = false

    var body: some View {
        HStack(spacing: 8) {
            Label {
                Text(URL(fileURLWithPath: thread.projectPath ?? "").lastPathComponent)
            } icon: { Image(systemName: "folder") }
            if let branch = thread.branch {
                Label { Text(branch).font(.system(size: 12, design: .monospaced)).lineLimit(1) } icon: { Image(systemName: "arrow.triangle.branch") }
                    .fixedSize()
            }
            Text(thread.worktreePath != nil ? String(localized: "Worktree") : String(localized: "Checkout"))
                .foregroundStyle(Theme.faint)
            if let url = thread.prURL, let link = URL(string: url) {
                Link(destination: link) {
                    Text("PR #\(link.lastPathComponent)").foregroundStyle(Theme.accentText)
                }
            }
            if let step = model.currentPlanStep(threadId: thread.id) {
                // The step gives way first: the project, branch and buttons keep their width.
                Label { Text(step).lineLimit(1).truncationMode(.middle) } icon: { Image(systemName: "checklist") }
                    .foregroundStyle(Theme.working)
                    .layoutPriority(-1)
                    .help(step)
                    .accessibilityLabel("Plan Step: \(step)")
            }
            Spacer()
            if let server = model.devServers[thread.id] {
                HStack(spacing: 6) {
                    Circle().fill(server.running ? Theme.success : Theme.faint).frame(width: 7, height: 7)
                    Text(server.url.map { $0.replacingOccurrences(of: "http://", with: "") } ?? server.command)
                        .font(.system(size: 12, design: .monospaced)).lineLimit(1)
                    if let url = server.url.flatMap(URL.init(string:)) {
                        Button(String(localized: "Open")) { NSWorkspace.shared.open(url) }.buttonStyle(CBLinkButtonStyle())
                    }
                    Button(String(localized: "Stop")) { model.devServerManager?.stop(key: thread.id) }.buttonStyle(CBLinkButtonStyle())
                }
                .padding(.horizontal, 8)
                .frame(height: 22)
                .background(Capsule().fill(Theme.card))
                .help(server.command)
            }
            if let dir = thread.workDir {
                Button(String(localized: "Show in Finder")) { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: dir)]) }
                    .buttonStyle(CBLinkButtonStyle())
            }
            if thread.worktreePath != nil {
                Button(String(localized: "Remove Worktree…")) { confirmRemove = true }
                    .buttonStyle(CBLinkButtonStyle())
                    .confirmationDialog(String(localized: "Remove this worktree?"), isPresented: $confirmRemove) {
                        Button(String(localized: "Remove Worktree"), role: .destructive) {
                            model.removeWorktree(threadId: thread.id, deleteBranch: false)
                        }
                        Button(String(localized: "Remove Worktree and Branch"), role: .destructive) {
                            model.removeWorktree(threadId: thread.id, deleteBranch: true)
                        }
                    } message: {
                        Text("The folder is deleted, with any changes that aren't committed. The chat stays.")
                    }
            }
        }
        .font(.system(size: 12))
        .foregroundStyle(Theme.muted)
        .labelStyle(.titleAndIcon)
        .padding(.horizontal, 16)
        .frame(height: 30)
        .background(Theme.pane)
        .overlay(alignment: .bottom) { CBDivider() }
    }
}

/// In a channel, on a coding member's messages (PRD 7.18): its coding chat's branch and state, the
/// review round, and Open Tab. Allow cards of that chat show here too.
struct HandoffWorkCard: View {
    @Environment(AppModel.self) private var model
    let threadId: String
    let agentId: String
    let round: Int

    var body: some View {
        let thread = try? model.database?.thread(id: threadId)
        let busy = model.isThreadBusy(threadId)
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "arrow.triangle.branch").foregroundStyle(Color(hex: 0xA78BFA))
                Text(thread?.branch ?? thread?.title ?? "").font(.system(size: 12, design: .monospaced)).lineLimit(1)
                Text(URL(fileURLWithPath: thread?.projectPath ?? "").lastPathComponent).foregroundStyle(Theme.faint)
                if busy {
                    Text("Working…").foregroundStyle(Theme.waiting)
                } else {
                    Text("Round \(round) of \(CodingHandoff.maxRounds)").foregroundStyle(Theme.faint)
                }
                Spacer()
                Button(String(localized: "Open Tab")) { model.openThread(threadId, agentId: agentId) }
                    .buttonStyle(.cb(.secondary, .small))
            }
            .font(.system(size: 12))
            ForEach(model.commandPrompts(threadId: threadId)) { request in
                CommandAllowCard(request: request)
            }
        }
        .padding(10)
        .frame(maxWidth: 560, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous).fill(Theme.pane))
        .overlay(RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous).strokeBorder(Theme.lineStrong))
    }
}
