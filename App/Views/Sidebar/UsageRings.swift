import CrewbaseCore
import SwiftUI

/// Usage colors from PRD 7.14: green below 70%, amber 70–89%, red at 90% and above.
enum UsageLevel {
    static func color(_ utilization: Double?) -> Color {
        guard let utilization else { return Theme.faint }
        if utilization >= 0.9 { return Theme.error }
        if utilization >= 0.7 { return Theme.working }
        return Theme.success
    }

    static func percent(_ utilization: Double) -> String {
        "\(Int((utilization * 100).rounded()))%"
    }

    static func resetText(_ resetsAt: Int64?, now: Date = Date()) -> String? {
        guard let resetsAt else { return nil }
        let seconds = Double(resetsAt) - now.timeIntervalSince1970
        guard seconds > 0 else { return nil }
        let formatter = DateComponentsFormatter()
        formatter.allowedUnits = seconds >= 86_400 ? [.day, .hour] : [.hour, .minute]
        formatter.unitsStyle = .abbreviated
        formatter.maximumUnitCount = 2
        return formatter.string(from: seconds)
    }
}

/// What the ring and bars show for one account.
struct AccountUsage {
    var fiveHour: RateLimitWindow?
    var sevenDay: RateLimitWindow?
    var reported: Bool
    var recordedAt: Int64?

    init(_ account: Account, now: Date = Date()) {
        reported = account.provider.info.reportsRateLimits
        fiveHour = account.rateLimit?.fiveHourWindow
        sevenDay = account.rateLimit?.sevenDayWindow
        recordedAt = account.rateLimit?.recordedAt
    }

    func fiveHourUsed(now: Date = Date()) -> Double? { fiveHour?.effectiveUtilization(now: now) }
    func weeklyUsed(now: Date = Date()) -> Double? { sevenDay?.effectiveUtilization(now: now) }
}

/// A labeled usage bar, shared by the ring popover and Settings › Providers.
struct UsageBar: View {
    let title: String
    let utilization: Double?
    var resetsAt: Int64?
    var compact = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title).font(.system(size: compact ? 11 : 12, weight: .medium))
                Spacer()
                Text(utilization.map(UsageLevel.percent) ?? "–")
                    .font(.system(size: compact ? 11 : 12, weight: .semibold).monospacedDigit())
                    .foregroundStyle(utilization == nil ? Theme.faint : Theme.text)
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Theme.line)
                    Capsule().fill(UsageLevel.color(utilization))
                        .frame(width: max(0, geo.size.width * CGFloat(utilization ?? 0)))
                }
            }
            .frame(height: 5)
            if let reset = UsageLevel.resetText(resetsAt), utilization != nil {
                Text("Resets in \(reset)").font(.system(size: 10)).foregroundStyle(Theme.faint)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title): \(utilization.map(UsageLevel.percent) ?? String(localized: "unknown"))")
    }
}

/// One ring per signed-in account at the bottom of the rail (PRD 7.14).
struct UsageRingsStack: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let accounts = model.ringAccounts
        if !accounts.isEmpty {
            VStack(spacing: 8) {
                ForEach(accounts) { account in
                    UsageRing(account: account)
                }
            }
            .padding(.bottom, 4)
        }
    }
}

struct UsageRing: View {
    @Environment(AppModel.self) private var model
    let account: Account
    @State private var hovering = false
    @State private var popoverHover = false
    @State private var showPopover = false
    @FocusState private var focused: Bool

    var body: some View {
        let usage = AccountUsage(account)
        let used = usage.fiveHourUsed()
        Button {
            showPopover = false
            model.openUsage(account: account)
        } label: {
            ZStack {
                Circle().stroke(Theme.line, lineWidth: 3)
                if let used {
                    Circle()
                        .trim(from: 0, to: CGFloat(max(used, 0.02)))
                        .stroke(UsageLevel.color(used), style: StrokeStyle(lineWidth: 3, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                }
                Image(systemName: account.provider.symbol)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(hovering || focused ? Theme.text : Theme.muted)
            }
            .frame(width: 30, height: 30)
            .padding(5)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(hovering || focused ? Theme.cardRaised : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusable()
        .focused($focused)
        .onHover { inside in
            hovering = inside
            updatePopover()
        }
        .onChange(of: focused) { updatePopover() }
        .focusEffectDisabled()
        .cbPopover(isPresented: $showPopover, edge: .trailing, takesFocus: false) {
            UsagePopover(account: account)
                .onHover { inside in
                    popoverHover = inside
                    updatePopover()
                }
        }
        #if DEBUG
        .onChange(of: model.debugPopoverAccountId) { _, id in
            if id == account.id { showPopover = true }
        }
        .onAppear {
            if model.debugPopoverAccountId == account.id { showPopover = true }
        }
        #endif
        .accessibilityLabel(Self.voiceOverLabel(account: account, used: used, reported: usage.reported))
        .accessibilityHint("Opens Usage for this account")
    }

    private func updatePopover() {
        if hovering || focused || popoverHover {
            showPopover = true
        } else {
            // Leave a moment to move the pointer into the popover.
            Task {
                try? await Task.sleep(for: .milliseconds(250))
                if !hovering, !focused, !popoverHover { showPopover = false }
            }
        }
    }

    static func voiceOverLabel(account: Account, used: Double?, reported: Bool) -> String {
        let name = "\(account.provider.info.name), \(account.displayName)"
        if !reported { return String(localized: "\(name): usage limit not reported") }
        guard let used else { return String(localized: "\(name): usage not known yet") }
        return String(localized: "\(name): \(Int((used * 100).rounded()))% of 5-hour limit used")
    }
}

struct UsagePopover: View {
    @Environment(AppModel.self) private var model
    let account: Account

    var body: some View {
        let usage = AccountUsage(account)
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                ProviderMark(provider: account.provider, size: 28)
                VStack(alignment: .leading, spacing: 1) {
                    Text(account.provider.info.name).font(.system(size: 13, weight: .semibold))
                    Text(account.displayName).font(.system(size: 11)).foregroundStyle(Theme.muted)
                }
            }
            if usage.reported {
                UsageBar(title: String(localized: "5-Hour Limit"), utilization: usage.fiveHourUsed(),
                         resetsAt: usage.fiveHour?.resetsAt)
                UsageBar(title: String(localized: "Weekly Limit"), utilization: usage.weeklyUsed(),
                         resetsAt: usage.sevenDay?.resetsAt)
                if let at = usage.recordedAt {
                    Text("Updated \(RelativeTime.string(fromMillis: at))")
                        .font(.system(size: 10)).foregroundStyle(Theme.faint)
                } else {
                    Text("Usage appears after this account's next run.")
                        .font(.system(size: 11)).foregroundStyle(Theme.faint)
                }
            } else {
                Text("Usage limit not reported by Codex")
                    .font(.system(size: 12)).foregroundStyle(Theme.muted)
            }
            CBDivider()
            let count = model.agentCount(using: account)
            Text(count == 1 ? String(localized: "Used by 1 agent") : String(localized: "Used by \(count) agents"))
                .font(.system(size: 11)).foregroundStyle(Theme.muted)
        }
        .padding(14)
        .frame(width: 240)
    }
}
