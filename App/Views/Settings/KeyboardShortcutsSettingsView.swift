import CrewbaseCore
import SwiftUI

/// Settings › Keyboard Shortcuts (PRD 7.19): shortcuts that work from any app, editable, and Crewbase's own
/// shortcuts, listed.
struct KeyboardShortcutsSettingsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        SettingsPage(title: String(localized: "Keyboard Shortcuts"),
                     subtitle: String(localized: "Shortcuts that work from any app, and the ones inside Crewbase.")) {
            CBSectionLabel(String(localized: "Work in Any App"))
            CBCard {
                ForEach(Array(GlobalShortcutAction.allCases.enumerated()), id: \.element) { index, action in
                    if index > 0 { CBDivider() }
                    GlobalShortcutRow(action: action)
                }
            }
            Text("Click a field and press the keys. Use ⌃, ⌥ or both with ⌘ so the shortcut doesn't take over keys other apps use.")
                .font(.system(size: 12)).foregroundStyle(Theme.faint)
                .fixedSize(horizontal: false, vertical: true)

            CBSectionLabel(String(localized: "Push to Talk"))
            CBCard { PushToTalkRow() }

            ForEach(["Crewbase", "Composer", "Workflow Canvas"], id: \.self) { group in
                CBSectionLabel(group == "Crewbase" ? String(localized: "In Crewbase") : group)
                CBCard {
                    let rows = AppShortcut.inApp.filter { $0.group == group }
                    ForEach(Array(rows.enumerated()), id: \.element) { index, shortcut in
                        if index > 0 { CBDivider() }
                        HStack {
                            Text(shortcut.title).font(.system(size: 13.5)).foregroundStyle(Theme.text)
                            Spacer()
                            KeyCaps(text: shortcut.display)
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                    }
                }
            }
        }
    }
}

private struct GlobalShortcutRow: View {
    @Environment(AppModel.self) private var model
    let action: GlobalShortcutAction

    /// The dock's state names the macOS shortcut only; every row shows the same full warning.
    private func currentState(_ spec: HotKeySpec?) -> HotKeyState? {
        guard action == .toggleDock else { return model.globalShortcutStates[action] }
        var state = model.hotKeyState
        state.conflict = spec.flatMap(AppModel.shortcutWarning)
        return state
    }

    var body: some View {
        let spec = action == .toggleDock ? model.dockSettings.hotKey : model.globalShortcuts[action]
        let state = currentState(spec)
        VStack(alignment: .leading, spacing: 8) {
            CBSettingsRow(title: action.title, subtitle: action.help) {
                HStack(spacing: 6) {
                    CBShortcutRecorder(shortcut: spec,
                                       record: { model.setGlobalShortcut(action, $0) },
                                       onRecordingChange: { model.suspendHotKey($0) })
                    if action == .toggleDock {
                        if spec != .default {
                            Button { model.setGlobalShortcut(.toggleDock, .default) } label: {
                                Image(systemName: "arrow.counterclockwise")
                            }
                            .buttonStyle(CBIconButtonStyle(size: 26))
                            .help("Reset to \(HotKeySpec.default.display)")
                            .accessibilityLabel("Reset to Default")
                        } else {
                            Color.clear.frame(width: 26, height: 26)
                        }
                    } else if spec != nil {
                        Button { model.setGlobalShortcut(action, nil) } label: { Image(systemName: "xmark.circle.fill") }
                            .buttonStyle(CBIconButtonStyle(size: 26))
                            .help("Clear")
                            .accessibilityLabel("Clear \(action.title)")
                    } else {
                        Color.clear.frame(width: 26, height: 26)
                    }
                }
            }
            if let state, spec != nil, state.failure != nil || state.conflict != nil || !state.registered {
                VStack(alignment: .leading, spacing: 4) {
                    if let failure = state.failure {
                        Label(failure, systemImage: "exclamationmark.triangle.fill").foregroundStyle(Theme.error)
                    } else if !state.registered {
                        Label(String(localized: "Not registered. Record another shortcut."), systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(Theme.error)
                    }
                    if let conflict = state.conflict {
                        Label(conflict, systemImage: "info.circle").foregroundStyle(Theme.waiting)
                    }
                }
                .font(.system(size: 12))
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 16)
                .padding(.bottom, 10)
            }
        }
    }
}

/// Hold to dictate while Crewbase is in front (PRD 7.21). Defaults to ⌥Space; can be turned off.
private struct PushToTalkRow: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let spec = model.speech.settings.pushToTalk
        CBSettingsRow(title: String(localized: "Hold to Dictate"),
                      subtitle: String(localized: "While Crewbase is in front, hold to dictate into the composer and let go to stop. Send on Release is in This Computer › Voice.")) {
            HStack(spacing: 6) {
                CBShortcutRecorder(shortcut: spec,
                                   record: { value in
                                       model.speech.update { $0.pushToTalk = value }
                                       return true
                                   },
                                   onRecordingChange: { model.speech.recordingShortcut = $0 })
                if spec != SpeechSettings.defaultPushToTalk {
                    Button { model.speech.update { $0.pushToTalk = SpeechSettings.defaultPushToTalk } } label: {
                        Image(systemName: "arrow.counterclockwise")
                    }
                    .buttonStyle(CBIconButtonStyle(size: 26))
                    .help("Reset to \(SpeechSettings.defaultPushToTalk.display)")
                    .accessibilityLabel("Reset to Default")
                }
                if spec != nil {
                    Button { model.speech.update { $0.pushToTalk = nil } } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(CBIconButtonStyle(size: 26))
                        .help("Turn Off")
                        .accessibilityLabel("Turn Off Push to Talk")
                }
            }
        }
    }
}

/// A shortcut shown as key caps.
private struct KeyCaps: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 12.5, weight: .medium, design: .rounded))
            .foregroundStyle(Theme.muted)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Theme.cardRaised))
            .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Theme.line))
    }
}
