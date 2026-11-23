import Foundation

/// Auto Mode's guard (PRD 7.18, 7.25): Claude Code runs this as a `PreToolUse` hook before every command
/// and file write, so Crewbase's own rules still apply when its auto mode classifier would allow an action
/// without asking. `.env` writes are denied; what Crewbase always asks about (`git push`, `gh pr create`,
/// `rm`, `docker`, commands outside the safe list…) is asked, which reaches the Allow card through the
/// permission tool; everything else is left to Claude Code's own check.
public enum PermissionHook {
    /// `Crewbase --permission-hook` reads the hook's JSON on stdin and writes its decision on stdout.
    public static let flag = "--permission-hook"
    /// JSON arrays the run passes in the CLI's environment (hooks inherit it).
    public static let rootsEnv = "CREWBASE_HOOK_ROOTS"
    public static let allowedEnv = "CREWBASE_HOOK_ALLOWED"
    public static let matcher = "Bash|Write|Edit|MultiEdit|NotebookEdit"

    /// The `hooks` settings entry that runs `executable --permission-hook`.
    public static func settings(executable: String) -> [String: Any] {
        let quoted = "'" + executable.replacingOccurrences(of: "'", with: "'\\''") + "'"
        return ["PreToolUse": [["matcher": matcher,
                                "hooks": [["type": "command", "command": "\(quoted) \(flag)", "timeout": 30]]]]]
    }

    /// The environment that tells the hook the run's folders and Always Allow rules.
    public static func environment(roots: [String], allowed: [String]) -> [String: String] {
        func json(_ list: [String]) -> String {
            String(decoding: (try? JSONSerialization.data(withJSONObject: list)) ?? Data("[]".utf8), as: UTF8.self)
        }
        return [rootsEnv: json(roots), allowedEnv: json(allowed)]
    }

    /// The reply to one `PreToolUse` call, or nil to leave the decision to Claude Code.
    public static func respond(to input: Data, environment: [String: String]) -> Data? {
        guard let object = try? JSONSerialization.jsonObject(with: input) as? [String: Any],
              let tool = object["tool_name"] as? String else { return nil }
        let toolInput = object["tool_input"] as? [String: Any] ?? [:]
        let inputJSON = String(decoding: (try? JSONSerialization.data(withJSONObject: toolInput)) ?? Data("{}".utf8),
                               as: UTF8.self)
        func list(_ key: String) -> [String]? {
            environment[key].flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String] }
        }
        let cwd = object["cwd"] as? String
        let roots = list(rootsEnv) ?? cwd.map { [$0] } ?? []
        let decision: (String, String)
        switch ApprovalPolicy.decide(toolName: tool, input: inputJSON, roots: roots, allowed: list(allowedEnv) ?? []) {
        case .allow: return nil
        case let .ask(_, reason, _): decision = ("ask", reason)
        case let .deny(message): decision = ("deny", message)
        }
        let reply: [String: Any] = ["hookSpecificOutput": ["hookEventName": "PreToolUse",
                                                            "permissionDecision": decision.0,
                                                            "permissionDecisionReason": decision.1]]
        return try? JSONSerialization.data(withJSONObject: reply)
    }

    /// Runs the hook: stdin in, decision out.
    public static func run() {
        let input = FileHandle.standardInput.readDataToEndOfFile()
        if let reply = respond(to: input, environment: ProcessInfo.processInfo.environment) {
            FileHandle.standardOutput.write(reply)
        }
    }
}
