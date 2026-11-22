import AppKit
import CrewbaseCore
import SwiftUI

/// A settings page: title, short description and sections.
struct SettingsPage<Content: View>: View {
    let title: String
    var subtitle: String?
    @ViewBuilder var content: () -> Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(.system(size: 20, weight: .semibold)).accessibilityAddTraits(.isHeader)
                    if let subtitle {
                        Text(subtitle).font(.system(size: 12.5)).foregroundStyle(Theme.muted)
                    }
                }
                content()
            }
            .frame(maxWidth: 640, alignment: .leading)
            .padding(.horizontal, 28)
            .padding(.vertical, 22)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// Settings › General: workspace name, data folders, launch at login and the menu bar icon.
struct GeneralSettingsView: View {
    @Environment(AppModel.self) private var model
    @AppStorage(MenuBarIcon.defaultsKey) private var showMenuBarIcon = true
    @AppStorage(Notifier.desktopKey) private var desktopNotifications = true
    @AppStorage(Notifier.previewKey) private var messagePreview = true
    @AppStorage(Notifier.taskSoundKey) private var taskSound = ""
    @State private var testSent = false
    @State private var name = ""
    @State private var loginOn = LoginItem.isOn
    @State private var loginNeedsApproval = LoginItem.needsApproval
    @State private var loginError: String?

    var body: some View {
        SettingsPage(title: String(localized: "General")) {
            CBSectionLabel(String(localized: "Workspace"))
            CBCard {
                CBSettingsRow(title: String(localized: "Workspace Name"),
                              subtitle: String(localized: "Shown in the menu bar.")) {
                    CBTextField(placeholder: AppModel.defaultWorkspaceName, text: $name) {
                        model.setWorkspaceName(name)
                    }
                    .frame(width: 230)
                    .onChange(of: name) { _, value in model.setWorkspaceName(value) }
                }
                CBDivider()
                folderRow(title: String(localized: "Data Folder"),
                          url: model.database?.paths.supportDir,
                          detail: String(localized: "The database and account sign-ins."))
                CBDivider()
                folderRow(title: String(localized: "Agent Folders"),
                          url: model.database?.paths.workspaceRoot,
                          detail: String(localized: "Each agent's workspace, grouped by space."))
            }

            CBSectionLabel(String(localized: "Background")).padding(.top, 4)
            CBCard {
                CBSettingsRow(title: String(localized: "Launch at Login"), subtitle: loginSubtitle) {
                    Toggle(String(localized: "Launch at Login"), isOn: Binding(get: { loginOn }, set: setLogin))
                        .toggleStyle(.cb)
                        .labelsHidden()
                }
                CBDivider()
                CBSettingsRow(title: String(localized: "Show Menu Bar Icon"),
                              subtitle: String(localized: "Running agents, what needs you and quick actions, from the menu bar.")) {
                    Toggle(String(localized: "Show Menu Bar Icon"), isOn: $showMenuBarIcon)
                        .toggleStyle(.cb)
                        .labelsHidden()
                }
                CBDivider()
                CBSettingsRow(title: String(localized: "Keep Running with the Window Closed"),
                              subtitle: String(localized: "Closing the main window keeps the dock, the menu bar and running agents going. Quit with ⌘Q or from the menu bar.")) {
                    CBBadge(text: String(localized: "Always On"), tone: .neutral)
                }
            }
            if let loginError {
                Text(loginError).font(.system(size: 12)).foregroundStyle(Theme.error)
            }

            CBSectionLabel(String(localized: "Notifications")).padding(.top, 4)
            CBCard {
                CBSettingsRow(title: String(localized: "Desktop Notifications"),
                              subtitle: String(localized: "Replies, finished tasks and approvals, as each agent's Notify Me allows.")) {
                    Toggle(String(localized: "Desktop Notifications"), isOn: $desktopNotifications)
                        .toggleStyle(.cb)
                        .labelsHidden()
                }
                CBDivider()
                CBSettingsRow(title: String(localized: "Show Message Preview"),
                              subtitle: String(localized: "Show the start of the reply in the notification.")) {
                    Toggle(String(localized: "Show Message Preview"), isOn: $messagePreview)
                        .toggleStyle(.cb)
                        .labelsHidden()
                        .disabled(!desktopNotifications)
                }
                CBDivider()
                CBSettingsRow(title: String(localized: "Send Test"),
                              subtitle: String(localized: "Posts a test notification. macOS asks for permission the first time.")) {
                    Button(testSent ? String(localized: "Sent") : String(localized: "Send Test")) {
                        model.notifier?.post(title: "Crewbase", body: String(localized: "Notifications are working."),
                                             target: .init(kind: .test))
                        testSent = true
                        Task {
                            try? await Task.sleep(for: .seconds(2))
                            testSent = false
                        }
                    }
                    .buttonStyle(.cb(.secondary, .small))
                }
                CBDivider()
                CBSettingsRow(title: String(localized: "Play a Sound When a Task Finishes")) {
                    CBSelect(label: String(localized: "Play a Sound When a Task Finishes"),
                             selection: Binding(get: { taskSound }, set: { value in
                                 taskSound = value
                                 if !value.isEmpty { NSSound(named: NSSound.Name(value))?.play() }
                             }),
                             options: Notifier.taskSounds.map { ($0, $0.isEmpty ? String(localized: "None") : $0) },
                             width: 140)
                }
            }

            CBSectionLabel(String(localized: "Webhooks")).padding(.top, 4)
            WebhookSettingsCard()
        }
        .onAppear {
            name = model.workspaceName
            refreshLogin()
        }
    }

