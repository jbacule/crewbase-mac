import Foundation

/// Which Crewbase this process is: the installed **stable** app or the **Crewbase Dev** build.
///
/// Debug builds are Crewbase Dev (bundle `app.crewbase.mac.dev`, Info.plist `CrewbaseEnvironment = dev`).
/// Dev keeps everything apart from stable so both can run side by side: its own Application Support
/// folder, `~/Crewbase Dev` workspace, Keychain services, distributed notifications and pairing scheme.
public enum AppEnvironment: String, Sendable, CaseIterable {
    case stable
    case dev

    /// The Info.plist key the build sets (`$(CREWBASE_ENVIRONMENT)` in project.yml).
    public static let infoKey = "CrewbaseEnvironment"

    /// This process's environment, from the main bundle's Info.plist; stable when the key is missing
    /// (tests, command-line tools).
    public static let current: AppEnvironment = from(infoValue: Bundle.main.object(forInfoDictionaryKey: infoKey))

    static func from(infoValue: Any?) -> AppEnvironment {
        (infoValue as? String).flatMap { AppEnvironment(rawValue: $0.lowercased()) } ?? .stable
    }

    public var isDev: Bool { self == .dev }

    /// "Crewbase" or "Crewbase Dev": the Application Support folder and the workspace folder in `~`.
    public var folderName: String { isDev ? "Crewbase Dev" : "Crewbase" }

    /// Keychain services and notification names: `app.crewbase.mac…` becomes `app.crewbase.mac.dev…` in Dev.
    public func namespaced(_ identifier: String) -> String {
        let stablePrefix = "app.crewbase.mac"
        guard isDev, identifier.hasPrefix(stablePrefix) else { return identifier }
        return "app.crewbase.mac.dev" + identifier.dropFirst(stablePrefix.count)
    }
}
