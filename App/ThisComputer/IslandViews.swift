import CrewbaseCore
import SwiftUI

/// The island's look (ThisComputer board): pure black so it blends into the notch, rounded only at the
/// bottom on a notch display, a pill elsewhere.
enum IslandStyle {
    static let fill = Color.black
    static let rowText = Color(hex: 0xE8EAED)
    static let secondary = Color(hex: 0x9AA3AD)
    static let faint = Color(hex: 0x7D8590)
    static let needsYouText = Color(hex: 0x5EEAD4)
}

extension IslandController {
    func screen(_ id: String) -> IslandScreen? {
        NSScreen.screens.map(Self.islandScreen).first { $0.id == id }
    }
}

struct IslandView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let island: IslandController
    let screenId: String

    var body: some View {
        let screen = island.screen(screenId)
        let notch = screen.flatMap(IslandGeometry.notchRect)
        let settings = model.islandSettings
        let collapsed = screen.map { IslandGeometry.collapsedFrame($0, widthScale: settings.widthScale, heightScale: settings.heightScale) }
            ?? CGRect(origin: .zero, size: IslandGeometry.pillSize)
        let expanded = island.isExpanded(screenId)
        let items = model.islandItems
        GeometryReader { proxy in
            VStack(spacing: 0) {
                IslandBand(items: items, expanded: expanded, notchWidth: notch?.width, height: collapsed.height,
                           width: proxy.size.width)
                if expanded {
                    VStack(spacing: 0) {
                        if items.isEmpty {
                            IslandIdleRow()
                        } else {
                            ForEach(items.prefix(IslandGeometry.maxRows)) { item in
                                IslandRow(item: item) { island.open(item) }
                            }
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.top, 6)
                    .transition(.opacity)
                }
                Spacer(minLength: 0)
            }
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .top)
            .background(shape(notch: notch != nil, expanded: expanded, height: collapsed.height).fill(IslandStyle.fill))
            .clipShape(shape(notch: notch != nil, expanded: expanded, height: collapsed.height))
            .contentShape(Rectangle())
            .onTapGesture {
                // A tap on the collapsed island opens its top item.
                if !expanded, let first = items.first { island.open(first) }
            }
        }
        .animation(Theme.motion(reduceMotion), value: expanded)
        .foregroundStyle(IslandStyle.rowText)
        .environment(\.colorScheme, .dark)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(accessibilitySummary(items))
    }

    private func shape(notch: Bool, expanded: Bool, height: CGFloat) -> UnevenRoundedRectangle {
        let r: CGFloat = expanded ? 20 : (notch ? min(height * 0.42, 14) : height / 2)
        let top: CGFloat = notch ? 0 : r
        return UnevenRoundedRectangle(topLeadingRadius: top, bottomLeadingRadius: r, bottomTrailingRadius: r,
                                      topTrailingRadius: top, style: .continuous)
    }

    private func accessibilitySummary(_ items: [IslandItem]) -> String {
        guard let first = items.first else { return String(localized: "Crewbase, nothing going on") }
        return items.count == 1 ? "Crewbase: \(first.name) \(IslandStatus.label(first))"
            : "Crewbase: \(items.count) items, \(first.name) \(IslandStatus.label(first))"
    }
}

/// The top band: in the wings beside the notch (or across the pill). Collapsed: the top item's avatar
/// and status; expanded: "Crewbase" and the item count.
private struct IslandBand: View {
    let items: [IslandItem]
    let expanded: Bool
    let notchWidth: CGFloat?
    let height: CGFloat
    let width: CGFloat

    var body: some View {
        let wing = notchWidth.map { max((width - $0) / 2 - 10, 0) }
        HStack(spacing: 0) {
            leading
                .frame(width: wing, alignment: .leading)
                .frame(maxWidth: wing == nil ? .infinity : nil, alignment: .leading)
            if let notchWidth { Color.clear.frame(width: notchWidth) }
            trailing
                .frame(width: wing, alignment: .trailing)
        }
        .padding(.horizontal, 10)
        .frame(width: width, height: height)
        .font(.system(size: 12))
        .lineLimit(1)
    }

