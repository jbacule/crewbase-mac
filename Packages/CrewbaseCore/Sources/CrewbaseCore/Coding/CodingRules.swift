import Foundation

/// What a Developer agent may run without asking (PRD 7.18). Every Bash command and file write goes
/// through Crewbase's permission tool, which allows the safe ones at once and asks the person about the
/// rest with an inline Allow card.
public enum DeveloperRules {
    /// Commands that run without asking: reading the repo, building, testing, running the app and local
    /// git work. Matched as whole-word prefixes of each part of a command line.
    public static let safePrefixes: [String] = [
        // Looking around
        "ls", "pwd", "cat", "head", "tail", "wc", "file", "stat", "which", "echo", "printf", "true", "date",
        "find", "grep", "rg", "sort", "uniq", "diff", "cut", "tr", "basename", "dirname", "realpath", "tree",
        "sed", "awk", "jq", "env", "sleep", "test", "[", "mkdir", "touch", "cp", "mv", "lsof", "ps",
        "open -a Simulator", "osascript -e 'quit app", "osascript -e \"quit app", "curl -s http://localhost", "curl -sI http://localhost", "curl http://localhost",
        "curl -s http://127.0.0.1", "curl http://127.0.0.1",
        // Local git
        "git status", "git diff", "git log", "git show", "git add", "git commit", "git switch", "git checkout",
        "git restore", "git stash", "git fetch", "git pull", "git rev-parse", "git ls-files", "git grep",
        "git blame", "git remote -v", "git remote get-url", "git branch", "git merge-base", "git worktree list",
        "git config --get", "git describe", "git tag --list", "git cherry-pick", "git rebase", "git check-ignore",
        "git ls-remote", "git shortlog", "git reflog", "git name-rev", "git cat-file",
        // GitHub, read only
        "gh pr view", "gh pr checks", "gh pr list", "gh pr status", "gh pr diff", "gh run view", "gh run list",
        "gh run watch", "gh repo view", "gh issue view", "gh issue list", "gh auth status", "gh browse --no-browser",
        // Build, test, run
        "npm test", "npm run", "npm install", "npm ci", "npm ls", "npm view", "npx", "pnpm", "yarn", "bun", "node",
        "deno", "tsc", "eslint", "prettier", "vite", "next",
        "swift build", "swift test", "swift run", "swift package", "xcodebuild", "xcodegen", "xcrun simctl",
        "xcrun swift", "pod install", "fastlane", "make", "cmake", "cargo", "rustc", "go build", "go test",
        "go run", "go vet", "go mod", "pytest", "python -m pytest", "python3 -m pytest", "python", "python3",
        "pip install", "pip3 install", "uv", "ruby", "bundle", "rake", "rails", "php", "composer",
        "gradle", "./gradlew", "mvn", "dotnet", "flutter", "dart", "scripts/", "./scripts/", "bin/", "./bin/",
    ]

    /// Always asks, even when a broader rule would allow it: these change things outside the Mac or
    /// can't be undone.
    public static let alwaysAsk: [String] = [
        "git push", "git branch -D", "git branch -d", "git branch --delete", "git reset --hard", "git clean",
        "git worktree remove", "git rebase --onto", "git tag -d", "git remote add", "git remote remove",
        "git remote set-url", "gh pr create", "gh pr merge", "gh pr close", "gh pr edit", "gh pr review",
        "gh pr comment", "gh repo", "gh release", "gh api", "gh issue create", "gh issue comment",
        "gh issue close", "gh workflow run", "gh secret", "gh auth", "rm", "rmdir", "sudo", "chmod",
        "chown", "kill", "killall", "pkill", "launchctl", "defaults write", "osascript", "curl", "wget",
        "ssh", "scp", "rsync", "npm publish", "npm login", "pod trunk", "cargo publish", "docker",
        "python -c", "python3 -c", "node -e",
    ]

