import Foundation

public struct TokenUsage: Sendable, Hashable, Codable {
    public var input: Int = 0
    public var output: Int = 0
    public var cacheRead: Int = 0
    public var cacheWrite: Int = 0
    public init(input: Int = 0, output: Int = 0, cacheRead: Int = 0, cacheWrite: Int = 0) {
        self.input = input
        self.output = output
        self.cacheRead = cacheRead
        self.cacheWrite = cacheWrite
    }
}

public struct RateLimitWindow: Sendable, Hashable, Codable {
    /// Share of the window used, 0 to 1.
    public var utilization: Double
    /// Unix seconds.
    public var resetsAt: Int64?

    public init(utilization: Double, resetsAt: Int64?) {
        self.utilization = utilization
        self.resetsAt = resetsAt
    }

    /// Usage that counts now: a window whose reset time has passed is back to 0.
    public func effectiveUtilization(now: Date = Date()) -> Double {
        if let resetsAt, Double(resetsAt) <= now.timeIntervalSince1970 { return 0 }
        return min(max(utilization, 0), 1)
    }
}

public struct RateLimitSnapshot: Sendable, Hashable, Codable {
    public static let fiveHour = "five_hour"
    public static let sevenDay = "seven_day"

    public var windows: [String: RateLimitWindow]
    /// Unix milliseconds.
    public var recordedAt: Int64

    public init(windows: [String: RateLimitWindow], recordedAt: Int64 = nowMillis()) {
        self.windows = windows
        self.recordedAt = recordedAt
    }

    public var fiveHourWindow: RateLimitWindow? { windows[Self.fiveHour] }
    public var sevenDayWindow: RateLimitWindow? { windows[Self.sevenDay] }

    /// The highest current usage across windows; the binding limit for pooling.
    public func peakUtilization(now: Date = Date()) -> Double {
        windows.values.map { $0.effectiveUtilization(now: now) }.max() ?? 0
    }

    /// The soonest future reset among windows, in Unix seconds.
    public func nextReset(now: Date = Date()) -> Int64? {
        windows.values.compactMap(\.resetsAt).filter { Double($0) > now.timeIntervalSince1970 }.min()
    }

    /// Merges a newer event into this one: windows not in the new event keep their last value.
    public func merging(_ newer: RateLimitSnapshot) -> RateLimitSnapshot {
        RateLimitSnapshot(windows: windows.merging(newer.windows) { _, new in new }, recordedAt: newer.recordedAt)
    }
}

/// Everything accumulated from one CLI run's stdout.
public struct RunState: Sendable {
    public var text = ""
    public var steps: [Step] = []
    public var sessionId: String?
    public var usage = TokenUsage()
    public var costUsd: Double = 0
    public var error: String?
    public var rateLimit: RateLimitSnapshot?
    var seenToolIds = Set<String>()

    public init(sessionId: String? = nil) {
        self.sessionId = sessionId
    }
}

public enum ParserOutput: Sendable, Equatable {
    case delta(String)
    case step(Step)
}

/// Turns CLI stdout lines into text deltas, steps, usage and session ids.
/// Parsers ignore unknown events and malformed lines.
public protocol OutputParser: Sendable {
    func consume(_ line: String, into state: inout RunState) -> [ParserOutput]
}

extension OutputParser {
    /// Feeds a whole recorded transcript; used by tests and replays.
    public func consumeAll(_ text: String, into state: inout RunState) -> [ParserOutput] {
        text.split(whereSeparator: \.isNewline).flatMap { consume(String($0), into: &state) }
    }
}

public enum Parsers {
    public static func parser(for provider: ProviderID) -> any OutputParser {
        switch provider.info.mode {
        case .streamJSON: ClaudeStreamParser()
        case .jsonEvents: CodexEventParser()
        case .plainText: PlainTextParser()
        }
    }
}

typealias JSONObject = [String: Any]

private func decodeLine(_ line: String) -> JSONObject? {
    guard let data = line.data(using: .utf8),
          let obj = try? JSONSerialization.jsonObject(with: data) as? JSONObject else { return nil }
    return obj
}

private func int(_ value: Any?) -> Int {
    if let n = value as? NSNumber { return n.intValue }
    return 0
}

private extension RunState {
    mutating func append(_ text: String, _ outputs: inout [ParserOutput]) {
        guard !text.isEmpty else { return }
        self.text += text
        outputs.append(.delta(text))
    }

    mutating func addStep(_ step: Step, _ outputs: inout [ParserOutput]) {
        steps.append(step)
        outputs.append(.step(step))
    }
}

/// One-line summary of a tool call's input, as shown under "N steps".
func summarizeToolInput(_ input: Any?) -> String {
    guard let input = input as? JSONObject else { return "" }
    let keys = ["command", "file_path", "path", "pattern", "query", "url", "description"]
    var value: String?
    for key in keys {
        if let s = input[key] as? String { value = s; break }
    }
    if value == nil {
        value = input.keys.sorted().compactMap { input[$0] as? String }.first
    }
    return String((value ?? "").prefix(140))
}

// MARK: - Claude Code (stream-json)

public struct ClaudeStreamParser: OutputParser {
    public init() {}

