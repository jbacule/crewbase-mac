import Foundation

/// Markdown turned into plain text for one-line previews: chat list rows, the dock's header, the
/// finished-work card and the island (PRD 7.17). Headings, list and quote marks, table pipes, code
/// fences, image and link syntax, emphasis and math delimiters are dropped; whitespace is collapsed.
public enum PlainPreview {
    /// What a Mermaid block reads as in a preview.
    public static let diagramText = "Diagram"

    /// One line of plain text, cut to `limit` characters with "…".
    public static func of(_ markdown: String, limit: Int = 120) -> String {
        let joined = lines(markdown).joined(separator: " ")
        return cut(collapse(joined), limit: limit)
    }

    /// The text's lines as plain text, empty lines and markup-only lines removed.
    public static func lines(_ markdown: String) -> [String] {
        var out: [String] = []
        var fence: (marker: String, mermaid: Bool)?
        var mathBlock = false
        for raw in markdown.components(separatedBy: .newlines) {
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            if let open = fence {
                if trimmed.hasPrefix(open.marker), trimmed.drop(while: { String($0) == String(open.marker.first ?? "`") })
                    .trimmingCharacters(in: .whitespaces).isEmpty {
                    fence = nil
                } else if !open.mermaid {
                    append(collapse(trimmed), to: &out)
                }
                continue
            }
            if let marker = fenceMarker(trimmed) {
                let info = trimmed.dropFirst(marker.count).trimmingCharacters(in: .whitespaces).lowercased()
                let mermaid = info.hasPrefix("mermaid") || info.hasPrefix("mmd")
                fence = (marker, mermaid)
                if mermaid { append(diagramText, to: &out) }
                continue
            }
            // Display math on its own lines: $$ … $$ or \[ … \].
            if trimmed == "$$" || trimmed == "\\[" || trimmed == "\\]" {
                mathBlock.toggle()
                continue
            }
            if mathBlock {
                append(collapse(trimmed), to: &out)
                continue
            }
            append(line(trimmed), to: &out)
        }
        return out
    }

