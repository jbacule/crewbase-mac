import CrewbaseCore
import SwiftUI

/// Settings › Vault (PRD 7.11): named secrets every run gets as CREWBASE_SECRET_<NAME>. Values live only
/// in the Keychain; this page never shows them.
struct VaultSettingsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        SettingsPage(title: String(localized: "Vault"),
                     subtitle: String(localized: "Secrets your agents can use in scripts and commands. Every run gets each item as an environment variable.")) {
            HStack {
                CBSectionLabel(String(localized: "Items"))
                Spacer()
                Button {
                    model.settingsSheet = .newVaultItem
                } label: {
                    Label("New Item", systemImage: "plus")
                }
                .buttonStyle(.cb(.primary, .small))
            }
            if model.vaultItems.isEmpty {
                CBCard {
                    BrandEmptyState(title: String(localized: "No Vault Items"),
                                    message: String(localized: "Add an API key or token, and agents read it from CREWBASE_SECRET_<NAME> instead of you pasting it into chat."),
                                    markSize: 44)
                        .padding(.horizontal, 16)
                }
            } else {
                CBCard {
                    HStack {
                        Text("Name").frame(maxWidth: .infinity, alignment: .leading)
                        Text("Type").frame(width: 80, alignment: .leading)
                        Text("Environment Variable").frame(width: 250, alignment: .leading)
                        Spacer().frame(width: 28)
                    }
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(Theme.faint)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    ForEach(model.vaultItems) { item in
                        CBDivider()
                        VaultRow(item: item)
                    }
                }
            }
            Text("Values are saved only in your Mac's Keychain and are never shown again. Agents see them only inside their runs; avoid asking an agent to print them.")
                .font(.system(size: 12)).foregroundStyle(Theme.faint)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct VaultRow: View {
    @Environment(AppModel.self) private var model
    let item: VaultItem

    var body: some View {
        HStack {
            HStack(spacing: 9) {
                Image(systemName: item.kind == .note ? "note.text" : "key.fill")
                    .font(.system(size: 12)).foregroundStyle(Theme.accentText).frame(width: 18)
                Text(item.name).font(.system(size: 13.5, weight: .medium)).lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            CBBadge(text: item.kind.label).frame(width: 80, alignment: .leading)
            Text(item.envName).font(.system(size: 12, design: .monospaced)).foregroundStyle(Theme.muted)
                .lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                .frame(width: 250, alignment: .leading)
            Button {
                model.settingsSheet = .deleteVaultItem(item)
            } label: {
                Image(systemName: "trash")
            }
            .buttonStyle(CBIconButtonStyle(size: 28))
            .accessibilityLabel("Delete \(item.name)")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
        .accessibilityElement(children: .contain)
    }
}

struct NewVaultItemSheet: View {
    @Environment(AppModel.self) private var model
    let close: () -> Void
    @State private var name = ""
    @State private var kind: VaultKind = .apiKey
    @State private var value = ""
    @State private var error: String?

    var body: some View {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        CBSheetPanel(title: String(localized: "New Vault Item"), width: 480, close: close) {
            CBFieldLabel(title: String(localized: "Name")) {
                CBTextField(placeholder: String(localized: "e.g. Stripe Key"), text: $name)
            }
            CBFieldLabel(title: String(localized: "Type")) {
                CBSegmented(selection: $kind, options: VaultKind.allCases.map { ($0, $0.label) })
            }
            CBFieldLabel(title: String(localized: "Value")) {
                if kind == .note {
                    CBTextEditor(placeholder: String(localized: "Private text, e.g. a service account JSON"), text: $value,
                                 minHeight: 90, maxHeight: 180, monospaced: true)
                } else {
                    CBTextField(placeholder: String(localized: "Paste the secret"), text: $value, secure: true, monospaced: true)
                }
            }
            HStack(spacing: 6) {
                Text("Runs get it as").font(.system(size: 12)).foregroundStyle(Theme.faint)
                Text(trimmed.isEmpty ? "CREWBASE_SECRET_…" : VaultItem.envName(for: trimmed))
                    .font(.system(size: 12, design: .monospaced)).foregroundStyle(Theme.accentText)
            }
            if let error { Text(error).font(.system(size: 12)).foregroundStyle(Theme.error) }
        } footer: {
            Button("Cancel", action: close).buttonStyle(.cbGhost)
            Button("Save Item") {
                error = model.createVaultItem(name: name, kind: kind, value: value)
                if error == nil { close() }
            }
            .buttonStyle(.cbPrimary)
            .disabled(trimmed.isEmpty || value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            .keyboardShortcut(.defaultAction)
        }
    }
}

struct DeleteVaultItemSheet: View {
    @Environment(AppModel.self) private var model
    let item: VaultItem
    let close: () -> Void

    var body: some View {
        CBSheetPanel(title: String(localized: "Delete Vault Item"), width: 440, close: close) {
            Text("Delete \(item.name)?").font(.system(size: 14, weight: .medium))
            Text("Its value is removed from your Keychain, and runs no longer get \(item.envName). This can't be undone.")
                .font(.system(size: 12.5)).foregroundStyle(Theme.muted)
                .fixedSize(horizontal: false, vertical: true)
        } footer: {
            Button("Cancel", action: close).buttonStyle(.cbGhost)
            Button("Delete Item") {
                model.deleteVaultItem(item)
                close()
            }
            .buttonStyle(.cbDanger)
        }
    }
}
