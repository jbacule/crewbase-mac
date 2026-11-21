import CoreGraphics
import CrewbaseCore
import Foundation
import Observation

/// Card sizes on the canvas, in canvas points (at 100% zoom).
enum WorkflowLayout {
    static let nodeWidth: CGFloat = 228
    static let nodeHeight: CGFloat = 66
    static let conditionHeight: CGFloat = 92
    /// Condition output ports, from the card's top.
    static let yesY: CGFloat = 56
    static let noY: CGFloat = 78
    static let minZoom: CGFloat = 0.25
    static let maxZoom: CGFloat = 2
    static let gap: CGFloat = 72

    static func height(_ type: WorkflowNodeType) -> CGFloat { type == .condition ? conditionHeight : nodeHeight }

    static func size(_ type: WorkflowNodeType) -> CGSize { CGSize(width: nodeWidth, height: height(type)) }

    /// The input port, in canvas coordinates.
    static func inputPort(_ node: WorkflowNode) -> CGPoint {
        CGPoint(x: node.position.x, y: node.position.y + height(node.type) / 2)
    }

    /// An output port; `handle` picks a condition's Yes ("true") or No ("false").
    static func outputPort(_ node: WorkflowNode, handle: String?) -> CGPoint {
        let x = node.position.x + nodeWidth
        guard node.type == .condition else { return CGPoint(x: x, y: node.position.y + nodeHeight / 2) }
        return CGPoint(x: x, y: node.position.y + (handle == WorkflowBranch.no.rawValue ? noY : yesY))
    }

    static func rect(_ node: WorkflowNode) -> CGRect {
        CGRect(origin: CGPoint(x: node.position.x, y: node.position.y), size: size(node.type))
    }
}

/// The open workflow: its graph as edited, the view transform, the selection and its runs. Edits save
/// 500 ms after the last change.
@MainActor
@Observable
final class WorkflowEditor {
    enum Selection: Hashable {
        case node(String)
        case edge(String)
    }

    /// A connection being dragged out of an output port (screen coordinates for `location`).
    struct PendingConnection: Equatable {
        var source: String
        var handle: String?
        var location: CGPoint
        var target: String?
    }

    static let saveDelay: Duration = .milliseconds(500)

    let workflowId: String
    var name: String {
        didSet { if name != oldValue { scheduleRename() } }
    }
    var spaceId: String?
    var graph: WorkflowGraph {
        didSet { if graph != oldValue { scheduleSave() } }
    }
    var selection: Selection?
    var showRuns = false
    var zoom: CGFloat = 1
    var pan: CGSize = .zero
    var canvasSize: CGSize = .zero
    var pending: PendingConnection?
    var error: String? {
        didSet { if error != nil { scheduleErrorClear() } }
    }
    var addMenuOpen = false
    private(set) var runs: [WorkflowRun] = []
    private(set) var didFit = false
    /// True until the person pans or zooms: resizing the canvas (e.g. opening Runs) fits again.
    @ObservationIgnored private var autoFit = true

    @ObservationIgnored private weak var model: AppModel?
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private var renameTask: Task<Void, Never>?
    @ObservationIgnored private var errorTask: Task<Void, Never>?
    @ObservationIgnored private var runsTask: Task<Void, Never>?

    init(workflow: Workflow, model: AppModel) {
        workflowId = workflow.id
        name = workflow.name
        spaceId = workflow.spaceId
        graph = workflow.graph
        self.model = model
        if let db = model.database {
            let id = workflow.id
            runsTask = Task { [weak self] in
                do {
                    for try await runs in db.observeWorkflowRuns(workflowId: id) { self?.runs = runs }
                } catch {
                    log.error("Workflow runs observation failed: \(error.localizedDescription, privacy: .public)")
                }
            }
        }
    }

    /// Saves anything pending and stops observing.
    func close() {
        flush()
        runsTask?.cancel()
        errorTask?.cancel()
    }

