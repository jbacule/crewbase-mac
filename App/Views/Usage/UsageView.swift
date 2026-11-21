import Charts
import CrewbaseCore
import SwiftUI

/// Usage (PRD 7.8): what agents cost, from the CLIs' own reports, with a daily chart, totals and breakdowns.
struct UsageView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 0) {
            UsageHeader()
                .padding(.horizontal, 32)
                .padding(.top, 22)
                .padding(.bottom, model.usageAccount == nil ? 18 : 10)
            if let account = model.usageAccount {
                HStack {
                    AccountFilterChip(account: account) { model.usageAccountId = nil }
                    Spacer()
                }
                .padding(.horizontal, 32)
                .padding(.bottom, 14)
            }
            if let report = model.usageReport {
                if report.totals.runs == 0 {
                    UsageEmptyState(days: report.filter.days)
                } else {
                    ScrollView {
                        UsageContent(report: report)
                            .padding(.horizontal, 32)
                            .padding(.bottom, 32)
                    }
                    .scrollIndicators(.automatic)
                }
            } else if let error = model.usageError {
                BrandEmptyState(title: String(localized: "Usage Couldn't Load"), message: error)
                    .frame(maxHeight: .infinity)
            } else {
                Spacer()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        // Reloads on every filter change and whenever a run starts or finishes.
        .task(id: model.usageQueryKey) { await model.watchUsage() }
    }
}

// MARK: - Header

private struct UsageHeader: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        HStack(spacing: 8) {
            Text("Usage")
                .font(.system(size: 22, weight: .semibold))
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 12)
            CBSelect(label: String(localized: "Space"),
                     selection: Binding(get: { model.usageSpaceFilter.rawValue },
                                        set: { model.usageSpaceFilter = SpaceFilter(rawValue: $0) }),
                     options: model.spaceFilterOptions, width: 140)
            CBSelect(label: String(localized: "Agent"),
                     selection: Binding(get: { model.usageAgentId ?? "" },
                                        set: { model.usageAgentId = $0.isEmpty ? nil : $0 }),
                     options: [("", String(localized: "All Agents"))] + model.usageAgentOptions.map { ($0.id, $0.name) },
                     width: 160)
            CBSegmented(selection: $model.usageMetric,
                        options: [(.cost, String(localized: "Cost")), (.tokens, String(localized: "Tokens"))])
                .accessibilityLabel("Metric")
            CBSelect(label: String(localized: "Range"), selection: $model.usageDays,
                     options: [(7, String(localized: "7 Days")), (30, String(localized: "30 Days")),
                               (90, String(localized: "90 Days"))],
                     width: 110)
            Button {
                model.refreshUsage()
            } label: {
                Image(systemName: "arrow.clockwise")
            }
            .buttonStyle(CBIconButtonStyle(bordered: true))
            .accessibilityLabel("Refresh")
            .help("Refresh")
        }
    }
}

/// The account a usage ring filtered to, with a button that removes the filter.
private struct AccountFilterChip: View {
    let account: Account
    let remove: () -> Void

    var body: some View {
        CBChip {
            Text("Account").foregroundStyle(Theme.muted)
            ProviderMark(provider: account.provider, size: 16)
            Text("\(account.provider.info.name) · \(account.displayName)").foregroundStyle(Theme.text)
            Button(action: remove) {
                Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).foregroundStyle(Theme.muted)
                    .frame(width: 16, height: 16)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .focusEffectDisabled()
            .accessibilityLabel("Remove Account Filter")
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .contain)
    }
}

// MARK: - Content

private struct UsageContent: View {
    let report: UsageReport
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 28) {
                UsageSummary(report: report, metric: model.usageMetric)
                    .frame(width: 280, alignment: .leading)
                DailyChartCard(days: report.daily, metric: model.usageMetric)
            }
            CBSectionLabel(String(localized: "Totals"))
                .padding(.top, 24)
                .padding(.bottom, 10)
            TotalsRow(totals: report.totals)
            BreakdownSection(report: report)
                .padding(.top, 22)
        }
    }
}

/// The big total, run count and per-provider rows.
private struct UsageSummary: View {
    let report: UsageReport
    let metric: UsageMetric

