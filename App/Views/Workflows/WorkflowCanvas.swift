import AppKit
import CrewbaseCore
import SwiftUI

enum WorkflowColors {
    static let canvas = Color(hex: 0x0B0D0F)
    static let dot = Color(hex: 0x30363E)
    static let connector = Color(hex: 0x4B5560)
    static let nodeFill = Color(hex: 0x1C2025)
    static let nodeBorder = Color(hex: 0x323840)

    static func type(_ type: WorkflowNodeType) -> Color { Color(hex: type.colorHex) }

    /// The outline a node gets from its step in the latest run.
    static func outline(_ status: WorkflowStepStatus?) -> Color? {
        switch status {
        case .done: Theme.success
        case .running: Theme.working
        case .error, .rejected: Theme.error
        case .waiting: Theme.waiting
        case nil: nil
        }
    }
}

/// The node canvas: dot grid, bezier connectors, draggable cards with ports. Pan by dragging the
/// background or scrolling with two fingers; zoom with a pinch, ⌘-scroll, ⌘+ / ⌘- or the toolbar.
struct WorkflowCanvas: View {
    @Environment(AppModel.self) private var model
    @Bindable var editor: WorkflowEditor
    @State private var panStart: CGSize?
    @State private var dragStart: WorkflowPoint?
    @State private var dragMoved = false

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .topLeading) {
                background
                ForEach(editor.graph.nodes) { node in
                    nodeView(node)
                }
                if editor.graph.nodes.isEmpty { emptyState.frame(width: geo.size.width, height: geo.size.height) }
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
            .coordinateSpace(name: Self.space)
            .clipped()
            .background(CanvasEventMonitor(editor: editor))
            .onAppear { editor.canvasResized(geo.size) }
            .onChange(of: geo.size) { _, size in editor.canvasResized(size) }
        }
        .background(WorkflowColors.canvas)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Workflow Canvas")
    }

    static let space = "workflowCanvas"

    // MARK: Background: grid, edges, live connection

    private var background: some View {
        let zoom = editor.zoom
        let pan = editor.pan
        let graph = editor.graph
        let selection = editor.selection
        let pending = editor.pending
        return Canvas { context, size in
            // Dot grid, every 22 canvas points (doubled when it gets dense).
            var spacing = 22 * zoom
            while spacing < 11 { spacing *= 2 }
            let dot = max(1.2, 1.6 * min(zoom, 1.4))
            var dots = Path()
            let startX = pan.width.truncatingRemainder(dividingBy: spacing) - spacing
            let startY = pan.height.truncatingRemainder(dividingBy: spacing) - spacing
            var x = startX
            while x < size.width + spacing {
                var y = startY
                while y < size.height + spacing {
                    dots.addEllipse(in: CGRect(x: x - dot / 2, y: y - dot / 2, width: dot, height: dot))
                    y += spacing
                }
                x += spacing
            }
            context.fill(dots, with: .color(WorkflowColors.dot))

            func screen(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x * zoom + pan.width, y: p.y * zoom + pan.height) }
            let byId = Dictionary(uniqueKeysWithValues: graph.nodes.map { ($0.id, $0) })
            let width = max(1.5, 2 * min(zoom, 1.2))
            for edge in graph.edges {
                guard let s = byId[edge.source], let t = byId[edge.target] else { continue }
                let a = screen(WorkflowLayout.outputPort(s, handle: edge.sourceHandle))
                let b = screen(WorkflowLayout.inputPort(t))
                let (c1, c2) = WorkflowEditor.curve(from: a, to: b)
                var path = Path()
                path.move(to: a)
                path.addCurve(to: b, control1: c1, control2: c2)
                let selected = selection == .edge(edge.id)
                context.stroke(path, with: .color(selected ? Theme.accent : WorkflowColors.connector),
                               style: StrokeStyle(lineWidth: selected ? width + 1 : width, lineCap: .round))
            }
            if let pending, let s = byId[pending.source] {
                let a = screen(WorkflowLayout.outputPort(s, handle: pending.handle))
                let b = pending.target.flatMap { byId[$0] }.map { screen(WorkflowLayout.inputPort($0)) } ?? pending.location
                let (c1, c2) = WorkflowEditor.curve(from: a, to: b)
                var path = Path()
                path.move(to: a)
                path.addCurve(to: b, control1: c1, control2: c2)
                context.stroke(path, with: .color(Theme.accent),
                               style: StrokeStyle(lineWidth: width, lineCap: .round, dash: [6, 5]))
            }
        }
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 0, coordinateSpace: .named(Self.space))
                .onChanged { value in
                    if panStart == nil, hypot(value.translation.width, value.translation.height) > 3 {
                        panStart = editor.pan
                        editor.panBy(.zero)
                    }
                    if let start = panStart {
                        editor.pan = CGSize(width: start.width + value.translation.width,
                                            height: start.height + value.translation.height)
                    }
                }
                .onEnded { value in
                    if panStart == nil { editor.tapBackground(at: value.startLocation) }
                    panStart = nil
                }
        )
        .accessibilityHidden(true)
    }

    // MARK: Nodes

    private func nodeView(_ node: WorkflowNode) -> some View {
        let size = WorkflowLayout.size(node.type)
        let center = editor.toScreen(CGPoint(x: node.position.x + size.width / 2, y: node.position.y + size.height / 2))
        let summary = node.summary { id in model.agent(id: id)?.name }
        return WorkflowNodeCard(node: node, summary: summary, outline: WorkflowColors.outline(editor.runStatus(for: node.id)),
                                selected: editor.selection == .node(node.id),
                                connectTarget: editor.pending?.target == node.id, editor: editor)
            .frame(width: size.width, height: size.height)
            .scaleEffect(editor.zoom)
            .position(center)
            .gesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .named(Self.space))
                    .onChanged { value in
                        if dragStart == nil {
                            dragStart = node.position
                            dragMoved = false
                            editor.select(.node(node.id))
                        }
                        guard let start = dragStart else { return }
                        if !dragMoved, hypot(value.translation.width, value.translation.height) < 2 { return }
                        dragMoved = true
                        editor.panBy(.zero)
                        let x = (start.x + value.translation.width / editor.zoom).rounded()
                        let y = (start.y + value.translation.height / editor.zoom).rounded()
                        editor.graph.update(node.id) { $0.position = WorkflowPoint(x: x, y: y) }
                    }
                    .onEnded { _ in
                        dragStart = nil
                        dragMoved = false
                    }
            )
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: WorkflowNodeType.trigger.symbol)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(WorkflowColors.type(.trigger))
                .frame(width: 44, height: 44)
                .background(RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(WorkflowColors.type(.trigger).opacity(0.16)))
            Text("Start with a Trigger").font(.system(size: 15, weight: .semibold))
            Text("A trigger starts the workflow: when you click Run, on a schedule, or from a webhook.")
                .font(.system(size: 12.5)).foregroundStyle(Theme.muted)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 300)
            Button {
                editor.add(.trigger)
            } label: {
                Label("Add Trigger", systemImage: "plus")
            }
            .buttonStyle(.cb(.secondary, .small))
        }
    }
}

