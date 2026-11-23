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
    /// The latest plan the agent keeps with its todo tool.
    public var plan: [PlanItem]?
    /// Claude's `result` event arrived: the reply is complete, though the CLI may still write a
    /// `prompt_suggestion` before it exits.
    public var resultSeen = false
    /// The CLI's own next-prompt suggestion (Claude Code's `prompt_suggestion`, PRD 7.24).
    public var promptSuggestion: String?
    /// `result` events seen in this process. A message sent while Claude works can start another turn in
    /// the same process (PRD 7.25); its usage adds up, while `total_cost_usd` is already the running total.
    public var turns = 0
    var seenToolIds = Set<String>()
    /// Claude TaskCreate calls waiting for their result, which carries the new task's id: tool use id → plan index.
    var pendingTaskCreates: [String: Int] = [:]

    public init(sessionId: String? = nil) {
        self.sessionId = sessionId
    }
}

public enum ParserOutput: Sendable, Equatable {
    case delta(String)
    case step(Step)
    /// The whole plan after a change.
    case plan([PlanItem])
    /// Claude read a user message from stdin (`--replay-user-messages` echoes it with its `uuid`).
    case userInput(String)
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

    mutating func setPlan(_ plan: [PlanItem], _ outputs: inout [ParserOutput]) {
        guard plan != self.plan else { return }
        self.plan = plan
        outputs.removeAll { if case .plan = $0 { true } else { false } }
        outputs.append(.plan(plan))
    }
}

private func planStatus(_ value: Any?) -> PlanStatus? {
    switch value as? String {
    case "pending": .pending
    case "in_progress": .inProgress
    case "completed": .completed
    default: nil
    }
}