    var body: some View {
        let totals = report.totals
        let unpriced = report.providers.filter { $0.key != ProviderID.claude.rawValue }
        VStack(alignment: .leading, spacing: 0) {
            Text(metric == .cost ? UsageFormat.cost(totals.costUsd) : UsageFormat.tokens(totals.tokens))
                .font(.system(size: 44, weight: .bold).monospacedDigit())
                .tracking(-1.3)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .accessibilityLabel(metric == .cost ? "Total cost" : "Total tokens")
                .accessibilityValue(metric == .cost ? UsageFormat.cost(totals.costUsd) : UsageFormat.tokens(totals.tokens))
            Text(metric == .cost
                 ? "\(UsageFormat.runs(totals.runs)) · reported by Claude Code · USD"
                 : "\(UsageFormat.runs(totals.runs)) · input and output tokens")
                .font(.system(size: 12))
                .foregroundStyle(Theme.muted)
            VStack(spacing: 9) {
                ForEach(report.providers) { group in
                    ProviderUsageRow(group: group, metric: metric)
                }
            }
            .padding(.top, 16)
            if let note = Self.note(for: unpriced) {
                Text(note)
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.muted)
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 12)
            }
        }
    }

    /// Explains why only Claude has a dollar figure.
    static func note(for groups: [UsageGroup]) -> String? {
        let names = groups.compactMap { ProviderID(rawValue: $0.key) }
        guard !names.isEmpty else { return nil }
        var lines: [String] = []
        if names.contains(.codex) {
            lines.append(String(localized: "ChatGPT runs show tokens only. Codex doesn’t report a price."))
        }
        let silent = names.filter { $0 == .gemini || $0 == .opencode }.map(\.info.name)
        if !silent.isEmpty {
            lines.append(String(localized: "\(silent.joined(separator: " and ")) runs don’t report cost or tokens."))
        }
        return lines.joined(separator: " ")
    }
}

private struct ProviderUsageRow: View {
    let group: UsageGroup
    let metric: UsageMetric

    var body: some View {
        let provider = ProviderID(rawValue: group.key)
        HStack(spacing: 8) {
            if let provider { ProviderMark(provider: provider, size: 20) }
            Text(group.label).font(.system(size: 14))
            Text(UsageFormat.runs(group.runs)).font(.system(size: 12)).foregroundStyle(Theme.faint)
            Spacer(minLength: 8)
            Text(value(provider)).font(.system(size: 14, weight: .semibold).monospacedDigit())
        }
        .accessibilityElement(children: .combine)
    }

    /// Claude in dollars (in the Cost metric); everyone else in tokens.
    private func value(_ provider: ProviderID?) -> String {
        if metric == .cost, provider == .claude { return UsageFormat.cost(group.costUsd) }
        if group.tokens == 0, group.costUsd == 0, provider != .claude { return String(localized: "Not Reported") }
        return "\(UsageFormat.tokens(group.tokens)) tok"
    }
}

// MARK: - Daily chart

private struct DailyChartCard: View {
    let days: [UsageDay]
    let metric: UsageMetric
    @Environment(AppModel.self) private var model
    @State private var hoverKey: String?

