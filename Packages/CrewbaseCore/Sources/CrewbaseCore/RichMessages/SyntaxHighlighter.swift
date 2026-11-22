import Foundation

/// A small tokenizer for code block colors (PRD 7.3.6): keywords, types, strings, numbers and comments
/// for common languages. Not a parser; unknown languages get strings, numbers and comments only.
public enum SyntaxKind: String, Sendable, Equatable {
    case plain, keyword, type, string, number, comment
}

public struct SyntaxRun: Sendable, Equatable {
    public var text: String
    public var kind: SyntaxKind

    public init(_ text: String, _ kind: SyntaxKind) {
        self.text = text
        self.kind = kind
    }
}

public struct SyntaxLanguage: Sendable {
    public var name: String
    public var keywords: Set<String>
    public var lineComments: [String]
    public var blockComment: (String, String)?
    public var quotes: Set<Character>
    /// Capitalized identifiers read as types.
    public var capitalizedTypes = true
    public var caseInsensitive = false
}

public enum SyntaxHighlighter {
    /// The display name for a fence's info string ("swift" → "Swift"), "" when none was given.
    public static func displayName(_ lang: String) -> String {
        let key = lang.lowercased()
        let names = ["js": "JavaScript", "javascript": "JavaScript", "ts": "TypeScript", "typescript": "TypeScript",
                     "py": "Python", "python": "Python", "sh": "Shell", "bash": "Shell", "zsh": "Shell",
                     "shell": "Shell", "json": "JSON", "yaml": "YAML", "yml": "YAML", "sql": "SQL",
                     "html": "HTML", "xml": "XML", "css": "CSS", "cpp": "C++", "c++": "C++", "objc": "Objective-C",
                     "cs": "C#", "csharp": "C#", "kt": "Kotlin", "rb": "Ruby", "rs": "Rust", "go": "Go",
                     "md": "Markdown", "markdown": "Markdown", "tsx": "TSX", "jsx": "JSX", "php": "PHP",
                     "toml": "TOML", "diff": "Diff", "swift": "Swift", "java": "Java", "kotlin": "Kotlin",
                     "ruby": "Ruby", "rust": "Rust", "c": "C", "dockerfile": "Dockerfile", "text": "Text",
                     "plaintext": "Text"]
        if let name = names[key] { return name }
        return key.isEmpty ? "" : key.prefix(1).uppercased() + key.dropFirst()
    }

