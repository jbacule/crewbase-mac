import Foundation

/// `$skill` in the composer (PRD 7.3.6): typing `$` opens a skill picker; a picked skill is written as
/// `$slug`, and the prompt gets that skill's instructions.
public enum SkillMentions {
    public static let maxBodyLength = 8_000

    /// The text after the last "$" when it starts a word and is still being typed (nil otherwise).
    public static func currentQuery(_ text: String) -> String? {
        guard let dollar = text.lastIndex(of: "$") else { return nil }
        if dollar > text.startIndex, !text[text.index(before: dollar)].isWhitespace { return nil }
        let rest = text[text.index(after: dollar)...]
        guard rest.count <= 40, rest.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }) else { return nil }
        return String(rest)
    }

    /// Skills whose slug or name starts with (or, failing that, contains) the query.
    public static func matches(_ query: String, skills: [Skill]) -> [Skill] {
        let q = query.lowercased()
        guard !q.isEmpty else { return skills }
        let prefix = skills.filter { $0.slug.lowercased().hasPrefix(q) || $0.name.lowercased().hasPrefix(q) }
        if !prefix.isEmpty { return prefix }
        return skills.filter { $0.slug.lowercased().contains(q) || $0.name.lowercased().contains(q) }
    }

    /// Replaces the "$query" being typed with "$slug ".
    public static func insert(_ slug: String, into text: String) -> String {
        guard let dollar = text.lastIndex(of: "$") else { return text + "$\(slug) " }
        return String(text[..<dollar]) + "$\(slug) "
    }

    /// The skills a message names as `$slug`, in order, without repeats.
    public static func mentioned(in text: String, skills: [Skill]) -> [Skill] {
        let bySlug = Dictionary(skills.map { ($0.slug.lowercased(), $0) }, uniquingKeysWith: { first, _ in first })
        var out: [Skill] = []
        var i = text.startIndex
        while let dollar = text[i...].firstIndex(of: "$") {
            let start = text.index(after: dollar)
            let boundary = dollar == text.startIndex || text[text.index(before: dollar)].isWhitespace
            var end = start
            while end < text.endIndex, text[end].isLetter || text[end].isNumber || text[end] == "-" || text[end] == "_" {
                end = text.index(after: end)
            }
            if boundary, end > start, let skill = bySlug[text[start..<end].lowercased()], !out.contains(skill) {
                out.append(skill)
            }
            i = end > start ? end : start
            if i >= text.endIndex { break }
        }
        return out
    }

    /// What the prompt gets for the skills named with `$`: their instructions.
    public static func promptNote(for text: String, skills: [Skill]) -> String? {
        let picked = mentioned(in: text, skills: skills)
        guard !picked.isEmpty else { return nil }
        let parts = picked.map { skill -> String in
            let body = skill.body.count > maxBodyLength ? String(skill.body.prefix(maxBodyLength)) + "\n[…]" : skill.body
            return "### Skill: \(skill.name) ($\(skill.slug))\n\(body)"
        }
        return "The person asked you to use these skills for this message:\n\n" + parts.joined(separator: "\n\n")
    }
}
