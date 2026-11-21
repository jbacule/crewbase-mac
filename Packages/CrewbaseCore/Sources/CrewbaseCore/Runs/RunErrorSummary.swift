import Foundation

/// Turns a failed run's raw error output into one short sentence for the chat, keeping the raw text
/// for "Show Details".
public enum RunErrorSummary {
    public static let maxLength = 160

    public static func summarize(provider: ProviderID, error: String) -> String {
        let name = provider.info.name
        let text = PlainTextParser.stripANSI(error)
        let lines = text.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !isStackFrame($0) }
        let lower = text.lowercased()

        if lower.contains("not installed on this mac") { return lines.first.map { clip($0) } ?? "\(name) isn't installed." }
        if lower.contains("not logged in") || lower.contains("please run /login") || lower.contains("not signed in")
            || lower.contains("invalid api key") || lower.contains("authentication_error") || lower.contains("unauthorized") {
            return "\(name) isn't signed in. Check the account in Settings › Providers."
        }
        if lower.contains("rate limit") || lower.contains("usage limit") || lower.contains("quota")
            || lower.contains("resource_exhausted") || lower.contains("status 429") || lower.contains("(429)") {
            return "\(name) hit a usage limit. Try again later or switch accounts."
        }
        if lower.contains("enotfound") || lower.contains("network") || lower.contains("econnrefused")
            || lower.contains("timed out") {
            return "\(name) couldn't reach its service. Check the internet connection."
        }
        if let message = errorMessage(in: lines) {
            return clip("\(name) stopped with an error: \(message)")
        }
        if let first = lines.last(where: { !$0.lowercased().hasPrefix("exited with code") }) ?? lines.first {
            return clip("\(name) stopped with an error: \(first)")
        }
        return "\(name) stopped with an error."
    }

    /// The message of the first line shaped like "SomethingError: message" or "Error: message".
    static func errorMessage(in lines: [String]) -> String? {
        guard let regex = try? NSRegularExpression(pattern: #"(?:^|[\s:\[])(?:[A-Za-z]*Error|error|ERROR|fatal)\s*:\s*(.+)$"#)
        else { return nil }
        for line in lines {
            let ns = line as NSString
            guard let match = regex.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)) else { continue }
            var message = ns.substring(with: match.range(at: 1)).trimmingCharacters(in: .whitespaces)
            // Nested "Error: XError: message" keeps only the innermost message.
            while let inner = regex.firstMatch(in: message, range: NSRange(location: 0, length: (message as NSString).length)) {
                message = (message as NSString).substring(with: inner.range(at: 1)).trimmingCharacters(in: .whitespaces)
            }
            if !message.isEmpty { return firstSentence(message) }
        }
        return nil
    }

    static func isStackFrame(_ line: String) -> Bool {
        line.hasPrefix("at ") || line.hasPrefix("file://") || line.hasPrefix("node:") || line == "^"
    }

    static func firstSentence(_ text: String) -> String {
        if let range = text.range(of: ". ") { return String(text[..<range.lowerBound]) + "." }
        return text
    }

    static func clip(_ text: String) -> String {
        text.count <= maxLength ? text : String(text.prefix(maxLength - 1)).trimmingCharacters(in: .whitespaces) + "…"
    }
}
