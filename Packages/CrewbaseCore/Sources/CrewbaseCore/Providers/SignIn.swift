import Foundation

// MARK: - Sign-in status checks

/// Runs `claude auth status` / `codex login status` per account (read-only) and caches the answer for
/// 60 seconds, like provider detection.
public actor SignInChecker {
    private let detector: ProviderDetector
    private var cache: [String: (SignInStatus, Date)] = [:]

    public init(detector: ProviderDetector) {
        self.detector = detector
    }

    public func status(for account: Account, force: Bool = false) async -> SignInStatus {
        if !force, let (status, at) = cache[account.id], Date().timeIntervalSince(at) < ProviderDetector.cacheSeconds {
            return status
        }
        let status = await Self.check(account: account, detector: detector)
        cache[account.id] = (status, Date())
        return status
    }

    public func forget(_ accountId: String) {
        cache[accountId] = nil
    }

    static func check(account: Account, detector: ProviderDetector) async -> SignInStatus {
        let provider = account.provider
        guard let args = SignInStatusParser.statusArguments(for: provider) else { return .unknown }
        let installed = await detector.status(provider)
        guard let path = installed.path else {
            return SignInStatus(state: .unknown, detail: "\(provider.info.binary) is not installed.")
        }
        // No API key here: the question is whether this folder holds a sign-in.
        let env = RunEnvironment.assemble(base: await detector.runEnvironment(), provider: provider,
                                          account: account, apiKey: nil, agentId: nil)
        do {
            let out = try await ProcessRunner.capture(path, args, env: env, timeout: 15)
            return SignInStatusParser.parse(provider: provider, stdout: out.stdout, stderr: out.stderr,
                                            exitCode: out.status)
        } catch {
            return SignInStatus(state: .unknown, detail: error.localizedDescription)
        }
    }
}

// MARK: - Add Account sign-in

public enum SignInUpdate: Sendable, Equatable {
    case event(SignInEvent)
    case exited(Int32)
}

/// One `claude auth login` / `codex login` process pointed at a new account folder.
///
/// stdin stays open so a pasted authorization code can be written to it. The person's own sign-in is
/// never touched: the command always runs with the account folder in `CLAUDE_CONFIG_DIR` / `CODEX_HOME`.
public final class SignInSession: @unchecked Sendable {
    public let provider: ProviderID
    public let accountId: String
    public let configDir: URL

    private let lock = NSLock()
    private var process: RunningProcess?
    private var stdin: FileHandle?

    public init(provider: ProviderID, accountId: String, configDir: URL) {
        self.provider = provider
        self.accountId = accountId
        self.configDir = configDir
    }

    /// The environment for the sign-in command. Exposed for tests.
    public static func environment(base: [String: String], provider: ProviderID, configDir: URL) -> [String: String] {
        var env = base
        env["CLAUDECODE"] = nil
        // An API key in the environment would make the CLI skip the account sign-in.
        if let key = provider.info.apiKeyEnv { env[key] = nil }
        if let variable = provider.info.accountEnv { env[variable] = configDir.path }
        // Ask CLIs not to draw interactive UI; output is read from a pipe.
        env["NO_COLOR"] = "1"
        env["TERM"] = "dumb"
        return env
    }

    /// Starts the sign-in command and streams what it prints, then its exit code.
    public func start(executable: String, baseEnvironment: [String: String]) throws -> AsyncStream<SignInUpdate> {
        guard let args = SignInCommand.arguments(for: provider) else { throw AccountError.notSupported(provider) }
        let env = Self.environment(base: baseEnvironment, provider: provider, configDir: configDir)
        let (proc, out, err, input) = try ProcessRunner.launch(executable, args, env: env, cwd: configDir,
                                                               openStdin: true)
        lock.lock()
        process = proc
        stdin = input
        lock.unlock()

        return AsyncStream { continuation in
            let parser = LockedParser()
            let task = Task.detached {
                await withTaskGroup(of: Void.self) { group in
                    for handle in [out, err] {
                        group.addTask {
                            for await piece in Self.pieces(handle) {
                                let events = piece.complete ? parser.consume(piece.text) : parser.consumePartial(piece.text)
                                for event in events { continuation.yield(.event(event)) }
                            }
                        }
                    }
                }
                let code = await proc.waitForExit()
                continuation.yield(.exited(code))
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    struct Piece: Sendable {
        var text: String
        var complete: Bool
    }

    /// Complete lines, plus the unfinished tail of each chunk (a prompt waiting for input).
    static func pieces(_ handle: FileHandle) -> AsyncStream<Piece> {
        AsyncStream { continuation in
            let buffer = LineBuffer()
            handle.readabilityHandler = { h in
                let data = h.availableData
                if data.isEmpty {
                    h.readabilityHandler = nil
                    if let rest = buffer.finish() { continuation.yield(Piece(text: rest, complete: true)) }
                    continuation.finish()
                    return
                }
                for line in buffer.append(data) { continuation.yield(Piece(text: line, complete: true)) }
                if let partial = buffer.pending() { continuation.yield(Piece(text: partial, complete: false)) }
            }
            continuation.onTermination = { _ in handle.readabilityHandler = nil }
        }
    }

    /// Writes a pasted authorization code to the CLI's stdin.
    public func submitCode(_ code: String) {
        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        lock.lock()
        let handle = stdin
        lock.unlock()
        try? handle?.write(contentsOf: Data((trimmed + "\n").utf8))
    }

    public func cancel() {
        lock.lock()
        let proc = process
        let handle = stdin
        stdin = nil
        lock.unlock()
        try? handle?.close()
        proc?.terminate()
    }
}

/// Shares one `SignInOutputParser` between the stdout and stderr readers.
final class LockedParser: @unchecked Sendable {
    private var parser = SignInOutputParser()
    private let lock = NSLock()

    func consume(_ line: String) -> [SignInEvent] {
        lock.lock()
        defer { lock.unlock() }
        return parser.consume(line)
    }

    func consumePartial(_ text: String) -> [SignInEvent] {
        lock.lock()
        defer { lock.unlock() }
        return parser.consumePartial(text)
    }
}
