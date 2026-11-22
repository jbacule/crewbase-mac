import Foundation

/// A GFM table, with Copy as Markdown and Copy as CSV (PRD 7.3.6).
public struct MarkdownTable: Sendable, Equatable {
    public enum Alignment: String, Sendable, Equatable { case leading, center, trailing }

    public var header: [String]
    public var alignments: [Alignment]
    public var rows: [[String]]

    public init(header: [String], alignments: [Alignment]? = nil, rows: [[String]]) {
        self.header = header
        self.alignments = alignments ?? Array(repeating: .leading, count: header.count)
        self.rows = rows
    }

    public var columnCount: Int { header.count }

    /// Parses a header row, a delimiter row and body rows. Rows are padded or cut to the header's width.
    public static func parse(_ text: String) -> MarkdownTable? {
        let lines = text.components(separatedBy: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        guard lines.count >= 2, isDelimiterRow(lines[1]) else { return nil }
        let header = cells(lines[0])
        guard !header.isEmpty else { return nil }
        let aligns = cells(lines[1]).map { cell -> Alignment in
            let left = cell.hasPrefix(":"), right = cell.hasSuffix(":")
            return left && right ? .center : (right ? .trailing : .leading)
        }
        let width = header.count
        func fit<T>(_ row: [T], _ filler: T) -> [T] {
            row.count >= width ? Array(row.prefix(width)) : row + Array(repeating: filler, count: width - row.count)
        }
        let rows = lines.dropFirst(2).map { fit(cells($0), "") }
        return MarkdownTable(header: header, alignments: fit(aligns, .leading), rows: Array(rows))
    }

    /// "| --- | :-: |" and the like.
    public static func isDelimiterRow(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.contains("-"), trimmed.contains("|") || trimmed.hasPrefix(":") || trimmed.hasPrefix("-") else { return false }
        let parts = cells(trimmed)
        guard !parts.isEmpty else { return false }
        return parts.allSatisfy { cell in
            var c = Substring(cell)
            if c.hasPrefix(":") { c = c.dropFirst() }
            if c.hasSuffix(":") { c = c.dropLast() }
            return !c.isEmpty && c.allSatisfy { $0 == "-" }
        } && (trimmed.contains("|") || parts.count > 1)
    }

    /// The cells of one row: outer pipes dropped, `\|` kept as a pipe, cells trimmed.
    static func cells(_ line: String) -> [String] {
        var row = line.trimmingCharacters(in: .whitespaces)
        if row.hasPrefix("|") { row.removeFirst() }
        if row.hasSuffix("|"), !row.hasSuffix("\\|") { row.removeLast() }
        var cells: [String] = []
        var current = ""
        var escaped = false
        var inCode = false
        for ch in row {
            if escaped {
                if ch != "|" { current.append("\\") }
                current.append(ch)
                escaped = false
            } else if ch == "\\" {
                escaped = true
            } else if ch == "`" {
                inCode.toggle()
                current.append(ch)
            } else if ch == "|", !inCode {
                cells.append(current.trimmingCharacters(in: .whitespaces))
                current = ""
            } else {
                current.append(ch)
            }
        }
        if escaped { current.append("\\") }
        cells.append(current.trimmingCharacters(in: .whitespaces))
        return cells
    }

    // MARK: Copy

    /// A tidy GFM table with padded columns.
    public func markdown() -> String {
        let all = [header] + rows
        let widths = (0..<columnCount).map { col in
            max(3, all.map { escapePipes($0[col]).count }.max() ?? 3)
        }
        func line(_ cells: [String]) -> String {
            "| " + cells.enumerated().map { escapePipes($1).padding(toLength: widths[$0], withPad: " ", startingAt: 0) }
                .joined(separator: " | ") + " |"
        }
        let delimiter = "| " + alignments.enumerated().map { index, align -> String in
            let w = widths[index]
            switch align {
            case .leading: return String(repeating: "-", count: w)
            case .center: return ":" + String(repeating: "-", count: w - 2) + ":"
            case .trailing: return String(repeating: "-", count: w - 1) + ":"
            }
        }.joined(separator: " | ") + " |"
        return ([line(header), delimiter] + rows.map(line)).joined(separator: "\n")
    }

    /// RFC 4180 CSV: fields with commas, quotes or line breaks are quoted; inline Markdown is dropped.
    public func csv() -> String {
        ([header] + rows).map { row in
            row.map { Self.csvField(Self.plainText($0)) }.joined(separator: ",")
        }.joined(separator: "\r\n")
    }

    static func csvField(_ value: String) -> String {
        guard value.contains(",") || value.contains("\"") || value.contains("\n") || value.contains("\r") else { return value }
        return "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }

    private func escapePipes(_ s: String) -> String { s.replacingOccurrences(of: "|", with: "\\|") }

    /// Cell text without emphasis and code markers, and links as their text.
    public static func plainText(_ cell: String) -> String {
        var s = cell
        // [text](url) -> text
        while let open = s.range(of: "["), let mid = s.range(of: "](", range: open.upperBound..<s.endIndex),
              let close = s.range(of: ")", range: mid.upperBound..<s.endIndex) {
            let text = String(s[open.upperBound..<mid.lowerBound])
            s.replaceSubrange(open.lowerBound..<close.upperBound, with: text)
        }
        for marker in ["**", "__", "~~", "`"] { s = s.replacingOccurrences(of: marker, with: "") }
        return s
    }
}
