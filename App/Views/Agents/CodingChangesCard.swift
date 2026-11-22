import AppKit
import CrewbaseCore
import SwiftUI

/// What a coding chat changed (PRD 7.18): the PR and its checks, the branch, the files and the commits,
/// with Open on GitHub and Merge. Shown under the latest reply.
struct CodingChangesCard: View {
    @Environment(AppModel.self) private var model
    let thread: ChatThread
    /// Reloads when a new reply finishes.
    let token: String
    @State private var summary: CodingSummary?
    @State private var merging = false
    @State private var confirmMerge = false
    @State private var error: String?

    var body: some View {
        // A placeholder keeps the view (and its loading task) alive until the summary is in.
        Group {
            if summary == nil || summary?.hasContent == false {
                Color.clear.frame(width: 1, height: 1)
            }
            if let summary, summary.hasContent {
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 8) {
                        Image(systemName: "arrow.triangle.branch").foregroundStyle(Color(hex: 0xA78BFA))
                        Text(summary.title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                        Spacer()
                    }
                    .padding(.horizontal, 12).padding(.vertical, 9)
                    .background(Theme.card)
                    if let pr = summary.pr {
                        row(String(localized: "Pull Request")) {
                            Link("#\(pr.number)", destination: pr.url).foregroundStyle(Theme.accentText)
                            Text(pr.state.capitalized).font(.system(size: 11.5)).foregroundStyle(Theme.muted)
                            Spacer()
                            Text(pr.checks).font(.system(size: 11.5, weight: .medium)).foregroundStyle(pr.checksColor)
                        }
                    }
                    row(String(localized: "Branch")) {
                        Text(thread.branch ?? "-").font(.system(size: 12, design: .monospaced))
                        if let base = summary.base {
                            Image(systemName: "arrow.right").font(.system(size: 9)).foregroundStyle(Theme.faint)
                            Text(base).font(.system(size: 12, design: .monospaced))
                        }
                        Spacer()
                        if thread.worktreePath != nil {
                            Text("Worktree").font(.system(size: 11.5)).foregroundStyle(Theme.faint)
                        }
                    }
                    if summary.files > 0 {
                        row(String(localized: "Files")) {
                            Text(summary.files == 1 ? String(localized: "1 changed") : String(localized: "\(summary.files) changed"))
                            Text("+\(summary.added)").foregroundStyle(Theme.success)
                            Text("−\(summary.removed)").foregroundStyle(Theme.error)
                            if summary.uncommitted { Text("· not all committed").foregroundStyle(Theme.waiting) }
                            Spacer()
                        }
                    }
                    if !summary.commits.isEmpty {
                        row(String(localized: "Commits")) {
                            Text(summary.commits.prefix(3).joined(separator: "\n"))
                                .font(.system(size: 12, design: .monospaced)).lineLimit(3)
                            Spacer()
                        }
                    }
                    HStack(spacing: 8) {
                        if let pr = summary.pr {
                            Button(String(localized: "View Diff")) { NSWorkspace.shared.open(pr.url.appendingPathComponent("files")) }
                                .buttonStyle(.cb(.secondary, .small))
                            Button(String(localized: "Open on GitHub")) { NSWorkspace.shared.open(pr.url) }
                                .buttonStyle(.cb(.secondary, .small))
                            Spacer()
                            if pr.state == "OPEN" {
                                Button(merging ? String(localized: "Merging…") : String(localized: "Merge")) { confirmMerge = true }
                                    .buttonStyle(.cb(.primary, .small))
                                    .disabled(merging)
                            }
                        } else if let dir = thread.workDir {
                            Button(String(localized: "Show in Finder")) {
                                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: dir)])
                            }
                            .buttonStyle(.cb(.secondary, .small))
                            Spacer()
                        }
                    }
                    .padding(.horizontal, 12).padding(.vertical, 9)
                    if let error {
                        Text(error).font(.system(size: 12)).foregroundStyle(Theme.error)
                            .padding(.horizontal, 12).padding(.bottom, 9)
                    }
                }
                .frame(maxWidth: 560, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous).fill(Theme.pane))
                .overlay(RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous).strokeBorder(Theme.lineStrong))
                .clipShape(RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
                .padding(.leading, 4)
                .confirmationDialog(String(localized: "Merge this pull request?"), isPresented: $confirmMerge) {
                    Button(String(localized: "Squash and Merge")) { merge() }
                } message: {
                    Text("Squash-merges it on GitHub and deletes its branch there.")
                }
            }
        }
        .task(id: "\(token)-\(thread.prURL ?? "")-\(merging)") { await load() }
    }

    private func row<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(spacing: 0) {
            CBDivider()
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(title).font(.system(size: 11.5)).foregroundStyle(Theme.faint).frame(width: 82, alignment: .leading)
                content()
            }
            .font(.system(size: 12.5))
            .padding(.horizontal, 12).padding(.vertical, 7)
        }
    }

    private func load() async {
        let thread = self.thread
        let loaded = await Task.detached { CodingSummary.load(thread) }.value
        summary = loaded
        if let url = loaded.pr?.url.absoluteString, url != thread.prURL {
            try? model.database?.setThreadPR(url, threadId: thread.id)
        }
    }

    private func merge() {
        guard let dir = thread.workDir, let pr = summary?.pr else { return }
        merging = true
        error = nil
        Task {
            let branch = thread.branch
            let result = await Task.detached { CodingSummary.merge(pr: pr.number, branch: branch, dir: dir) }.value
            if !result.ok { error = result.output.isEmpty ? String(localized: "Couldn't merge.") : result.output }
            merging = false
        }
    }
}

