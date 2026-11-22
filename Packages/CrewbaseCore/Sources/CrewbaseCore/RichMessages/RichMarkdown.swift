import Foundation

/// A message split into the parts the chat draws natively (PRD 7.3.6): code blocks, Mermaid diagrams,
/// display math, tables, images and link chips. Everything else stays Markdown for MarkdownUI.
public enum RichSegment: Sendable, Equatable {
    case markdown(String)
    case code(language: String, code: String)
    case mermaid(String)
    case math(String)
    case table(MarkdownTable)
    case image(source: String, alt: String)
    case link(url: URL, title: String)
}

/// What a fenced code block's info string asks for.
public enum FenceKind: Sendable, Equatable {
    case code(String)
    case mermaid
    case math

    public static func detect(_ info: String) -> FenceKind {
        let lang = info.trimmingCharacters(in: .whitespaces).split(separator: " ").first.map(String.init)?.lowercased() ?? ""
        switch lang {
        case "mermaid", "mmd": return .mermaid
        case "math", "latex", "tex", "katex": return .math
        default: return .code(lang)
        }
    }
}

public enum RichMarkdown {
    public static func segments(_ text: String) -> [RichSegment] {
        let lines = text.components(separatedBy: "\n")
        var out: [RichSegment] = []
        var prose: [String] = []
        func flush() {
            while prose.first?.trimmingCharacters(in: .whitespaces).isEmpty == true { prose.removeFirst() }
            while prose.last?.trimmingCharacters(in: .whitespaces).isEmpty == true { prose.removeLast() }
            let joined = prose.joined(separator: "\n")
            if !joined.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { out.append(.markdown(joined)) }
            prose = []
        }
        var i = 0
        while i < lines.count {
            let line = lines[i]
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            // Fenced code (an unclosed fence runs to the end, as while a reply streams).
            if let fence = openingFence(line) {
                flush()
                var body: [String] = []
                i += 1
                while i < lines.count, !isClosingFence(lines[i], fence: fence.marker) {
                    body.append(lines[i])
                    i += 1
                }
                i += 1
                let code = body.joined(separator: "\n")
                switch FenceKind.detect(fence.info) {
                case .mermaid: out.append(.mermaid(code))
                case .math: out.append(.math(code.trimmingCharacters(in: .whitespacesAndNewlines)))
                case .code(let lang): out.append(.code(language: lang, code: code))
                }
                continue
            }
            // Display math: $$…$$ or \[…\] on their own lines.
            if let (open, close) = displayMathDelimiters(trimmed) {
                let rest = String(trimmed.dropFirst(open.count))
                if let end = rest.range(of: close) {
                    let after = rest[end.upperBound...].trimmingCharacters(in: .whitespaces)
                    if after.isEmpty {
                        flush()
                        out.append(.math(String(rest[..<end.lowerBound]).trimmingCharacters(in: .whitespaces)))
                        i += 1
                        continue
                    }
                } else {
                    var body = [rest]
                    var j = i + 1
                    var closed = false
                    while j < lines.count {
                        let l = lines[j]
                        if let end = l.range(of: close) {
                            body.append(String(l[..<end.lowerBound]))
                            closed = true
                            break
                        }
                        body.append(l)
                        j += 1
                    }
                    if closed || j >= lines.count {
                        flush()
                        out.append(.math(body.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)))
                        i = j + 1
                        continue
                    }
                }
            }
            // A GFM table: a header row, then a delimiter row.
            if line.contains("|"), i + 1 < lines.count, MarkdownTable.isDelimiterRow(lines[i + 1]) {
                var rows = [line, lines[i + 1]]
                var j = i + 2
                while j < lines.count, lines[j].contains("|"), !lines[j].trimmingCharacters(in: .whitespaces).isEmpty {
                    rows.append(lines[j])
                    j += 1
                }
                if let table = MarkdownTable.parse(rows.joined(separator: "\n")) {
                    flush()
                    out.append(.table(table))
                    i = j
                    continue
                }
            }
            // An image or a link alone on its line.
            if let image = standaloneImage(trimmed) {
                flush()
                out.append(.image(source: image.source, alt: image.alt))
                i += 1
                continue
            }
            if let link = standaloneLink(trimmed) {
                flush()
                out.append(.link(url: link.url, title: link.title))
                i += 1
                continue
            }
            prose.append(line)
            i += 1
        }
        flush()
        return out
    }

    // MARK: Fences

    struct Fence { var marker: String; var info: String }

    static func openingFence(_ line: String) -> Fence? {
        let indent = line.prefix { $0 == " " }.count
        guard indent <= 3 else { return nil }
        let rest = line.dropFirst(indent)
        guard let first = rest.first, first == "`" || first == "~" else { return nil }
        let marker = rest.prefix { $0 == first }
        guard marker.count >= 3 else { return nil }
        let info = String(rest.dropFirst(marker.count)).trimmingCharacters(in: .whitespaces)
        if first == "`", info.contains("`") { return nil }
        return Fence(marker: String(marker), info: info)
    }

    static func isClosingFence(_ line: String, fence: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard let char = fence.first, trimmed.hasPrefix(fence) else { return false }
        return trimmed.allSatisfy { $0 == char }
    }

    // MARK: Display math

    static func displayMathDelimiters(_ trimmed: String) -> (String, String)? {
        if trimmed.hasPrefix("$$") { return ("$$", "$$") }
        if trimmed.hasPrefix("\\[") { return ("\\[", "\\]") }
        return nil
    }

    // MARK: Standalone image and link

    static func standaloneImage(_ trimmed: String) -> (source: String, alt: String)? {
        guard trimmed.hasPrefix("!["), trimmed.hasSuffix(")"),
              let close = trimmed.range(of: "]("), !trimmed[close.upperBound...].contains("](") else { return nil }
        let alt = String(trimmed[trimmed.index(trimmed.startIndex, offsetBy: 2)..<close.lowerBound])
        var src = String(trimmed[close.upperBound..<trimmed.index(before: trimmed.endIndex)])
        if let space = src.firstIndex(of: " ") { src = String(src[..<space]) } // drop a "title"
        if src.hasPrefix("<"), src.hasSuffix(">") { src = String(src.dropFirst().dropLast()) }
        guard !src.isEmpty, !alt.contains("]") else { return nil }
        return (src, alt)
    }

    static func standaloneLink(_ trimmed: String) -> (url: URL, title: String)? {
        if trimmed.hasPrefix("["), trimmed.hasSuffix(")"), let close = trimmed.range(of: "]("),
           !trimmed[close.upperBound...].contains("](") {
            let title = String(trimmed[trimmed.index(after: trimmed.startIndex)..<close.lowerBound])
            let raw = String(trimmed[close.upperBound..<trimmed.index(before: trimmed.endIndex)])
            guard !title.isEmpty, !title.contains("]"), let url = webURL(raw) else { return nil }
            return (url, title)
        }
        var raw = trimmed
        if raw.hasPrefix("<"), raw.hasSuffix(">") { raw = String(raw.dropFirst().dropLast()) }
        guard !raw.contains(" "), let url = webURL(raw) else { return nil }
        return (url, url.host ?? raw)
    }

    static func webURL(_ raw: String) -> URL? {
        guard let url = URL(string: raw), let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
              let host = url.host, !host.isEmpty else { return nil }
        return url
    }
}

