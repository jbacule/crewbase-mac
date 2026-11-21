import CrewbaseCore
import SwiftUI

/// Add Account: signs a new account in through the CLI with its own config folder. The CLI either opens
/// the browser itself or prints a page address and waits for a pasted code; both are handled.
struct AddAccountSheet: View {
    @Environment(AppModel.self) private var model
    @Bindable var flow: SignInFlow
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 10) {
                Image(systemName: flow.provider.symbol)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Theme.accentText)
                    .frame(width: 34, height: 34)
                    .background(RoundedRectangle(cornerRadius: 10).fill(Theme.cardRaised))
                VStack(alignment: .leading, spacing: 2) {
                    Text("Add \(flow.provider.info.name) Account").font(.system(size: 15, weight: .semibold))
                    Text("Your existing sign-in on this Mac stays as it is.")
                        .font(.system(size: 11)).foregroundStyle(Theme.muted)
                }
            }

            content

            HStack {
                Spacer()
                switch flow.phase {
                case .done:
                    Button("Done") { close() }.keyboardShortcut(.defaultAction)
                case .running, .verifying:
                    Button("Cancel") {
                        flow.cancel()
                        close()
                    }
                    .keyboardShortcut(.cancelAction)
                case .ready, .failed:
                    Button("Cancel") { close() }.keyboardShortcut(.cancelAction)
                    Button(flow.phase == .ready ? String(localized: "Sign In with Browser") : String(localized: "Try Again")) {
                        flow.start(model: model)
                    }
                    .keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(20)
        .frame(width: 480)
        .onDisappear { if flow.isRunning { flow.cancel() } }
    }

    @ViewBuilder
    private var content: some View {
        switch flow.phase {
        case .ready:
            Text(flow.provider == .claude
                 ? "Crewbase runs “claude auth login” with a new, private config folder. Sign in with the account you want to add in the browser page that opens."
                 : "Crewbase runs “codex login” with a new, private CODEX_HOME folder. Sign in with the account you want to add in the browser page that opens.")
                .font(.system(size: 12)).foregroundStyle(Theme.muted)
                .fixedSize(horizontal: false, vertical: true)
        case .running:
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(flow.browserOpened || flow.openedURL ? "Finish signing in in your browser…" : "Waiting for the sign-in page…")
                        .font(.system(size: 12, weight: .medium))
                }
                if flow.pageURL != nil {
                    Button("Open Sign-In Page Again") { flow.openPage() }
                        .buttonStyle(.link)
                }
                if let code = flow.deviceCode {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Enter this code on the sign-in page").font(.system(size: 11)).foregroundStyle(Theme.muted)
                        Text(code).font(.system(size: 20, weight: .semibold, design: .monospaced)).textSelection(.enabled)
                    }
                }
                if flow.wantsCode || flow.pageURL != nil {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(flow.wantsCode ? "Paste the code the sign-in page shows you:" : "If the page shows a code, paste it here:")
                            .font(.system(size: 11)).foregroundStyle(Theme.muted)
                        HStack {
                            TextField("Authorization Code", text: $flow.code)
                                .textFieldStyle(.roundedBorder)
                                .onSubmit { flow.submitCode() }
                            Button("Submit Code") { flow.submitCode() }
                                .disabled(flow.code.trimmingCharacters(in: .whitespaces).isEmpty)
                        }
                    }
                }
                outputLog
            }
        case .verifying:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Checking the new sign-in…").font(.system(size: 12))
            }
        case .done(let name):
            Label("Added \(name).", systemImage: "checkmark.circle.fill")
                .foregroundStyle(Theme.success)
                .font(.system(size: 13, weight: .medium))
            Text("Pick it for an agent from the model menu in the chat header.")
                .font(.system(size: 11)).foregroundStyle(Theme.muted)
        case .failed(let reason):
            VStack(alignment: .leading, spacing: 8) {
                Label("The account wasn't added.", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(Theme.error)
                    .font(.system(size: 13, weight: .medium))
                Text(reason).font(.system(size: 11)).foregroundStyle(Theme.muted).textSelection(.enabled)
                outputLog
            }
        }
    }

    @ViewBuilder
    private var outputLog: some View {
        if !flow.lines.isEmpty {
            ScrollView {
                Text(flow.lines.suffix(8).joined(separator: "\n"))
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(Theme.faint)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
            }
            .frame(maxHeight: 90)
            .padding(8)
            .background(RoundedRectangle(cornerRadius: 8).fill(Theme.cardRaised))
        }
    }
}