/// One step card: colored icon tile, title, one-line summary, ports. Outlined by its latest run step;
/// a teal ring when selected.
struct WorkflowNodeCard: View {
    let node: WorkflowNode
    let summary: String
    let outline: Color?
    let selected: Bool
    let connectTarget: Bool
    let editor: WorkflowEditor

    var body: some View {
        let color = WorkflowColors.type(node.type)
        ZStack(alignment: .topLeading) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: node.type.symbol)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(color)
                    .frame(width: 28, height: 28)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(color.opacity(0.16)))
                VStack(alignment: .leading, spacing: 2) {
                    Text(node.title).font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.text).lineLimit(1)
                    Text(summary).font(.system(size: 11.5)).foregroundStyle(Theme.muted).lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(.leading, 12)
            .padding(.trailing, 16)
            .padding(.top, 12)
            if node.type == .condition {
                branchLabel(.yes, y: WorkflowLayout.yesY)
                branchLabel(.no, y: WorkflowLayout.noY)
            }
        }
        .frame(width: WorkflowLayout.nodeWidth, height: WorkflowLayout.height(node.type), alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(WorkflowColors.nodeFill))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
            .strokeBorder(outline ?? (connectTarget ? Theme.accent : WorkflowColors.nodeBorder),
                          lineWidth: outline != nil || connectTarget ? 2 : 1))
        .overlay {
            if selected {
                RoundedRectangle(cornerRadius: 15, style: .continuous)
                    .strokeBorder(Theme.accent, lineWidth: 2)
                    .padding(-4)
            }
        }
        .overlay(alignment: .topLeading) { ports }
        .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(node.type.label) step: \(node.title)")
        .accessibilityValue(summary)
        .accessibilityAddTraits(selected ? [.isSelected, .isButton] : .isButton)
        .accessibilityAction { editor.select(.node(node.id)) }
        .accessibilityHint("Arrow keys move the selected step; Shift moves it further.")
    }

    private func branchLabel(_ branch: WorkflowBranch, y: CGFloat) -> some View {
        Text(branch.label)
            .font(.system(size: 10.5, weight: .semibold))
            .foregroundStyle(branch == .yes ? Theme.success : Theme.error)
            .frame(width: WorkflowLayout.nodeWidth - 18, alignment: .trailing)
            .offset(y: y - 7)
    }

    private var ports: some View {
        let h = WorkflowLayout.height(node.type)
        return ZStack(alignment: .topLeading) {
            if node.type.hasInput {
                PortDot(active: connectTarget)
                    .offset(x: -6, y: h / 2 - 6)
                    .allowsHitTesting(false)
            }
            if node.type == .condition {
                OutputPort(editor: editor, source: node.id, handle: WorkflowBranch.yes.rawValue)
                    .offset(x: WorkflowLayout.nodeWidth - 11, y: WorkflowLayout.yesY - 11)
                OutputPort(editor: editor, source: node.id, handle: WorkflowBranch.no.rawValue)
                    .offset(x: WorkflowLayout.nodeWidth - 11, y: WorkflowLayout.noY - 11)
            } else if node.type.hasOutput {
                OutputPort(editor: editor, source: node.id, handle: nil)
                    .offset(x: WorkflowLayout.nodeWidth - 11, y: h / 2 - 11)
            }
        }
    }
}