// MARK: - Inline rewriting

/// Inline math and link icons for MarkdownUI: `$x^2$` and `\(x\)` become inline images with the
/// `cbmath` scheme (drawn by the math renderer), and `[text](https://…)` gets the site's icon in front
/// (an inline image with the `cbfavicon` scheme). Code spans are left alone.
public enum InlineRewrite {
    public static let mathScheme = "cbmath"
    public static let faviconScheme = "cbfavicon"

    public static func rewrite(_ markdown: String) -> String {
        var out = ""
        var chars = Array(markdown)
        var i = 0
        let n = chars.count
        func peek(_ k: Int) -> Character? { i + k < n ? chars[i + k] : nil }
        while i < n {
            let c = chars[i]
            // Code spans: copy through to the matching run of backticks.
            if c == "`" {
                var run = 0
                while i + run < n, chars[i + run] == "`" { run += 1 }
                let fence = String(repeating: "`", count: run)
                if let end = find(fence, in: chars, from: i + run) {
                    out += String(chars[i..<(end + run)])
                    i = end + run
                } else {
                    out += fence
                    i += run
                }
                continue
            }
            if c == "\\", peek(1) == "$" {
                out += "\\$"
                i += 2
                continue
            }
            if c == "\\", peek(1) == "(", let end = find("\\)", in: chars, from: i + 2) {
                let latex = String(chars[(i + 2)..<end])
                if !latex.contains("\n"), !latex.trimmingCharacters(in: .whitespaces).isEmpty {
                    out += mathImage(latex)
                    i = end + 2
                    continue
                }
            }
            if c == "$", peek(1) != "$", let end = inlineMathEnd(chars, open: i) {
                out += mathImage(String(chars[(i + 1)..<end]))
                i = end + 1
                continue
            }
            if c == "$", peek(1) == "$" {
                // "$$…$$" inside a line: show it as inline math too.
                if let end = find("$$", in: chars, from: i + 2) {
                    let latex = String(chars[(i + 2)..<end])
                    if !latex.contains("\n"), !latex.trimmingCharacters(in: .whitespaces).isEmpty {
                        out += mathImage(latex)
                        i = end + 2
                        continue
                    }
                }
                out += "$$"
                i += 2
                continue
            }
            // A link (not an image): put the site's icon in front.
            if c == "[", (i == 0 || chars[i - 1] != "!"), let link = linkAt(chars, i),
               let host = link.url.host?.lowercased(), link.url.scheme?.lowercased() == "https" {
                out += "![](\(faviconScheme)://\(host)) "
                out += String(chars[i..<link.end])
                i = link.end
                continue
            }
            out.append(c)
            i += 1
        }
        chars.removeAll()
        return out
    }