    public static func language(_ lang: String) -> SyntaxLanguage {
        let key = lang.lowercased()
        let cStyle: (String, String) = ("/*", "*/")
        switch key {
        case "swift":
            return SyntaxLanguage(name: "swift", keywords: [
                "actor", "as", "associatedtype", "async", "await", "break", "case", "catch", "class", "continue",
                "default", "defer", "deinit", "do", "else", "enum", "extension", "fallthrough", "false", "fileprivate",
                "for", "func", "guard", "if", "import", "in", "init", "inout", "internal", "is", "let", "nil",
                "nonisolated", "open", "operator", "override", "print", "private", "protocol", "public", "repeat",
                "rethrows", "return", "self", "Self", "some", "any", "static", "struct", "subscript", "super",
                "switch", "throw", "throws", "true", "try", "typealias", "var", "where", "while", "mutating", "lazy",
                "weak", "final", "convenience", "required", "@MainActor", "@State", "@Binding", "@Observable"],
                lineComments: ["//"], blockComment: cStyle, quotes: ["\""])
        case "python", "py":
            return SyntaxLanguage(name: "python", keywords: [
                "False", "None", "True", "and", "as", "assert", "async", "await", "break", "class", "continue", "def",
                "del", "elif", "else", "except", "finally", "for", "from", "global", "if", "import", "in", "is",
                "lambda", "nonlocal", "not", "or", "pass", "raise", "return", "try", "while", "with", "yield",
                "print", "self", "match", "case"],
                lineComments: ["#"], blockComment: nil, quotes: ["\"", "'"])
        case "js", "javascript", "ts", "typescript", "jsx", "tsx":
            return SyntaxLanguage(name: "js", keywords: [
                "async", "await", "break", "case", "catch", "class", "const", "continue", "debugger", "default",
                "delete", "do", "else", "export", "extends", "false", "finally", "for", "from", "function", "if",
                "import", "in", "instanceof", "interface", "let", "new", "null", "of", "return", "super", "switch",
                "this", "throw", "true", "try", "type", "typeof", "undefined", "var", "void", "while", "yield",
                "enum", "implements", "private", "public", "readonly", "static", "as", "console"],
                lineComments: ["//"], blockComment: cStyle, quotes: ["\"", "'", "`"])
        case "go":
            return SyntaxLanguage(name: "go", keywords: [
                "break", "case", "chan", "const", "continue", "default", "defer", "else", "fallthrough", "for",
                "func", "go", "goto", "if", "import", "interface", "map", "package", "range", "return", "select",
                "struct", "switch", "type", "var", "nil", "true", "false"],
                lineComments: ["//"], blockComment: cStyle, quotes: ["\"", "`", "'"])
        case "rust", "rs":
            return SyntaxLanguage(name: "rust", keywords: [
                "as", "async", "await", "break", "const", "continue", "crate", "else", "enum", "extern", "false", "fn",
                "for", "if", "impl", "in", "let", "loop", "match", "mod", "move", "mut", "pub", "ref", "return",
                "self", "Self", "static", "struct", "super", "trait", "true", "type", "unsafe", "use", "where",
                "while", "dyn", "println!"],
                lineComments: ["//"], blockComment: cStyle, quotes: ["\""])
        case "java", "kotlin", "kt", "c", "cpp", "c++", "cs", "csharp", "objc", "php", "dart", "scala":
            return SyntaxLanguage(name: key, keywords: [
                "abstract", "auto", "bool", "boolean", "break", "byte", "case", "catch", "char", "class", "const",
                "continue", "default", "delete", "do", "double", "else", "enum", "extends", "extern", "false",
                "final", "finally", "float", "for", "fun", "function", "if", "implements", "import", "include",
                "int", "interface", "long", "namespace", "new", "null", "nullptr", "object", "override", "package",
                "private", "protected", "public", "return", "short", "signed", "sizeof", "static", "struct",
                "super", "switch", "template", "this", "throw", "throws", "true", "try", "typedef", "typename",
                "unsigned", "using", "val", "var", "void", "volatile", "when", "while", "#include", "#define",
                "echo", "string"],
                lineComments: ["//"], blockComment: cStyle, quotes: ["\"", "'"])
        case "ruby", "rb":
            return SyntaxLanguage(name: "ruby", keywords: [
                "alias", "and", "begin", "break", "case", "class", "def", "defined?", "do", "else", "elsif", "end",
                "ensure", "false", "for", "if", "in", "module", "next", "nil", "not", "or", "puts", "redo",
                "rescue", "retry", "return", "self", "super", "then", "true", "undef", "unless", "until", "when",
                "while", "yield", "require", "attr_accessor"],
                lineComments: ["#"], blockComment: nil, quotes: ["\"", "'"])
        case "sh", "bash", "zsh", "shell", "console", "dockerfile":
            return SyntaxLanguage(name: "shell", keywords: [
                "if", "then", "else", "elif", "fi", "for", "in", "do", "done", "while", "until", "case", "esac",
                "function", "return", "export", "local", "echo", "cd", "set", "unset", "source", "exit", "sudo",
                "FROM", "RUN", "COPY", "CMD", "ENV", "WORKDIR", "EXPOSE", "ENTRYPOINT", "ARG"],
                lineComments: ["#"], blockComment: nil, quotes: ["\"", "'"], capitalizedTypes: false)
        case "sql":
            return SyntaxLanguage(name: "sql", keywords: [
                "select", "from", "where", "and", "or", "not", "insert", "into", "values", "update", "set", "delete",
                "create", "table", "index", "on", "join", "left", "right", "inner", "outer", "group", "by", "order",
                "having", "limit", "as", "distinct", "null", "is", "in", "primary", "key", "references", "alter",
                "drop", "with", "union", "case", "when", "then", "else", "end", "desc", "asc", "count", "exists"],
                lineComments: ["--"], blockComment: cStyle, quotes: ["'", "\""], capitalizedTypes: false,
                caseInsensitive: true)
        case "json":
            return SyntaxLanguage(name: "json", keywords: ["true", "false", "null"], lineComments: [],
                                  blockComment: nil, quotes: ["\""], capitalizedTypes: false)
        case "yaml", "yml", "toml":
            return SyntaxLanguage(name: "yaml", keywords: ["true", "false", "null", "yes", "no"], lineComments: ["#"],
                                  blockComment: nil, quotes: ["\"", "'"], capitalizedTypes: false)
        case "html", "xml", "svg":
            return SyntaxLanguage(name: "html", keywords: [], lineComments: [], blockComment: ("<!--", "-->"),
                                  quotes: ["\"", "'"], capitalizedTypes: false)
        case "css", "scss":
            return SyntaxLanguage(name: "css", keywords: ["important", "media", "import"], lineComments: [],
                                  blockComment: cStyle, quotes: ["\"", "'"], capitalizedTypes: false)
        default:
            return SyntaxLanguage(name: key, keywords: [], lineComments: ["//", "#"], blockComment: cStyle,
                                  quotes: ["\"", "'"], capitalizedTypes: false)
        }
    }