    @ViewBuilder private var leading: some View {
        if expanded || items.isEmpty {
            HStack(spacing: 7) {
                BrandMark(size: 16)
                if expanded || notchWidth == nil {
                    Text(items.isEmpty && !expanded ? IslandIdleRow.greeting : "Crewbase")
                        .foregroundStyle(Color(hex: 0xC9CED4))
                }
            }
        } else if let first = items.first {
            HStack(spacing: 7) {
                AgentAvatar(name: first.name, color: first.color, size: 20)
                if notchWidth == nil {
                    Text(first.kind == .computerUse ? String(localized: "\(first.name) is using your computer") : first.name)
                        .font(.system(size: 12, weight: .medium))
                }
            }
        }
    }

    @ViewBuilder private var trailing: some View {
        if expanded {
            Text(items.isEmpty ? "" : (items.count == 1 ? String(localized: "1 item") : String(localized: "\(items.count) items")))
                .foregroundStyle(IslandStyle.faint)
        } else if let first = items.first {
            HStack(spacing: 5) {
                IslandStatusIcon(kind: first.kind)
                if items.count > 1 {
                    Text("\(items.count)").font(.system(size: 11, weight: .semibold)).foregroundStyle(IslandStyle.secondary)
                }
            }
        } else if notchWidth != nil {
            Text("Hi").foregroundStyle(IslandStyle.faint)
        }
    }
}

private struct IslandRow: View {
    @Environment(AppModel.self) private var model
    let item: IslandItem
    let open: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 8) {
            AgentAvatar(name: item.name, color: item.color, size: 20)
            if item.kind == .computerUse {
                Text("\(item.name) is using your computer").font(.system(size: 12.5, weight: .medium)).lineLimit(1)
                Spacer(minLength: 6)
                Button {
                    model.stopComputerUse(agentId: item.chatId)
                } label: {
                    Text("Stop").font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Theme.error)
                        .padding(.horizontal, 9)
                        .frame(height: 22)
                        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Theme.error.opacity(0.14)))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .focusEffectDisabled()
                .accessibilityLabel("Stop \(item.name) Using Your Computer")
            } else {
                Text(item.name).font(.system(size: 12.5, weight: .medium)).lineLimit(1).layoutPriority(1)
                // A working row's detail is its plan step, when the run keeps a plan.
                if !item.detail.isEmpty {
                    Text(item.detail).font(.system(size: 12)).foregroundStyle(IslandStyle.faint).lineLimit(1)
                }
                Spacer(minLength: 6)
                IslandStatus(item: item)
            }
        }
        .padding(.horizontal, 6)
        .frame(height: IslandGeometry.rowHeight)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(hovering ? Color.white.opacity(0.08) : .clear))
        .contentShape(Rectangle())
        .onTapGesture(perform: open)
        .onHover { hovering = $0 }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel("\(item.name), \(IslandStatus.label(item))")
        .accessibilityAction(named: "Open") { open() }
    }
}

private struct IslandIdleRow: View {
    static var greeting: String {
        let hour = Calendar.current.component(.hour, from: Date())
        if hour < 12 { return String(localized: "Good morning") }
        if hour < 18 { return String(localized: "Good afternoon") }
        return String(localized: "Good evening")
    }

    var body: some View {
        HStack(spacing: 8) {
            Text(Self.greeting).font(.system(size: 12.5, weight: .medium))
            Text("Nothing needs you").font(.system(size: 12)).foregroundStyle(IslandStyle.faint)
            Spacer()
        }
        .padding(.horizontal, 6)
        .frame(height: IslandGeometry.rowHeight)
    }
}

/// The status on the right of a row: "Working…", "Needs You", "Done · 2m", "New Reply".
struct IslandStatus: View {
    let item: IslandItem

    static func label(_ item: IslandItem) -> String {
        switch item.kind {
        case .listening: String(localized: "Listening…")
        case .computerUse: String(localized: "using your computer")
        case .working: String(localized: "Working…")
        case .needsYou: String(localized: "Needs You")
        case .finished: String(localized: "Done · \(RelativeTime.string(fromMillis: item.at))")
        case .unread: String(localized: "New Reply")
        }
    }