    /// The parts of a command line: split on `&&`, `||`, `;`, `|` and new lines. Quoted text is kept
    /// together.
    public static func parts(_ command: String) -> [String] {
        let command = withoutHeredocs(command)
        var parts: [String] = []
        var current = ""
        var quote: Character?
        let chars = Array(command)
        var i = 0
        func flush() {
            let trimmed = current.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { parts.append(trimmed) }
            current = ""
        }
        while i < chars.count {
            let c = chars[i]
            if let q = quote {
                current.append(c)
                if c == q { quote = nil }
            } else if c == "\"" || c == "'" {
                quote = c
                current.append(c)
            } else if c == "\n" || c == ";" {
                flush()
            } else if (c == "&" || c == "|"), i + 1 < chars.count, chars[i + 1] == c {
                flush()
                i += 1
            } else if c == "|" {
                flush()
            } else {
                current.append(c)
            }
            i += 1
        }
        flush()
        // `cd <dir>` and environment assignments in front of a command don't change what it does here.
        return parts.compactMap { part in
            // Comments aren't commands.
            if part.hasPrefix("#") { return nil }
            var words = part.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
            while let first = words.first, first.contains("="), !first.hasPrefix("-"), first.first?.isLetter == true {
                // `APP=$(find …)`: the command inside the substitution is what runs.
                if let open = first.range(of: "$(") {
                    let inner = String(first[open.upperBound...])
                    words[0] = inner
                    if inner.isEmpty { words.removeFirst() }
                    break
                }
                words.removeFirst()
            }
            if let last = words.last, last.hasSuffix(")"), part.contains("$(") { words[words.count - 1] = String(last.dropLast()) }
            let joined = words.joined(separator: " ")
            return joined.isEmpty ? nil : joined
        }
    }