private struct PortDot: View {
    var active = false
    var body: some View {
        Circle()
            .fill(WorkflowColors.canvas)
            .overlay(Circle().strokeBorder(active ? Theme.accent : WorkflowColors.connector, lineWidth: 2))
            .frame(width: 12, height: 12)
    }
}

/// An output port: drag from it to an input port to connect.
private struct OutputPort: View {
    let editor: WorkflowEditor
    let source: String
    let handle: String?
    @State private var hovering = false
    @State private var dragging = false

    var body: some View {
        PortDot(active: hovering || dragging)
            .scaleEffect(hovering || dragging ? 1.25 : 1)
            .frame(width: 22, height: 22)
            .contentShape(Circle())
            .onHover { hovering = $0 }
            .gesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .named(WorkflowCanvas.space))
                    .onChanged { value in
                        if !dragging {
                            dragging = true
                            editor.beginConnection(source: source, handle: handle, at: value.location)
                        } else {
                            editor.moveConnection(to: value.location)
                        }
                    }
                    .onEnded { value in
                        dragging = false
                        editor.endConnection(at: value.location)
                    }
            )
            .accessibilityLabel(handle.map { $0 == WorkflowBranch.yes.rawValue ? "Yes Output" : "No Output" } ?? "Output")
    }
}

// MARK: - Trackpad, scroll wheel and keys

/// Routes scroll (pan), ⌘-scroll and pinch (zoom), ⌘+ / ⌘- / ⌘0 and Delete to the canvas while the
/// pointer is over it (keys: while its window is key and no text field is editing).
private struct CanvasEventMonitor: NSViewRepresentable {
    let editor: WorkflowEditor

    func makeNSView(context: Context) -> MonitorView {
        let view = MonitorView()
        view.editor = editor
        return view
    }

    func updateNSView(_ view: MonitorView, context: Context) {
        view.editor = editor
    }

    static func dismantleNSView(_ view: MonitorView, coordinator: ()) {
        view.removeMonitors()
    }

    final class MonitorView: NSView {
        weak var editor: WorkflowEditor?
        private var monitors: [Any] = []

        override var isFlipped: Bool { true }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            removeMonitors()
            guard window != nil else { return }
            let pointer = NSEvent.addLocalMonitorForEvents(matching: [.scrollWheel, .magnify]) { [weak self] event in
                guard let self, let editor = self.editor, event.window === self.window else { return event }
                let point = self.convert(event.locationInWindow, from: nil)
                guard self.bounds.contains(point) else { return event }
                MainActor.assumeIsolated {
                    if event.type == .magnify {
                        editor.setZoom(editor.zoom * (1 + event.magnification), anchor: point)
                    } else if event.modifierFlags.contains(.command) {
                        let delta = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY : event.scrollingDeltaY * 8
                        editor.setZoom(editor.zoom * (1 + delta / 300), anchor: point)
                    } else {
                        let scale: CGFloat = event.hasPreciseScrollingDeltas ? 1 : 12
                        editor.panBy(CGSize(width: event.scrollingDeltaX * scale, height: event.scrollingDeltaY * scale))
                    }
                }
                return nil
            }
            let keys = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, let editor = self.editor, let window = self.window, event.window === window,
                      window.isKeyWindow else { return event }
                // Leave keys alone while a text field or editor is being typed in.
                if window.firstResponder is NSText { return event }
                let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
                let chars = event.charactersIgnoringModifiers ?? ""
                let keyCode = event.keyCode
                let handled = MainActor.assumeIsolated { () -> Bool in
                    if flags == .command || flags == [.command, .shift] {
                        switch chars {
                        case "=", "+": editor.zoomIn(); return true
                        case "-", "_": editor.zoomOut(); return true
                        case "0": editor.fit(); return true
                        default: return false
                        }
                    }
                    if flags.subtracting([.function, .numericPad]).isEmpty, keyCode == 51 || keyCode == 117,
                       editor.selection != nil {
                        editor.deleteSelection()
                        return true
                    }
                    // Arrows move the selected step (Shift: larger steps); ⌥ arrows change the
                    // selected step.
                    let arrows: [UInt16: (CGFloat, CGFloat)] = [123: (-1, 0), 124: (1, 0), 125: (0, 1), 126: (0, -1)]
                    let mods = flags.subtracting([.function, .numericPad])
                    if let (dx, dy) = arrows[keyCode] {
                        if mods == .option {
                            editor.selectAdjacent(forward: dx + dy > 0)
                            return true
                        }
                        if (mods.isEmpty || mods == .shift), editor.selectedNode != nil {
                            editor.nudgeSelection(dx: dx, dy: dy, large: mods == .shift)
                            return true
                        }
                    }
                    return false
                }
                return handled ? nil : event
            }
            monitors = [pointer, keys].compactMap { $0 }
        }

        func removeMonitors() {
            for monitor in monitors { NSEvent.removeMonitor(monitor) }
            monitors = []
        }
    }
}
