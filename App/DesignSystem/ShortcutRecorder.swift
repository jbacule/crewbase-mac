import AppKit
import CrewbaseCore
import SwiftUI

/// A field-styled control that records a key combination. Click it, press the keys; Esc cancels.
/// While recording it shows "Type a shortcut" with the accent border.
struct CBShortcutRecorder: View {
    /// nil shows "Not Set".
    let shortcut: HotKeySpec?
    /// Called with a recorded combination; return false to reject it (it then shows `rejectedMessage`).
    let record: (HotKeySpec) -> Bool
    var onRecordingChange: (Bool) -> Void = { _ in }
    @State private var recording = false
    @State private var monitor: Any?
    @State private var hint: String?
    @State private var hovering = false

    var body: some View {
        VStack(alignment: .trailing, spacing: 4) {
            Button(action: toggle) {
                HStack(spacing: 8) {
                    Image(systemName: "keyboard").font(.system(size: 11)).foregroundStyle(Theme.faint)
                    Text(recording ? String(localized: "Type a shortcut…") : (shortcut?.display ?? String(localized: "Not Set")))
                        .font(.system(size: 13, weight: recording ? .regular : .medium, design: .rounded))
                        .foregroundStyle(recording || shortcut == nil ? Theme.faint : Theme.text)
                        .frame(minWidth: 96, alignment: .leading)
                    if recording {
                        Text("Esc").font(.system(size: 10, weight: .semibold)).foregroundStyle(Theme.muted)
                            .padding(.horizontal, 5).padding(.vertical, 1)
                            .background(RoundedRectangle(cornerRadius: 4).fill(Theme.cardRaised))
                    }
                }
                .modifier(CBFieldChrome(focused: recording, border: hovering ? Theme.lineStrong : Theme.line))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .focusEffectDisabled()
            .onHover { hovering = $0 }
            .accessibilityLabel("Shortcut")
            .accessibilityValue(recording ? "Recording" : (shortcut?.display ?? "Not Set"))
            .accessibilityHint("Click, then press the new key combination")
            if let hint {
                Text(hint).font(.system(size: 11)).foregroundStyle(Theme.waiting)
            }
        }
        .onDisappear { stop() }
    }

    private func toggle() {
        recording ? stop() : start()
    }

    private func start() {
        hint = nil
        recording = true
        onRecordingChange(true)
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            MainActor.assumeIsolated { handle(event) }
            return nil
        }
    }

    private func handle(_ event: NSEvent) {
        if event.keyCode == 53 { // Esc
            stop()
            return
        }
        guard let spec = HotKeySpec(event: event) else {
            hint = String(localized: "Include ⌘, ⌥ or ⌃.")
            return
        }
        stop()
        if !record(spec) { hint = String(localized: "\(spec.display) isn't available. Try another.") }
    }

    private func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        if recording {
            recording = false
            onRecordingChange(false)
        }
    }
}
