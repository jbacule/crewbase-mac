import Foundation

/// ⌘V images (PRD 7.3.6): saved straight into the agent's `uploads/` as `pasted-<timestamp>.png`.
public enum PastedImage {
    public static let prefix = "pasted-"

    /// "pasted-20261122-101500.png" (local time).
    public static func fileName(at date: Date = Date(), timeZone: TimeZone = .current) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return "\(prefix)\(formatter.string(from: date)).png"
    }

    /// Where a pasted image goes: `<workspace>/uploads/pasted-<timestamp>.png`, with "-2", "-3", … when
    /// several land in the same second.
    public static func destination(workspace: URL, at date: Date = Date(), timeZone: TimeZone = .current,
                                   fileManager: FileManager = .default) -> URL {
        let uploads = workspace.appendingPathComponent(WorkspacePaths.uploadsFolder, isDirectory: true)
        let name = fileName(at: date, timeZone: timeZone)
        let base = (name as NSString).deletingPathExtension
        var candidate = uploads.appendingPathComponent(name)
        var n = 2
        while fileManager.fileExists(atPath: candidate.path) {
            candidate = uploads.appendingPathComponent("\(base)-\(n).png")
            n += 1
        }
        return candidate
    }

    /// Writes PNG data to a new pasted file in the agent's uploads and returns its URL.
    public static func save(_ png: Data, workspace: URL, at date: Date = Date(),
                            fileManager: FileManager = .default) throws -> URL {
        let url = destination(workspace: workspace, at: date, fileManager: fileManager)
        try fileManager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try png.write(to: url, options: .withoutOverwriting)
        return url
    }

    public static func isPasted(_ url: URL) -> Bool { url.lastPathComponent.hasPrefix(prefix) }
}

extension LibraryScanner {
    /// The workspace-relative paths a message's files are sent as. Files already in the agent's
    /// `uploads/` (pasted images) are used where they are; others are copied in.
    public static func prepareUploads(_ urls: [URL], workspace: URL, fileManager: FileManager = .default) throws -> [String] {
        let uploads = workspace.appendingPathComponent(WorkspacePaths.uploadsFolder, isDirectory: true)
            .standardizedFileURL.resolvingSymlinksInPath().path + "/"
        var out: [String] = []
        for url in urls {
            let path = url.standardizedFileURL.resolvingSymlinksInPath().path
            if path.hasPrefix(uploads), !path.dropFirst(uploads.count).contains("/") {
                out.append("\(WorkspacePaths.uploadsFolder)/\(url.lastPathComponent)")
            } else {
                out += try copyIntoUploads([url], workspace: workspace, fileManager: fileManager)
            }
        }
        return out
    }

    /// Absolute paths of the attached raster images (for `codex exec -i`).
    public static func imagePaths(_ relative: [String], workspace: String) -> [String] {
        relative.filter(AttachmentKind.isRaster).map { "\(workspace)/\($0)" }
    }
}

/// Where a Markdown image may load from (PRD 7.3.6): remote images over https only; local images only
/// from the agent's workspace (uploads included) or `~/Crewbase/Shared`.
public enum ImageSource: Sendable, Equatable {
    case remote(URL)
    case local(URL)
    case blocked
}

public enum ImagePolicy {
    public static func resolve(_ raw: String, workspace: String?, shared: String?) -> ImageSource {
        let src = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !src.isEmpty else { return .blocked }
        if let url = URL(string: src), let scheme = url.scheme?.lowercased() {
            switch scheme {
            case "https": return url.host?.isEmpty == false ? .remote(url) : .blocked
            case "file": return local(url.path, workspace: workspace, shared: shared)
            default:
                // "C:" style or other schemes (http, data, javascript…) never load.
                if src.hasPrefix("/") { break }
                return .blocked
            }
        }
        let decoded = src.removingPercentEncoding ?? src
        if decoded.hasPrefix("/") { return local(decoded, workspace: workspace, shared: shared) }
        if decoded.hasPrefix("~/") {
            return local(NSHomeDirectory() + String(decoded.dropFirst(1)), workspace: workspace, shared: shared)
        }
        guard let workspace else { return .blocked }
        return local(workspace + "/" + decoded, workspace: workspace, shared: shared)
    }

    private static func local(_ path: String, workspace: String?, shared: String?) -> ImageSource {
        let url = URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath()
        let roots = [workspace, shared].compactMap { $0 }
            .map { URL(fileURLWithPath: $0).standardizedFileURL.resolvingSymlinksInPath().path }
        guard roots.contains(where: { url.path.hasPrefix($0 + "/") }) else { return .blocked }
        return .local(url)
    }

    /// True when `path` (resolved) is inside one of `roots`.
    public static func isInside(_ path: String, roots: [String]) -> Bool {
        let resolved = URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath().path
        return roots.contains { root in
            let r = URL(fileURLWithPath: root).standardizedFileURL.resolvingSymlinksInPath().path
            return resolved.hasPrefix(r + "/")
        }
    }
}

/// "173 KB", "1.2 MB".
public enum FileSizeText {
    public static func string(_ bytes: Int64) -> String {
        if bytes < 1024 { return "\(bytes) B" }
        let kb = Double(bytes) / 1024
        if kb < 1024 { return "\(Int(kb.rounded())) KB" }
        let mb = kb / 1024
        if mb < 1024 { return mb < 10 ? String(format: "%.1f MB", mb) : "\(Int(mb.rounded())) MB" }
        return String(format: "%.1f GB", mb / 1024)
    }
}
