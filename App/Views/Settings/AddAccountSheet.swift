import CrewbaseCore
import SwiftUI

/// Add Account: signs a new account in through the CLI with its own config folder. The CLI either opens
/// the browser itself or prints a page address and waits for a pasted code; both are handled.
struct AddAccountSheet: View {
    @Environment(AppModel.self) private var model
    @Bindable var flow: SignInFlow
    let close: () -> Void

    var body: some View {
        CBSheetPanel(title: String(localized: "Add \(flow.provider.info.name) Account"), close: dismiss) {
            HStack(spacing: 10) {
                ProviderMark(provider: flow.provider, size: 34)
                Text("Your existing sign-in on this Mac stays as it is.")
                    .font(.system(size: 12.5)).foregroundStyle(Theme.muted)
            }
            content
        } footer: {
            switch flow.phase {
            case .done:
                Button("Done", action: close).buttonStyle(.cbPrimary).keyboardShortcut(.defaultAction)
            case .running, .verifying:
                Button("Cancel", action: dismiss).buttonStyle(.cbGhost)
            case .ready, .failed:
                Button("Cancel", action: close).buttonStyle(.cbGhost)
                Button(flow.phase == .ready ? String(localized: "Sign In with Browser") : String(localized: "Try Again")) {
                    flow.start(model: model)
                }
                .buttonStyle(.cbPrimary)
                .keyboardShortcut(.defaultAction)
            }
        }
        .onDisappear { if flow.isRunning { flow.cancel() } }
    }

    private func dismiss() {
        if flow.isRunning { flow.cancel() }
        close()
    }

    @ViewBuilder
    private var content: some View {
        switch flow.phase {
        case .ready:
            Text(flow.provider == .claude
                 ? "Crewbase runs “claude auth login” with a new, private config folder. Sign in with the account you want to add on the browser page that opens."
                 : "Crewbase runs “codex login” with a new, private CODEX_HOME folder. Sign in with the account you want to add on the browser page that opens.")
                .font(.system(size: 13)).foregroundStyle(Theme.text)
                .fixedSize(horizontal: false, vertical: true)
        case .running:
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    CBStatusDot(status: .working)
                    Text(flow.browserOpened || flow.openedURL ? "Finish signing in in your browser…" : "Waiting for the sign-in page…")
                        .font(.system(size: 13, weight: .medium))
                }
                if flow.pageURL != nil {
                    Button("Open Sign-In Page Again") { flow.openPage() }
                        .buttonStyle(CBLinkButtonStyle())
                }
                if let code = flow.deviceCode {
                    VStack(alignment: .leading, spacing: 4) {
                        CBSectionLabel(String(localized: "Code for the Sign-In Page"), narrow: true)
                        Text(code).font(.system(size: 20, weight: .semibold, design: .monospaced)).textSelection(.enabled)
                    }
                }
                if flow.wantsCode || flow.pageURL != nil {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(flow.wantsCode ? "Paste the code the sign-in page shows you:" : "If the page shows a code, paste it here:")
                            .font(.system(size: 12)).foregroundStyle(Theme.muted)
                        HStack(spacing: 8) {
                            CBTextField(placeholder: String(localized: "Authorization Code"), text: $flow.code,
                                        monospaced: true) { flow.submitCode() }
                            Button("Submit Code") { flow.submitCode() }
                                .buttonStyle(.cbSecondary)
                                .disabled(flow.code.trimmingCharacters(in: .whitespaces).isEmpty)
                        }
                    }
                }
                outputLog
            }
        case .verifying:
            HStack(spacing: 8) {
                CBStatusDot(status: .working)
                Text("Checking the new sign-in…").font(.system(size: 13))
            }
        case .done(let name):
            HStack(spacing: 8) {
                CBStatusDot(status: .done)
                Text("Added \(name).").font(.system(size: 13, weight: .medium))
            }
            Text("Pick it for an agent from the model menu in the chat header.")
                .font(.system(size: 12)).foregroundStyle(Theme.muted)
        case .failed(let reason):
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    CBStatusDot(status: .error)
                    Text("The account wasn't added.").font(.system(size: 13, weight: .medium))
                }
                Text(reason).font(.system(size: 12)).foregroundStyle(Theme.muted).textSelection(.enabled)
                outputLog
            }
        }
    }

    @ViewBuilder
    private var outputLog: some View {
        if !flow.lines.isEmpty {
            ScrollView {
                Text(flow.lines.suffix(8).joined(separator: "\n"))
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(Theme.faint)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
            }
            .frame(maxHeight: 90)
            .padding(10)
            .background(RoundedRectangle(cornerRadius: Theme.fieldRadius).fill(Theme.card))
            .overlay(RoundedRectangle(cornerRadius: Theme.fieldRadius).strokeBorder(Theme.line))
        }
    }
}
