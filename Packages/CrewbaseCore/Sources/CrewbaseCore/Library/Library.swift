import Foundation

/// One file in an agent's workspace, as the Library shows it (PRD 7.9).
public struct LibraryFile: Sendable, Hashable, Identifiable {
    public var url: URL
    public var agentId: String
    /// Path inside the workspace, e.g. "uploads/report.pdf".
    public var relativePath: String
    public var size: Int64
    public var modified: Date

    public var id: String { url.path }
    public var name: String { url.lastPathComponent }
    /// The folder inside the workspace ("" for the top level).
    public var folder: String {
        let parts = relativePath.split(separator: "/").dropLast()
        return parts.joined(separator: "/")
    }
    public var isUpload: Bool { relativePath.hasPrefix(WorkspacePaths.uploadsFolder + "/") }
    public var fileExtension: String { url.pathExtension.lowercased() }
}

public enum LibraryScanner {
    /// Folders that are never shown even though they are not hidden.
    public static let skippedFolders: Set<String> = ["node_modules"]
    public static let maxFilesPerAgent = 5000

    /// Every visible file in the agents' workspaces, newest first. Hidden files and folders (such as
    /// `.claude`) are excluded.
    public static func scan(agents: [Agent], fileManager: FileManager = .default) -> [LibraryFile] {
        var files: [LibraryFile] = []
        let keys: [URLResourceKey] = [.isRegularFileKey, .isDirectoryKey, .fileSizeKey, .contentModificationDateKey]
        for agent in agents {
            let root = URL(fileURLWithPath: agent.workspaceDir, isDirectory: true).resolvingSymlinksInPath()
            guard let enumerator = fileManager.enumerator(at: root, includingPropertiesForKeys: keys,
                                                          options: [.skipsHiddenFiles, .skipsPackageDescendants])
            else { continue }
            var count = 0
            for case let url as URL in enumerator {
                guard let values = try? url.resourceValues(forKeys: Set(keys)) else { continue }
                if values.isDirectory == true {
                    if skippedFolders.contains(url.lastPathComponent) { enumerator.skipDescendants() }
                    continue
                }
                guard values.isRegularFile == true else { continue }
                let standardized = url.resolvingSymlinksInPath()
                guard standardized.path.hasPrefix(root.path + "/") else { continue }
                let relative = String(standardized.path.dropFirst(root.path.count + 1))
                files.append(LibraryFile(url: standardized, agentId: agent.id, relativePath: relative,
                                         size: Int64(values.fileSize ?? 0),
                                         modified: values.contentModificationDate ?? .distantPast))
                count += 1
                if count >= maxFilesPerAgent { break }
            }
        }
        return files.sorted { $0.modified > $1.modified }
    }

    /// Copies files into the agent's `uploads/` folder, renaming on conflict ("name 2.ext"). Returns the
    /// workspace-relative paths of the copies.
    public static func copyIntoUploads(_ sources: [URL], workspace: URL,
                                       fileManager: FileManager = .default) throws -> [String] {
        let uploads = workspace.appendingPathComponent(WorkspacePaths.uploadsFolder, isDirectory: true)
        try fileManager.createDirectory(at: uploads, withIntermediateDirectories: true)
        var out: [String] = []
        for source in sources {
            let base = source.deletingPathExtension().lastPathComponent
            let ext = source.pathExtension
            var name = source.lastPathComponent
            var n = 2
            while fileManager.fileExists(atPath: uploads.appendingPathComponent(name).path) {
                name = ext.isEmpty ? "\(base) \(n)" : "\(base) \(n).\(ext)"
                n += 1
            }
            try fileManager.copyItem(at: source, to: uploads.appendingPathComponent(name))
            out.append("\(WorkspacePaths.uploadsFolder)/\(name)")
        }
        return out
    }

    /// The text added to a prompt so the agent knows about attached files.
    public static func attachmentNote(_ paths: [String], workspace: String) -> String {
        guard !paths.isEmpty else { return "" }
        let list = paths.map { "- \(workspace)/\($0)" }.joined(separator: "\n")
        return "\n\nAttached files (copied into your workspace):\n\(list)"
    }
}
