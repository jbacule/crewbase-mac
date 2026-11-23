#if DEBUG
import AppKit
import CrewbaseCore
import Foundation
import SwiftUI

/// Debug-only launch arguments that drive the app without clicking, for smoke tests:
///   -debugModel codex:gpt-6-luna[:low]   switch the selected agent's provider, model and effort
///   -debugAccount <account id>|default   set the selected agent's account
///   -debugSend "first||second"           send messages in order, each after the previous run ends
///   -debugStopAfter 2                    stop the last message's run after N seconds
///   -debugTestConnection claude,codex    run Test Connection for each provider in order
///   -debugSettings providers:claude      open Settings at a section (and provider)
///   -debugAddAccountSheet claude         show the Add Account sheet (ready state; nothing is run)
///   -debugRingPopover YES                show the first usage ring's popover
///   -debugReport /tmp/report.json        write Test Connection results and ring data as JSON
///   -debugCreateSpace "Name|Brief"      create a space (or reuse one with that name) and show it
///   -debugSpaceMemory "fact"            add a shared memory to that space
///   -debugNewAgent "Name"               create an agent in the shown space and select it
///   -debugSelectAgent "Name"            select an agent by name
///   -debugMoveToSpace "Name"|personal   move the selected agent (no confirmation)
///   -debugAssignSkill code-review,…     assign catalog skills to the selected agent
///   -debugAttach /path/a.txt,/path/b    attach files to the next message
///   -debugSpaceFilter all|personal|Name show a space in the agents list
///   -debugInspector main|memories|…     open the agent settings inspector at a page
///   -debugSheet move:Name|delete|newSpace  show a main-window dialog
///   -debugArea library                  switch areas (after sending)
///   -debugLibraryAgent "Name"           show one agent's files in the Library
///   -debugPreview "file name"           open a Library file's Quick Look preview
///   -debugSpaceSettings "Name"          open Settings › Spaces at a space
///   -debugDumpPrompt /tmp/prompt.txt    write the selected agent's system prompt (as a Claude run gets it)
///   -debugDeleteAgents "A,B"            delete agents by name (cleanup)
///   -debugDeleteSpaces "A,B"            delete spaces by name, moving any agents to Personal (cleanup)
///   -debugWindowSize 980x680            resize the main window
///   -debugPinAgents "A,B"               pin agents to the dock; -debugUnpinAgents "A,B" unpins
///   -debugDockEdge left|right           move the dock to an edge (saved like the setting)
///   -debugDock collapsed|picker|"Name"  show the dock tab, the "+" picker, or the quick chat on an agent
///   -debugDockSend "text"               send from the quick chat and wait for the reply to stream
///   -debugDockMidSnapshot /tmp/mid.png  snapshot every window while that reply is streaming
///   -debugDockBackground "text"         ⌘Return from the quick chat: run it as a background task
///   -debugCloseMain YES                 close the main window while the dock reply streams
///   -debugReopenMain YES                reopen the main window at the end (like the Dock icon)
///   -debugMenuBarSnapshot /tmp/menu.png render the menu bar extra's content (and its icon) to PNGs
///   -debugLoginItem status|cycle        log launch-at-login status; cycle registers then unregisters
///   -debugDeleteRoutines "A,B"          delete routines by name (cleanup); -debugDeleteTasks all|"text"
///   -debugTask "Agent|prompt"           start a background task and wait for it to end
///   -debugRoutine "Name|Agent|freq[:day]|HH:mm|instruction"  create (or update) a routine; freq is
///                                        hourly|daily|weekdays|weekly:<0-6>|monthly:<1-28>
///   -debugRoutineDueNextMinute YES      move that routine to the next minute and wait for the scheduler
///   -debugRoutineTestRun "Name"         Test Run a routine and wait for its note
///   -debugRoutineEditor "Name"|new      open the routine editor
///   -debugScheduleAgent "Name"          show Schedule filtered to an agent (like the inspector's row)
///   -debugHotKey default|<keyCode>:cmd,opt,ctrl,shift  set the dock shortcut (only saved if it registers)
///   -debugUsageRing 1                   click the Nth usage ring (opens Usage filtered to that account)
///   -debugUsageSpace all|personal|Name  set Usage's space filter; -debugUsageAgent "Name" its agent filter
///   -debugUsageMetric cost|tokens       -debugUsageDays 7|30|90   -debugUsageDimension model|agent|day|skill|source|space
///   -debugUsageHover 2026-11-21|last    show the daily chart's tooltip for a day
///   -debugUsageReport /tmp/usage.json   write the shown usage report (totals and every breakdown) as JSON
///   -debugRemoveApps github,jira@Acme   disconnect apps (Global, or in a space after @) and remove their secrets
///   -debugFakeApp github=http://127.0.0.1:8765[@Acme]  connect an app to a local stub server (loopback only)
///   -debugMarketplace apps|agents|skills  show a Marketplace page
///   -debugConnectSheet github[@Acme]    open the Connect sheet; with -debugConnectToken <fake> it submits that token
///   -debugAddCatalogAgent researcher    add a catalog agent to the shown space (logs its skills)
///   -debugCreateSkill "Name|description|body"   create a custom skill; -debugDeleteSkills "slug,slug" deletes
///   -debugImportSkill <github link>     import a SKILL.md and log it
///   -debugSkillSearch <text>            start the Skills search field with text (a link shows the import card)
///   -debugSkillSheet new|edit:slug|add:slug|delete:slug  open a skill dialog
///   -debugVaultItem "Name|api_key|value" create a vault item; -debugDeleteVault "A,B" deletes by name
///   -debugVaultSheet new                open the New Vault Item dialog (in Settings › Vault)
///   -debugFallbackOff "Acme:github"     turn on "Only Use This Space's Connection" for an app
///   -debugAppsReport /tmp/apps.json     write connections, the selected agent's app tools and prompt lines
///   -debugDeleteWorkflows "A,B"        delete workflows by name (cleanup)
///   -debugWorkflow "Name|acceptance|webhook|agent:AgentName|schedule:HH:mm|empty"  create (or rebuild) a test workflow
///   -debugOpenWorkflow "Name"|list      open a workflow's editor, or the list
///   -debugRunWorkflow "Name"            run it and wait until it finishes or pauses
///   -debugWorkflowMidSnapshot /tmp/w.png  snapshot windows right after that run stops or pauses
///   -debugApproveWorkflow approve|reject  answer the open workflow's waiting run and wait for the end
///   -debugWaitWebhookRun 90             wait up to N seconds for a webhook run of the open workflow
///   -debugWorkflowSelect "Step Title"   select a step (shows the inspector)
///   -debugWorkflowRuns YES              show the runs panel
///   -debugWorkflowReport /tmp/wf.json   write workflows, ids, webhook URLs and runs as JSON
///   -debugQuitWhenDone YES              quit after the automation finishes
///   Phase 9 arguments (About, shortcuts, Keychain check, canvas keyboard): see DebugPhase9.swift
///   Phase 10 arguments (channels, thread tabs, chat list filter and row menus): see DebugPhase10.swift
///   Phase 11 arguments (agent settings, forced usage limits, Queue and Steer, Notify Me): see DebugPhase11.swift
///   Phase 12 arguments (rich messages, attachments, message actions, Side Question): see DebugPhase12.swift
///   Phase 13 arguments (This Computer: island, dock, Hold ⌘Q, keep awake, Computer Use): see DebugPhase13.swift
///   Phase 14 arguments (the agent dock check: dock steps, full-height chat snapshots): see DebugPhase14.swift
///   -debugSettings appBehavior|island|agentDock|computerUse  opens a This Computer page
///   -debugSnapshot /tmp/shot.png         write PNGs of the main window (and other open windows as
///                                        shot-2.png, shot-3.png, …) when done
@MainActor
enum DebugAutomation {
    static func run(_ model: AppModel) {
        let defaults = UserDefaults.standard
        let modelArg = defaults.string(forKey: "debugModel")
        let accountArg = defaults.string(forKey: "debugAccount")
        let sendArg = defaults.string(forKey: "debugSend")
        let stopAfter = defaults.double(forKey: "debugStopAfter")
        let testArg = defaults.string(forKey: "debugTestConnection")
        let settingsArg = defaults.string(forKey: "debugSettings")
        let popover = defaults.bool(forKey: "debugRingPopover")
        let sheetArg = defaults.string(forKey: "debugAddAccountSheet")
        let snapshot = defaults.string(forKey: "debugSnapshot")
        let report = defaults.string(forKey: "debugReport")
        let phase3 = (["debugCreateSpace", "debugNewAgent", "debugSelectAgent", "debugSpaceSettings", "debugDumpPrompt",
                      "debugDeleteAgents", "debugDeleteSpaces", "debugInspector", "debugArea", "debugSpaceFilter",
                      "debugDock", "debugPinAgents", "debugUnpinAgents", "debugMenuBarSnapshot", "debugLoginItem",
                      "debugWindowSize", "debugDockEdge", "debugTask", "debugRoutine", "debugRoutineTestRun",
                      "debugRoutineEditor", "debugDeleteRoutines", "debugDeleteTasks", "debugScheduleAgent",
                      "debugHotKey", "debugUsageRing", "debugUsageSpace", "debugUsageAgent", "debugUsageMetric",
                      "debugUsageDays", "debugUsageDimension", "debugUsageHover", "debugUsageReport",
                      "debugRemoveApps", "debugFakeApp", "debugMarketplace", "debugConnectSheet", "debugAddCatalogAgent",
                      "debugCreateSkill", "debugDeleteSkills", "debugImportSkill", "debugSkillSearch", "debugSkillSheet",
                      "debugVaultItem", "debugDeleteVault", "debugVaultSheet", "debugFallbackOff", "debugAppsReport"]
            + DebugAutomation.workflowKeys + DebugAutomation.phase9Keys + DebugAutomation.phase10Keys
            + DebugAutomation.phase11Keys)
            .contains { defaults.string(forKey: $0) != nil }
            || DebugAutomation.phase12Keys.contains { defaults.string(forKey: $0) != nil }
            || DebugAutomation.phase13Keys.contains { defaults.string(forKey: $0) != nil }
            || DebugAutomation.phase14Keys.contains { defaults.string(forKey: $0) != nil }
            || DebugAutomation.phase15Keys.contains { defaults.string(forKey: $0) != nil }
            || DebugAutomation.phase18Keys.contains { defaults.string(forKey: $0) != nil }
            || DebugAutomation.phase21Keys.contains { defaults.string(forKey: $0) != nil }
            || DebugAutomation.phase22Keys.contains { defaults.string(forKey: $0) != nil }
        guard modelArg != nil || accountArg != nil || sendArg != nil || testArg != nil || settingsArg != nil
                || popover || snapshot != nil || phase3 else { return }
        Task {
            while model.selectedAgent == nil { try? await Task.sleep(for: .milliseconds(100)) }
            await runSpaces(model, defaults: defaults)
            await runMarketplaceSetup(model, defaults: defaults)
            await runPhase10Setup(model, defaults: defaults)
            await runPhase11Setup(model, defaults: defaults)
            await runPhase12Setup(model, defaults: defaults)
            await runPhase13Setup(model, defaults: defaults)
            let agent = model.selectedAgent ?? model.agents.first?.agent
            if let modelArg, let agent {
                let parts = modelArg.split(separator: ":").map(String.init)
                if parts.count >= 2, let provider = ProviderID(rawValue: parts[0]) {
                    let effort = parts.count >= 3 ? parts[2] : agent.effort
                    model.setModel(agentId: agent.id, provider: provider, model: parts[1], effort: effort)
                    log.info("debug: model set to \(modelArg, privacy: .public)")
                    try? await Task.sleep(for: .milliseconds(300))
                }
            }
            if let accountArg, let agent {
                model.setAgentAccount(agentId: agent.id, accountId: accountArg == "default" ? nil : accountArg)
                log.info("debug: account set to \(accountArg, privacy: .public)")
                try? await Task.sleep(for: .milliseconds(300))
            }
            let messages = (sendArg ?? "").components(separatedBy: "||").filter { !$0.isEmpty }
            for (index, text) in messages.enumerated() {
                if index > 0 { try? await Task.sleep(for: .milliseconds(500)) }
                model.send(text)
                log.info("debug: sent message \(index + 1, privacy: .public)")
                try? await Task.sleep(for: .milliseconds(300))
                if index == messages.count - 1, stopAfter > 0 {
                    try? await Task.sleep(for: .seconds(stopAfter))
                    model.stop()
                    log.info("debug: stop requested")
                }
                while model.isThreadBusy(model.selectedThreadId) {
                    try? await Task.sleep(for: .milliseconds(200))
                }
            }
            // Wait for detection so tests and screenshots see real provider state.
            while model.providers.isEmpty { try? await Task.sleep(for: .milliseconds(100)) }
            for name in (testArg ?? "").split(separator: ",") {
                guard let provider = ProviderID(rawValue: String(name)) else { continue }
                model.testConnection(provider)
                while model.testResults[provider] == .running || model.testResults[provider] == nil {
                    try? await Task.sleep(for: .milliseconds(200))
                }
            }
            if let settingsArg {
                let parts = settingsArg.split(separator: ":").map(String.init)
                let section = SettingsSection(name: parts[0]) ?? .providers
                model.openSettings(section, provider: parts.count > 1 ? ProviderID(rawValue: parts[1]) : nil)
                log.info("debug: settings opened at \(settingsArg, privacy: .public)")
            }
            if let sheetArg, let provider = ProviderID(rawValue: sheetArg) {
                try? await Task.sleep(for: .milliseconds(500))
                model.settingsSheet = .addAccount(SignInFlow(provider: provider))
            }
            if popover {
                while model.checkingSignIn { try? await Task.sleep(for: .milliseconds(100)) }
                try? await Task.sleep(for: .seconds(1))
                model.debugPopoverAccountId = model.ringAccounts.first?.id
                log.info("debug: ring popover for \(model.debugPopoverAccountId ?? "-", privacy: .public)")
            }
            await runAfterSend(model, defaults: defaults)
            await runDock(model, defaults: defaults)
            await runTasksAndSchedule(model, defaults: defaults)
            await runUsage(model, defaults: defaults)
            await runMarketplaceScreens(model, defaults: defaults)
            await runWorkflows(model, defaults: defaults)
            await runPhase10(model, defaults: defaults)
            await runPhase11(model, defaults: defaults)
            await runPhase12(model, defaults: defaults)
            await runPhase13(model, defaults: defaults)
            await runPhase14(model, defaults: defaults)
            await runPhase15(model, defaults: defaults)
            await runPhase18(model, defaults: defaults)
            await runPhase21(model, defaults: defaults)
            await runPhase22(model, defaults: defaults)
            await runPhase9(model, defaults: defaults)
            if let snapshot {
                // Another app's "Hide Others" can hide Crewbase mid-run; snapshots need its windows on screen.
                if NSApp.isHidden { NSApp.unhide(nil) }
                try? await Task.sleep(for: .seconds(2.5))
                writeSnapshots(to: snapshot)
            }
            if let report { writeReport(model, to: report) }
            log.info("debug: automation finished")
            if defaults.bool(forKey: "debugQuitWhenDone") {
                try? await Task.sleep(for: .milliseconds(500))
                NSApp.terminate(nil)
            }
        }
    }

