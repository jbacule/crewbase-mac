import Foundation

/// Git work for coding chats (PRD 7.18): a worktree per chat beside the repo, on its own branch.
public enum Worktree {
    public struct GitError: LocalizedError, Sendable {
        public var errorDescription: String?
        init(_ text: String) { errorDescription = text }
    }

    /// Runs git in `cwd` and returns its trimmed output; throws with git's own message on failure.
    @discardableResult
    public static func git(_ args: [String], cwd: String) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = args
        process.currentDirectoryURL = URL(fileURLWithPath: cwd, isDirectory: true)
        var env = ProcessInfo.processInfo.environment
        env["GIT_TERMINAL_PROMPT"] = "0"
        process.environment = env
        let out = Pipe(), err = Pipe()
        process.standardOutput = out
        process.standardError = err
        try process.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        let errData = err.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let text = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard process.terminationStatus == 0 else {
            let message = String(decoding: errData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            throw GitError(message.isEmpty ? "git \(args.first ?? "") failed" : message)
        }
        return text
    }

    /// The repo's top folder when `path` is inside a git repo.
    public static func repoRoot(_ path: String) -> String? {
        try? git(["rev-parse", "--show-toplevel"], cwd: path)
    }

    public static func currentBranch(_ repo: String) -> String? {
        guard let name = try? git(["rev-parse", "--abbrev-ref", "HEAD"], cwd: repo), name != "HEAD" else { return nil }
        return name
    }

    /// Local branches, current first.
    public static func branches(_ repo: String) -> [String] {
        let list = ((try? git(["for-each-ref", "--format=%(refname:short)", "refs/heads"], cwd: repo)) ?? "")
            .split(separator: "\n").map(String.init)
        guard let current = currentBranch(repo) else { return list }
        return [current] + list.filter { $0 != current }
    }

    /// A branch name from the task: "fix/" or "feat/" and a few lowercase words.
    public static func branchName(for task: String, existing: Set<String> = []) -> String {
        let lower = task.lowercased()
        let fixWords = ["fix", "bug", "broken", "doesn't", "doesnt", "don't", "dont", "error", "crash", "wrong", "missing", "fail"]
        let kind = fixWords.contains(where: { lower.contains($0) }) ? "fix" : "feat"
        let stop: Set<String> = ["the", "a", "an", "to", "in", "on", "of", "and", "or", "for", "it", "is", "this", "that",
                                 "can", "we", "you", "please", "fix", "make", "add", "with", "when", "from", "be", "i", "my",
                                 "should", "doesn", "t", "don", "s", "isn", "not", "then", "test", "open", "pr"]
        let words = lower.components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty && !stop.contains($0) }
        let slug = words.prefix(4).joined(separator: "-")
        var name = "\(kind)/\(slug.isEmpty ? "change" : slug)"
        var n = 2
        let base = name
        while existing.contains(name) {
            name = "\(base)-\(n)"
            n += 1
        }
        return name
    }

    /// The worktree folder beside the repo: `../<repo>-<branch's last part>`, made unique.
    public static func defaultPath(repo: String, branch: String) -> String {
        let root = URL(fileURLWithPath: repo)
        let leaf = branch.split(separator: "/").last.map(String.init) ?? branch
        let base = root.deletingLastPathComponent().appendingPathComponent("\(root.lastPathComponent)-\(leaf)").path
        var path = base
        var n = 2
        while FileManager.default.fileExists(atPath: path) {
            path = "\(base)-\(n)"
            n += 1
        }
        return path
    }

    /// True for `.env` and `.env.*` files other than templates (`.env.example` and the like).
    public static func isSecretEnv(_ path: String) -> Bool {
        let name = (path as NSString).lastPathComponent
        guard name == ".env" || name.hasPrefix(".env.") else { return false }
        return !["example", "sample", "template"].contains { name.hasSuffix($0) }
    }

    /// Makes a worktree on a new `branch` from `base` and copies `copyFiles` (repo-relative) into it.
    /// Returns the worktree's path and the files it copied.
    public static func create(repo: String, branch: String, base: String, copyFiles: [String]) throws -> (path: String, copied: [String]) {
        let path = defaultPath(repo: repo, branch: branch)
        try git(["worktree", "add", "-b", branch, path, base], cwd: repo)
        var copied: [String] = []
        let fm = FileManager.default
        for file in copyFiles where !isSecretEnv(file) {
            let from = URL(fileURLWithPath: repo).appendingPathComponent(file)
            let to = URL(fileURLWithPath: path).appendingPathComponent(file)
            guard fm.fileExists(atPath: from.path), !fm.fileExists(atPath: to.path) else { continue }
            try? fm.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
            if (try? fm.copyItem(at: from, to: to)) != nil { copied.append(file) }
        }
        return (path, copied)
    }

    /// Removes the worktree folder; with `deleteBranch`, also its local branch.
    public static func remove(repo: String, path: String, deleteBranch: String? = nil) throws {
        if FileManager.default.fileExists(atPath: path) {
            try git(["worktree", "remove", "--force", path], cwd: repo)
        } else {
            _ = try? git(["worktree", "prune"], cwd: repo)
        }
        if let deleteBranch { _ = try? git(["branch", "-D", deleteBranch], cwd: repo) }
    }

    /// Commits on `branch` not on `base`, newest first, as (hash, subject).
    public static func commits(repo: String, branch: String, base: String) -> [(hash: String, subject: String)] {
        let text = (try? git(["log", "--format=%h%x09%s", "\(base)..\(branch)"], cwd: repo)) ?? ""
        return text.split(separator: "\n").compactMap { line in
            let parts = line.split(separator: "\t", maxSplits: 1).map(String.init)
            return parts.count == 2 ? (parts[0], parts[1]) : nil
        }
    }

    /// Files changed on `branch` against `base` (committed and not), with added and removed lines.
    public static func diffStat(workDir: String, base: String) -> (files: [String], added: Int, removed: Int) {
        let text = (try? git(["diff", "--numstat", base], cwd: workDir)) ?? ""
        var files: [String] = []
        var added = 0, removed = 0
        for line in text.split(separator: "\n") {
            let parts = line.split(separator: "\t").map(String.init)
            guard parts.count >= 3 else { continue }
            added += Int(parts[0]) ?? 0
            removed += Int(parts[1]) ?? 0
            files.append(parts[2])
        }
        return (files, added, removed)
    }
}