/// A coding chat's changes, read with git and gh.
struct CodingSummary: Sendable {
    struct PR: Sendable {
        var number: Int
        var url: URL
        var state: String
        var checks: String
        var checksColor: Color
    }

    var title: String
    var base: String?
    var files = 0
    var added = 0
    var removed = 0
    var uncommitted = false
    var commits: [String] = []
    var pr: PR?

    var hasContent: Bool { pr != nil || files > 0 || !commits.isEmpty }

    static func load(_ thread: ChatThread) -> CodingSummary {
        guard let dir = thread.workDir, FileManager.default.fileExists(atPath: dir) else {
            return CodingSummary(title: thread.title)
        }
        var base = thread.baseBranch
        if base == nil, let upstream = try? Worktree.git(["rev-parse", "--abbrev-ref", "@{upstream}"], cwd: dir) {
            base = upstream
        }
        var summary = CodingSummary(title: thread.title, base: base)
        if let base {
            let stat = Worktree.diffStat(workDir: dir, base: base)
            summary.files = stat.files.count
            summary.added = stat.added
            summary.removed = stat.removed
            let log = (try? Worktree.git(["log", "--format=%h %s", "\(base)..HEAD"], cwd: dir)) ?? ""
            summary.commits = log.split(separator: "\n").map(String.init)
            if let first = summary.commits.last { summary.title = String(first.drop(while: { $0 != " " }).dropFirst()) }
        }
        summary.uncommitted = !((try? Worktree.git(["status", "--porcelain"], cwd: dir)) ?? "").isEmpty
        let view = shell("gh pr view --json number,url,state,statusCheckRollup", in: dir)
        if view.ok, let data = view.output.data(using: .utf8),
           let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let number = object["number"] as? Int, let link = (object["url"] as? String).flatMap(URL.init(string:)) {
            let checks = (object["statusCheckRollup"] as? [[String: Any]]) ?? []
            let results = checks.map { (($0["conclusion"] as? String) ?? ($0["state"] as? String) ?? "").uppercased() }
            let label: String
            let color: Color
            if results.isEmpty {
                label = String(localized: "No Checks"); color = Theme.faint
            } else if results.contains(where: { ["FAILURE", "ERROR", "CANCELLED", "TIMED_OUT"].contains($0) }) {
                label = String(localized: "✕ Checks Failing"); color = Theme.error
            } else if results.allSatisfy({ ["SUCCESS", "NEUTRAL", "SKIPPED"].contains($0) }) {
                label = String(localized: "✓ Checks Passing · \(results.count)"); color = Theme.success
            } else {
                label = String(localized: "Checks Running"); color = Theme.waiting
            }
            summary.pr = PR(number: number, url: link, state: (object["state"] as? String) ?? "OPEN", checks: label, checksColor: color)
        }
        return summary
    }

    /// Squash-merges the PR on GitHub, then deletes its branch there. It runs outside the repo, so a branch
    /// checked out in another worktree (usually main) doesn't stop it.
    static func merge(pr: Int, branch: String?, dir: String) -> (ok: Bool, output: String) {
        let repo = shell("gh repo view --json nameWithOwner -q .nameWithOwner", in: dir)
        guard repo.ok, !repo.output.isEmpty else { return repo }
        let neutral = NSTemporaryDirectory()
        let merged = shell("gh pr merge \(pr) --squash --repo \(repo.output)", in: neutral)
        guard merged.ok else { return merged }
        if let branch, !branch.isEmpty {
            _ = shell("gh api -X DELETE repos/\(repo.output)/git/refs/heads/\(branch)", in: neutral)
        }
        return (true, merged.output)
    }

    /// Runs a command through the login shell (so gh and git are on the PATH) in `dir`.
    static func shell(_ command: String, in dir: String) -> (ok: Bool, output: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        process.arguments = ["-lc", command]
        process.currentDirectoryURL = URL(fileURLWithPath: dir, isDirectory: true)
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        do { try process.run() } catch { return (false, error.localizedDescription) }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus == 0, String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
    }
}