    var body: some View {
        let shown = shownKey
        CBCard {
            VStack(alignment: .leading, spacing: 0) {
                Text(metric == .cost ? "Daily Cost" : "Daily Tokens")
                    .font(.system(size: 14, weight: .semibold))
                    .padding(.bottom, 10)
                Chart(days) { day in
                    BarMark(x: .value("Day", day.start, unit: .day), y: .value(metricTitle, day.value(metric)))
                        .foregroundStyle(barColor(day, hovered: shown))
                        .clipShape(UnevenRoundedRectangle(topLeadingRadius: 3, topTrailingRadius: 3, style: .continuous))
                }
                .chartXAxis {
                    AxisMarks(values: xTicks) { _ in
                        AxisValueLabel(format: .dateTime.month(.abbreviated).day(), centered: true)
                            .font(.system(size: 11))
                            .foregroundStyle(Theme.faint)
                    }
                }
                .chartYAxis {
                    AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) { value in
                        AxisGridLine(stroke: StrokeStyle(lineWidth: 1, dash: [2, 3]))
                            .foregroundStyle(Theme.line)
                        AxisValueLabel {
                            if let number = value.as(Double.self) {
                                Text(metric == .cost ? UsageFormat.axisCost(number) : UsageFormat.tokens(Int(number)))
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(Theme.faint)
                            }
                        }
                    }
                }
                .chartYScale(domain: 0...yMax)
                .chartPlotStyle { plot in
                    plot.overlay(alignment: .bottom) { Rectangle().fill(Theme.line).frame(height: 1) }
                }
                .chartOverlay { proxy in
                    GeometryReader { geo in
                        Rectangle().fill(.clear).contentShape(Rectangle())
                            .onContinuousHover { phase in
                                switch phase {
                                case .active(let point):
                                    hoverKey = day(at: point, proxy: proxy, geo: geo)?.key
                                case .ended:
                                    hoverKey = nil
                                }
                            }
                        if let key = shown, let day = days.first(where: { $0.key == key }),
                           let anchor = proxy.plotFrame,
                           let x = proxy.position(forX: day.start.addingTimeInterval(12 * 3600)) {
                            let plot = geo[anchor]
                            let barTop = proxy.position(forY: day.value(metric)) ?? plot.height
                            ChartTooltip(day: day, metric: metric)
                                .fixedSize()
                                .position(x: min(max(plot.minX + x, plot.minX + 60), plot.maxX - 60),
                                          y: max(plot.minY + barTop - 30, plot.minY + 18))
                                .allowsHitTesting(false)
                        }
                    }
                }
                .frame(height: 170)
                .accessibilityLabel(metric == .cost ? "Daily cost chart" : "Daily tokens chart")
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
        }
    }

    private var shownKey: String? {
        #if DEBUG
        if let key = model.debugUsageHoverDay {
            return key == "last" ? days.last(where: { $0.runs > 0 })?.key : key
        }
        #endif
        return hoverKey
    }

    private var metricTitle: String { metric == .cost ? "Cost" : "Tokens" }

    private var yMax: Double {
        let top = days.map { $0.value(metric) }.max() ?? 0
        return top > 0 ? top * 1.15 : (metric == .cost ? 0.01 : 10)
    }

    /// About five evenly spaced date labels, the last one on today.
    private var xTicks: [Date] {
        guard !days.isEmpty else { return [] }
        let step = max(1, days.count / 5)
        return stride(from: days.count - 1, through: 0, by: -step).map { days[$0].start }.reversed()
    }

    /// Teal bars; today's (and the hovered one) brighter.
    private func barColor(_ day: UsageDay, hovered: String?) -> Color {
        if day.key == hovered { return Theme.accentHover }
        if hovered == nil, day.id == days.last?.id { return Theme.accent }
        return Theme.accent.opacity(0.6)
    }

    private func day(at point: CGPoint, proxy: ChartProxy, geo: GeometryProxy) -> UsageDay? {
        guard let anchor = proxy.plotFrame else { return nil }
        let x = point.x - geo[anchor].minX
        guard let date: Date = proxy.value(atX: x) else { return nil }
        return days.last { $0.start <= date }
    }
}

/// The hover value: a small panel in the menu/popover style.
private struct ChartTooltip: View {
    let day: UsageDay
    let metric: UsageMetric

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(day.start.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day()))
                .font(.system(size: 11))
                .foregroundStyle(Theme.muted)
            Text(metric == .cost ? UsageFormat.cost(day.costUsd, precise: true) : "\(UsageFormat.tokens(day.tokens)) tokens")
                .font(.system(size: 13, weight: .semibold).monospacedDigit())
                .foregroundStyle(Theme.text)
            Text(UsageFormat.runs(day.runs)).font(.system(size: 11)).foregroundStyle(Theme.faint)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Theme.panel))
        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Theme.lineStrong))
        .shadow(color: .black.opacity(0.35), radius: 12, y: 6)
    }
}

// MARK: - Totals

private struct TotalsRow: View {
    let totals: UsageTotals

    var body: some View {
        let items: [(String, String)] = [
            (String(localized: "Input Tokens"), UsageFormat.tokens(totals.inputTokens)),
            (String(localized: "Output Tokens"), UsageFormat.tokens(totals.outputTokens)),
            (String(localized: "Cache Reads"), UsageFormat.tokens(totals.cacheRead)),
            (String(localized: "Cache Writes"), UsageFormat.tokens(totals.cacheWrite)),
            (String(localized: "Runs"), totals.runs.formatted()),
        ]
        HStack(spacing: 10) {
            ForEach(items, id: \.0) { item in
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.0).font(.system(size: 12)).foregroundStyle(Theme.muted)
                    Text(item.1).font(.system(size: 20, weight: .semibold).monospacedDigit())
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.card))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.line))
                .accessibilityElement(children: .combine)
            }
        }
    }
}

