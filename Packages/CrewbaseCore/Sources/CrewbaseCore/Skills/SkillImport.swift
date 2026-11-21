import Foundation
import GRDB

/// Imports a skill from a GitHub link to a `SKILL.md` file or a skill folder (PRD 7.10).
public enum SkillImport {
    public struct Parsed: Sendable, Hashable {
        public var name: String
        public var description: String
        /// The Markdown after the front matter.
        public var body: String
    }

    /// True when the text looks like a link this importer can try (the search field switches to Import).
    public static func looksLikeLink(_ text: String) -> Bool {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return t.hasPrefix("https://github.com/") || t.hasPrefix("https://raw.githubusercontent.com/")
            || t.hasPrefix("github.com/") || t.hasPrefix("raw.githubusercontent.com/")
    }

    /// github.com blob and tree links → raw.githubusercontent.com; folders → their `SKILL.md`.
    /// A bare repository link uses the default branch (`HEAD`) and its root `SKILL.md`.
    public static func rawURL(from link: String) throws -> URL {
        var text = link.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.contains("://") { text = "https://" + text }
        guard var components = URLComponents(string: text), components.scheme?.lowercased() == "https",
              let host = components.host?.lowercased() else { throw invalid }
        components.query = nil
        components.fragment = nil
        var parts = components.path.split(separator: "/").map(String.init)
        switch host {
        case "github.com", "www.github.com":
            guard parts.count >= 2 else { throw invalid }
            let owner = parts[0], repo = parts[1]
            var rest = Array(parts.dropFirst(2))
            if let mode = rest.first, mode == "blob" || mode == "tree" || mode == "raw" {
                rest.removeFirst()
                guard !rest.isEmpty else { throw invalid }
            } else if rest.isEmpty {
                rest = ["HEAD"]
            } else {
                throw invalid
            }
            parts = [owner, repo] + rest
        case "raw.githubusercontent.com":
            guard parts.count >= 3 else { throw invalid }
        default:
            throw invalid
        }
        guard !parts.contains(".."), !parts.contains(".") else { throw invalid }
        if !(parts.last ?? "").lowercased().hasSuffix(".md") { parts.append("SKILL.md") }
        var out = URLComponents()
        out.scheme = "https"
        out.host = "raw.githubusercontent.com"
        out.path = "/" + parts.joined(separator: "/")
        guard let url = out.url else { throw invalid }
        return url
    }

    static var invalid: AppError {
        AppError.message("Paste a github.com link to a SKILL.md file or a skill folder.")
    }

    /// Splits YAML front matter (`name`, `description`) from the body. Handles quoted values and folded
    /// or literal block scalars; other keys are ignored. The name falls back to the folder name.
    public static func parse(_ raw: String, url: URL? = nil) -> Parsed {
        let text = raw.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\u{FEFF}", with: "")
        var meta: [String: String] = [:]
        var body = text
        let lines = text.components(separatedBy: "\n")
        if lines.first?.trimmingCharacters(in: .whitespaces) == "---",
           let end = lines.dropFirst().firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == "---" }) {
            meta = frontMatter(Array(lines[1..<end]))
            body = lines[(end + 1)...].joined(separator: "\n")
        }
        var name = meta["name"] ?? ""
        if name.isEmpty, let url {
            let components = url.pathComponents
            if components.count >= 2 {
                let file = components[components.count - 1]
                name = file.lowercased() == "skill.md" ? components[components.count - 2] : (file as NSString).deletingPathExtension
            }
        }
        if name.isEmpty {
            name = body.components(separatedBy: "\n").first { $0.hasPrefix("# ") }.map { String($0.dropFirst(2)) } ?? "Imported Skill"
        }
        return Parsed(name: name.trimmingCharacters(in: .whitespaces), description: meta["description"] ?? "",
                      body: body.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    static func frontMatter(_ lines: [String]) -> [String: String] {
        var out: [String: String] = [:]
        var index = 0
        while index < lines.count {
            let line = lines[index]
            index += 1
            guard !line.hasPrefix(" "), !line.hasPrefix("\t"), let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].trimmingCharacters(in: .whitespaces)
            var value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            if value.hasPrefix(">") || value.hasPrefix("|") {
                let folded = value.hasPrefix(">")
                var block: [String] = []
                while index < lines.count, lines[index].hasPrefix(" ") || lines[index].hasPrefix("\t") || lines[index].isEmpty {
                    block.append(lines[index].trimmingCharacters(in: .whitespaces))
                    index += 1
                }
                value = block.joined(separator: folded ? " " : "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            } else if (value.hasPrefix("\"") && value.hasSuffix("\"") && value.count >= 2)
                        || (value.hasPrefix("'") && value.hasSuffix("'") && value.count >= 2) {
                let quote = value.first
                value = String(value.dropFirst().dropLast())
                value = quote == "\"" ? value.replacingOccurrences(of: "\\\"", with: "\"") : value.replacingOccurrences(of: "''", with: "'")
            }
            out[key] = value
        }
        return out
    }

    /// Downloads and parses the skill (at most 512 KB of text).
    public static func fetch(_ link: String, transport: any HTTPTransport = URLSessionTransport()) async throws -> (URL, Parsed) {
        let url = try rawURL(from: link)
        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        let (data, response) = try await transport.send(request)
        guard response.statusCode == 200 else {
            throw AppError.message(response.statusCode == 404
                                   ? "No SKILL.md at \(url.absoluteString). Link to the SKILL.md file or the folder that holds it."
                                   : "Couldn't fetch \(url.absoluteString) (\(response.statusCode)).")
        }
        guard data.count <= 512 * 1024, let text = String(data: data, encoding: .utf8) else {
            throw AppError.message("That file isn't a Markdown skill.")
        }
        return (url, parse(text, url: url))
    }
}

