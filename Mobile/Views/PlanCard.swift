import CrewbaseMobileKit
import SwiftUI

/// The plan an agent keeps with its todo tool, above its reply, like the Mac's plan card: a check for done
/// items, a pulsing dot for the one in progress and a dashed circle for pending ones.
/// Open while the run works; a finished run shows it collapsed to "Plan · 5 of 5 Done".
struct PlanCard: View {
    let items: [MPlanItem]
    let working: Bool
    /// nil follows the run: open while working, collapsed once it's done.
    @State private var expanded: Bool?

    private var open: Bool { expanded ?? working }
    private var done: Int { items.filter { $0.status == .completed }.count }
    private var current: MPlanItem? { items.first { $0.status == .inProgress } }
    private var summary: String { String(localized: "\(done) of \(items.count) Done") }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(.snappy) { expanded = !open }
            } label: {
                header
            }
            .buttonStyle(.plain)
            .accessibilityLabel(open ? String(localized: "Hide Plan") : String(localized: "Show Plan"))
            .accessibilityValue(summary)
            if open {
                Rectangle().fill(Theme.line).frame(height: 1)
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                        PlanRow(item: item, working: working)
                    }
                }
                .padding(.horizontal, 13)
                .padding(.vertical, 10)
            }
        }
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(Theme.line))
    }

    private var header: some View {
        HStack(spacing: 6) {
            Image(systemName: "checklist")
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(working ? Theme.working : Theme.accentText)
            Text("Plan").font(.system(size: 13.5, weight: .semibold)).foregroundStyle(Theme.text)
            Text("· \(summary)").foregroundStyle(Theme.muted).layoutPriority(1)
            if !open, working, let current {
                Text("· \(current.label(working: true))")
                    .foregroundStyle(Theme.working)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            Spacer(minLength: 6)
            Image(systemName: "chevron.right")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(Theme.muted)
                .rotationEffect(.degrees(open ? 90 : 0))
        }
        .font(.system(size: 13.5))
        .padding(.horizontal, 13)
        .frame(minHeight: 40)
        .contentShape(Rectangle())
    }
}

private struct PlanRow: View {
    let item: MPlanItem
    let working: Bool

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 9) {
            PlanStatusIcon(status: item.status, working: working)
                .frame(width: 16, height: 16)
                .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 4.5 }
            Text(item.label(working: working))
                .font(.system(size: 14, weight: item.status == .inProgress ? .medium : .regular))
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
    let status: MPlanItem.Status
    let working: Bool
    @State private var pulse = false

    var body: some View {
        switch status {
        case .completed:
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 15))
                .foregroundStyle(Theme.success)
        case .inProgress:
            ZStack {
                Circle().strokeBorder(Theme.working.opacity(0.45), lineWidth: 1.3)
                StatusDot(color: working ? Theme.working : Theme.faint, size: 8)
                    .opacity(working && pulse ? 0.35 : 1)
            }
            .frame(width: 15, height: 15)
            .onAppear {
                guard working else { return }
                withAnimation(.easeInOut(duration: 0.8).repeatForever(autoreverses: true)) { pulse = true }
            }
        case .pending:
            Circle()
                .strokeBorder(Theme.faint, style: StrokeStyle(lineWidth: 1.3, dash: [2.4, 2.2]))
                .frame(width: 14, height: 14)
        }
    }
}
