import CrewbaseCore
import AppKit
import SwiftUI

/// The horizontal lockup (docs/brand/logo-horizontal*.svg): the mark plus the "Crewbase" wordmark,
/// light text on dark surfaces and dark text on light ones.
struct BrandLockup: View {
    var markSize: CGFloat = 44
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        HStack(spacing: markSize * 0.19) {
            BrandMark(size: markSize).accessibilityHidden(true)
            Text(verbatim: "Crewbase")
                .font(.system(size: markSize * 0.6, weight: .bold))
                .tracking(-0.03 * markSize * 0.6)
                .foregroundStyle(Color(hex: scheme == .dark ? 0xE8EAED : 0x1F2328))
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Crewbase")
    }
}

enum CrewbaseInfo {
    static let repositoryURL = URL(string: "https://github.com/jbacule/crewbase-mac")
    static var version: String {
        let info = Bundle.main.infoDictionary ?? [:]
        let short = info["CFBundleShortVersionString"] as? String ?? "0"
        let build = info["CFBundleVersion"] as? String ?? "0"
        return String(localized: "Version \(short) (\(build))")
    }
}

/// Crewbase › About Crewbase.
struct AboutView: View {
    var body: some View {
        VStack(spacing: 14) {
            BrandLockup(markSize: 48)
                .padding(.top, 8)
            Text(CrewbaseInfo.version)
                .font(.system(size: 12.5))
                .foregroundStyle(Theme.muted)
                .textSelection(.enabled)
            Text("Run AI agents through the Claude Code and Codex CLIs. Your data stays on this Mac.")
                .font(.system(size: 13))
                .foregroundStyle(Theme.text)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            if let url = CrewbaseInfo.repositoryURL {
                Button(String(localized: "GitHub Repository")) { NSWorkspace.shared.open(url) }
                    .buttonStyle(.cb(.secondary, .small))
                    .help(url.absoluteString)
            }
        }
        .padding(.horizontal, 28)
        .padding(.vertical, 22)
        .frame(width: 360)
        .background(Theme.ground)
        .foregroundStyle(Theme.text)
    }
}

/// Help › Keyboard Shortcuts.
struct KeyboardShortcutsSheet: View {
    @Environment(AppModel.self) private var model
    let close: () -> Void

    private struct Shortcut: Identifiable {
        let keys: String
        let title: String
        var id: String { title }
    }

    private var groups: [(title: String, items: [Shortcut])] {
        [
            (String(localized: "General"), [
                Shortcut(keys: "⌘N  ⌘T", title: String(localized: "New Thread Tab")),
                Shortcut(keys: "⌘W", title: String(localized: "Close Tab")),
                Shortcut(keys: "⌃Tab  ⌃⇧Tab", title: String(localized: "Next or Previous Tab")),
                Shortcut(keys: "⇧⌘N", title: String(localized: "New Agent")),
                Shortcut(keys: "⌘1 – ⌘7", title: String(localized: "Switch Areas")),
                Shortcut(keys: "⌘F", title: String(localized: "Search Chats")),
                Shortcut(keys: "⌥⌘↓  ⌥⌘↑", title: String(localized: "Next or Previous Agent")),
                Shortcut(keys: "⌘,", title: String(localized: "Settings")),
                Shortcut(keys: "⌘/", title: String(localized: "Keyboard Shortcuts")),
                Shortcut(keys: "Esc", title: String(localized: "Close a Dialog or Menu")),
            ]),
            (String(localized: "Chat"), [
                Shortcut(keys: "Return", title: String(localized: "Send")),
                Shortcut(keys: "⇧Return", title: String(localized: "New Line")),
                Shortcut(keys: "⌘.", title: String(localized: "Stop Run")),
            ]),
            (String(localized: "Dock"), [
                Shortcut(keys: model.dockSettings.hotKey.display, title: String(localized: "Show or Hide the Dock")),
                Shortcut(keys: "⌘Return", title: String(localized: "Run as a Background Task")),
                Shortcut(keys: "Esc", title: String(localized: "Collapse the Dock")),
            ] + GlobalShortcutAction.allCases.compactMap { action in
                // Shortcuts set in Settings › Shortcuts that work from any app.
                guard action != .toggleDock, let spec = model.globalShortcuts[action] else { return nil }
                return Shortcut(keys: spec.display, title: action.title)
            }),
            (String(localized: "Workflows"), [
                Shortcut(keys: "⌘R", title: String(localized: "Run Workflow")),
                Shortcut(keys: "⌘0", title: String(localized: "Fit Canvas")),
                Shortcut(keys: "⌘+  ⌘−", title: String(localized: "Zoom In or Out")),
                Shortcut(keys: "← → ↑ ↓", title: String(localized: "Move the Selected Step")),
                Shortcut(keys: "⇧ Arrows", title: String(localized: "Move It Further")),
                Shortcut(keys: "⌥ Arrows", title: String(localized: "Select the Next or Previous Step")),
                Shortcut(keys: "Delete", title: String(localized: "Delete the Selected Step or Connection")),
            ]),
        ]
    }

    var body: some View {
        CBSheetPanel(title: String(localized: "Keyboard Shortcuts"), width: 640, close: close) {
            HStack(alignment: .top, spacing: 24) {
                VStack(alignment: .leading, spacing: 16) {
                    ForEach(groups.prefix(2), id: \.title) { group in section(group.title, group.items) }
                }
                VStack(alignment: .leading, spacing: 16) {
                    ForEach(groups.suffix(2), id: \.title) { group in section(group.title, group.items) }
                }
            }
            Text("Turn on Keyboard Navigation in System Settings › Keyboard to move between controls with Tab.")
                .font(.system(size: 12)).foregroundStyle(Theme.muted)
        } footer: {
            Button(String(localized: "Done"), action: close)
                .buttonStyle(.cbPrimary)
                .keyboardShortcut(.defaultAction)
        }
    }

    private func section(_ title: String, _ items: [Shortcut]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            CBSectionLabel(title, narrow: true)
            ForEach(items) { item in
                HStack(spacing: 10) {
                    Text(item.title).font(.system(size: 13)).foregroundStyle(Theme.text)
                    Spacer(minLength: 8)
                    Text(item.keys)
                        .font(.system(size: 12, weight: .medium, design: .rounded))
                        .foregroundStyle(Theme.muted)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Theme.cardRaised))
                        .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Theme.lineStrong))
                }
                .accessibilityElement(children: .combine)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