// MARK: - Breakdown

private struct BreakdownSection: View {
    let report: UsageReport
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        let metric = model.usageMetric
        let dimension = model.usageDimension
        let rows = report.breakdown(dimension, sortedBy: metric)
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                CBSectionLabel(String(localized: "Breakdown"))
                Spacer()
                CBSegmented(selection: $model.usageDimension,
                            options: UsageDimension.allCases.map { ($0, $0.title) })
                    .accessibilityLabel("Breakdown")
            }
            .padding(.bottom, 8)
            BreakdownHeaderRow(dimension: dimension)
            ForEach(rows) { row in
                BreakdownRow(row: row, dimension: dimension, share: row.share(metric, of: report.totals))
            }
            if dimension == .skill {
                Text("A run counts toward every skill its agent had, so shares can add up to more than 100%.")
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.faint)
                    .padding(.top, 10)
            }
        }
    }
}

private enum BreakdownColumns {
    static let runs: CGFloat = 70
    static let cost: CGFloat = 90
    static let share: CGFloat = 130
    static let tokens: CGFloat = 90
}

private struct BreakdownHeaderRow: View {
    let dimension: UsageDimension

    var body: some View {
        HStack(spacing: 0) {
            Text(dimension.title).frame(maxWidth: .infinity, alignment: .leading)
            Text("Runs").frame(width: BreakdownColumns.runs, alignment: .trailing)
            Text("Cost").frame(width: BreakdownColumns.cost, alignment: .trailing)
            Text("Share").frame(width: BreakdownColumns.share, alignment: .trailing)
            Text("Tokens").frame(width: BreakdownColumns.tokens, alignment: .trailing)
        }
        .font(.system(size: 12, weight: .medium))
        .foregroundStyle(Theme.muted)
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .overlay(alignment: .bottom) { CBDivider() }
        .accessibilityAddTraits(.isHeader)
    }
}

private struct BreakdownRow: View {
    let row: UsageGroup
    let dimension: UsageDimension
    let share: Double
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 0) {
            NameCell(row: row, dimension: dimension)
                .frame(maxWidth: .infinity, alignment: .leading)
            Text(row.runs.formatted()).frame(width: BreakdownColumns.runs, alignment: .trailing)
            Text(UsageFormat.cost(row.costUsd, precise: true)).frame(width: BreakdownColumns.cost, alignment: .trailing)
            HStack(spacing: 8) {
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Theme.cardRaised)
                        Capsule().fill(Theme.accent).frame(width: geo.size.width * share)
                    }
                }
                .frame(width: 60, height: 5)
                Text(UsageFormat.percent(share)).frame(width: 44, alignment: .trailing)
            }
            .frame(width: BreakdownColumns.share, alignment: .trailing)
            Text(UsageFormat.tokens(row.tokens)).frame(width: BreakdownColumns.tokens, alignment: .trailing)
        }
        .font(.system(size: 13).monospacedDigit())
        .padding(.horizontal, 10)
        .padding(.vertical, 9)
        .overlay(alignment: .bottom) { CBDivider() }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(row.label)
        .accessibilityValue("\(UsageFormat.runs(row.runs)), \(UsageFormat.cost(row.costUsd, precise: true)), \(UsageFormat.percent(share)), \(UsageFormat.tokens(row.tokens)) tokens")
    }
}

/// The first column: agents with their avatar and space mark, spaces with their color.
private struct NameCell: View {
    let row: UsageGroup
    let dimension: UsageDimension
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 8) {
            switch dimension {
            case .agent:
                if let agent = model.agent(id: row.key) {
                    AgentAvatar(emoji: agent.avatar, color: agent.color, size: 20, spaceColor: model.spaceColor(for: agent))
                } else {
                    DeletedAgentAvatar(size: 20)
                }
            case .space:
                Circle().fill(row.key.isEmpty ? Theme.idle : Color(hexString: model.space(id: row.key)?.color ?? "#3A424B"))
                    .frame(width: 8, height: 8)
            default:
                EmptyView()
            }
            Text(label).lineLimit(1).truncationMode(.middle)
                .foregroundStyle(isPlaceholder ? Theme.muted : Theme.text)
        }
    }

    private var label: String {
        switch dimension {
        case .day: UsageFormat.day(row.key) ?? row.key
        case .agent: model.agent(id: row.key)?.name ?? row.label
        case .space: model.space(id: row.key)?.name ?? row.label
        default: row.label
        }
    }

    private var isPlaceholder: Bool {
        if row.label == UsageLabel.noSkill, dimension == .skill { return true }
        return row.isDeleted && label == row.label
    }
}

