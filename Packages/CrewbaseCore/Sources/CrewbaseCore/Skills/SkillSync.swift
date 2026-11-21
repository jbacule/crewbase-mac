import Foundation

/// Delivers assigned skills to Claude agents as `<workspace>/.claude/skills/<slug>/SKILL.md` (PRD 7.10).
///
/// Folders Crewbase writes carry a `.crewbase-skill` marker. Only marked folders are removed when a skill
/// is unassigned, so skills the person or the agent added by hand are never touched.
public enum SkillSync {
    public static let marker = ".crewbase-skill"

    public static func skillsDir(workspace: URL) -> URL {
        workspace.appendingPathComponent(".claude/skills", isDirectory: true)
    }

    /// SKILL.md text: the body as is when it already has front matter, otherwise front matter with the
    /// slug as name and the one-line summary as description.
    public static func fileContents(for skill: Skill) -> String {
        let body = skill.body.trimmingCharacters(in: .whitespacesAndNewlines)
        if body.hasPrefix("---") { return body + "\n" }
        let description = skill.summary.replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespaces)
        return "---\nname: \(skill.slug)\ndescription: \(yamlScalar(description))\n---\n\n\(body)\n"
    }

    /// Writes every assigned skill and removes Crewbase-written skills that are no longer assigned.
    public static func sync(workspace: URL, skills: [Skill], fileManager: FileManager = .default) throws {
        let dir = skillsDir(workspace: workspace)
        let keep = Set(skills.map(\.slug))
        if let existing = try? fileManager.contentsOfDirectory(atPath: dir.path) {
            for name in existing where !keep.contains(name) {
                let folder = dir.appendingPathComponent(name, isDirectory: true)
                if fileManager.fileExists(atPath: folder.appendingPathComponent(marker).path) {
                    try fileManager.removeItem(at: folder)
                }
            }
        }
        guard !skills.isEmpty else { return }
        for skill in skills {
            let folder = dir.appendingPathComponent(skill.slug, isDirectory: true)
            try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
            let file = folder.appendingPathComponent("SKILL.md")
            let text = fileContents(for: skill)
            if (try? String(contentsOf: file, encoding: .utf8)) != text {
                try text.write(to: file, atomically: true, encoding: .utf8)
            }
            let markerFile = folder.appendingPathComponent(marker)
            if !fileManager.fileExists(atPath: markerFile.path) {
                try Data("Written by Crewbase. Unassigning the skill removes this folder.\n".utf8).write(to: markerFile)
            }
        }
    }

    /// Quotes a YAML value when it holds characters that would change its meaning.
    static func yamlScalar(_ value: String) -> String {
        let special = CharacterSet(charactersIn: ":#{}[],&*!|>'\"%@`")
        guard value.unicodeScalars.contains(where: special.contains) || value.hasPrefix("-") || value.hasPrefix("?")
        else { return value }
        return "\"" + value.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }
}
