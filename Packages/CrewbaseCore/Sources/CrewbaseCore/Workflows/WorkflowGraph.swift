import Foundation

/// The kinds of step a workflow can hold (PRD 7.7).
public enum WorkflowNodeType: String, Codable, Sendable, CaseIterable, Hashable {
    case trigger, prompt, llm, agent, condition, approval, output

    public enum Group: String, Sendable, CaseIterable {
        case inputs = "Inputs", steps = "Steps", flow = "Flow"
    }

    public var label: String {
        switch self {
        case .trigger: "Trigger"
        case .prompt: "Prompt"
        case .llm: "LLM"
        case .agent: "Agent"
        case .condition: "Condition"
        case .approval: "Approval"
        case .output: "Output"
        }
    }

    /// The icon tile color from DESIGN.md › Workflows.
    public var colorHex: UInt32 {
        switch self {
        case .trigger: 0xF59E0B
        case .prompt: 0x60A5FA
        case .llm: 0xA78BFA
        case .agent: 0x2DD4BF
        case .condition: 0xF472B6
        case .approval: 0xFB923C
        case .output: 0x34D399
        }
    }

    /// SF Symbol for the icon tile.
    public var symbol: String {
        switch self {
        case .trigger: "bolt.fill"
        case .prompt: "text.alignleft"
        case .llm: "sparkles"
        case .agent: "person.crop.circle"
        case .condition: "arrow.triangle.branch"
        case .approval: "checkmark.seal"
        case .output: "tray.and.arrow.down"
        }
    }

    public var group: Group {
        switch self {
        case .trigger, .prompt: .inputs
        case .llm, .agent: .steps
        case .condition, .approval, .output: .flow
        }
    }

    /// One line for the Add Node menu.
    public var blurb: String {
        switch self {
        case .trigger: "Starts the workflow"
        case .prompt: "Text that can use {{input}}"
        case .llm: "One model call, no tools"
        case .agent: "Hand the input to an agent"
        case .condition: "Branch on the text"
        case .approval: "Pause until you approve"
        case .output: "The final result"
        }
    }

    public var hasInput: Bool { self != .trigger }
    public var hasOutput: Bool { self != .output }
}

/// How a trigger starts its workflow.
public enum WorkflowTriggerKind: String, Codable, Sendable, CaseIterable {
    case manual, schedule, webhook
}

/// What a condition checks, case-insensitively.
public enum WorkflowConditionMode: String, Codable, Sendable, CaseIterable {
    case contains
    case notContains = "not_contains"
    case empty
}

/// Output handles of a condition node.
public enum WorkflowBranch: String, Codable, Sendable {
    case yes = "true"
    case no = "false"

    public var label: String { self == .yes ? "Yes" : "No" }
}

/// A node's settings. One flat bag of optional fields, matching the prototype's JSON so graphs stay
/// portable; each node type reads only its own fields.
public struct WorkflowNodeData: Codable, Sendable, Hashable {
    public var label: String?
    // Trigger
    public var kind: WorkflowTriggerKind?
    public var freq: RoutineFrequency?
    public var time: String?
    public var weekday: Int?
    public var monthday: Int?
    // Prompt
    public var text: String?
    // LLM and Agent
    public var model: String?
    public var prompt: String?
    public var agentId: String?
    // Condition
    public var mode: WorkflowConditionMode?
    public var value: String?
    // Approval
    public var message: String?

    public init(label: String? = nil, kind: WorkflowTriggerKind? = nil, freq: RoutineFrequency? = nil,
                time: String? = nil, weekday: Int? = nil, monthday: Int? = nil, text: String? = nil,
                model: String? = nil, prompt: String? = nil, agentId: String? = nil,
                mode: WorkflowConditionMode? = nil, value: String? = nil, message: String? = nil) {
        self.label = label
        self.kind = kind
        self.freq = freq
        self.time = time
        self.weekday = weekday
        self.monthday = monthday
        self.text = text
        self.model = model
        self.prompt = prompt
        self.agentId = agentId
        self.mode = mode
        self.value = value
        self.message = message
    }

    public static let defaultLLMModel = "claude-haiku-5-5"
    public static let defaultApproval = "Approve before continuing?"

    /// New-node settings per type.
    public static func defaults(for type: WorkflowNodeType, agentId: String? = nil) -> WorkflowNodeData {
        switch type {
        case .trigger: WorkflowNodeData(kind: .manual, freq: .daily, time: "09:00", weekday: 1, monthday: 1)
        case .prompt: WorkflowNodeData(text: "")
        case .llm: WorkflowNodeData(model: defaultLLMModel, prompt: "Summarize this in three bullets:\n\n{{input}}")
        case .agent: WorkflowNodeData(prompt: "{{input}}", agentId: agentId)
        case .condition: WorkflowNodeData(mode: .contains, value: "")
        case .approval: WorkflowNodeData(message: defaultApproval)
        case .output: WorkflowNodeData()
        }
    }