    private var loginSubtitle: String {
        if loginNeedsApproval {
            return String(localized: "Waiting for approval in System Settings › General › Login Items.")
        }
        return String(localized: "Start Crewbase when you log in, so the dock and menu bar are ready.")
    }

    private func setLogin(_ on: Bool) {
        loginError = LoginItem.set(on)
        refreshLogin()
    }

    private func refreshLogin() {
        loginOn = LoginItem.isOn
        loginNeedsApproval = LoginItem.needsApproval
    }

    private func folderRow(title: String, url: URL?, detail: String) -> some View {
        CBSettingsRow(title: title, subtitle: url.map { "\(detail) \(($0.path as NSString).abbreviatingWithTildeInPath)" } ?? detail) {
            Button(String(localized: "Reveal in Finder")) {
                if let url { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            }
            .buttonStyle(.cb(.secondary, .small))
            .disabled(url == nil)
        }
    }
}

/// Settings › General › Webhooks: the listener's port, whether it's listening, and the base URL.
struct WebhookSettingsCard: View {
    @Environment(AppModel.self) private var model
    @State private var port = ""
    @State private var portError: String?
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            card
            if let portError {
                Text(portError).font(.system(size: 12)).foregroundStyle(Theme.error)
            }
        }
        .onAppear { port = String(model.webhookPort) }
    }

    private var card: some View {
        CBCard {
            CBSettingsRow(title: String(localized: "Port"),
                          subtitle: String(localized: "Workflows with a webhook trigger listen here, on 127.0.0.1 only. Default \(String(WebhookServer.defaultPort)).")) {
                HStack(spacing: 8) {
                    CBTextField(placeholder: String(WebhookServer.defaultPort), text: $port, monospaced: true, onSubmit: apply)
                        .frame(width: 90)
                        .accessibilityLabel(String(localized: "Webhook Port"))
                    Button(String(localized: "Apply"), action: apply)
                        .buttonStyle(.cb(.secondary, .small))
                        .disabled(Int(port) == Int(model.webhookPort) && portError == nil && isListening)
                }
            }
            CBDivider()
            CBSettingsRow(title: String(localized: "Status"), subtitle: statusDetail) {
                HStack(spacing: 7) {
                    CBStatusDot(status: statusDot, size: 8)
                    Text(statusTitle).font(.system(size: 13, weight: .medium))
                }
                .accessibilityElement(children: .combine)
            }
            CBDivider()
            CBSettingsRow(title: String(localized: "Base URL"),
                          subtitle: String(localized: "Add a workflow's id to post to it.")) {
                HStack(spacing: 6) {
                    Text(model.webhookBaseURL)
                        .font(.system(size: 12, design: .monospaced))
                        .textSelection(.enabled)
                        .lineLimit(1)
                        .fixedSize()
                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(model.webhookBaseURL, forType: .string)
                        copied = true
                        Task {
                            try? await Task.sleep(for: .seconds(1.5))
                            copied = false
                        }
                    } label: {
                        Image(systemName: copied ? "checkmark" : "doc.on.doc")
                    }
                    .buttonStyle(CBIconButtonStyle(size: 28))
                    .accessibilityLabel(copied ? String(localized: "Copied") : String(localized: "Copy Base URL"))
                    .help(String(localized: "Copy Base URL"))
                }
            }
        }
    }

    private var isListening: Bool {
        if case .ready = model.webhookState { return true }
        return false
    }

    private func apply() {
        let value = Int(port.trimmingCharacters(in: .whitespaces)) ?? -1
        portError = model.setWebhookPort(value)
        if portError == nil { port = String(value) }
    }

    private var statusDot: CBStatusDot.Status {
        switch model.webhookState {
        case .ready: .done
        case .starting: .working
        case .addressInUse, .failed: .error
        case .stopped: .idle
        }
    }

    private var statusTitle: String {
        switch model.webhookState {
        case .ready: String(localized: "Listening")
        case .starting: String(localized: "Starting")
        case .addressInUse: String(localized: "Address in Use")
        case .failed: String(localized: "Not Listening")
        case .stopped: String(localized: "Stopped")
        }
    }

    private var statusDetail: String {
        switch model.webhookState {
        case .ready(let port): String(localized: "Accepting requests on 127.0.0.1:\(String(port)).")
        case .starting: String(localized: "Opening the port.")
        case .addressInUse(let port):
            String(localized: "Another app already uses port \(String(port)). Pick a free port above, for example \(String(Int(port) + 1)).")
        case .failed(let message): message
        case .stopped: String(localized: "The listener isn't running.")
        }
    }
}
