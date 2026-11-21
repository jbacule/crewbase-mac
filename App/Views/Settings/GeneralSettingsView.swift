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