    /// The command line without heredoc bodies (`cat <<'EOF' … EOF`): their lines are input, not commands.
    static func withoutHeredocs(_ command: String) -> String {
        guard command.contains("<<") else { return command }
        let marker = try! NSRegularExpression(pattern: #"<<-?\s*['"]?([A-Za-z_][A-Za-z0-9_]*)['"]?"#)
        var out: [String] = []
        var terminator: String?
        for line in command.components(separatedBy: "\n") {
            if let end = terminator {
                if line.trimmingCharacters(in: .whitespaces) == end { terminator = nil }
                continue
            }
            out.append(line)
            let range = NSRange(line.startIndex..., in: line)
            if let match = marker.firstMatch(in: line, range: range), let word = Range(match.range(at: 1), in: line) {
                terminator = String(line[word])
            }
        }
        return out.joined(separator: "\n")
    }

    /// True when `part` starts with `prefix` as whole words ("git push" matches "git push -u", not
    /// "git pushx"; "scripts/" matches "scripts/run.sh").
    public static func matches(_ part: String, prefix: String) -> Bool {
        guard part.hasPrefix(prefix) else { return false }
        if prefix.hasSuffix("/") || prefix.contains("://") { return true }
        let rest = part.dropFirst(prefix.count)
        return rest.isEmpty || rest.first == " "
    }

    /// Why a part needs asking, or nil when it may run.
    static func needsAsking(_ part: String, allowed: [String]) -> Bool {
        if part.hasPrefix("cd ") || part == "cd" { return false }
        // Opening an app the project just built (`open build/…/App.app`).
        if matches(part, prefix: "open") {
            let args = part.split(separator: " ").dropFirst().map(String.init).filter { !$0.hasPrefix("-") }
            if !args.isEmpty, args.allSatisfy({ !$0.hasPrefix("/") && !$0.hasPrefix("~") && !$0.contains("..")
                && $0.trimmingCharacters(in: CharacterSet(charactersIn: "\"'/")).hasSuffix(".app") }) { return false }
        }
        // curl to this Mac only (a dev server), with or without the scheme.
        if matches(part, prefix: "curl") {
            let urls = part.split(separator: " ").filter { $0.contains(".") || $0.contains(":") || $0.contains("localhost") }
                .filter { !$0.hasPrefix("-") }
            if !urls.isEmpty, urls.allSatisfy({ word in
                let host = word.replacingOccurrences(of: "http://", with: "").replacingOccurrences(of: "https://", with: "")
                    .trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
                return host.hasPrefix("localhost") || host.hasPrefix("127.0.0.1") || host.hasPrefix("[::1]")
            }) { return false }
        }
        if allowed.contains(where: { matches(part, prefix: $0) }) { return false }
        // The longest matching prefix wins: "git branch -D" asks although "git branch" is safe, and
        // "curl http://localhost" is safe although "curl" asks.
        let ask = alwaysAsk.filter { matches(part, prefix: $0) }.map(\.count).max() ?? -1
        let safe = safePrefixes.filter { matches(part, prefix: $0) }.map(\.count).max() ?? -1
        if safe < 0 { return true }
        return ask >= safe
    }

    /// The rule Always Allow saves for a command: its first one to three words ("git push",
    /// "gh pr create", "rm").
    public static func rule(for part: String) -> String {
        let words = part.split(separator: " ").map(String.init)
        guard let first = words.first else { return part }
        let take: Int
        switch first {
        case "gh": take = 3
        case "git", "npm", "pnpm", "yarn", "swift", "xcrun", "go", "cargo", "docker", "python", "python3", "node":
            take = 2
        default: take = 1
        }
        return words.prefix(take).filter { !$0.hasPrefix("-") }.joined(separator: " ")
    }

    /// A one-line reason shown on the Allow card.
    public static func risk(of part: String) -> String {
        if matches(part, prefix: "git push") { return String(localized: "Pushes commits to the remote.") }
        if matches(part, prefix: "gh pr create") { return String(localized: "Opens a pull request on GitHub.") }
        if matches(part, prefix: "gh pr merge") { return String(localized: "Merges a pull request on GitHub.") }
        if part.hasPrefix("gh ") { return String(localized: "Changes something on GitHub.") }
        if matches(part, prefix: "rm") || matches(part, prefix: "git clean") || part.contains(" -D") || part.contains("--delete") {
            return String(localized: "Deletes files or branches.")
        }
        if matches(part, prefix: "git reset --hard") { return String(localized: "Throws away uncommitted changes.") }
        return String(localized: "Not on the list of commands that run without asking.")
    }
}

/// What the permission tool does with one tool call.
public enum ApprovalDecision: Equatable, Sendable {
    case allow
    /// Ask the person: a one-line summary, why, and the rule Always Allow would save.
    case ask(summary: String, reason: String, rule: String?)
    case deny(String)
}

public enum ApprovalPolicy {
    static let redirect = try! NSRegularExpression(pattern: #"(?:^|\s)\d?>>?\s*([^\s|;&<>]+)"#)

    /// Paths a shell part writes to: redirect targets, `tee` files, the last `cp`/`mv` argument, and
    /// `touch`/`mkdir` arguments.
    static func writeTargets(_ part: String) -> [String] {
        var out: [String] = []
        let range = NSRange(part.startIndex..., in: part)
        for match in redirect.matches(in: part, range: range) {
            if let r = Range(match.range(at: 1), in: part) { out.append(String(part[r])) }
        }
        let words = part.split(separator: " ").map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "\"'")) }
        guard let first = words.first else { return out }
        let args = words.dropFirst().filter { !$0.hasPrefix("-") && !$0.contains(">") }
        switch first {
        case "tee", "touch", "mkdir": out += args
        case "cp", "mv": if args.count >= 2, let last = args.last { out.append(last) }
        default: break
        }
        return out.filter { !$0.hasPrefix("&") && !$0.isEmpty }
    }

    /// True for paths inside a root, or in a temporary or device folder. Relative paths resolve against
    /// the work folder (the last root).
    static func inside(_ raw: String, roots: [String]) -> Bool {
        var path = raw.trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
        if path.hasPrefix("$TMPDIR") || path.hasPrefix("${TMPDIR") || path.hasPrefix("/dev/") || path.hasPrefix("/tmp")
            || path.hasPrefix("/private/tmp") || path.hasPrefix("/var/folders") || path.hasPrefix("/private/var/folders") {
            return true
        }
        if path.hasPrefix("$") { return false }
        if path.hasPrefix("~/") || path == "~" { path = NSHomeDirectory() + path.dropFirst(1) }
        guard let base = roots.last else { return false }
        let resolved = URL(fileURLWithPath: path, relativeTo: URL(fileURLWithPath: base, isDirectory: true)).standardizedFileURL.path
        return roots.contains { root in
            let r = URL(fileURLWithPath: root).standardizedFileURL.path
            return resolved == r || resolved.hasPrefix(r + "/")
        }
    }

    /// True when a `cd <dir>` or `git -C <dir>` part points outside every root. Relative paths resolve
    /// against the work folder, the last root.
    static func leavesRoots(_ part: String, roots: [String]) -> Bool {
        var target: String?
        if part.hasPrefix("cd ") {
            target = String(part.dropFirst(3))
        } else if part.hasPrefix("git -C ") {
            target = part.dropFirst(7).split(separator: " ").first.map(String.init)
        }
        guard var dir = target?.trimmingCharacters(in: CharacterSet(charactersIn: " \"'")), !dir.isEmpty,
              let base = roots.last else { return false }
        if dir == "-" || dir == "~" || dir.hasPrefix("$") { return false }
        if dir.hasPrefix("~/") { dir = NSHomeDirectory() + dir.dropFirst(1) }
        let resolved = URL(fileURLWithPath: dir, relativeTo: URL(fileURLWithPath: base, isDirectory: true))
            .standardizedFileURL.path
        return !roots.contains { root in
            let r = URL(fileURLWithPath: root).standardizedFileURL.path
            return resolved == r || resolved.hasPrefix(r + "/")
        }
    }

    static let writeTools: Set<String> = ["Write", "Edit", "MultiEdit", "NotebookEdit"]

    /// `input` is the tool's input as JSON. `roots` are the folders the agent may write in freely (its
    /// work folder, workspace and added folders).
    public static func decide(toolName: String, input: String, roots: [String], allowed: [String]) -> ApprovalDecision {
        let object = (try? JSONSerialization.jsonObject(with: Data(input.utf8))) as? [String: Any] ?? [:]
        if toolName == "Bash" {
            // An input that can't be read is asked about, never allowed.
            guard let command = object["command"] as? String else {
                return .ask(summary: input, reason: String(localized: "Crewbase couldn't read this command."), rule: nil)
            }
            // Moving into another folder (`cd ../other-repo`, `git -C …`) asks: it may be another agent's worktree.
            if DeveloperRules.parts(command).contains(where: { leavesRoots($0, roots: roots) }) {
                return .ask(summary: command, reason: String(localized: "Works in a folder outside the project."), rule: nil)
            }
            // Shell writes (`>`, `tee`, `cp`/`mv` targets, `touch`, `mkdir`) outside the project ask, like file writes.
            if DeveloperRules.parts(command).contains(where: { part in
                writeTargets(part).contains { !inside($0, roots: roots) }
            }) {
                return .ask(summary: command, reason: String(localized: "Writes a file outside the project."), rule: nil)
            }
            let asking = DeveloperRules.parts(command).filter { DeveloperRules.needsAsking($0, allowed: allowed) }
            guard let first = asking.first else { return .allow }
            return .ask(summary: command, reason: DeveloperRules.risk(of: first), rule: DeveloperRules.rule(for: first))
        }
        if writeTools.contains(toolName) {
            let path = (object["file_path"] as? String) ?? (object["notebook_path"] as? String) ?? ""
            let name = (path as NSString).lastPathComponent
            if name == ".env" || name.hasPrefix(".env.") && !["example", "sample", "template"].contains(where: name.hasSuffix) {
                return .deny(String(localized: "Crewbase doesn't let agents change .env files. Tell the person the variable to set instead."))
            }
            let inside = roots.contains { root in
                let r = FolderAccess.normalized(root)
                return path == r || path.hasPrefix(r.hasSuffix("/") ? r : r + "/")
            }
            if inside { return .allow }
            return .ask(summary: String(localized: "\(toolName) \(path)"),
                        reason: String(localized: "This file is outside the project."), rule: nil)
        }
        return .allow
    }
}