    /// The code as lines of colored runs (one array per line; multi-line strings and comments carry over).
    public static func highlight(_ code: String, language lang: String) -> [[SyntaxRun]] {
        let language = language(lang)
        let chars = Array(code)
        var lines: [[SyntaxRun]] = [[]]
        func emit(_ text: String, _ kind: SyntaxKind) {
            let parts = text.components(separatedBy: "\n")
            for (index, part) in parts.enumerated() {
                if index > 0 { lines.append([]) }
                guard !part.isEmpty else { continue }
                if let last = lines[lines.count - 1].last, last.kind == kind {
                    lines[lines.count - 1][lines[lines.count - 1].count - 1].text += part
                } else {
                    lines[lines.count - 1].append(SyntaxRun(part, kind))
                }
            }
        }
        func starts(_ s: String, at i: Int) -> Bool {
            let t = Array(s)
            guard i + t.count <= chars.count else { return false }
            return Array(chars[i..<(i + t.count)]) == t
        }
        let keywords = language.caseInsensitive ? Set(language.keywords.map { $0.lowercased() }) : language.keywords
        var i = 0
        while i < chars.count {
            let c = chars[i]
            if let block = language.blockComment, starts(block.0, at: i) {
                var j = i + block.0.count
                while j < chars.count, !starts(block.1, at: j) { j += 1 }
                j = min(chars.count, j + block.1.count)
                emit(String(chars[i..<j]), .comment)
                i = j
                continue
            }
            if let marker = language.lineComments.first(where: { starts($0, at: i) }),
               !(marker == "#" && language.name == "css") {
                var j = i
                while j < chars.count, chars[j] != "\n" { j += 1 }
                emit(String(chars[i..<j]), .comment)
                _ = marker
                i = j
                continue
            }
            if language.quotes.contains(c) {
                let triple = starts(String(repeating: c, count: 3), at: i) && (language.name == "python" || language.name == "swift")
                let close = triple ? String(repeating: c, count: 3) : String(c)
                var j = i + close.count
                while j < chars.count {
                    if chars[j] == "\\" { j += 2; continue }
                    if starts(close, at: j) { j += close.count; break }
                    if !triple, c != "`", chars[j] == "\n" { break }
                    j += 1
                }
                j = min(j, chars.count)
                emit(String(chars[i..<j]), .string)
                i = j
                continue
            }
            if c.isNumber, i == 0 || !(chars[i - 1].isLetter || chars[i - 1] == "_") {
                var j = i
                let hex = chars[i] == "0" && i + 1 < chars.count && (chars[i + 1] == "x" || chars[i + 1] == "X")
                if hex { j += 2 }
                while j < chars.count {
                    let d = chars[j]
                    if d.isNumber || d == "_" || (hex && d.isHexDigit) {
                        j += 1
                    } else if d == ".", !hex, j + 1 < chars.count, chars[j + 1].isNumber {
                        j += 1
                    } else {
                        break
                    }
                }
                emit(String(chars[i..<j]), .number)
                i = j
                continue
            }
            if c.isLetter || c == "_" || c == "@" || c == "#" {
                var j = i + 1
                while j < chars.count, chars[j].isLetter || chars[j].isNumber || chars[j] == "_" || chars[j] == "!" || chars[j] == "?" { j += 1 }
                let word = String(chars[i..<j])
                let lookup = language.caseInsensitive ? word.lowercased() : word
                if keywords.contains(lookup) {
                    emit(word, .keyword)
                } else if language.capitalizedTypes, let first = word.first, first.isUppercase {
                    emit(word, .type)
                } else {
                    emit(word, .plain)
                }
                i = j
                continue
            }
            emit(String(c), .plain)
            i += 1
        }
        return lines
    }
}