// MARK: - Skill store additions (Create Skill, edit, delete, import)

extension AppDatabase {
    /// Adds a skill to "Your Skills". The slug comes from the name; an existing skill from the same source
    /// with that slug is returned instead of a duplicate, otherwise the slug gets a number.
    @discardableResult
    public func createSkill(name raw: String, summary: String, body: String, category: String = "Custom",
                            source: SkillSource = .custom) throws -> Skill {
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw AppError.message("Name the skill.") }
        return try writer.write { db in
            let base = Self.slug(name, fallback: "skill")
            if source != .custom, let existing = try Skill.filter(Column("slug") == base).fetchOne(db), existing.source == source {
                return existing
            }
            var slug = base
            var n = 2
            // Catalog slugs stay free so installing that catalog skill later never collides.
            while try Skill.filter(Column("slug") == slug).fetchCount(db) > 0 || (source != .marketplace && SkillCatalog.entry(slug: slug) != nil) {
                slug = "\(base)-\(n)"
                n += 1
            }
            let skill = Skill(slug: slug, name: name, summary: summary.trimmingCharacters(in: .whitespacesAndNewlines),
                              body: body.trimmingCharacters(in: .whitespacesAndNewlines), category: category, source: source)
            try skill.insert(db)
            return skill
        }
    }

    public func updateSkill(id: String, name: String, summary: String, body: String) throws {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw AppError.message("Name the skill.") }
        try writer.write { db in
            guard var skill = try Skill.fetchOne(db, key: id) else { return }
            skill.name = name
            skill.summary = summary.trimmingCharacters(in: .whitespacesAndNewlines)
            skill.body = body.trimmingCharacters(in: .whitespacesAndNewlines)
            try skill.update(db)
        }
    }

    /// Deletes a skill and its assignments (agents lose it on their next run).
    public func deleteSkill(id: String) throws {
        _ = try writer.write { db in try Skill.deleteOne(db, key: id) }
    }

    /// Agents per installed skill, live.
    public func observeSkillAgentCounts() -> AsyncThrowingStream<[String: Int], Error> {
        observeValue { db in
            var out: [String: Int] = [:]
            for row in try Row.fetchAll(db, sql: "SELECT skillId, COUNT(*) AS n FROM agentSkill GROUP BY skillId") {
                out[row["skillId"]] = row["n"]
            }
            return out
        }
    }

    public func importSkill(_ parsed: SkillImport.Parsed) throws -> Skill {
        try createSkill(name: parsed.name, summary: parsed.description, body: parsed.body, category: "Imported", source: .github)
    }
}
