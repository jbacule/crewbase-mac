import AppKit
import CrewbaseCore
import SwiftUI

// MARK: - App Behavior

/// Settings › This Computer › App Behavior (PRD 7.16): start and quit, and what runs in the background.
struct AppBehaviorSettingsView: View {
    @Environment(AppModel.self) private var model
    @AppStorage(MenuBarIcon.defaultsKey) private var showMenuBarIcon = true
    @State private var loginOn = LoginItem.isOn
    @State private var loginNeedsApproval = LoginItem.needsApproval
    @State private var loginError: String?

    var body: some View {
        let behavior = model.appBehavior
        SettingsPage(title: String(localized: "App Behavior")) {
            CBSectionLabel(String(localized: "Start and Quit"))
            CBCard {
                CBSettingsRow(title: String(localized: "Launch Crewbase at Login"), subtitle: loginSubtitle) {
                    toggle(String(localized: "Launch Crewbase at Login"), Binding(get: { loginOn }, set: setLogin))
                }
                CBDivider()
                CBSettingsRow(title: String(localized: "Restore the Last Workspace on Launch"),
                              subtitle: String(localized: "Reopen your last chat, tabs and chat windows.")) {
                    toggle(String(localized: "Restore the Last Workspace on Launch"),
                           Binding(get: { behavior.restoreWorkspace }, set: { value in model.updateAppBehavior { $0.restoreWorkspace = value } }))
                }
                CBDivider()
                CBSettingsRow(title: String(localized: "Hold ⌘Q to Quit"), subtitle: quitSubtitle(behavior.quitHold)) {
                    CBSelect(label: String(localized: "Hold ⌘Q to Quit"),
                             selection: Binding(get: { behavior.quitHold }, set: { value in model.updateAppBehavior { $0.quitHold = value } }),
                             options: [(QuitHoldMode.whileAgentsWork, String(localized: "While Agents Work")),
                                       (QuitHoldMode.always, String(localized: "Always")),
                                       (QuitHoldMode.never, String(localized: "Never"))],
                             width: 180)
                }
            }
            if let loginError {
                Text(loginError).font(.system(size: 12)).foregroundStyle(Theme.error)
            }

            CBSectionLabel(String(localized: "Background")).padding(.top, 4)
            CBCard {
                CBSettingsRow(title: String(localized: "Show Crewbase in the Menu Bar"),
                              subtitle: String(localized: "Running agents, what needs you and quick actions. Closing the main window keeps Crewbase running.")) {
                    toggle(String(localized: "Show Crewbase in the Menu Bar"), $showMenuBarIcon)
                }
                CBDivider()
                CBSettingsRow(title: String(localized: "Keep This Computer Awake"),
                              subtitle: String(localized: "Routines run on time while the computer is connected to power. The display can still turn off.")) {
                    toggle(String(localized: "Keep This Computer Awake"),
                           Binding(get: { behavior.keepAwake }, set: { value in model.updateAppBehavior { $0.keepAwake = value } }))
                }
                CBDivider()
                CBSettingsRow(title: String(localized: "Also on Battery"),
                              subtitle: String(localized: "Keep the computer awake on battery power too. The battery runs down faster.")) {
                    toggle(String(localized: "Also on Battery"),
                           Binding(get: { behavior.keepAwakeOnBattery }, set: { value in model.updateAppBehavior { $0.keepAwakeOnBattery = value } }))
                        .disabled(!behavior.keepAwake)
                }
            }
            HStack(spacing: 7) {
                CBStatusDot(status: model.keepAwakeReason == nil ? .idle : .done, size: 8)
                Text(awakeStatus).font(.system(size: 12)).foregroundStyle(Theme.muted)
            }
            .padding(.leading, 2)
            .accessibilityElement(children: .combine)
        }
        .onAppear(perform: refreshLogin)
    }

    private func toggle(_ label: String, _ binding: Binding<Bool>) -> some View {
        Toggle(label, isOn: binding).toggleStyle(.cb).labelsHidden()
    }

    private func quitSubtitle(_ mode: QuitHoldMode) -> String {
        switch mode {
        case .whileAgentsWork: String(localized: "While an agent works, hold ⌘Q or press it twice to quit.")
        case .always: String(localized: "Hold ⌘Q or press it twice to quit.")
        case .never: String(localized: "One ⌘Q quits and stops every run.")
        }
    }