private func nonEmpty(_ value: Any?) -> String? {
    guard let s = (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty else { return nil }
    return s
}

// MARK: - Claude plans (TaskCreate/TaskUpdate, or TodoWrite on older CLIs)

enum ClaudePlanTools {
    /// Plan tools are kept out of the steps list: the plan card shows them.
    static let names: Set<String> = ["TodoWrite", "TaskCreate", "TaskUpdate", "TaskList", "TaskGet"]

    /// Applies one plan tool call to the plan. Returns nil when the call doesn't change it.
    static func apply(name: String, toolUseId: String, input: JSONObject, to state: inout RunState) -> [PlanItem]? {
        var plan = state.plan ?? []
        switch name {
        case "TodoWrite":
            guard let todos = input["todos"] as? [JSONObject] else { return nil }
            return todos.compactMap { todo in
                guard let text = nonEmpty(todo["content"]) else { return nil }
                return PlanItem(text: text, activeForm: nonEmpty(todo["activeForm"]),
                                status: planStatus(todo["status"]) ?? .pending)
            }
        case "TaskCreate":
            guard let text = nonEmpty(input["subject"]) else { return nil }
            state.pendingTaskCreates[toolUseId] = plan.count
            plan.append(PlanItem(text: text, activeForm: nonEmpty(input["activeForm"]), status: .pending))
            return plan
        case "TaskUpdate":
            guard let id = (input["taskId"] as? String) ?? (input["taskId"] as? NSNumber)?.stringValue,
                  let index = plan.firstIndex(where: { $0.id == id }) else { return nil }
            if input["status"] as? String == "deleted" {
                plan.remove(at: index)
                return plan
            }
            if let status = planStatus(input["status"]) { plan[index].status = status }
            if let subject = nonEmpty(input["subject"]) { plan[index].text = subject }
            if let active = nonEmpty(input["activeForm"]) { plan[index].activeForm = active }
            return plan
        default:
            return nil
        }
    }

    /// A TaskCreate result names the new task's id ("Task #3 created successfully: …"), which later
    /// TaskUpdate calls use.
    static func applyResult(event: JSONObject, to state: inout RunState) {
        guard !state.pendingTaskCreates.isEmpty, let message = event["message"] as? JSONObject,
              let content = message["content"] as? [JSONObject] else { return }
        for block in content where block["type"] as? String == "tool_result" {
            guard let useId = block["tool_use_id"] as? String,
                  let index = state.pendingTaskCreates.removeValue(forKey: useId),
                  var plan = state.plan, plan.indices.contains(index) else { continue }
            var id = ((event["tool_use_result"] as? JSONObject)?["task"] as? JSONObject)?["id"] as? String
            if id == nil {
                let text = (block["content"] as? String)
                    ?? (block["content"] as? [JSONObject])?.compactMap { $0["text"] as? String }.joined() ?? ""
                if let match = text.firstMatch(of: #/Task #(\w+) created/#) { id = String(match.1) }
            }
            guard let id else { continue }
            plan[index].id = id
            state.plan = plan
        }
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
                if ClaudePlanTools.names.contains(name) {
                    if let plan = ClaudePlanTools.apply(name: name, toolUseId: id,
                                                        input: block["input"] as? JSONObject ?? [:], to: &state) {
                        state.setPlan(plan, &out)
                    }
                    continue
                }
                if name.hasPrefix("mcp__crewbase__") { name.removeFirst("mcp__crewbase__".count) }
                state.addStep(Step(name: name, detail: summarizeToolInput(block["input"])), &out)
            }
        case "user":
            guard !isSubAgent else { break }
            ClaudePlanTools.applyResult(event: ev, to: &state)
            // A replayed message's content is a list of blocks, or (older CLIs) a plain string.
            if let uuid = ev["uuid"] as? String, let message = ev["message"] as? JSONObject {
                if let content = message["content"] as? [JSONObject],
                   content.contains(where: { $0["type"] as? String == "text" }),
                   !content.contains(where: { $0["type"] as? String == "tool_result" }) {
                    out.append(.userInput(uuid))
                } else if message["content"] is String {
                    out.append(.userInput(uuid))
                }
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
            let usage = TokenUsage(input: int(u["input_tokens"]) + cacheWrite,
                                   output: int(u["output_tokens"]),
                                   cacheRead: int(u["cache_read_input_tokens"]),
                                   cacheWrite: cacheWrite)
            if state.turns == 0 {
                state.usage = usage
            } else {
                state.usage = TokenUsage(input: state.usage.input + usage.input, output: state.usage.output + usage.output,
                                         cacheRead: state.usage.cacheRead + usage.cacheRead,
                                         cacheWrite: state.usage.cacheWrite + usage.cacheWrite)
            }
            state.turns += 1
            if ev["is_error"] as? Bool == true {
                state.error = (ev["result"] as? String) ?? (ev["subtype"] as? String) ?? "Claude error"
            }
            if let sid = ev["session_id"] as? String, state.sessionId == nil { state.sessionId = sid }
            if state.text.isEmpty, let result = ev["result"] as? String, state.error == nil {
                state.append(result, &out)
            }
            state.resultSeen = true
        case "prompt_suggestion":
            if let text = nonEmpty(ev["suggestion"]) { state.promptSuggestion = text }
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
        case "item.started", "item.updated", "item.completed":
            guard let item = ev["item"] as? JSONObject, let itype = item["type"] as? String else { break }
            if itype == "todo_list" {
                if let plan = Self.plan(from: item) { state.setPlan(plan, &out) }
                break
            }
            guard type != "item.updated" else { break }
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

extension CodexEventParser {
    /// A `todo_list` item (`items: [{text, completed}]`) as a plan. Codex has no in-progress state, so the
    /// first item not yet done is the one being worked on.
    static func plan(from item: JSONObject) -> [PlanItem]? {
        guard let items = item["items"] as? [JSONObject] else { return nil }
        var plan = items.compactMap { entry -> PlanItem? in
            guard let text = nonEmpty(entry["text"]) else { return nil }
            return PlanItem(text: text, status: entry["completed"] as? Bool == true ? .completed : .pending)
        }
        if let next = plan.firstIndex(where: { $0.status == .pending }) { plan[next].status = .inProgress }
        return plan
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
