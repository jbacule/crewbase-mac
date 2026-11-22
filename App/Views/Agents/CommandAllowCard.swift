import CrewbaseCore
import SwiftUI

/// "<Agent> wants to push" (PRD 7.18): a command a Developer agent waits to run. Allow runs it once,
/// Always Allow saves its rule on the agent, Deny tells the agent to stop and ask.
struct CommandAllowCard: View {
    @Environment(AppModel.self) private var model
    let request: CommandRequest

    var body: some View {
        let name = model.agent(id: request.agentId)?.name ?? String(localized: "The agent")
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 7) {
                Image(systemName: "checkmark.shield").font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.accentText)
                Text(Self.headline(name: name, request: request))
                    .font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.text)
            }
            Text(request.summary)
                .font(.system(size: 12, design: .monospaced))
                .foregroundStyle(Theme.text)
                .textSelection(.enabled)
                .lineLimit(6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.ground))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Theme.line))
            if let reason = request.reason, !reason.isEmpty {
                Text(reason).font(.system(size: 12)).foregroundStyle(Theme.muted)
            }
            HStack(spacing: 8) {
                Button(String(localized: "Allow")) { model.commandApproval?.answer(request.id, allow: true) }
                    .buttonStyle(.cb(.primary, .small))
                if let rule = request.rule, !rule.isEmpty {
                    Button(String(localized: "Always Allow “\(rule)”")) {
                        model.commandApproval?.answer(request.id, allow: true, always: true)
                    }
                    .buttonStyle(.cb(.secondary, .small))
                }
                Button(String(localized: "Deny")) { model.commandApproval?.answer(request.id, allow: false) }
                    .buttonStyle(.cb(.secondary, .small))
            }
        }
        .padding(12)
        .frame(maxWidth: 520, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous).fill(Theme.card))
        .overlay(RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous).strokeBorder(Theme.accent.opacity(0.7)))
        .accessibilityElement(children: .contain)
        .onAppear {
            model.scrollAnchor = .bottom
            model.scrollTarget = (request.messageId ?? request.id, (model.scrollTarget?.token ?? 0) + 1)
        }
    }

    static func headline(name: String, request: CommandRequest) -> String {
        let text = request.summary
        if text.contains("gh pr create") { return String(localized: "\(name) wants to open a pull request") }
        if text.contains("gh pr merge") { return String(localized: "\(name) wants to merge a pull request") }
        if text.contains("git push") { return String(localized: "\(name) wants to push") }
        if request.toolName != "Bash" { return String(localized: "\(name) wants to change a file outside the project") }
        return String(localized: "\(name) wants to run a command")
    }
}