    var body: some View {
        HStack(spacing: 5) {
            switch item.kind {
            case .listening:
                IslandListeningMeter()
                Text(Self.label(item)).foregroundStyle(Theme.accent)
            case .working:
                IslandSpinner()
                Text(Self.label(item)).foregroundStyle(Theme.working)
            case .needsYou:
                Circle().fill(Theme.accent).frame(width: 6, height: 6)
                Text(Self.label(item)).foregroundStyle(IslandStyle.needsYouText)
            case .finished:
                Text(Self.label(item)).foregroundStyle(IslandStyle.secondary)
            case .unread:
                Circle().fill(IslandStyle.secondary).frame(width: 5, height: 5)
                Text(Self.label(item)).foregroundStyle(IslandStyle.secondary)
            case .computerUse:
                EmptyView()
            }
        }
        .font(.system(size: 12))
        .lineLimit(1)
        .fixedSize()
    }
}

/// The collapsed island's status: a spinner, a teal dot, a check or a dot.
private struct IslandStatusIcon: View {
    let kind: IslandItemKind

    var body: some View {
        switch kind {
        case .listening: IslandListeningMeter()
        case .working: IslandSpinner()
        case .needsYou: Circle().fill(Theme.accent).frame(width: 8, height: 8)
        case .finished: Image(systemName: "checkmark").font(.system(size: 10, weight: .bold)).foregroundStyle(Theme.success)
        case .unread: Circle().fill(IslandStyle.secondary).frame(width: 7, height: 7)
        case .computerUse: Image(systemName: "cursorarrow.rays").font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.waiting)
        }
    }
}

/// The level meter while dictation listens (PRD 7.21).
struct IslandListeningMeter: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        LevelMeter(level: model.speech.level, barWidth: 2, maxHeight: 11)
    }
}

/// An amber arc that turns while an agent works (still under Reduce Motion).
struct IslandSpinner: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var size: CGFloat = 11

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: reduceMotion)) { context in
            let angle = reduceMotion ? 0 : context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1) * 360
            Circle()
                .trim(from: 0.12, to: 0.82)
                .stroke(Theme.working, style: StrokeStyle(lineWidth: 1.8, lineCap: .round))
                .rotationEffect(.degrees(angle))
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

// MARK: - Settings previews

/// A small preview of the island at the chosen size on a built-in (notch) or external display.
struct IslandSizePreview: View {
    let title: String
    let notch: Bool
    let widthScale: Double
    let heightScale: Double

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ZStack(alignment: .top) {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(LinearGradient(colors: [Color(hex: 0x2B3440), Color(hex: 0x1E252E)], startPoint: .top, endPoint: .bottom))
                Rectangle().fill(Color.black.opacity(0.35)).frame(height: 9)
                island
            }
            .frame(height: 92)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.line))
            Text(title).font(.system(size: 12)).foregroundStyle(Theme.muted)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title) preview, \(Int(widthScale * 100))% wide, \(Int(heightScale * 100))% high")
    }

    @ViewBuilder private var island: some View {
        // A third of real size: a 188 pt notch, 38 pt tall.
        let notchW: CGFloat = 62, notchH: CGFloat = 12.5
        if notch {
            let w = max(notchW + 3, (notchW + 42) * widthScale), h = max(notchH, notchH * heightScale)
            HStack(spacing: 0) {
                Circle().fill(Color(hex: 0xA78BFA)).frame(width: 6, height: 6).frame(maxWidth: .infinity)
                Color.clear.frame(width: notchW)
                IslandSpinner(size: 5).frame(maxWidth: .infinity)
            }
            .frame(width: w, height: h)
            .background(UnevenRoundedRectangle(bottomLeadingRadius: h * 0.42, bottomTrailingRadius: h * 0.42).fill(.black))
        } else {
            let w = 74 * widthScale, h = 10 * heightScale
            HStack(spacing: 4) {
                Circle().fill(Color(hex: 0xA78BFA)).frame(width: 5, height: 5)
                Capsule().fill(Color.white.opacity(0.5)).frame(width: w * 0.35, height: 2.5)
                Spacer(minLength: 0)
                IslandSpinner(size: 5)
            }
            .padding(.horizontal, 6)
            .frame(width: w, height: h)
            .background(Capsule().fill(.black))
            .padding(.top, 12)
        }
    }
}
