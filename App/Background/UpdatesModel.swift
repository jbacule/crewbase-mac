import AppKit
import CrewbaseCore
import Foundation
import os

/// Check for Updates (PRD 7.22): reads `latest.json` from the website, compares it with the running
/// version and, when a newer release exists, shows a banner with Download and What's New. Nothing is
/// installed automatically. Stable checks once a day in the background; Crewbase Dev only checks when
/// asked (Settings › General › Check for Updates).
///
/// Debug launch arguments: `-debugUpdateCheck YES` checks at launch, `-debugUpdateCurrentVersion 0.0.1`
/// pretends to be an older version, `-debugUpdateFeedURL <url>` reads another feed.
@MainActor
@Observable
final class UpdatesModel {
    enum State: Equatable {
        case idle
        case checking
        case upToDate(String)
        case available(UpdateFeed)
        case requiresNewerSystem(UpdateFeed)
        case failed(String)
    }

    private(set) var state: State = .idle
    private(set) var lastChecked: Date? = UserDefaults.standard.object(forKey: lastCheckKey) as? Date
    /// The version whose banner was closed; it stays hidden until a newer one comes out.
    private(set) var dismissedVersion: String? = UserDefaults.standard.string(forKey: dismissedKey)

    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private let log = Logger(subsystem: "app.crewbase.mac", category: "updates")

    static let lastCheckKey = "updates.lastCheck"
    static let dismissedKey = "updates.dismissedVersion"

    var currentVersion: String {
        #if DEBUG
        if let fake = UserDefaults.standard.string(forKey: "debugUpdateCurrentVersion") { return fake }
        #endif
        return Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.0.0"
    }

    private var feedURL: URL {
        #if DEBUG
        if let custom = UserDefaults.standard.string(forKey: "debugUpdateFeedURL").flatMap(URL.init(string:)) { return custom }
        #endif
        return UpdateFeed.url
    }

    /// The release the banner offers, unless the user closed it for that version.
    var bannerRelease: UpdateFeed? {
        guard case .available(let feed) = state, feed.version != dismissedVersion else { return nil }
        return feed
    }

    /// Starts the daily background check (stable only) and, in Debug, any harness check.
    func start() {
        #if DEBUG
        if UserDefaults.standard.bool(forKey: "debugUpdateCheck") {
            Task { await check(userInitiated: true) }
        }
        #endif
        guard AppEnvironment.current == .stable, loop == nil else { return }
        loop = Task { [weak self] in
            // Let launch settle first, then look every hour whether a day has passed.
            try? await Task.sleep(for: .seconds(20))
            while !Task.isCancelled {
                guard let self else { return }
                if UpdateCheck.isDue(lastCheck: self.lastChecked) { await self.check(userInitiated: false) }
                try? await Task.sleep(for: .seconds(3600))
            }
        }
    }

    /// Reads the feed now. A background check that fails stays quiet; Check for Updates shows the error.
    func check(userInitiated: Bool) async {
        if state == .checking { return }
        let previous = state
        state = .checking
        do {
            let feed = try await UpdateCheck.fetch(from: feedURL)
            lastChecked = Date()
            UserDefaults.standard.set(lastChecked, forKey: Self.lastCheckKey)
            switch UpdateCheck.evaluate(feed, currentVersion: currentVersion) {
            case .upToDate(let latest): state = .upToDate(latest)
            case .available(let feed):
                state = .available(feed)
                // Asking again brings a closed banner back.
                if userInitiated { setDismissed(nil) }
            case .requiresNewerSystem(let feed): state = .requiresNewerSystem(feed)
            }
            log.info("debug: update check found \(feed.version, privacy: .public), running \(self.currentVersion, privacy: .public)")
        } catch {
            log.error("Update check failed: \(error.localizedDescription, privacy: .public)")
            state = userInitiated ? .failed(Self.message(for: error)) : previous
        }
    }

    func dismissBanner() {
        if let release = bannerRelease { setDismissed(release.version) }
    }

    /// Download opens the website's Download page (version, size and SHA-256), not the DMG itself.
    func openDownload() {
        NSWorkspace.shared.open(UpdateFeed.downloadPageURL)
    }

    func openNotes(_ feed: UpdateFeed) {
        NSWorkspace.shared.open(feed.notesUrl ?? URL(string: "https://crewbase.jbacule.com/changelog/")!)
    }

    private func setDismissed(_ version: String?) {
        dismissedVersion = version
        UserDefaults.standard.set(version, forKey: Self.dismissedKey)
    }

    private static func message(for error: Error) -> String {
        if error is UpdateFeed.ParseError { return String(localized: "The update feed couldn't be read.") }
        if let urlError = error as? URLError, urlError.code == .notConnectedToInternet {
            return String(localized: "You're offline.")
        }
        return String(localized: "Couldn't reach crewbase.jbacule.com.")
    }
}