    private static func agent(named name: String, _ model: AppModel) -> Agent? {
        model.agents.first { $0.agent.name.caseInsensitiveCompare(name) == .orderedSame }?.agent
    }

    private static func space(named name: String, _ model: AppModel) -> Space? {
        model.spaces.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }
    }

    /// Phase 3 setup steps that run before any message is sent.
    private static func runSpaces(_ model: AppModel, defaults: UserDefaults) async {
        let pause = { try? await Task.sleep(for: .milliseconds(400)) }
        for name in (defaults.string(forKey: "debugDeleteAgents") ?? "").split(separator: ",") {
            if let agent = agent(named: String(name), model) {
                model.deleteAgent(agent.id)
                log.info("debug: deleted agent \(name, privacy: .public)")
                await pause()
            }
        }
        for name in (defaults.string(forKey: "debugDeleteSpaces") ?? "").split(separator: ",") {
            if let space = space(named: String(name), model) {
                let error = model.deleteSpace(space, moveAgentsToPersonal: true)
                log.info("debug: deleted space \(name, privacy: .public) error=\(error ?? "-", privacy: .public)")
                await pause()
            }
        }
        if let arg = defaults.string(forKey: "debugCreateSpace") {
            let parts = arg.components(separatedBy: "|")
            let existing = space(named: parts[0], model)
            if let target = existing ?? model.createSpace(name: parts[0]) {
                if parts.count > 1 {
                    var next = target
                    next.brief = parts.dropFirst().joined(separator: "|").replacingOccurrences(of: "\\n", with: "\n")
                    model.updateSpace(next)
                }
                if let fact = defaults.string(forKey: "debugSpaceMemory"),
                   (try? model.database?.spaceMemories(spaceId: target.id).contains { $0.text == fact }) != true {
                    _ = model.addMemory(spaceId: target.id, text: fact)
                }
                await pause()
                model.spaceFilter = .space(target.id)
                log.info("debug: space \(target.name, privacy: .public) slug=\(target.slug, privacy: .public)")
            }
        }
        if let filter = defaults.string(forKey: "debugSpaceFilter") {
            switch filter {
            case "all": model.spaceFilter = .all
            case "personal": model.spaceFilter = .personal
            default: if let s = space(named: filter, model) { model.spaceFilter = .space(s.id) }
            }
        }
        if let name = defaults.string(forKey: "debugNewAgent") {
            if let existing = agent(named: name, model) {
                model.selectAgent(existing.id)
            } else if let agent = model.createAgent(name: name, openSettings: false) {
                log.info("debug: created agent \(name, privacy: .public) at \(agent.workspaceDir, privacy: .public)")
            }
            await pause()
        }
        if let name = defaults.string(forKey: "debugSelectAgent"), let agent = agent(named: name, model) {
            model.selectAgent(agent.id)
            await pause()
        }
        if let target = defaults.string(forKey: "debugMoveToSpace"), let agent = model.selectedAgent {
            let spaceId = target == "personal" ? nil : space(named: target, model)?.id
            let error = model.moveAgent(agent.id, toSpace: spaceId)
            await pause()
            log.info("debug: moved \(agent.name, privacy: .public) error=\(error ?? "-", privacy: .public) now=\(model.selectedAgent?.workspaceDir ?? "-", privacy: .public)")
        }
        if let slugs = defaults.string(forKey: "debugAssignSkill"), let agent = model.selectedAgent {
            for slug in slugs.split(separator: ",") { model.setSkill(slug: String(slug), assigned: true, agentId: agent.id) }
            await pause()
        }
        if let files = defaults.string(forKey: "debugAttach") {
            model.attach(files.split(separator: ",").map { URL(fileURLWithPath: String($0)) })
        }
        if let path = defaults.string(forKey: "debugDumpPrompt"), let agent = model.selectedAgent, let db = model.database {
            let prompt = db.assemblePrompt(for: agent, toolServerAvailable: true)
            try? prompt.system.write(toFile: path, atomically: true, encoding: .utf8)
            log.info("debug: prompt written to \(path, privacy: .public)")
        }
    }

    /// Phase 3 steps that show screens after messages are sent.
    private static func runAfterSend(_ model: AppModel, defaults: UserDefaults) async {
        if let page = defaults.string(forKey: "debugInspector") {
            let pages: [String: InspectorPage] = ["main": .main, "profile": .profile, "instructions": .instructions,
                                                  "memories": .memories, "skills": .skills, "backupModels": .backupModels,
                                                  "chatColor": .chatColor, "permissions": .permissions,
                                                  "folders": .folders, "advanced": .advanced, "notifyMe": .notifyMe]
            model.inspectorPage = pages[page] ?? .main
            model.inspectorOpen = true
        }
        if let sheet = defaults.string(forKey: "debugSheet"), let agent = model.selectedAgent {
            if sheet.hasPrefix("move:") {
                let name = String(sheet.dropFirst(5))
                model.mainSheet = .moveAgent(agentId: agent.id, toSpace: space(named: name, model)?.id)
            } else if sheet == "delete" {
                model.mainSheet = .deleteAgent(agent.id)
            } else if sheet == "newSpace" {
                model.mainSheet = .newSpace
            }
        }
        if let area = defaults.string(forKey: "debugArea"), let value = Area(rawValue: area) {
            model.area = value
            if let name = defaults.string(forKey: "debugLibraryAgent"), let agent = agent(named: name, model) {
                model.libraryScope = .agent(agent.id)
            }
            if value == .library {
                model.refreshLibrary()
                try? await Task.sleep(for: .seconds(1.5))
                if let name = defaults.string(forKey: "debugPreview") {
                    model.libraryPreview = model.libraryFiles.first { $0.name == name }
                }
                for file in model.libraryFiles.prefix(40) {
                    log.info("debug: library \(file.relativePath, privacy: .public) agent=\(file.agentId, privacy: .public)")
                }
            }
        }
        if let name = defaults.string(forKey: "debugSpaceSettings") {
            model.openSpaceSettings(space(named: name, model)?.id)
        }
    }


    // MARK: Phase 4: dock, menu bar and background

    private static func runDock(_ model: AppModel, defaults: UserDefaults) async {
        let pause = { (ms: Int) in try? await Task.sleep(for: .milliseconds(ms)) }
        if let size = defaults.string(forKey: "debugWindowSize") {
            let parts = size.split(separator: "x").compactMap { Double($0) }
            if parts.count == 2, let window = model.mainWindow {
                var frame = window.frame
                frame.origin.y += frame.height - parts[1]
                frame.size = NSSize(width: parts[0], height: parts[1])
                window.setFrame(frame, display: true)
                log.info("debug: main window resized to \(size, privacy: .public)")
            }
        }
        for (key, pin) in [("debugPinAgents", true), ("debugUnpinAgents", false)] {
            for name in (defaults.string(forKey: key) ?? "").split(separator: ",") {
                if let agent = agent(named: String(name), model) {
                    model.setPinned(pin, agentId: agent.id)
                    log.info("debug: \(pin ? "pinned" : "unpinned", privacy: .public) \(name, privacy: .public)")
                }
            }
        }
        if let edge = defaults.string(forKey: "debugDockEdge").flatMap(DockEdge.init(rawValue:)) {
            model.updateDockSettings { $0.edge = edge }
        }
        await pause(600)
        if let arg = defaults.string(forKey: "debugLoginItem") {
            log.info("debug: login item status=\(LoginItem.statusName, privacy: .public)")
            if arg == "cycle" {
                let registered = LoginItem.set(true)
                log.info("debug: login item register error=\(registered ?? "-", privacy: .public) status=\(LoginItem.statusName, privacy: .public)")
                let unregistered = LoginItem.set(false)
                log.info("debug: login item unregister error=\(unregistered ?? "-", privacy: .public) status=\(LoginItem.statusName, privacy: .public)")
            }
        }
        if let path = defaults.string(forKey: "debugMenuBarSnapshot") {
            writeMenuBarSnapshot(model, to: path)
        }
        guard let dock = model.dock else { return }
        log.info("debug: dock agents=\(model.dockAgents.map(\.name).joined(separator: ","), privacy: .public) hotkey=\(model.hotKey?.isRegistered == true) status=\(model.hotKey?.status ?? -1)")
        if let target = defaults.string(forKey: "debugDock") {
            switch target {
            case "collapsed": dock.collapse()
            case "picker": dock.openPicker()
            default:
                if let agent = agent(named: target, model) { dock.open(agentId: agent.id) }
            }
            await pause(1500)
            log.info("debug: dock keyWindow=\(String(describing: NSApp.keyWindow.map { type(of: $0) }), privacy: .public) firstResponder=\(String(describing: dock.debugWindows.last?.firstResponder.map { type(of: $0) }), privacy: .public)")
            log.info("debug: dock expanded=\(dock.isExpanded) agent=\(dock.agentId ?? "-", privacy: .public) windows=\(dock.debugWindows.map { NSStringFromRect($0.frame) }.joined(separator: " "), privacy: .public) key=\(dock.debugWindows.contains { $0.isKeyWindow }) appActive=\(NSApp.isActive)")
        }
        if let text = defaults.string(forKey: "debugDockSend"), dock.agentId != nil {
            dock.draft = text
            dock.send(text)
            dock.draft = ""
            let threadId = dock.threadId
            log.info("debug: dock sent thread=\(threadId ?? "-", privacy: .public)")
            let start = Date()
            while !model.live.values.contains(where: { !$0.text.isEmpty }), Date().timeIntervalSince(start) < 90 {
                await pause(100)
            }
            log.info("debug: dock first text after \(Date().timeIntervalSince(start), format: .fixed(precision: 1))s")
            if defaults.bool(forKey: "debugCloseMain"), let window = model.mainWindow {
                window.performClose(nil)
                await pause(500)
                log.info("debug: main window closed; visible windows=\(NSApp.windows.filter(\.isVisible).count) busy=\(model.isThreadBusy(threadId)) pid=\(ProcessInfo.processInfo.processIdentifier)")
            }
            if let mid = defaults.string(forKey: "debugDockMidSnapshot") {
                await pause(900)
                let partial = model.live.values.map(\.text.count).max() ?? 0
                log.info("debug: mid-stream live chars=\(partial) busy=\(model.isThreadBusy(threadId))")
                writeSnapshots(to: mid)
                if let menu = defaults.string(forKey: "debugMenuBarSnapshot") {
                    writeMenuBarSnapshot(model, to: (menu as NSString).deletingPathExtension + "-running.png")
                }
            }
            while model.isThreadBusy(threadId) { await pause(200) }
            let reply = (try? threadId.flatMap { try model.database?.messages(threadId: $0) })??.last
            log.info("debug: dock reply finished status=\(reply?.meta.status?.rawValue ?? "-", privacy: .public) model=\(reply?.meta.model ?? "-", privacy: .public) chars=\(reply?.content.count ?? 0) mainVisible=\(model.mainWindow?.isVisible == true) unseen=\(model.unseenReplies.count)")
        }
        if let text = defaults.string(forKey: "debugDockBackground"), dock.agentId != nil {
            dock.sendInBackground(text)
            log.info("debug: background notice=\(dock.notice ?? "-", privacy: .public) error=\(dock.error ?? "-", privacy: .public)")
            await pause(800)
            let taskThreads = Array(model.taskByThread.keys)
            log.info("debug: task threads=\(taskThreads.count) statuses=\(model.tasks.prefix(3).map(\.status.rawValue).joined(separator: ","), privacy: .public)")
            while taskThreads.contains(where: { model.isThreadBusy($0) }) { await pause(200) }
            await pause(500)
            if let task = model.tasks.first {
                log.info("debug: task ended status=\(task.status.rawValue, privacy: .public) summary=\(task.summary.prefix(80), privacy: .public) needsYou=\(model.needsYouCount)")
            }
        }
        if defaults.bool(forKey: "debugReopenMain") {
            model.showMainWindow()
            await pause(1200)
            log.info("debug: main window reopened visible=\(model.mainWindow?.isVisible == true)")
        }
    }

    // MARK: Phase 5: tasks, routines, schedule, notifications, hotkey

    private static func routine(named name: String, _ model: AppModel) -> Routine? {
        model.routines.first { $0.routine.name.caseInsensitiveCompare(name) == .orderedSame }?.routine
    }

    private static func runTasksAndSchedule(_ model: AppModel, defaults: UserDefaults) async {
        let pause = { (ms: Int) in try? await Task.sleep(for: .milliseconds(ms)) }
        guard let db = model.database else { return }
        // Let the routine observation deliver its first value.
        await pause(500)
        for name in (defaults.string(forKey: "debugDeleteRoutines") ?? "").split(separator: ",") {
            if let r = routine(named: String(name), model) {
                model.deleteRoutine(id: r.id)
                log.info("debug: deleted routine \(name, privacy: .public)")
            }
        }
        if let arg = defaults.string(forKey: "debugDeleteTasks") {
            for task in model.tasks where arg == "all" || task.prompt.localizedCaseInsensitiveContains(arg) {
                model.removeTask(task)
            }
            log.info("debug: deleted tasks matching \(arg, privacy: .public)")
        }
        await pause(300)
        if let arg = defaults.string(forKey: "debugHotKey") {
            let spec: HotKeySpec?
            if arg == "default" {
                spec = .default
            } else {
                let parts = arg.split(separator: ":")
                let mods = parts.count > 1 ? parts[1].split(separator: ",").map(String.init) : []
                spec = UInt32(parts.first ?? "").map {
                    HotKeySpec(keyCode: $0, key: "K\($0)", command: mods.contains("cmd"), option: mods.contains("opt"),
                               control: mods.contains("ctrl"), shift: mods.contains("shift"))
                }
            }
            if let spec {
                let ok = model.setDockHotKey(spec)
                let stored = (try? db.setting(DockSettings.key, as: DockSettings.self))?.hotKey.display ?? "-"
                log.info("debug: hotkey \(spec.display, privacy: .public) ok=\(ok) registered=\(model.hotKeyState.registered) failure=\(model.hotKeyState.failure ?? "-", privacy: .public) conflict=\(model.hotKeyState.conflict ?? "-", privacy: .public) stored=\(stored, privacy: .public)")
            }
        }
        if let arg = defaults.string(forKey: "debugTask") {
            let parts = arg.components(separatedBy: "|")
            if parts.count >= 2, let agent = agent(named: parts[0], model) {
                let task = model.startTask(agentId: agent.id, prompt: parts.dropFirst().joined(separator: "|"))
                log.info("debug: task started id=\(task?.id ?? "-", privacy: .public)")
                let start = Date()
                while let id = task?.id, model.tasks.first(where: { $0.id == id })?.status.isActive != false,
                      Date().timeIntervalSince(start) < 240 {
                    await pause(300)
                }
                await pause(800)
                if let id = task?.id, let ended = model.tasks.first(where: { $0.id == id }) {
                    log.info("debug: task ended status=\(ended.status.rawValue, privacy: .public) summary=\(ended.summary, privacy: .public) badge=\(model.tasksBadgeCount) dockBadge=\(NSApp.dockTile.badgeLabel ?? "-", privacy: .public)")
                }
                logNotifier(model)
            }
        }
        if let arg = defaults.string(forKey: "debugRoutine") {
            let parts = arg.components(separatedBy: "|")
            if parts.count >= 5, let agent = agent(named: parts[1], model) {
                let freqParts = parts[2].split(separator: ":")
                let freq = RoutineFrequency(rawValue: String(freqParts.first ?? "")) ?? .daily
                let day = freqParts.count > 1 ? Int(freqParts[1]) : nil
                var next = routine(named: parts[0], model)
                    ?? Routine(agentId: agent.id, name: parts[0], instruction: "")
                let isNew = routine(named: parts[0], model) == nil
                next.agentId = agent.id
                next.freq = freq
                next.weekday = freq == .weekly ? day : 1
                next.monthday = freq == .monthly ? day : 1
                next.time = parts[3]
                next.instruction = parts[4...].joined(separator: "|")
                next.active = true
                if defaults.bool(forKey: "debugRoutineDueNextMinute") {
                    // Daily at the next whole minute (at least 20 s away) in the schedule's time zone.
                    let calendar = model.scheduleCalendar
                    let target = Date().addingTimeInterval(80)
                    let c = calendar.dateComponents([.hour, .minute], from: target)
                    next.freq = .daily
                    next.time = String(format: "%02d:%02d", c.hour ?? 0, c.minute ?? 0)
                }
                let saved = model.saveRoutine(next, isNew: isNew)
                log.info("debug: routine \(parts[0], privacy: .public) saved time=\(saved?.time ?? "-", privacy: .public) next=\(saved?.nextRun ?? 0) upcoming=\(model.upcomingRoutine?.name ?? "-", privacy: .public)")
                if defaults.bool(forKey: "debugRoutineDueNextMinute"), let saved {
                    let start = Date()
                    let before = (try? db.routineRuns(routineId: saved.id).count) ?? 0
                    while ((try? db.routineRuns(routineId: saved.id).count) ?? 0) == before, Date().timeIntervalSince(start) < 180 {
                        await pause(500)
                    }
                    log.info("debug: scheduler fired after \(Date().timeIntervalSince(start), format: .fixed(precision: 0))s next=\((try? db.routine(id: saved.id))?.nextRun ?? 0)")
                    await waitForRoutine(saved.id, model, db: db)
                }
            }
            await pause(500)
        }
        if let name = defaults.string(forKey: "debugRoutineTestRun"), let r = routine(named: name, model) {
            let next = r.nextRun
            model.runRoutine(id: r.id)
            await waitForRoutine(r.id, model, db: db)
            log.info("debug: test run kept nextRun=\((try? db.routine(id: r.id))?.nextRun == next)")
        }
        if let name = defaults.string(forKey: "debugScheduleAgent"), let agent = agent(named: name, model) {
            model.openSchedule(agentId: agent.id)
        }
        if let name = defaults.string(forKey: "debugRoutineEditor") {
            await pause(300)
            model.mainSheet = .routine(id: name == "new" ? nil : routine(named: name, model)?.id)
        }
    }

    private static func waitForRoutine(_ id: String, _ model: AppModel, db: AppDatabase) async {
        let start = Date()
        while model.runningRoutineIds.contains(id), Date().timeIntervalSince(start) < 240 {
            try? await Task.sleep(for: .milliseconds(300))
        }
        try? await Task.sleep(for: .milliseconds(500))
        if let run = try? db.routineRuns(routineId: id, limit: 1).first {
            let day = Calendar.current.isDateInToday(Date(timeIntervalSince1970: TimeInterval(run.at) / 1000))
            log.info("debug: routine run status=\(run.status.rawValue, privacy: .public) today=\(day) note=\(run.note ?? "-", privacy: .public) thread=\(run.threadId ?? "-", privacy: .public)")
        }
        logNotifier(model)
    }

    private static func logNotifier(_ model: AppModel) {
        if let last = model.notifier?.lastRequest {
            log.info("debug: notification request kind=\(last.target.kind.rawValue, privacy: .public) title=\(last.title, privacy: .public) body=\(last.body.prefix(80), privacy: .public) thread=\(last.target.threadId ?? "-", privacy: .public) auth=\(model.notifier?.authorization ?? "-", privacy: .public)")
        } else {
            log.info("debug: no notification requested auth=\(model.notifier?.authorization ?? "-", privacy: .public)")
        }
    }

    /// The menu bar extra's window only exists while it is open, so render its content offscreen, plus
    /// the template icon as the menu bar would tint it (black on a light bar, white on a dark one).
    private static func writeMenuBarSnapshot(_ model: AppModel, to path: String) {
        let host = NSHostingView(rootView: MenuBarContent().environment(model))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 400), styleMask: [.borderless],
                              backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        window.setContentSize(host.fittingSize)
        host.layoutSubtreeIfNeeded()
        if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
            host.cacheDisplay(in: host.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
            log.info("debug: menu bar content snapshot \(path, privacy: .public) size=\(NSStringFromSize(host.bounds.size), privacy: .public)")
        }
        guard let icon = NSImage(named: MenuBarIcon.imageName) else {
            log.error("debug: menu bar icon missing")
            return
        }
        let base = (path as NSString).deletingPathExtension
        let side = 72
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: side * 2, pixelsHigh: side, bitsPerSample: 8,
                                            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                            bytesPerRow: 0, bitsPerPixel: 0) else { return }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        for (index, (ground, ink)) in [(NSColor.white, NSColor.black), (NSColor.black, NSColor.white)].enumerated() {
            let cell = NSRect(x: index * side, y: 0, width: side, height: side)
            ground.setFill()
            cell.fill()
            let tinted = NSImage(size: icon.size, flipped: false) { rect in
                icon.draw(in: rect)
                ink.set()
                rect.fill(using: .sourceAtop)
                return true
            }
            tinted.draw(in: cell.insetBy(dx: 12, dy: 12))
        }
        NSGraphicsContext.restoreGraphicsState()
        try? bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: base + "-icon.png"))
        log.info("debug: menu bar icon template=\(icon.isTemplate) size=\(NSStringFromSize(icon.size), privacy: .public)")
    }

    private static func writeReport(_ model: AppModel, to path: String) {
        var tests: [String: Any] = [:]
        for (provider, state) in model.testResults {
            guard case .finished(let r) = state else { continue }
            tests[provider.rawValue] = ["ok": r.ok, "reply": r.reply, "error": r.error ?? NSNull(),
                                        "model": r.model, "ms": r.durationMs]
        }
        let rings = model.ringAccounts.map { account -> [String: Any] in
            let usage = AccountUsage(account)
            return ["provider": account.provider.rawValue, "account": account.isSystem ? "system" : account.id,
                    "fiveHour": usage.fiveHourUsed() ?? NSNull(), "weekly": usage.weeklyUsed() ?? NSNull(),
                    "reported": usage.reported, "agents": model.agentCount(using: account),
                    "signIn": model.signIn[account.id]?.state.rawValue ?? "unchecked"]
        }
        let object: [String: Any] = ["tests": tests, "rings": rings]
        if let data = try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: URL(fileURLWithPath: path))
        }
    }

    // MARK: Phase 6: usage

    private static func runUsage(_ model: AppModel, defaults: UserDefaults) async {
        if let ring = defaults.string(forKey: "debugUsageRing") {
            while model.checkingSignIn { try? await Task.sleep(for: .milliseconds(100)) }
            let index = max(0, (Int(ring) ?? 1) - 1)
            if index < model.ringAccounts.count {
                let account = model.ringAccounts[index]
                model.openUsage(account: account)
                log.info("debug: usage ring \(index + 1) clicked account=\(account.id, privacy: .public)")
            }
        }
        if let arg = defaults.string(forKey: "debugUsageSpace") {
            model.area = .usage
            if let space = space(named: arg, model) {
                model.usageSpaceFilter = .space(space.id)
            } else {
                model.usageSpaceFilter = SpaceFilter(rawValue: arg)
            }
        }
        if let name = defaults.string(forKey: "debugUsageAgent") {
            model.usageAgentId = agent(named: name, model)?.id
        }
        if let metric = defaults.string(forKey: "debugUsageMetric").flatMap(UsageMetric.init(rawValue:)) {
            model.usageMetric = metric
        }
        if let days = defaults.string(forKey: "debugUsageDays").flatMap(Int.init) { model.usageDays = days }
        if let dimension = defaults.string(forKey: "debugUsageDimension").flatMap(UsageDimension.init(rawValue:)) {
            model.usageDimension = dimension
        }
        model.debugUsageHoverDay = defaults.string(forKey: "debugUsageHover")
        guard model.area == .usage else { return }
        // Let the view's task load the report for the final filters.
        try? await Task.sleep(for: .seconds(1.5))
        guard let path = defaults.string(forKey: "debugUsageReport"), let report = model.usageReport else { return }
        let group = { (g: UsageGroup) -> [String: Any] in
            ["key": g.key, "label": g.label, "runs": g.runs, "costUsd": g.costUsd, "tokens": g.tokens,
             "share": g.share(model.usageMetric, of: report.totals)]
        }
        var json: [String: Any] = [
            "filter": ["days": report.filter.days, "agentId": report.filter.agentId as Any? ?? NSNull(),
                       "space": String(describing: report.filter.space),
                       "accountId": report.filter.account?.accountId as Any? ?? NSNull(),
                       "start": report.daily.first?.key ?? "", "end": report.daily.last?.key ?? ""],
            "totals": ["runs": report.totals.runs, "costUsd": report.totals.costUsd,
                       "inputTokens": report.totals.inputTokens, "outputTokens": report.totals.outputTokens,
                       "cacheRead": report.totals.cacheRead, "cacheWrite": report.totals.cacheWrite],
            "providers": report.providers.map(group),
            "dailyNonZero": report.daily.filter { $0.runs > 0 }.map { ["day": $0.key, "runs": $0.runs, "costUsd": $0.costUsd] },
        ]
        var breakdowns: [String: Any] = [:]
        for dimension in UsageDimension.allCases {
            breakdowns[dimension.rawValue] = report.breakdown(dimension, sortedBy: model.usageMetric).map(group)
        }
        json["breakdowns"] = breakdowns
        if let data = try? JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: URL(fileURLWithPath: path))
            log.info("debug: usage report written \(path, privacy: .public)")
        }
    }

    // MARK: Phase 7: marketplace, apps, skills and vault

    /// "github@Acme" → (GitHub, Acme's id); nil space means Global.
    private static func appScope(_ text: String, _ model: AppModel) -> (AppID, String?)? {
        let parts = text.split(separator: "@", maxSplits: 1).map(String.init)
        guard let app = AppID(rawValue: parts[0].lowercased()) else { return nil }
        return (app, parts.count > 1 ? space(named: parts[1], model)?.id : nil)
    }

    private static func runMarketplaceSetup(_ model: AppModel, defaults: UserDefaults) async {
        guard let db = model.database else { return }
        try? await Task.sleep(for: .milliseconds(300))
        for item in (defaults.string(forKey: "debugRemoveApps") ?? "").split(separator: ",") {
            if let (app, spaceId) = appScope(String(item), model), let connection = model.connection(app, spaceId: spaceId) {
                model.disconnectApp(connection)
                log.info("debug: disconnected \(item, privacy: .public)")
            }
        }
        if let arg = defaults.string(forKey: "debugFakeApp") {
            let parts = arg.split(separator: "=", maxSplits: 1).map(String.init)
            let target = parts.count > 1 ? parts[1].split(separator: "@", maxSplits: 1).map(String.init) : []
            if let app = AppID(rawValue: parts[0]), let base = target.first, let url = URL(string: base),
               ["127.0.0.1", "localhost"].contains(url.host ?? "") {
                let spaceId = target.count > 1 ? space(named: target[1], model)?.id : nil
                do {
                    let connection = try await model.connectApp(app, values: ["token": "stub-token", "baseURL": base], spaceId: spaceId)
                    log.info("debug: fake \(app.rawValue, privacy: .public) connected account=\(connection.account ?? "-", privacy: .public) scope=\(spaceId ?? "global", privacy: .public)")
                } catch {
                    log.error("debug: fake app failed: \(error.localizedDescription, privacy: .public)")
                }
            }
        }
        if let arg = defaults.string(forKey: "debugFallbackOff") {
            let parts = arg.split(separator: ":").map(String.init)
            if parts.count == 2, let s = space(named: parts[0], model), let app = AppID(rawValue: parts[1]) {
                model.setGlobalFallback(off: true, app: app, space: s)
            }
        }
        for name in (defaults.string(forKey: "debugDeleteVault") ?? "").split(separator: ",") {
            if let item = model.vaultItems.first(where: { $0.name.caseInsensitiveCompare(String(name)) == .orderedSame }) {
                model.deleteVaultItem(item)
                log.info("debug: deleted vault item \(name, privacy: .public)")
            }
        }
        if let arg = defaults.string(forKey: "debugVaultItem") {
            let parts = arg.components(separatedBy: "|")
            if parts.count == 3, let kind = VaultKind(rawValue: parts[1]) {
                let error = model.createVaultItem(name: parts[0], kind: kind, value: parts[2])
                log.info("debug: vault item \(parts[0], privacy: .public) env=\(VaultItem.envName(for: parts[0]), privacy: .public) error=\(error ?? "-", privacy: .public)")
            }
        }
        for slug in (defaults.string(forKey: "debugDeleteSkills") ?? "").split(separator: ",") {
            if let skill = model.skills.first(where: { $0.slug == slug }) {
                model.deleteSkill(id: skill.id)
                log.info("debug: deleted skill \(slug, privacy: .public)")
            }
        }
        if let arg = defaults.string(forKey: "debugCreateSkill") {
            let parts = arg.components(separatedBy: "|")
            if case .success(let skill) = model.createSkill(name: parts[0], summary: parts.count > 1 ? parts[1] : "",
                                                            body: parts.count > 2 ? parts[2...].joined(separator: "|").replacingOccurrences(of: "\\n", with: "\n") : "") {
                log.info("debug: created skill \(skill.slug, privacy: .public)")
            }
        }
        if let link = defaults.string(forKey: "debugImportSkill") {
            do {
                let skill = try await model.importSkill(link: link)
                log.info("debug: imported skill slug=\(skill.slug, privacy: .public) name=\(skill.name, privacy: .public) summary=\(skill.summary.prefix(80), privacy: .public) bodyChars=\(skill.body.count) source=\(skill.source.rawValue, privacy: .public)")
            } catch {
                log.error("debug: import failed: \(error.localizedDescription, privacy: .public)")
            }
        }
        if let key = defaults.string(forKey: "debugAddCatalogAgent"), let entry = AgentCatalog.entry(key: key) {
            if let agent = model.addCatalogAgent(entry) {
                let skills = (try? db.assignedSkills(agentId: agent.id).map(\.slug)) ?? []
                log.info("debug: catalog agent \(agent.name, privacy: .public) space=\(model.space(id: agent.spaceId)?.name ?? "Personal", privacy: .public) skills=\(skills.joined(separator: ","), privacy: .public) instructions=\(agent.instructions.prefix(40), privacy: .public) workspace=\(agent.workspaceDir, privacy: .public)")
            }
            try? await Task.sleep(for: .milliseconds(400))
        }
        try? await Task.sleep(for: .milliseconds(300))
        if let path = defaults.string(forKey: "debugDumpPrompt"), let agent = model.selectedAgent {
            try? db.assemblePrompt(for: agent, toolServerAvailable: true).system.write(toFile: path, atomically: true, encoding: .utf8)
        }
        if let path = defaults.string(forKey: "debugAppsReport") {
            var json: [String: Any] = ["connections": model.appConnections.map {
                ["app": $0.app.rawValue, "scope": model.scopeName($0.spaceId), "account": $0.account ?? ""]
            }]
            if let agent = model.selectedAgent {
                let tools = AppTools(database: db, secrets: model.secrets, agentId: agent.id).tools().map(\.name)
                json["agent"] = agent.name
                json["agentSpace"] = model.space(id: agent.spaceId)?.name ?? "Personal"
                json["tools"] = tools
                json["promptLines"] = AppResolution.promptLines((try? db.resolvedAppConnections(for: agent)) ?? [:])
            }
            json["vault"] = model.vaultItems.map { ["name": $0.name, "kind": $0.kind.rawValue, "env": $0.envName] }
            json["skills"] = model.skills.map { ["slug": $0.slug, "source": $0.source.rawValue, "agents": model.skillAgentCounts[$0.id] ?? 0] }
            if let data = try? JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys]) {
                try? data.write(to: URL(fileURLWithPath: path))
            }
        }
    }

    private static func runMarketplaceScreens(_ model: AppModel, defaults: UserDefaults) async {
        if let page = defaults.string(forKey: "debugMarketplace").flatMap(MarketplacePage.init(rawValue:)) {
            model.debugSkillSearch = defaults.string(forKey: "debugSkillSearch")
            model.openMarketplace(page)
            try? await Task.sleep(for: .milliseconds(500))
        }
        if let arg = defaults.string(forKey: "debugConnectSheet"), let (app, spaceId) = appScope(arg, model) {
            model.debugConnectToken = defaults.string(forKey: "debugConnectToken")
            model.mainSheet = .connectApp(app, spaceId: spaceId)
            if model.debugConnectToken != nil { try? await Task.sleep(for: .seconds(5)) }
        }
        if let arg = defaults.string(forKey: "debugSkillSheet") {
            let slug = arg.split(separator: ":").dropFirst().joined(separator: ":")
            let skill = model.skills.first { $0.slug == slug }
            if arg == "new" {
                model.mainSheet = .editSkill(id: nil)
            } else if arg.hasPrefix("edit:"), let skill {
                model.mainSheet = .editSkill(id: skill.id)
            } else if arg.hasPrefix("add:") {
                model.mainSheet = .addSkill(slug: slug)
            } else if arg.hasPrefix("delete:"), let skill {
                model.mainSheet = .deleteSkill(skill.id)
            }
        }
        if defaults.string(forKey: "debugVaultSheet") == "new" {
            model.openSettings(.vault)
            try? await Task.sleep(for: .milliseconds(500))
            model.settingsSheet = .newVaultItem
        }
    }

    static func writeSnapshots(to path: String) {
        let windows = NSApp.windows.filter { $0.isVisible && $0.contentView != nil && $0.frame.width > 40
            && $0.identifier != MermaidRenderer.windowIdentifier }
        if windows.isEmpty {
            log.info("debug: hidden=\(NSApp.isHidden) active=\(NSApp.isActive) no visible windows to snapshot: \(NSApp.windows.map { "\(type(of: $0)) visible=\($0.isVisible) \(NSStringFromRect($0.frame))" }.joined(separator: "; "), privacy: .public)")
        }
        let main = windows.first { $0.identifier?.rawValue.hasPrefix("main") == true } ?? windows.first
        let ordered = (main.map { [$0] } ?? []) + windows.filter { $0 !== main }
        let base = (path as NSString).deletingPathExtension
        let ext = (path as NSString).pathExtension.isEmpty ? "png" : (path as NSString).pathExtension
        for (index, window) in ordered.enumerated() {
            guard let view = window.contentView?.superview ?? window.contentView,
                  let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { continue }
            view.cacheDisplay(in: view.bounds, to: rep)
            guard let data = rep.representation(using: .png, properties: [:]) else { continue }
            let target = index == 0 ? path : "\(base)-\(index + 1).\(ext)"
            try? data.write(to: URL(fileURLWithPath: target))
            log.info("debug: snapshot written \(target, privacy: .public) (\(window.title, privacy: .public) \(String(describing: type(of: window)), privacy: .public) \(NSStringFromRect(window.frame), privacy: .public))")
        }
    }
}
#endif
