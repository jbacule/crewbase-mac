import CrewbaseCore
import SwiftUI

/// The strip under the title bar when a newer Crewbase is out: Download, What's New and close.
struct UpdateBanner: View {
    @Environment(AppModel.self) private var model
    let release: UpdateFeed

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "arrow.down.circle.fill")
                .font(.system(size: 15))
                .foregroundStyle(Theme.accent)
                .accessibilityHidden(true)
            Text("Crewbase \(release.version) is available. You have \(model.updates.currentVersion).")
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(Theme.text)
                .lineLimit(1)
            Spacer(minLength: 8)
            Button(String(localized: "What's New")) { model.updates.openNotes(release) }
                .buttonStyle(.cb(.ghost, .small))
            Button(String(localized: "Download")) { model.updates.openDownload() }
                .buttonStyle(.cb(.primary, .small))
            Button {
                model.updates.dismissBanner()
            } label: {
                Image(systemName: "xmark").font(.system(size: 10, weight: .semibold))
            }
            .buttonStyle(.cb(.ghost, .small))
            .help(String(localized: "Hide until the next version"))
            .accessibilityLabel(String(localized: "Close"))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
        .background(Theme.userBubble)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.userBubbleBorder).frame(height: 1) }
        .accessibilityElement(children: .contain)
    }
}

/// Settings › General › Updates: the running version, the last check and Check for Updates.
struct UpdateSettingsCard: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let updates = model.updates
        CBCard {
            CBSettingsRow(title: String(localized: "Check for Updates"), subtitle: status(updates)) {
                HStack(spacing: 8) {
                    if case .available(let feed) = updates.state {
                        Button(String(localized: "What's New")) { updates.openNotes(feed) }
                            .buttonStyle(.cb(.ghost, .small))
                        Button(String(localized: "Download")) { updates.openDownload() }
                            .buttonStyle(.cb(.primary, .small))
                    }
                    Button(updates.state == .checking ? String(localized: "Checking…") : String(localized: "Check Now")) {
                        Task { await updates.check(userInitiated: true) }
                    }
                    .buttonStyle(.cb(.secondary, .small))
                    .disabled(updates.state == .checking)
                }
            }
        }
    }

    private func status(_ updates: UpdatesModel) -> String {
        let running = String(localized: "You have \(updates.currentVersion).")
        switch updates.state {
        case .checking:
            return String(localized: "\(running) Checking crewbase.jbacule.com…")
        case .upToDate:
            return String(localized: "\(running) That's the latest version.")
        case .available(let feed):
            return String(localized: "Crewbase \(feed.version) is available. \(running)")
        case .requiresNewerSystem(let feed):
            return String(localized: "Crewbase \(feed.version) needs macOS \(feed.minimumSystemVersion ?? "") or later. \(running)")
        case .failed(let message):
            return "\(running) \(message)"
        case .idle:
            if let last = updates.lastChecked {
                return String(localized: "\(running) Last checked \(last.formatted(.relative(presentation: .named))).")
            }
            return AppEnvironment.current == .dev
                ? String(localized: "\(running) Crewbase Dev checks only when you ask.")
                : String(localized: "\(running) Crewbase checks once a day.")
        }
    }
}