    /// The closing "$" of inline math opened at `open`: content must not start or end with a space,
    /// stays on one line, and the closing "$" isn't followed by a digit ("$5 and $10" is money).
    static func inlineMathEnd(_ chars: [Character], open: Int) -> Int? {
        let n = chars.count
        guard open + 1 < n, !chars[open + 1].isWhitespace else { return nil }
        var j = open + 1
        while j < n, j - open < 300 {
            let c = chars[j]
            if c == "\n" { return nil }
            if c == "\\" { j += 2; continue }
            if c == "`" { return nil }
            if c == "$" {
                guard j > open + 1, !chars[j - 1].isWhitespace else { return nil }
                if j + 1 < n, chars[j + 1].isNumber || chars[j + 1] == "$" { return nil }
                // "$10, $20" is money: a number followed by more words isn't math.
                let content = chars[(open + 1)..<j]
                if content.first?.isNumber == true, content.contains(where: \.isWhitespace) { return nil }
                return j
            }
            j += 1
        }
        return nil
    }

    static func find(_ needle: String, in chars: [Character], from start: Int) -> Int? {
        let target = Array(needle)
        guard !target.isEmpty, start <= chars.count - target.count else { return nil }
        var i = start
        while i <= chars.count - target.count {
            if Array(chars[i..<(i + target.count)]) == target { return i }
            i += 1
        }
        return nil
    }

    static func linkAt(_ chars: [Character], _ start: Int) -> (url: URL, end: Int)? {
        guard let close = find("](", in: chars, from: start + 1) else { return nil }
        let text = chars[(start + 1)..<close]
        guard !text.isEmpty, !text.contains("["), !text.contains("\n") else { return nil }
        guard let paren = chars[(close + 2)...].firstIndex(of: ")") else { return nil }
        var raw = String(chars[(close + 2)..<paren])
        if let space = raw.firstIndex(of: " ") { raw = String(raw[..<space]) }
        guard let url = URL(string: raw) else { return nil }
        return (url, paren + 1)
    }

    static func mathImage(_ latex: String) -> String {
        let data = Data(latex.trimmingCharacters(in: .whitespaces).utf8).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        return "![math](\(mathScheme)://m/\(data))"
    }

    /// The LaTeX inside a `cbmath` URL.
    public static func latex(from url: URL) -> String? {
        guard url.scheme == mathScheme else { return nil }
        let encoded = url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !encoded.isEmpty else { return nil }
        var b64 = encoded.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while b64.count % 4 != 0 { b64 += "=" }
        return Data(base64Encoded: b64).map { String(decoding: $0, as: UTF8.self) }
    }
}
