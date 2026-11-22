import Foundation

/// Folder rules for agent workspaces (PRD 5, "Data locations"):
/// `~/Crewbase/<space-slug>/<agent-slug>/` for agents in a space and `~/Crewbase/Personal/<agent-slug>/`
/// for agents in no space.
public enum WorkspacePaths {
    public static let personalFolder = "Personal"
    public static let uploadsFolder = "uploads"
    /// Folder names under `~/Crewbase` that a space slug may not take (compared case-insensitively,
    /// because APFS volumes usually are).
    public static let reservedSpaceSlugs: Set<String> = ["personal", "agents", "shared"]
    /// `~/Crewbase/Shared`: readable and writable by every agent (PRD 7.3.4 Folders).
    public static let sharedFolder = "Shared"

    /// `base`, or `base-2`, `base-3`, … so that the folder exists neither on disk nor in `taken`.
    public static func uniqueFolder(base: String, in parent: URL, taken: Set<String> = [],
                                    fileManager: FileManager = .default) -> URL {
        let lowerTaken = Set(taken.map { $0.lowercased() })
        var name = base
        var n = 2
        while true {
            let candidate = parent.appendingPathComponent(name, isDirectory: true)
            if !lowerTaken.contains(candidate.path.lowercased()), !fileManager.fileExists(atPath: candidate.path) {
                return candidate
            }
            name = "\(base)-\(n)"
            n += 1
        }
    }

    /// A slug for a new space that is not reserved and not used by another space.
    public static func spaceSlug(for name: String, existing: [String]) -> String {
        let base = AppDatabase.slug(name, fallback: "space")
        let used = Set(existing.map { $0.lowercased() }).union(reservedSpaceSlugs)
        var slug = base
        var n = 2
        while used.contains(slug.lowercased()) {
            slug = "\(base)-\(n)"
            n += 1
        }
        return slug
    }

    /// The folder name Claude Code uses under `<config>/projects/` for sessions started in `path`.
    public static func claudeProjectFolder(for path: String) -> String {
        String(path.unicodeScalars.map { scalar -> Character in
            scalar.isASCII && CharacterSet.alphanumerics.contains(scalar) ? Character(scalar) : "-"
        })
    }

    /// Moves an agent folder. Nothing is deleted: the source is moved in one step, and when the source
    /// is missing an empty destination is created instead.
    public static func moveFolder(from source: URL, to destination: URL, fileManager: FileManager = .default) throws {
        try fileManager.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        if fileManager.fileExists(atPath: source.path) {
            try fileManager.moveItem(at: source, to: destination)
        } else {
            try fileManager.createDirectory(at: destination, withIntermediateDirectories: true)
        }
    }

    /// Claude Code keys saved sessions by working folder, so a moved workspace would lose `--resume`.
    /// Copies each config folder's session files for `oldPath` to the folder for `newPath` (the originals
    /// stay). Returns the session ids now available at the new path.
    @discardableResult
    public static func copyClaudeSessions(from oldPath: String, to newPath: String, configDirs: [URL],
                                          fileManager: FileManager = .default) -> Set<String> {
        var available: Set<String> = []
        for config in configDirs {
            let projects = config.appendingPathComponent("projects", isDirectory: true)
            let oldDir = projects.appendingPathComponent(claudeProjectFolder(for: oldPath), isDirectory: true)
            let newDir = projects.appendingPathComponent(claudeProjectFolder(for: newPath), isDirectory: true)
            guard let items = try? fileManager.contentsOfDirectory(atPath: oldDir.path) else { continue }
            try? fileManager.createDirectory(at: newDir, withIntermediateDirectories: true)
            for item in items {
                let target = newDir.appendingPathComponent(item)
                if !fileManager.fileExists(atPath: target.path) {
                    try? fileManager.copyItem(at: oldDir.appendingPathComponent(item), to: target)
                }
                if item.hasSuffix(".jsonl"), fileManager.fileExists(atPath: target.path) {
                    available.insert(String(item.dropLast(6)))
                }
            }
        }
        return available
    }

    /// Whether any of the config folders holds a saved session `id` for work started in `path`.
    public static func claudeSessionExists(_ id: String, path: String, configDirs: [URL],
                                           fileManager: FileManager = .default) -> Bool {
        configDirs.contains { config in
            let file = config.appendingPathComponent("projects")
                .appendingPathComponent(claudeProjectFolder(for: path))
                .appendingPathComponent("\(id).jsonl")
            return fileManager.fileExists(atPath: file.path)
        }
    }
}
