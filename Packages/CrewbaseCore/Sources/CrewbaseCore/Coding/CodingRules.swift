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
        "md5", "shasum", "sha256sum", "base64", "xxd", "od", "hexdump", "nl", "column", "comm", "paste", "seq",
        "du", "df", "uname", "sw_vers", "whoami", "hostname", "printenv", "mktemp", "type", "command -v",
        // Shell built-ins
        "set", "export", "unset", "read", "local", "shift", "exit", "return", "break", "continue", ":",
        "[[", "wait", "trap -", "pushd", "popd",
        // Read-only tools
        "openssl rand", "sqlite3 -readonly", "claude --version", "claude --help", "codex --version", "gitleaks",
        "uvx", "pip-audit", "pnpm audit", "npm audit",
        "open -a Simulator", "osascript -e 'quit app", "osascript -e \"quit app", "curl -s http://localhost", "curl -sI http://localhost", "curl http://localhost",
        "curl -s http://127.0.0.1", "curl http://127.0.0.1",
        // Local git
        "git status", "git diff", "git log", "git show", "git add", "git commit", "git switch", "git checkout",
        "git restore", "git stash", "git fetch", "git pull", "git rev-parse", "git ls-files", "git grep",
        "git blame", "git remote -v", "git remote get-url", "git branch", "git merge-base", "git worktree list",
        "git config --get", "git describe", "git tag --list", "git cherry-pick", "git rebase", "git check-ignore",
        "git ls-remote", "git shortlog", "git reflog", "git name-rev", "git cat-file", "git merge-tree",
        "git for-each-ref", "git count-objects", "git var",
        // GitHub, read only
        "gh pr view", "gh pr checks", "gh pr list", "gh pr status", "gh pr diff", "gh run view", "gh run list",
        "gh run watch", "gh repo view", "gh issue view", "gh issue list", "gh auth status", "gh browse --no-browser",
        "gh release view", "gh release list", "gh workflow list", "gh workflow view", "gh variable list",
        "gh label list", "gh search", "gh status",
        // Docker, read only
        "docker ps", "docker images", "docker logs", "docker inspect", "docker compose ps", "docker compose logs",
        "docker version", "docker info",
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
        "uv publish", "twine",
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
        return parts.compactMap(command(in:))
    }

    /// Shell keywords in front of a command (`do npm test`, `if grep …`, `! git diff --quiet`).
    static let leadingKeywords: Set<String> = ["do", "then", "else", "elif", "if", "while", "until", "time", "!"]
    /// Parts that are only shell structure, not commands.
    static let structureOnly: Set<String> = ["done", "fi", "esac", "else", "then", "do", "{", "}", "(", ")"]

    /// The command a part runs, without shell structure (`for`/`do`/`done`, `( … )`, `{ …; }`), leading
    /// environment assignments, and wrappers that run the rest (`timeout 60`, `command`, `env X=1`).
    /// Nil when the part runs nothing.
    static func command(in raw: String) -> String? {
        var part = raw.trimmingCharacters(in: .whitespaces)
        // Comments aren't commands.
        if part.hasPrefix("#") { return nil }
        // Subshells and groups: `(pnpm test 2>&1 | tail)`, `{ git diff; cat x; }`.
        while let first = part.first, first == "(" || (first == "{" && (part.count == 1 || part.dropFirst().first == " ")) {
            part = String(part.dropFirst()).trimmingCharacters(in: .whitespaces)
        }
        while part.hasSuffix(")"), part.filter({ $0 == "(" }).count < part.filter({ $0 == ")" }).count {
            part = String(part.dropLast()).trimmingCharacters(in: .whitespaces)
        }
        if part == "}" { return nil }
        if part.hasSuffix(" }") { part = String(part.dropLast(2)).trimmingCharacters(in: .whitespaces) }

        var words = shellWords(part)
        while let first = words.first {
            if leadingKeywords.contains(first) {
                words.removeFirst()
            } else if first == "for" || first == "case" || first == "select" {
                // A loop or case header runs nothing, except a command substitution in its list.
                guard let open = part.range(of: "$(") else { return nil }
                return command(in: String(part[open.upperBound...]))
            } else if first.contains("$((") , first.contains("=") {
                // `i=$((i+1))`: arithmetic.
                words.removeFirst()
            } else if first.contains("="), !first.hasPrefix("-"), first.first?.isLetter == true || first.first == "_" {
                // `APP=$(find …)`: the command inside the substitution is what runs.
                if let open = first.range(of: "$(") {
                    let inner = String(first[open.upperBound...])
                    words[0] = inner
                    if inner.isEmpty { words.removeFirst() }
                    break
                }
                words.removeFirst()
            } else if first == "timeout" || first == "gtimeout" {
                // `timeout [-s SIG] 60 cmd`: the duration is the first word that isn't an option.
                words.removeFirst()
                while let w = words.first, w.hasPrefix("-") {
                    words.removeFirst()
                    if (w == "-s" || w == "-k" || w == "--signal" || w == "--kill-after"), !words.isEmpty { words.removeFirst() }
                }
                if !words.isEmpty { words.removeFirst() }
            } else if (first == "command" || first == "nohup" || first == "env"), words.count > 1,
                      !(first == "command" && words[1].hasPrefix("-")) {
                // `command -v x` only looks; `command x`, `nohup x` and `env X=1 x` run x.
                words.removeFirst()
                if first == "env" { while let w = words.first, w.hasPrefix("-") { words.removeFirst() } }
            } else {
                break
            }
        }
        if let last = words.last, last.hasSuffix(")"), part.contains("$(") { words[words.count - 1] = String(last.dropLast()) }
        let joined = words.joined(separator: " ")
        return joined.isEmpty || structureOnly.contains(joined) ? nil : joined
    }

    /// Splits on spaces outside quotes, keeping the quotes in each word.
    static func shellWords(_ text: String) -> [String] {
        var words: [String] = []
        var current = ""
        var quote: Character?
        for c in text {
            if let q = quote {
                current.append(c)
                if c == q { quote = nil }
            } else if c == "\"" || c == "'" {
                quote = c
                current.append(c)
            } else if c == " " || c == "\t" {
                if !current.isEmpty { words.append(current) }
                current = ""
            } else {
                current.append(c)
            }
        }
        if !current.isEmpty { words.append(current) }
        return words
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

    /// curl options followed by a value.
    static let curlValueOptions: Set<String> = [
        "-b", "--cookie", "-c", "--cookie-jar", "-H", "--header", "-o", "--output", "-d", "--data", "--data-raw",
        "--data-binary", "--data-urlencode", "--json", "-X", "--request", "-u", "--user", "-A", "--user-agent",
        "-e", "--referer", "-F", "--form", "-T", "--upload-file", "-w", "--write-out", "-m", "--max-time",
        "--connect-timeout", "--retry", "-K", "--config", "-r", "--range", "-x", "--proxy",
    ]

    /// Why a part needs asking, or nil when it may run.
    static func needsAsking(_ part: String, allowed: [String]) -> Bool {
        if part.hasPrefix("cd ") || part == "cd" { return false }
        // The end of a loop or block with its redirect (`done < lines.txt`); writes are checked separately.
        if let first = shellWords(part).first, ["done", "fi", "esac", "}"].contains(first) { return false }
        // Opening an app the project just built (`open build/…/App.app`).
        if matches(part, prefix: "open") {
            let args = part.split(separator: " ").dropFirst().map(String.init).filter { !$0.hasPrefix("-") }
            if !args.isEmpty, args.allSatisfy({ !$0.hasPrefix("/") && !$0.hasPrefix("~") && !$0.contains("..")
                && $0.trimmingCharacters(in: CharacterSet(charactersIn: "\"'/")).hasSuffix(".app") }) { return false }
        }
        // curl to this Mac only (a dev server), with or without the scheme.
        if matches(part, prefix: "curl") {
            // Option values (`-b jar.txt`, `-H "Origin: …"`, `-o out.json`) aren't URLs.
            var urls: [String] = []
            var words = shellWords(part).dropFirst()[...]
            while let word = words.popFirst() {
                if curlValueOptions.contains(word) || [">", ">>", "<", "2>", "2>>", "&>"].contains(word) {
                    _ = words.popFirst()
                    continue
                }
                if word.hasPrefix("-") || word.hasPrefix(">") || word.hasPrefix("2>") || word.hasPrefix("&") { continue }
                urls.append(word)
            }
            if !urls.isEmpty, urls.allSatisfy({ word in
                let host = word.replacingOccurrences(of: "http://", with: "").replacingOccurrences(of: "https://", with: "")
                    .trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
                return host.hasPrefix("localhost") || host.hasPrefix("127.0.0.1") || host.hasPrefix("[::1]")
            }) { return false }
        }
        // `gh api` reads (GET) unless a method, field or input is given.
        if matches(part, prefix: "gh api") {
            let writes: Set<String> = ["-X", "--method", "-f", "-F", "--field", "--raw-field", "--input"]
            if !shellWords(part).contains(where: { word in
                writes.contains(word) || writes.contains(where: { word.hasPrefix($0 + "=") }) || word.hasPrefix("-X")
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
    static func isTemporary(_ path: String) -> Bool {
        path.hasPrefix("$TMPDIR") || path.hasPrefix("${TMPDIR") || path.hasPrefix("/dev/") || path == "/tmp" || path.hasPrefix("/tmp/")
            || path.hasPrefix("/private/tmp/") || path.hasPrefix("/var/folders/") || path.hasPrefix("/private/var/folders/")
    }

    static let assignment = try! NSRegularExpression(
        pattern: #"(?:^|[\s;&|(])([A-Za-z_][A-Za-z0-9_]*)=("[^"$`]*"|'[^']*'|[^\s;&|"'$`()]+)(?=[\s;&|)]|$)"#)

    /// Plain variables the command line sets (`SP=/private/tmp/x`), so `cd $SP` and `cat > $SP/a.sh`
    /// resolve. Values with substitutions are left out.
    static func variables(in command: String) -> [String: String] {
        var vars: [String: String] = [:]
        let range = NSRange(command.startIndex..., in: command)
        for match in assignment.matches(in: command, range: range) {
            guard let name = Range(match.range(at: 1), in: command), let value = Range(match.range(at: 2), in: command) else { continue }
            vars[String(command[name])] = command[value].trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
        }
        return vars
    }

    /// `text` with `$NAME` and `${NAME}` replaced by the variables' values.
    static func expand(_ text: String, _ vars: [String: String]) -> String {
        guard text.contains("$"), !vars.isEmpty else { return text }
        var out = text
        for (name, value) in vars.sorted(by: { $0.key.count > $1.key.count }) {
            out = out.replacingOccurrences(of: "${\(name)}", with: value)
            out = out.replacingOccurrences(of: "\\$\(name)\\b", with: NSRegularExpression.escapedTemplate(for: value),
                                           options: .regularExpression)
        }
        return out
    }

    /// `raw` as an absolute path, relative paths resolved against `base`; nil for unresolved variables.
    static func resolve(_ raw: String, base: String) -> String? {
        var path = raw.trimmingCharacters(in: CharacterSet(charactersIn: " \"'"))
        if path.hasPrefix("$TMPDIR") || path.hasPrefix("${TMPDIR") { return NSTemporaryDirectory() }
        if path.hasPrefix("$") { return nil }
        if path.hasPrefix("~/") || path == "~" { path = NSHomeDirectory() + path.dropFirst(1) }
        return URL(fileURLWithPath: path, relativeTo: URL(fileURLWithPath: base, isDirectory: true)).standardizedFileURL.path
    }

    static func within(_ resolved: String, roots: [String]) -> Bool {
        isTemporary(resolved) || roots.contains { root in
            let r = URL(fileURLWithPath: root).standardizedFileURL.path
            return resolved == r || resolved.hasPrefix(r + "/")
        }
    }

    /// True for paths inside a root, or in a temporary or device folder. Relative paths resolve against
    /// `base`, by default the work folder (the last root).
    static func inside(_ raw: String, roots: [String], base: String? = nil) -> Bool {
        let path = raw.trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
        if isTemporary(path) { return true }
        guard let base = base ?? roots.last, let resolved = resolve(path, base: base) else { return false }
        return within(resolved, roots: roots)
    }

    /// The folder a `cd <dir>` or `git -C <dir>` part works in, and whether it changes the shell's folder.
    static func folder(of part: String) -> (dir: String, changesFolder: Bool)? {
        if part.hasPrefix("cd ") { return (String(part.dropFirst(3)), true) }
        if part.hasPrefix("git -C ") { return part.dropFirst(7).split(separator: " ").first.map { (String($0), false) } }
        return nil
    }

    /// True when a `cd <dir>` or `git -C <dir>` part points outside every root. Relative paths resolve
    /// against `base`, by default the work folder (the last root).
    static func leavesRoots(_ part: String, roots: [String], base: String? = nil) -> Bool {
        guard let (dir, _) = folder(of: part), let base = base ?? roots.last else { return false }
        let trimmed = dir.trimmingCharacters(in: CharacterSet(charactersIn: " \"'"))
        if trimmed.isEmpty || trimmed == "-" || trimmed == "~" { return false }
        // Unresolved variables can't be checked; the agent's scratchpad and other temporary folders are fine.
        guard let resolved = resolve(trimmed, base: base) else { return false }
        return !within(resolved, roots: roots)
    }

    /// `rm` of files only in temporary folders (the agent's scratchpad), which needs no asking.
    static func removesOnlyTemporary(_ part: String, base: String) -> Bool {
        guard DeveloperRules.matches(part, prefix: "rm") else { return false }
        let args = DeveloperRules.shellWords(part).dropFirst().filter { !$0.hasPrefix("-") }
        return !args.isEmpty && args.allSatisfy { arg in
            !arg.contains("*") && resolve(arg, base: base).map(isTemporary) == true
        }
    }

    static let writeTools: Set<String> = ["Write", "Edit", "MultiEdit", "NotebookEdit"]

    /// `.env`, `.env.local`, `.env.production`…; not the templates (`.env.example`, `.sample`, `.template`).
    static func isSecretEnv(_ name: String) -> Bool {
        name == ".env" || name.hasPrefix(".env.") && !["example", "sample", "template"].contains(where: name.hasSuffix)
    }

    /// The folders a Developer run may write in without asking: the workspace, Shared, added folders and
    /// the chat's work folder (last, so relative paths resolve there).
    public static func roots(agent: Agent, workDir: String?, shared: String) -> [String] {
        var list = [agent.workspaceDir, shared] + agent.extraFolders
        if let dir = workDir ?? agent.projectPath { list.append(dir) }
        return list
    }

    /// `input` is the tool's input as JSON. `roots` are the folders the agent may write in freely (its
    /// work folder, workspace and added folders).
    public static func decide(toolName: String, input: String, roots: [String], allowed: [String]) -> ApprovalDecision {
        let object = (try? JSONSerialization.jsonObject(with: Data(input.utf8))) as? [String: Any] ?? [:]
        if toolName == "Bash" {
            // An input that can't be read is asked about, never allowed.
            guard let command = object["command"] as? String else {
                return .ask(summary: input, reason: String(localized: "Crewbase couldn't read this command."), rule: nil)
            }
            let vars = variables(in: command)
            let parts = DeveloperRules.parts(command)
            // Walk the parts in order, following `cd` so relative paths resolve where the shell is.
            var cwd = roots.last ?? "/"
            var asking: [String] = []
            for part in parts {
                let expanded = expand(part, vars)
                // Moving into another folder (`cd ../other-repo`, `git -C …`) asks: it may be another agent's worktree.
                if leavesRoots(expanded, roots: roots, base: cwd) {
                    return .ask(summary: command, reason: String(localized: "Works in a folder outside the project."), rule: nil)
                }
                // Shell writes to secret `.env` files are refused, as file writes are (templates stay editable).
                if writeTargets(expanded).contains(where: { isSecretEnv(($0 as NSString).lastPathComponent) }) {
                    return .deny(String(localized: "Crewbase doesn't let agents change .env files. Tell the person the variable to set instead."))
                }
                // Shell writes (`>`, `tee`, `cp`/`mv` targets, `touch`, `mkdir`) outside the project ask, like file writes.
                if writeTargets(expanded).contains(where: { !inside($0, roots: roots, base: cwd) }) {
                    return .ask(summary: command, reason: String(localized: "Writes a file outside the project."), rule: nil)
                }
                if DeveloperRules.needsAsking(part, allowed: allowed), !removesOnlyTemporary(expanded, base: cwd) {
                    asking.append(part)
                }
                if let (dir, changes) = folder(of: expanded), changes, let next = resolve(dir, base: cwd) { cwd = next }
            }
            guard let first = asking.first else { return .allow }
            return .ask(summary: command, reason: DeveloperRules.risk(of: first), rule: DeveloperRules.rule(for: first))
        }
        if writeTools.contains(toolName) {
            let path = (object["file_path"] as? String) ?? (object["notebook_path"] as? String) ?? ""
            let name = (path as NSString).lastPathComponent
            if isSecretEnv(name) {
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