    // MARK: Saving

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: Self.saveDelay)
            guard !Task.isCancelled else { return }
            self?.saveNow()
        }
    }

    private func scheduleRename() {
        renameTask?.cancel()
        renameTask = Task { [weak self] in
            try? await Task.sleep(for: Self.saveDelay)
            guard !Task.isCancelled, let self else { return }
            self.model?.renameWorkflow(id: self.workflowId, name: self.name)
        }
    }

    private func saveNow() {
        saveTask = nil
        model?.saveWorkflowGraph(id: workflowId, graph: graph)
    }

    func flush() {
        if saveTask != nil {
            saveTask?.cancel()
            saveNow()
        }
        if renameTask != nil {
            renameTask?.cancel()
            renameTask = nil
            model?.renameWorkflow(id: workflowId, name: name)
        }
    }

    private func scheduleErrorClear() {
        errorTask?.cancel()
        errorTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled else { return }
            self?.error = nil
        }
    }

    func setSpace(_ id: String?) {
        spaceId = id
        model?.setWorkflowSpace(id: workflowId, spaceId: id)
    }

    // MARK: Runs

    var latestRun: WorkflowRun? { runs.first }

    func runStatus(for nodeId: String) -> WorkflowStepStatus? {
        latestRun?.latestEntry(for: nodeId)?.status
    }

    var isRunning: Bool {
        runs.contains { $0.status == .running }
    }

    func run() {
        flush()
        guard graph.trigger != nil else {
            error = WorkflowEngineError.noTrigger.errorDescription
            return
        }
        if model?.startWorkflowRun(workflowId) != nil {
            showRuns = true
        }
    }

    // MARK: Selection

    var selectedNode: WorkflowNode? {
        guard case .node(let id) = selection else { return nil }
        return graph.node(id)
    }

    func select(_ selection: Selection?) {
        self.selection = selection
        if case .node = selection { showRuns = false }
    }

    func deleteSelection() {
        switch selection {
        case .node(let id): graph.removeNode(id)
        case .edge(let id): graph.removeEdge(id)
        case nil: return
        }
        selection = nil
    }

    func updateData(_ id: String, _ change: (inout WorkflowNodeData) -> Void) {
        graph.update(id) { change(&$0.data) }
    }

    // MARK: Adding nodes

    /// Adds a node to the right of the selected (or last) node, connecting it when that node has a
    /// single output; the first node goes in the middle of the view.
    func add(_ type: WorkflowNodeType, agentId: String? = nil) {
        addMenuOpen = false
        if type == .trigger, graph.trigger != nil {
            error = WorkflowGraphError.oneTrigger.errorDescription
            return
        }
        let anchor = selectedNode ?? graph.nodes.last
        let position: WorkflowPoint
        if let anchor {
            var y = anchor.position.y
            let x = anchor.position.x + WorkflowLayout.nodeWidth + WorkflowLayout.gap
            // Step down past anything already there.
            while graph.nodes.contains(where: { WorkflowLayout.rect($0).insetBy(dx: -8, dy: -8)
                .intersects(CGRect(x: x, y: y, width: WorkflowLayout.nodeWidth, height: WorkflowLayout.height(type))) }) {
                y += WorkflowLayout.nodeHeight + 28
            }
            position = WorkflowPoint(x: x, y: y)
        } else {
            let center = toCanvas(CGPoint(x: canvasSize.width / 2, y: canvasSize.height / 2))
            position = WorkflowPoint(x: (center.x - WorkflowLayout.nodeWidth / 2).rounded(),
                                     y: (center.y - WorkflowLayout.height(type) / 2).rounded())
        }
        let node = WorkflowNode(type: type, position: position, data: .defaults(for: type, agentId: agentId))
        var next = graph
        do {
            try next.add(node)
        } catch {
            self.error = error.localizedDescription
            return
        }
        if let anchor, anchor.type != .output, anchor.type != .condition, type != .trigger {
            _ = try? next.connect(source: anchor.id, target: node.id)
        }
        graph = next
        select(.node(node.id))
        if anchor != nil {
            let keepFit = autoFit
            reveal(node)
            autoFit = keepFit
        }
    }

    // MARK: Connecting

    func beginConnection(source: String, handle: String?, at location: CGPoint) {
        pending = PendingConnection(source: source, handle: handle, location: location,
                                    target: target(at: location, excluding: source))
    }

    func moveConnection(to location: CGPoint) {
        guard var p = pending else { return }
        p.location = location
        p.target = target(at: location, excluding: p.source)
        pending = p
    }

    func endConnection(at location: CGPoint) {
        guard let p = pending else { return }
        pending = nil
        guard let target = target(at: location, excluding: p.source) else { return }
        do {
            let edge = try graph.connect(source: p.source, handle: p.handle, target: target)
            selection = .edge(edge.id)
        } catch WorkflowGraphError.duplicateEdge {
            // Already connected: nothing to do.
        } catch {
            self.error = error.localizedDescription
        }
    }

    /// Connects without dragging (the inspector's "Connect To…" menu).
    func connect(source: String, handle: String?, target: String) {
        do {
            let edge = try graph.connect(source: source, handle: handle, target: target)
            // Keep the source selected so its inspector (and menu) stays open for the next one.
            selection = .node(source)
            log.info("Workflow edge \(edge.id, privacy: .public) added from the inspector")
        } catch WorkflowGraphError.duplicateEdge {
        } catch {
            self.error = error.localizedDescription
        }
    }

    // MARK: Keyboard

    /// Arrow keys move the selected node: 10 points, or 50 with Shift.
    func nudgeSelection(dx: CGFloat, dy: CGFloat, large: Bool) {
        guard let node = selectedNode else { return }
        let step: Double = large ? 50 : 10
        graph.move(node.id, dx: Double(dx) * step, dy: Double(dy) * step)
        if let moved = graph.node(node.id) { reveal(moved) }
    }

    /// ⌥ arrows walk the selection through the steps (in the order they were added).
    func selectAdjacent(forward: Bool) {
        let nodes = graph.nodes
        guard !nodes.isEmpty else { return }
        let current = selectedNode.flatMap { node in nodes.firstIndex { $0.id == node.id } }
        let next: Int
        if let current {
            next = (current + (forward ? 1 : -1) + nodes.count) % nodes.count
        } else {
            next = forward ? 0 : nodes.count - 1
        }
        select(.node(nodes[next].id))
        reveal(nodes[next])
    }

    /// The node whose input port (or card) is under `location` (screen coordinates).
    private func target(at location: CGPoint, excluding source: String) -> String? {
        let point = toCanvas(location)
        let slop = 18 / zoom
        let candidates = graph.nodes.filter { $0.id != source && $0.type.hasInput }
        if let hit = candidates.first(where: { hypot(WorkflowLayout.inputPort($0).x - point.x,
                                                     WorkflowLayout.inputPort($0).y - point.y) <= slop }) {
            return hit.id
        }
        return candidates.last { WorkflowLayout.rect($0).insetBy(dx: -6 / zoom, dy: -6 / zoom).contains(point) }?.id
    }

    // MARK: Edges

    /// Control points of an edge's bezier, in canvas coordinates.
    static func curve(from a: CGPoint, to b: CGPoint) -> (CGPoint, CGPoint) {
        let dx = max(48, abs(b.x - a.x) / 2)
        return (CGPoint(x: a.x + dx, y: a.y), CGPoint(x: b.x - dx, y: b.y))
    }

    func endpoints(_ edge: WorkflowEdge) -> (CGPoint, CGPoint)? {
        guard let s = graph.node(edge.source), let t = graph.node(edge.target) else { return nil }
        return (WorkflowLayout.outputPort(s, handle: edge.sourceHandle), WorkflowLayout.inputPort(t))
    }

    /// The edge within a few points of `location` (screen coordinates).
    func edge(at location: CGPoint) -> WorkflowEdge? {
        let p = toCanvas(location)
        let tolerance = 7 / zoom
        var best: (WorkflowEdge, CGFloat)?
        for edge in graph.edges {
            guard let (a, b) = endpoints(edge) else { continue }
            let (c1, c2) = Self.curve(from: a, to: b)
            for i in 0...32 {
                let t = CGFloat(i) / 32
                let u = 1 - t
                let x = u * u * u * a.x + 3 * u * u * t * c1.x + 3 * u * t * t * c2.x + t * t * t * b.x
                let y = u * u * u * a.y + 3 * u * u * t * c1.y + 3 * u * t * t * c2.y + t * t * t * b.y
                let d = hypot(x - p.x, y - p.y)
                if d <= tolerance, d < (best?.1 ?? .infinity) { best = (edge, d) }
            }
        }
        return best?.0
    }

    func tapBackground(at location: CGPoint) {
        if let edge = edge(at: location) {
            select(.edge(edge.id))
        } else {
            select(nil)
        }
    }

    // MARK: View transform

    func toScreen(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x * zoom + pan.width, y: p.y * zoom + pan.height) }

    func toCanvas(_ p: CGPoint) -> CGPoint { CGPoint(x: (p.x - pan.width) / zoom, y: (p.y - pan.height) / zoom) }

    /// Zooms to `value`, keeping `anchor` (screen coordinates; the view's center by default) in place.
    func setZoom(_ value: CGFloat, anchor: CGPoint? = nil) {
        let next = min(max(value, WorkflowLayout.minZoom), WorkflowLayout.maxZoom)
        guard next != zoom else { return }
        autoFit = false
        let a = anchor ?? CGPoint(x: canvasSize.width / 2, y: canvasSize.height / 2)
        let ratio = next / zoom
        pan = CGSize(width: a.x - (a.x - pan.width) * ratio, height: a.y - (a.y - pan.height) * ratio)
        zoom = next
    }

    func zoomIn() { setZoom(Self.step(zoom, up: true)) }
    func zoomOut() { setZoom(Self.step(zoom, up: false)) }

    /// 25% steps below 100%, then 25% steps up to 200%.
    static func step(_ zoom: CGFloat, up: Bool) -> CGFloat {
        let stops: [CGFloat] = [0.25, 0.33, 0.5, 0.67, 0.75, 0.9, 1, 1.25, 1.5, 1.75, 2]
        if up { return stops.first { $0 > zoom + 0.001 } ?? WorkflowLayout.maxZoom }
        return stops.last { $0 < zoom - 0.001 } ?? WorkflowLayout.minZoom
    }

    func panBy(_ delta: CGSize) {
        autoFit = false
        pan = CGSize(width: pan.width + delta.width, height: pan.height + delta.height)
    }

    /// Frames every node with some margin, at no more than 100%.
    func fit() {
        guard canvasSize.width > 0, canvasSize.height > 0 else { return }
        didFit = true
        autoFit = true
        guard let first = graph.nodes.first else {
            zoom = 1
            pan = .zero
            return
        }
        let bounds = graph.nodes.dropFirst().reduce(WorkflowLayout.rect(first)) { $0.union(WorkflowLayout.rect($1)) }
        let margin: CGFloat = 80
        let fitZoom = min((canvasSize.width - margin * 2) / bounds.width, (canvasSize.height - margin * 2 - 40) / bounds.height, 1)
        zoom = min(max(fitZoom, WorkflowLayout.minZoom), WorkflowLayout.maxZoom)
        pan = CGSize(width: canvasSize.width / 2 - bounds.midX * zoom,
                     height: (canvasSize.height - 40) / 2 - bounds.midY * zoom)
    }

    /// Pans just enough to show a node.
    func reveal(_ node: WorkflowNode) {
        let rect = WorkflowLayout.rect(node)
        let topLeft = toScreen(rect.origin)
        let bottomRight = toScreen(CGPoint(x: rect.maxX, y: rect.maxY))
        var delta = CGSize.zero
        let margin: CGFloat = 40
        if bottomRight.x > canvasSize.width - margin { delta.width = canvasSize.width - margin - bottomRight.x }
        if topLeft.x < margin { delta.width = margin - topLeft.x }
        if bottomRight.y > canvasSize.height - margin - 56 { delta.height = canvasSize.height - margin - 56 - bottomRight.y }
        if topLeft.y < margin { delta.height = margin - topLeft.y }
        panBy(delta)
    }

    func canvasResized(_ size: CGSize) {
        canvasSize = size
        if (!didFit || autoFit), size.width > 0 { fit() }
    }
}