    public func consume(_ line: String, into state: inout RunState) -> [ParserOutput] {
        guard let ev = decodeLine(line), let type = ev["type"] as? String else { return [] }
        var out: [ParserOutput] = []
        let isSubAgent = !(ev["parent_tool_use_id"] is NSNull || ev["parent_tool_use_id"] == nil)

        switch type {
        case "system":
            if ev["subtype"] as? String == "init", let sid = ev["session_id"] as? String {
                state.sessionId = sid
            }
        case "stream_event":
            guard !isSubAgent, let e = ev["event"] as? JSONObject else { break }
            let etype = e["type"] as? String
            if etype == "message_start", !state.text.isEmpty, !state.text.hasSuffix("\n\n") {
                state.append("\n\n", &out)
            }
            if etype == "content_block_delta", let delta = e["delta"] as? JSONObject,
               delta["type"] as? String == "text_delta", let text = delta["text"] as? String {
                state.append(text, &out)
            }
        case "assistant":
            guard !isSubAgent, let message = ev["message"] as? JSONObject,
                  let content = message["content"] as? [JSONObject] else { break }
            for block in content where block["type"] as? String == "tool_use" {
                let id = block["id"] as? String ?? UUID().uuidString
                guard state.seenToolIds.insert(id).inserted else { continue }
                var name = block["name"] as? String ?? "tool"
                if name.hasPrefix("mcp__crewbase__") { name.removeFirst("mcp__crewbase__".count) }
                state.addStep(Step(name: name, detail: summarizeToolInput(block["input"])), &out)
            }
        case "rate_limit_event":
            guard let info = ev["rate_limit_info"] as? JSONObject,
                  let windows = info["unifiedWindows"] as? JSONObject else { break }
            var parsed: [String: RateLimitWindow] = [:]
            for (key, value) in windows {
                guard let w = value as? JSONObject, let u = w["utilization"] as? NSNumber else { continue }
                parsed[key] = RateLimitWindow(utilization: u.doubleValue,
                                              resetsAt: (w["resetsAt"] as? NSNumber)?.int64Value)
            }
            guard !parsed.isEmpty else { break }
            let snapshot = RateLimitSnapshot(windows: parsed, recordedAt: nowMillis())
            state.rateLimit = state.rateLimit?.merging(snapshot) ?? snapshot
        case "result":
            state.costUsd = (ev["total_cost_usd"] as? NSNumber)?.doubleValue ?? 0
            let u = ev["usage"] as? JSONObject ?? [:]
            let cacheWrite = int(u["cache_creation_input_tokens"])
            state.usage = TokenUsage(input: int(u["input_tokens"]) + cacheWrite,
                                     output: int(u["output_tokens"]),
                                     cacheRead: int(u["cache_read_input_tokens"]),
                                     cacheWrite: cacheWrite)
            if ev["is_error"] as? Bool == true {
                state.error = (ev["result"] as? String) ?? (ev["subtype"] as? String) ?? "Claude error"
            }
            if let sid = ev["session_id"] as? String, state.sessionId == nil { state.sessionId = sid }
            if state.text.isEmpty, let result = ev["result"] as? String, state.error == nil {
                state.append(result, &out)
            }
        default:
            break
        }
        return out
    }
}

// MARK: - Codex (exec --json)

public struct CodexEventParser: OutputParser {
    public init() {}

    public func consume(_ line: String, into state: inout RunState) -> [ParserOutput] {
        guard let ev = decodeLine(line), let type = ev["type"] as? String else { return [] }
        var out: [ParserOutput] = []
        switch type {
        case "thread.started":
            if let tid = ev["thread_id"] as? String { state.sessionId = tid }
        case "item.started", "item.completed":
            guard let item = ev["item"] as? JSONObject, let itype = item["type"] as? String else { break }
            let completed = type == "item.completed"
            switch (completed, itype) {
            case (true, "agent_message"):
                let text = item["text"] as? String ?? ""
                state.append((state.text.isEmpty ? "" : "\n\n") + text, &out)
            case (false, "command_execution"):
                let command = item["command"] as? String ?? ""
                state.addStep(Step(name: "Shell", detail: String(command.prefix(140))), &out)
            case (true, "file_change"):
                let changes = item["changes"] as? [JSONObject] ?? []
                let paths = changes.compactMap { $0["path"] as? String }.joined(separator: ", ")
                state.addStep(Step(name: "Edit", detail: String(paths.prefix(140))), &out)
            case (true, "web_search"):
                state.addStep(Step(name: "WebSearch", detail: item["query"] as? String ?? ""), &out)
            case (true, "mcp_tool_call"):
                state.addStep(Step(name: item["tool"] as? String ?? "tool", detail: ""), &out)
            default:
                // `error` items are config warnings ("ignoring unrecognized setting"); real failures
                // arrive as `turn.failed` or top-level `error` events.
                break
            }
        case "turn.completed":
            let u = ev["usage"] as? JSONObject ?? [:]
            let cached = int(u["cached_input_tokens"])
            state.usage = TokenUsage(input: int(u["input_tokens"]) - cached, output: int(u["output_tokens"]),
                                     cacheRead: cached, cacheWrite: int(u["cache_write_input_tokens"]))
        case "turn.failed", "error":
            let err = (ev["error"] as? JSONObject)?["message"] as? String
            state.error = err ?? (ev["message"] as? String) ?? "Codex error"
        default:
            break
        }
        return out
    }
}

// MARK: - Plain text (Gemini, OpenCode)

public struct PlainTextParser: OutputParser {
    public init() {}

    public static func stripANSI(_ s: String) -> String {
        s.replacingOccurrences(of: "\u{1B}\\[[0-9;?]*[A-Za-z]", with: "", options: .regularExpression)
    }

    public func consume(_ line: String, into state: inout RunState) -> [ParserOutput] {
        var out: [ParserOutput] = []
        state.append((state.text.isEmpty ? "" : "\n") + Self.stripANSI(line), &out)
        return out
    }
}
