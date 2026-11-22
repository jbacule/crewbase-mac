import CrewbaseCore
import SwiftUI

/// The plan an agent keeps with its todo tool, above its reply: a check circle for done steps, a pulsing dot
/// for the step in progress (its active form while the run works) and a dashed circle for pending ones.
/// Open while the run works; a finished run shows it collapsed to "Plan · 5 of 5 Done".
struct PlanCard: View {
    let items: [PlanItem]
    let working: Bool
    /// nil follows the run: open while working, collapsed once it's done.
    @State private var expanded: Bool?

    private var open: Bool { expanded ?? working }

    var body: some View {
        CBCard {
            Button {
                Theme.animate { expanded = !open }
            } label: {
                header
            }
            .buttonStyle(.plain)
            .focusEffectDisabled()
            .accessibilityLabel(open ? "Hide Plan" : "Show Plan")
            .accessibilityValue(summary)
            if open {
                CBDivider()
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                        PlanRow(item: item, working: working)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
            }
        }
        .frame(maxWidth: 520, alignment: .leading)
    }

    private var summary: String {
        String(localized: "\(items.completedCount) of \(items.count) Done")
    }

    private var header: some View {
        HStack(spacing: 6) {
            Image(systemName: "checklist")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(working ? Theme.working : Theme.accentText)
            Text("Plan").font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.text)
            Text("· \(summary)").foregroundStyle(Theme.muted)
            if !open, working, let current = items.currentItem {
                Text("· \(current.label(working: true))")
                    .foregroundStyle(Theme.working)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            Spacer(minLength: 6)
            Image(systemName: "chevron.right")
                .font(.system(size: 8, weight: .bold))
                .foregroundStyle(Theme.muted)
                .rotationEffect(.degrees(open ? 90 : 0))
        }
        .font(.system(size: 12))
        .padding(.horizontal, 12)
        .frame(height: 30)
        .contentShape(Rectangle())
    }
}

private struct PlanRow: View {
    let item: PlanItem
    let working: Bool

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            PlanStatusIcon(status: item.status, working: working)
                .frame(width: 14, height: 14)
                .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 4 }
            Text(item.label(working: working))
                .font(.system(size: 12, weight: item.status == .inProgress ? .medium : .regular))
                .foregroundStyle(color)
                .strikethrough(item.status == .completed, color: Theme.faint)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(item.label(working: working)), \(statusLabel)")
    }

    private var color: Color {
        switch item.status {
        case .completed: Theme.faint
        case .inProgress: Theme.text
        case .pending: Theme.muted
        }
    }

    private var statusLabel: String {
        switch item.status {
        case .completed: String(localized: "Done")
        case .inProgress: String(localized: "In Progress")
        case .pending: String(localized: "Pending")
        }
    }
}

private struct PlanStatusIcon: View {
    let status: PlanStatus
    let working: Bool

    var body: some View {
        switch status {
        case .completed:
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 13))
                .foregroundStyle(Theme.success)
        case .inProgress:
            ZStack {
                Circle().strokeBorder(Theme.working.opacity(0.45), lineWidth: 1.2)
                CBStatusDot(status: working ? .working : .waiting, size: 7)
            }
            .frame(width: 13, height: 13)
        case .pending:
            Circle()
                .strokeBorder(Theme.faint, style: StrokeStyle(lineWidth: 1.2, dash: [2.2, 2]))
                .frame(width: 12, height: 12)
        }
    }
}