    /// The schedule of a schedule trigger.
    public var schedule: RoutineSchedule {
        RoutineSchedule(freq: freq ?? .daily, time: time ?? "09:00", weekday: weekday ?? 1, monthday: monthday ?? 1)
    }
}

public struct WorkflowPoint: Codable, Sendable, Hashable {
    public var x: Double
    public var y: Double
    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }
}

public struct WorkflowNode: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var type: WorkflowNodeType
    /// Top-left corner in canvas coordinates.
    public var position: WorkflowPoint
    public var data: WorkflowNodeData

    public init(id: String = "", type: WorkflowNodeType, position: WorkflowPoint, data: WorkflowNodeData? = nil) {
        self.id = id.isEmpty ? "\(type.rawValue)-\(String(newID().prefix(8)))" : id
        self.type = type
        self.position = position
        self.data = data ?? .defaults(for: type)
    }

    /// The label shown on the card: the custom label or the type's name.
    public var title: String {
        let custom = data.label?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return custom.isEmpty ? type.label : custom
    }

    /// The card's one-line summary. `agentName` resolves an Agent step's agent.
    public func summary(agentName: (String) -> String?) -> String {
        let d = data
        switch type {
        case .trigger:
            switch d.kind ?? .manual {
            case .manual: return "Run manually"
            case .webhook: return "On webhook call"
            case .schedule: return Self.scheduleSummary(d.schedule)
            }
        case .prompt:
            let text = (d.text ?? "").replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
            return text.isEmpty ? "Empty prompt" : String(text.prefix(60))
        case .llm:
            return UsageLabel.model(d.model ?? WorkflowNodeData.defaultLLMModel)
        case .agent:
            return d.agentId.flatMap(agentName) ?? "Pick an agent"
        case .condition:
            switch d.mode ?? .contains {
            case .empty: return "If empty"
            case .contains: return "If contains “\(d.value?.isEmpty == false ? d.value ?? "" : "…")”"
            case .notContains: return "If not contains “\(d.value?.isEmpty == false ? d.value ?? "" : "…")”"
            }
        case .approval:
            let message = d.message?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return message.isEmpty ? WorkflowNodeData.defaultApproval : message
        case .output:
            return "Collects the result"
        }
    }

    /// "Daily at 09:00", "Mondays at 08:30", "Hourly at :15", …
    public static func scheduleSummary(_ s: RoutineSchedule) -> String {
        let (h, m) = s.hourMinute
        let time = String(format: "%02d:%02d", h, m)
        switch s.freq {
        case .hourly: return String(format: "Hourly at :%02d", m)
        case .daily: return "Daily at \(time)"
        case .weekdays: return "Weekdays at \(time)"
        case .weekly:
            let names = ["Sundays", "Mondays", "Tuesdays", "Wednesdays", "Thursdays", "Fridays", "Saturdays"]
            return "\(names[((s.weekday % 7) + 7) % 7]) at \(time)"
        case .monthly: return "Monthly on day \(min(max(s.monthday, 1), RoutineSchedule.maxMonthday)) at \(time)"
        }
    }
}

public struct WorkflowEdge: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var source: String
    public var target: String
    /// The output port on the source: "true" / "false" for condition branches, nil otherwise.
    public var sourceHandle: String?

    public init(id: String = "", source: String, target: String, sourceHandle: String? = nil) {
        self.id = id.isEmpty ? "e-\(String(newID().prefix(8)))" : id
        self.source = source
        self.target = target
        self.sourceHandle = sourceHandle
    }
}

/// Why a connection or a new node was refused.
public enum WorkflowGraphError: LocalizedError, Equatable, Sendable {
    case oneTrigger
    case selfLoop
    case duplicateEdge
    case noInput
    case noOutput
    case missingNode

    public var errorDescription: String? {
        switch self {
        case .oneTrigger: "A workflow has one trigger."
        case .selfLoop: "A step can't connect to itself."
        case .duplicateEdge: "These steps are already connected."
        case .noInput: "A trigger has no input."
        case .noOutput: "An output has no outgoing connection."
        case .missingNode: "That step no longer exists."
        }
    }
}

/// Nodes and the edges between them, as stored in `workflow.graph`.
public struct WorkflowGraph: Codable, Sendable, Hashable {
    public var nodes: [WorkflowNode]
    public var edges: [WorkflowEdge]