    private var awakeStatus: String {
        switch model.keepAwakeReason {
        case .run: String(localized: "Keeping this computer awake while an agent works.")
        case .routine:
            if let next = model.upcomingRoutine {
                String(localized: "Keeping this computer awake for \(next.name) at \(Date(timeIntervalSince1970: TimeInterval(next.nextRun) / 1000).formatted(date: .omitted, time: .shortened)).")
            } else {
                String(localized: "Keeping this computer awake for a routine.")
            }
        case nil:
            model.appBehavior.keepAwake
                ? String(localized: "Not keeping awake: no run is active and no routine is due within a day, or the computer is on battery.")
                : String(localized: "This computer sleeps as usual.")
        }
    }

    private var loginSubtitle: String {
        if loginNeedsApproval { return String(localized: "Waiting for approval in System Settings › General › Login Items.") }
        return String(localized: "Open the app when you sign in to this computer.")
    }

    private func setLogin(_ on: Bool) {
        loginError = LoginItem.set(on)
        refreshLogin()
    }

    private func refreshLogin() {
        loginOn = LoginItem.isOn
        loginNeedsApproval = LoginItem.needsApproval
    }
}

// MARK: - Dynamic Island

/// Settings › This Computer › Dynamic Island.
struct IslandSettingsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let settings = model.islandSettings
        SettingsPage(title: String(localized: "Dynamic Island"),
                     subtitle: String(localized: "What your agents are doing, around the notch. Hover to see everything; click an item to open it.")) {
            CBSectionLabel(String(localized: "Behavior"))
            CBCard {
                row(String(localized: "Show Status in the MacBook Notch"),
                    String(localized: "Agents that are working, need you or just finished. On a Mac without a notch, a pill at the top of the screen."),
                    \.showInNotch)
                CBDivider()
                row(String(localized: "Show Idle Island"),
                    String(localized: "The Crewbase mark and a greeting when nothing is going on. Off, the island hides when idle."),
                    \.showIdle)
                CBDivider()
                row(String(localized: "Show on Additional Displays"),
                    String(localized: "A pill at the top of every other display."), \.additionalDisplays)
                CBDivider()
                row(String(localized: "Haptic Feedback"),
                    String(localized: "A light tap on the trackpad when the island opens or you click it."), \.haptics)
            }
            Text("Agents set to Nothing in Notify Me, and muted agents and channels, stay off the island.")
                .font(.system(size: 12)).foregroundStyle(Theme.faint).padding(.leading, 2)

            CBSectionLabel(String(localized: "Size")).padding(.top, 4)
            CBCard {
                HStack(spacing: 14) {
                    IslandSizePreview(title: String(localized: "Built-in Display"), notch: true,
                                      widthScale: settings.widthScale, heightScale: settings.heightScale)
                    IslandSizePreview(title: String(localized: "External Display"), notch: false,
                                      widthScale: settings.widthScale, heightScale: settings.heightScale)
                }
                .padding(16)
                CBDivider()
                sliderRow(String(localized: "Width"), \.widthScale)
                CBDivider()
                sliderRow(String(localized: "Height"), \.heightScale)
                CBDivider()
                CBSettingsRow(title: String(localized: "Reset to Default"),
                              subtitle: String(localized: "The island never gets smaller than the notch.")) {
                    Button(String(localized: "Reset to Default")) {
                        model.updateIslandSettings {
                            $0.widthScale = 1
                            $0.heightScale = 1
                        }
                    }
                    .buttonStyle(.cb(.secondary, .small))
                    .disabled(settings.isDefaultSize)
                }
            }
        }
    }

    private func row(_ title: String, _ subtitle: String, _ key: WritableKeyPath<IslandSettings, Bool>) -> some View {
        CBSettingsRow(title: title, subtitle: subtitle) {
            Toggle(title, isOn: Binding(get: { model.islandSettings[keyPath: key] },
                                        set: { value in model.updateIslandSettings { $0[keyPath: key] = value } }))
                .toggleStyle(.cb)
                .labelsHidden()
        }
    }

    private func sliderRow(_ title: String, _ key: WritableKeyPath<IslandSettings, Double>) -> some View {
        HStack(spacing: 14) {
            Text(title).font(.system(size: 14, weight: .medium)).frame(width: 70, alignment: .leading)
            CBSlider(label: title, value: Binding(get: { model.islandSettings[keyPath: key] },
                                                  set: { value in model.updateIslandSettings { $0[keyPath: key] = value } }),
                     range: IslandSettings.scaleRange)
            Text("\(Int((model.islandSettings[keyPath: key] * 100).rounded()))%")
                .font(.system(size: 12.5).monospacedDigit()).foregroundStyle(Theme.muted)
                .frame(width: 44, alignment: .trailing)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }
}

// MARK: - Computer Use