    /// One Markdown line as plain text ("" for rules, table separators and empty lines).
    static func line(_ input: String) -> String {
        var s = input
        if s.isEmpty || isRule(s) || isTableSeparator(s) { return "" }
        // Block marks: headings, quotes, list bullets, numbers and checkboxes.
        var changed = true
        while changed {
            changed = false
            let before = s
            s = replace(s, #"^#{1,6}\s+"#, "")
            s = replace(s, #"^>\s?"#, "")
            s = replace(s, #"^[-*+]\s+"#, "")
            s = replace(s, #"^\d{1,3}[.)]\s+"#, "")
            s = replace(s, #"^\[[ xX]\]\s+"#, "")
            s = s.trimmingCharacters(in: .whitespaces)
            if s != before { changed = true }
        }
        // Table rows: cells joined with " · ".
        if s.hasPrefix("|") || (s.hasSuffix("|") && s.contains("|")) {
            let cells = s.split(separator: "|", omittingEmptySubsequences: false)
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
            s = cells.joined(separator: " · ")
        }
        return inline(s)
    }

    /// Inline Markdown as plain text: images, links, code, emphasis and math delimiters.
    static func inline(_ input: String) -> String {
        var s = input
        // Images: the alt text, or nothing.
        s = replace(s, #"!\[([^\]]*)\]\([^)]*\)"#, "$1")
        // Links: their text. Autolinks: the address.
        s = replace(s, #"\[([^\]]*)\]\([^)]*\)"#, "$1")
        s = replace(s, #"<((?:https?|mailto):[^>\s]+)>"#, "$1")
        // Inline code keeps its text.
        s = replace(s, #"`+([^`]*)`+"#, "$1")
        // Math: $$x$$, $x$, \(x\), \[x\].
        s = replace(s, #"\$\$([^$]+)\$\$"#, "$1")
        s = replace(s, #"(?<![\\\w$])\$([^$\s][^$]*?)\$(?![\w$])"#, "$1")
        s = replace(s, #"\\\((.+?)\\\)"#, "$1")
        s = replace(s, #"\\\[(.+?)\\\]"#, "$1")
        // Emphasis and strikethrough. Single underscores stay (snake_case).
        s = replace(s, #"(\*\*|__)(.+?)\1"#, "$2")
        s = replace(s, #"~~(.+?)~~"#, "$1")
        s = replace(s, #"(?<![\w*])\*([^*\s][^*]*?)\*(?![\w*])"#, "$1")
        s = replace(s, #"(?<![\w_])_([^_\s][^_]*?)_(?![\w_])"#, "$1")
        return collapse(s)
    }

    static func collapse(_ s: String) -> String {
        s.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    static func cut(_ s: String, limit: Int) -> String {
        guard limit > 1, s.count > limit else { return s }
        return String(s.prefix(limit - 1)).trimmingCharacters(in: .whitespaces) + "…"
    }

    private static func append(_ text: String, to out: inout [String]) {
        if !text.isEmpty { out.append(text) }
    }

    private static func fenceMarker(_ trimmed: String) -> String? {
        for mark in ["```", "~~~"] where trimmed.hasPrefix(mark) {
            let char = mark.first ?? "`"
            return String(trimmed.prefix { $0 == char })
        }
        return nil
    }

    private static func isRule(_ s: String) -> Bool {
        let compact = s.replacingOccurrences(of: " ", with: "")
        guard compact.count >= 3, let first = compact.first, "-*_".contains(first) else { return false }
        return compact.allSatisfy { $0 == first }
    }

    private static func isTableSeparator(_ s: String) -> Bool {
        s.contains("-") && s.allSatisfy { "|-: ".contains($0) }
    }

    private static func replace(_ s: String, _ pattern: String, _ template: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return s }
        return regex.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: template)
    }
}

/// Mermaid pie charts (PRD 7.17): tiny slices get no label inside the pie, where their percentages would
/// overlap ("2%%"); the legend names their share instead.
public enum MermaidPie {
    /// Slices under this share (in percent) lose their in-slice label.
    public static let smallSlicePercent = 5.0

    public struct Slice: Sendable, Equatable {
        public var label: String
        public var value: Double
    }

    /// The slices of a pie chart, or nil when `code` isn't one.
    public static func slices(_ code: String) -> [Slice]? {
        let lines = code.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }
        guard let head = lines.first(where: { !$0.isEmpty && !$0.hasPrefix("%%") }),
              head == "pie" || head.hasPrefix("pie ") else { return nil }
        return lines.compactMap(slice)
    }

    private static func slice(_ line: String) -> Slice? {
        guard let regex = try? NSRegularExpression(pattern: #"^["']([^"']*)["']\s*:\s*([0-9]*\.?[0-9]+)\s*$"#),
              let match = regex.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)),
              let labelRange = Range(match.range(at: 1), in: line), let valueRange = Range(match.range(at: 2), in: line),
              let value = Double(line[valueRange]) else { return nil }
        return Slice(label: String(line[labelRange]), value: value)
    }

    /// Shares in percent, in slice order (all zero for an empty pie).
    public static func percents(_ slices: [Slice]) -> [Double] {
        let total = slices.reduce(0) { $0 + max($1.value, 0) }
        guard total > 0 else { return slices.map { _ in 0 } }
        return slices.map { max($0.value, 0) / total * 100 }
    }

    /// "2.4%", "<0.1%", "12%".
    public static func format(_ percent: Double) -> String {
        if percent > 0, percent < 0.1 { return "<0.1%" }
        if percent < 10 {
            let rounded = (percent * 10).rounded() / 10
            return rounded == rounded.rounded() ? "\(Int(rounded))%" : String(format: "%.1f%%", rounded)
        }
        return "\(Int(percent.rounded()))%"
    }

    /// The code to draw: small slices' labels gain their share ("Pluto (2.4%)"), so the legend shows it.
    /// Anything that isn't a pie comes back unchanged.
    public static func prepared(_ code: String, threshold: Double = smallSlicePercent) -> String {
        guard let slices = slices(code), !slices.isEmpty else { return code }
        let shares = percents(slices)
        var index = 0
        return code.components(separatedBy: "\n").map { raw -> String in
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            guard let slice = slice(trimmed), index < shares.count else { return raw }
            defer { index += 1 }
            let share = shares[index]
            guard share < threshold else { return raw }
            let indent = String(raw.prefix { $0 == " " || $0 == "\t" })
            let value = trimmed[(trimmed.lastIndex(of: ":") ?? trimmed.endIndex)...].dropFirst()
                .trimmingCharacters(in: .whitespaces)
            return "\(indent)\"\(slice.label) (\(format(share)))\" : \(value)"
        }.joined(separator: "\n")
    }
}