/// A muted stand-in avatar for an agent that was deleted after it ran.
private struct DeletedAgentAvatar: View {
    let size: CGFloat

    var body: some View {
        Image(systemName: "person.fill.questionmark")
            .font(.system(size: size * 0.48))
            .foregroundStyle(Theme.faint)
            .frame(width: size, height: size)
            .background(RoundedRectangle(cornerRadius: size * 0.28, style: .continuous).fill(Theme.cardRaised))
            .overlay(RoundedRectangle(cornerRadius: size * 0.28, style: .continuous).strokeBorder(Theme.line))
            .accessibilityHidden(true)
    }
}

// MARK: - Empty state

private struct UsageEmptyState: View {
    let days: Int
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack {
            Spacer()
            BrandEmptyState(title: String(localized: "No Runs in This Range"),
                            message: model.usageFiltersActive
                                ? String(localized: "Nothing ran in the last \(days) days with these filters.")
                                : String(localized: "Usage shows up here once your agents have run in the last \(days) days."),
                            markSize: 52) {
                if model.usageFiltersActive {
                    Button("Clear Filters") { model.clearUsageFilters() }
                        .buttonStyle(.cb(.secondary, .small))
                        .padding(.top, 6)
                } else if days < 90 {
                    Button("Show 90 Days") { model.usageDays = 90 }
                        .buttonStyle(.cb(.secondary, .small))
                        .padding(.top, 6)
                }
            }
            Spacer()
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Formatting

extension UsageDimension {
    var title: String {
        switch self {
        case .model: String(localized: "Model")
        case .agent: String(localized: "Agent")
        case .day: String(localized: "Day")
        case .skill: String(localized: "Skill")
        case .source: String(localized: "Source")
        case .space: String(localized: "Space")
        }
    }
}

enum UsageFormat {
    /// "$18.42"; small amounts keep more digits when `precise`, otherwise "<$0.01".
    static func cost(_ value: Double, precise: Bool = false) -> String {
        if value == 0 { return "$0.00" }
        if value < 0.01 { return precise ? dollars(value, .fractionLength(4)) : "<$0.01" }
        return dollars(value, .fractionLength(2))
    }

    static func axisCost(_ value: Double) -> String {
        if value == 0 { return "$0" }
        return dollars(value, .significantDigits(1...2))
    }

    /// Always "$" (amounts are USD as the CLI reports them), with the person's digit grouping.
    private static func dollars(_ value: Double, _ precision: NumberFormatStyleConfiguration.Precision) -> String {
        "$" + value.formatted(.number.precision(precision))
    }

    /// 950, 12.4K, 1.31M.
    static func tokens(_ value: Int) -> String {
        let v = Double(value)
        if v >= 1_000_000 { return (v / 1_000_000).formatted(.number.precision(.significantDigits(1...3))) + "M" }
        if v >= 1_000 { return (v / 1_000).formatted(.number.precision(.significantDigits(1...3))) + "K" }
        return value.formatted()
    }

    static func percent(_ share: Double) -> String {
        share.formatted(.percent.precision(.fractionLength(share > 0 && share < 0.1 ? 1 : 0)))
    }

    static func runs(_ count: Int) -> String {
        count == 1 ? String(localized: "1 run") : String(localized: "\(count) runs")
    }

    /// "Sat, Nov 21" for a `yyyy-MM-dd` key.
    static func day(_ key: String) -> String? {
        let parser = DateFormatter()
        parser.locale = Locale(identifier: "en_US_POSIX")
        parser.dateFormat = "yyyy-MM-dd HH"
        // Noon, so the shown day never slips across a time zone boundary.
        return parser.date(from: key + " 12")?.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day())
    }
}