/// Settings › This Computer › Computer Use: the two macOS permissions and which agents may use them.
struct ComputerUseSettingsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let permissions = model.computerPermissions
        SettingsPage(title: String(localized: "Computer Use"),
                     subtitle: String(localized: "Let agents see and operate apps on this Mac. Turn it on per agent in its settings › Permissions.")) {
            CBSectionLabel(String(localized: "System Permissions"))
            CBCard {
                permissionRow(String(localized: "Screen Recording"), String(localized: "Lets agents see app windows."),
                              granted: permissions.screenRecording, pane: .screenRecording)
                CBDivider()
                permissionRow(String(localized: "Accessibility"), String(localized: "Lets agents click and type."),
                              granted: permissions.accessibility, pane: .accessibility)
            }
            HStack {
                Text("Permissions are managed by macOS.").font(.system(size: 12)).foregroundStyle(Theme.faint)
                Spacer()
                Button {
                    model.refreshComputerPermissions()
                } label: {
                    Label(String(localized: "Check Again"), systemImage: "arrow.clockwise")
                }
                .buttonStyle(.cb(.secondary, .small))
            }
            .padding(.leading, 2)

            CBSectionLabel(String(localized: "Agents")).padding(.top, 4)
            AgentComputerUseList()

            CBSectionLabel(String(localized: "Safeguards")).padding(.top, 4)
            CBCard {
                safeguard("hand.raised", String(localized: "Ask Once per Run"),
                          String(localized: "Before its first click or keystroke in a run, the agent asks in the chat: Allow for This Run or Deny. No answer in a minute counts as Deny."))
                CBDivider()
                safeguard("capsule.portrait", String(localized: "Always Visible"),
                          String(localized: "While an agent acts, the island shows “<Agent> is using your computer” with Stop."))
                CBDivider()
                safeguard("lock", String(localized: "No Passwords"),
                          String(localized: "Agents never type into password fields, and never operate Crewbase itself."))
            }
        }
        .onAppear { model.refreshComputerPermissions() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.refreshComputerPermissions()
        }
    }

    private func permissionRow(_ title: String, _ subtitle: String, granted: Bool,
                               pane: ComputerUseService.PrivacyPane) -> some View {
        CBSettingsRow(title: title, subtitle: subtitle) {
            HStack(spacing: 10) {
                CBBadge(text: granted ? String(localized: "✓ Granted") : String(localized: "Not Granted"),
                        tone: granted ? .success : .error)
                    .accessibilityLabel(granted ? "\(title) granted" : "\(title) not granted")
                Button(String(localized: "Manage")) { ComputerUseService.openPrivacyPane(pane) }
                    .buttonStyle(.cb(.secondary, .small))
                    .accessibilityLabel("Manage \(title)")
            }
        }
    }

    private func safeguard(_ symbol: String, _ title: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol).font(.system(size: 13)).foregroundStyle(Theme.accentText).frame(width: 18).padding(.top, 2)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 14, weight: .medium))
                Text(text).font(.system(size: 12.5)).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }
}

/// Claude agents with their Computer Use switch (the same one as in Agent Settings › Permissions).
private struct AgentComputerUseList: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let agents = model.visibleAgents.map(\.agent).filter { $0.provider == .claude }
        let granted = model.computerPermissions.allGranted
        CBCard {
            if agents.isEmpty {
                CBSettingsRow(title: String(localized: "No Claude Agents"),
                              subtitle: String(localized: "Computer Use works with Claude agents."))
            }
            ForEach(Array(agents.enumerated()), id: \.element.id) { index, agent in
                if index > 0 { CBDivider() }
                HStack(spacing: 12) {
                    AgentAvatar(emoji: agent.avatar, color: agent.color, size: 28, spaceColor: model.spaceColor(for: agent))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(agent.name).font(.system(size: 14, weight: .medium)).lineLimit(1)
                        Text(model.space(for: agent)?.name ?? String(localized: "Personal"))
                            .font(.system(size: 12)).foregroundStyle(Theme.muted)
                    }
                    Spacer()
                    Toggle(String(localized: "Computer Use for \(agent.name)"),
                           isOn: Binding(get: { agent.computerUse }, set: { model.setComputerUse($0, agentId: agent.id) }))
                        .toggleStyle(.cb)
                        .labelsHidden()
                        .disabled(!granted && !agent.computerUse)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 9)
            }
        }
        if !granted {
            Text("Grant both permissions to turn Computer Use on for an agent.")
                .font(.system(size: 12)).foregroundStyle(Theme.faint).padding(.leading, 2)
        }
    }
}
