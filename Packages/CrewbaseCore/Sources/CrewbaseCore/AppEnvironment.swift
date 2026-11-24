import Foundation

/// Which Crewbase this process is: the installed **stable** app or the **Crewbase Dev** build.
///
/// Debug builds are Crewbase Dev (bundle `app.crewbase.mac.dev`, Info.plist `CrewbaseEnvironment = dev`).
/// Dev keeps everything apart from stable so both can run side by side: its own Application Support
/// folder, `~/Crewbase Dev` workspace, Keychain services, distributed notifications and pairing scheme.
/// A Dev build made in a worktree is also its own instance (`AppInstance`), so several can run at once.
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
        AppInstance(environment: self, name: nil).namespaced(identifier)
    }
}

/// One running copy of Crewbase: the environment plus, for a Dev build made in a git worktree, the
/// worktree's name. Each named instance has its own bundle ID (`app.crewbase.mac.dev.<name>`), data and
/// workspace folders, Keychain services (so its own relay room) and notification names, so Dev builds
/// from different worktrees run side by side. The default Dev (no name) and stable are unchanged.
///
/// project.yml derives the name from `.claude/worktrees/<name>/`, or takes `CREWBASE_INSTANCE=<name>`
/// on the xcodebuild line, and the Info.plist key `CrewbaseInstance` carries it into the app. The tool
/// server and the permission hook run this same binary, so they read the same instance.
public struct AppInstance: Sendable, Hashable {
    /// The Info.plist key the build sets (`$(CREWBASE_INSTANCE_ID)` in project.yml).
    public static let infoKey = "CrewbaseInstance"
    /// Parent folder of every named instance, in Application Support and in `~`.
    public static let instancesFolderName = "Crewbase Dev Instances"

    public var environment: AppEnvironment
    /// Lowercase letters, digits and hyphens; nil for stable and the default Dev.
    public var name: String?

    public init(environment: AppEnvironment, name: String?) {
        self.environment = environment
        self.name = environment.isDev ? name.flatMap(Self.sanitized) : nil
    }

    /// This process's instance, from the main bundle's Info.plist.
    public static let current = AppInstance(
        environment: .current, name: Bundle.main.object(forInfoDictionaryKey: infoKey) as? String)

    /// A usable name, or nil for an empty or unexpanded (`$(…)`) value. Keeps it to what a bundle ID,
    /// a folder and a Keychain service all accept.
    static func sanitized(_ raw: String) -> String? {
        let allowed = Set("abcdefghijklmnopqrstuvwxyz0123456789-")
        var result = ""
        for char in raw.lowercased() {
            let mapped: Character = allowed.contains(char) ? char : "-"
            if mapped == "-", result.isEmpty || result.hasSuffix("-") { continue }
            result.append(mapped)
        }
        while result.hasSuffix("-") { result.removeLast() }
        if raw.contains("$(") || result.isEmpty { return nil }
        return String(result.prefix(60))
    }

    public var isNamed: Bool { name != nil }

    /// The folder in Application Support and in `~`, relative to them: `Crewbase`, `Crewbase Dev`, or
    /// `Crewbase Dev Instances/<name>`.
    public var relativeFolder: String {
        guard let name else { return environment.folderName }
        return Self.instancesFolderName + "/" + name
    }

    /// The workspace folder as the UI shows it: `~/Crewbase Dev Instances/<name>`.
    public var workspaceDisplayPath: String { "~/" + relativeFolder }

    /// "Crewbase Dev (name)" for a named instance, otherwise the environment's app name.
    public var displayName: String {
        guard let name else { return environment.folderName }
        return "Crewbase Dev (\(name))"
    }

    /// Keychain services and notification names: `app.crewbase.mac…` becomes `app.crewbase.mac.dev…` in
    /// Dev and `app.crewbase.mac.dev.<name>…` in a named instance.
    public func namespaced(_ identifier: String) -> String {
        let stablePrefix = "app.crewbase.mac"
        guard environment.isDev, identifier.hasPrefix(stablePrefix) else { return identifier }
        let prefix = name.map { "app.crewbase.mac.dev.\($0)" } ?? "app.crewbase.mac.dev"
        return prefix + identifier.dropFirst(stablePrefix.count)
    }
}
