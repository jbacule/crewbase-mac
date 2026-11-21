import Foundation

public struct ProviderStatus: Sendable, Hashable {
    public var id: ProviderID
    public var installed: Bool
    public var path: String?
    public var version: String?

    public init(id: ProviderID, installed: Bool, path: String? = nil, version: String? = nil) {
        self.id = id
        self.installed = installed
        self.path = path
        self.version = version
    }
}

/// Finds the provider CLIs on this Mac. GUI apps get a minimal PATH, so binaries are resolved through
/// the login shell first, then a list of common install folders. Results are cached for 60 seconds.
public actor ProviderDetector {
    public static let cacheSeconds: TimeInterval = 60

    private var cache: [ProviderID: ProviderStatus] = [:]
    private var cachedAt: Date?
    private var loginPath: String?
    private let overrides: [ProviderID: String]
    private let home: URL

    /// - Parameter overrides: fixed binary paths per provider (used by tests).
    public init(overrides: [ProviderID: String] = [:],
                home: URL = FileManager.default.homeDirectoryForCurrentUser) {
        self.overrides = overrides
        self.home = home
    }

    public func detect(force: Bool = false) async -> [ProviderID: ProviderStatus] {
        if !force, let cachedAt, Date().timeIntervalSince(cachedAt) < Self.cacheSeconds, !cache.isEmpty {
            return cache
        }
        if loginPath == nil || force { loginPath = await Self.resolveLoginPath() }
        let env = environment()
        var result: [ProviderID: ProviderStatus] = [:]
        await withTaskGroup(of: ProviderStatus.self) { group in
            for id in ProviderID.allCases {
                let override = overrides[id]
                let fallbacks = fallbackFolders()
                group.addTask {
                    await Self.detectOne(id, override: override, fallbacks: fallbacks, env: env)
                }
            }
            for await status in group { result[status.id] = status }
        }
        cache = result
        cachedAt = Date()
        return result
    }

    public func status(_ id: ProviderID) async -> ProviderStatus {
        let all = await detect()
        return all[id] ?? ProviderStatus(id: id, installed: false)
    }

    /// The person's environment with PATH extended by the login shell's PATH and the fallback folders,
    /// so CLIs (and the tools they spawn) resolve the same way they do in Terminal.
    public func environment() -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        var parts: [String] = []
        if let loginPath { parts += loginPath.split(separator: ":").map(String.init) }
        parts += (env["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin").split(separator: ":").map(String.init)
        parts += fallbackFolders()
        var seen = Set<String>()
        env["PATH"] = parts.filter { !$0.isEmpty && seen.insert($0).inserted }.joined(separator: ":")
        return env
    }

    public func runEnvironment() async -> [String: String] {
        _ = await detect()
        return environment()
    }

    func fallbackFolders() -> [String] {
        var dirs = [
            home.appendingPathComponent(".local/bin").path,
            "/opt/homebrew/bin",
            "/usr/local/bin",
            home.appendingPathComponent(".bun/bin").path,
        ]
        let nvm = home.appendingPathComponent(".nvm/versions/node")
        if let versions = try? FileManager.default.contentsOfDirectory(atPath: nvm.path) {
            for v in versions.sorted().reversed() {
                dirs.append(nvm.appendingPathComponent(v).appendingPathComponent("bin").path)
            }
        }
        return dirs
    }

    private static func detectOne(_ id: ProviderID, override: String?, fallbacks: [String],
                                  env: [String: String]) async -> ProviderStatus {
        let bin = id.info.binary
        var path: String?
        if let override {
            path = FileManager.default.isExecutableFile(atPath: override) ? override : nil
        } else {
            if let out = try? await ProcessRunner.capture("/bin/zsh", ["-lc", "command -v \(bin)"], timeout: 8),
               out.status == 0 {
                let found = out.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
                    .split(separator: "\n").last.map(String.init)
                if let found, found.hasPrefix("/"), FileManager.default.isExecutableFile(atPath: found) {
                    path = found
                }
            }
            if path == nil {
                path = fallbacks.map { ($0 as NSString).appendingPathComponent(bin) }
                    .first { FileManager.default.isExecutableFile(atPath: $0) }
            }
        }
        guard let path else { return ProviderStatus(id: id, installed: false) }
        var version: String?
        if let out = try? await ProcessRunner.capture(path, ["--version"], env: env, timeout: 8) {
            version = out.stdout.split(separator: "\n").first.map {
                $0.trimmingCharacters(in: .whitespaces)
            }
        }
        return ProviderStatus(id: id, installed: true, path: path, version: version)
    }

    private static func resolveLoginPath() async -> String? {
        guard let out = try? await ProcessRunner.capture("/bin/zsh", ["-lc", "printf %s \"$PATH\""], timeout: 8),
              out.status == 0 else { return nil }
        let value = out.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }
}