    public init(nodes: [WorkflowNode] = [], edges: [WorkflowEdge] = []) {
        self.nodes = nodes
        self.edges = edges
    }

    public var trigger: WorkflowNode? { nodes.first { $0.type == .trigger } }

    public func node(_ id: String) -> WorkflowNode? { nodes.first { $0.id == id } }

    /// The schedule to run on, when the trigger is a schedule trigger.
    public var schedule: RoutineSchedule? {
        guard let trigger, trigger.data.kind == .schedule else { return nil }
        return trigger.data.schedule
    }

    public var hasWebhookTrigger: Bool { trigger?.data.kind == .webhook }

    /// Adds a node; a second trigger is refused.
    public mutating func add(_ node: WorkflowNode) throws {
        if node.type == .trigger, trigger != nil { throw WorkflowGraphError.oneTrigger }
        nodes.append(node)
    }

    /// Checks a connection from `source` (and `handle`) to `target` without changing the graph.
    public func validateConnection(source: String, handle: String?, target: String) throws {
        guard let from = node(source), let to = node(target) else { throw WorkflowGraphError.missingNode }
        if source == target { throw WorkflowGraphError.selfLoop }
        if !from.type.hasOutput { throw WorkflowGraphError.noOutput }
        if !to.type.hasInput { throw WorkflowGraphError.noInput }
        let normalized = from.type == .condition ? (handle ?? WorkflowBranch.yes.rawValue) : nil
        if edges.contains(where: { $0.source == source && $0.target == target && $0.sourceHandle == normalized }) {
            throw WorkflowGraphError.duplicateEdge
        }
    }

    /// Connects an output port to an input port. Condition nodes need a handle ("true"/"false").
    @discardableResult
    public mutating func connect(source: String, handle: String? = nil, target: String) throws -> WorkflowEdge {
        try validateConnection(source: source, handle: handle, target: target)
        let isCondition = node(source)?.type == .condition
        let edge = WorkflowEdge(source: source, target: target,
                                sourceHandle: isCondition ? (handle ?? WorkflowBranch.yes.rawValue) : nil)
        edges.append(edge)
        return edge
    }

    /// Nodes `source` (and `handle`) can connect to right now, in graph order: for the inspector's
    /// "Connect To…" menu, the keyboard alternative to dragging a connector.
    public func connectableTargets(from source: String, handle: String? = nil) -> [WorkflowNode] {
        nodes.filter { (try? validateConnection(source: source, handle: handle, target: $0.id)) != nil }
    }

    /// Moves a node by a canvas offset (keyboard nudging), rounded to whole points.
    public mutating func move(_ id: String, dx: Double, dy: Double) {
        update(id) { $0.position = WorkflowPoint(x: ($0.position.x + dx).rounded(), y: ($0.position.y + dy).rounded()) }
    }

    /// Removes a node and every edge touching it.
    public mutating func removeNode(_ id: String) {
        nodes.removeAll { $0.id == id }
        edges.removeAll { $0.source == id || $0.target == id }
    }

    public mutating func removeEdge(_ id: String) {
        edges.removeAll { $0.id == id }
    }

    public mutating func update(_ id: String, _ change: (inout WorkflowNode) -> Void) {
        guard let index = nodes.firstIndex(where: { $0.id == id }) else { return }
        change(&nodes[index])
    }

    public func parents(of id: String) -> [String] {
        edges.filter { $0.target == id }.map(\.source)
    }

    // MARK: JSON

    public static func decode(_ json: String) -> WorkflowGraph {
        guard let data = json.data(using: .utf8),
              let graph = try? JSONDecoder().decode(WorkflowGraph.self, from: data) else { return WorkflowGraph() }
        return graph
    }

    public func encoded() -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(self) else { return #"{"edges":[],"nodes":[]}"# }
        return String(decoding: data, as: UTF8.self)
    }
}

/// `{{input}}` and `{{trigger}}` placeholders (spaces inside the braces allowed).
public enum WorkflowTemplate {
    public static func fill(_ template: String, input: String, trigger: String) -> String {
        guard template.contains("{{") else { return template }
        let pattern = #"\{\{\s*(input|trigger)\s*\}\}"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return template }
        let ns = template as NSString
        var out = ""
        var cursor = 0
        for match in regex.matches(in: template, range: NSRange(location: 0, length: ns.length)) {
            out += ns.substring(with: NSRange(location: cursor, length: match.range.location - cursor))
            out += ns.substring(with: match.range(at: 1)) == "input" ? input : trigger
            cursor = match.range.location + match.range.length
        }
        out += ns.substring(from: cursor)
        return out
    }
}
