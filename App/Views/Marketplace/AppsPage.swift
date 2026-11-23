import AppKit
import CrewbaseCore
import SwiftUI

/// Marketplace › Apps: Gmail, Google Chat, Slack, Jira, Notion and GitHub by category, each connected
/// Globally and/or per space. Gmail and Google Chat can hold several accounts per scope.
struct AppsPage: View {
    @Environment(AppModel.self) private var model
    @State private var search = ""

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                MarketplaceHeader(title: String(localized: "Apps"),
                                  subtitle: String(localized: "Connect the tools your agents work with. Tokens stay in your Mac's Keychain."))
                CBSearchField(placeholder: String(localized: "Search apps"), text: $search)
                ForEach(AppCatalog.categories, id: \.self) { category in
                    let apps = AppCatalog.apps(in: category).filter(matches)
                    if !apps.isEmpty {
                        VStack(alignment: .leading, spacing: 10) {
                            CBDivider()
                            HStack(spacing: 6) {
                                Text(category).font(.system(size: 15, weight: .semibold)).accessibilityAddTraits(.isHeader)
                                Text("\(apps.count)").font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.faint)
                            }
                            .padding(.top, 6)
                            LazyVGrid(columns: [GridItem(.flexible(), spacing: 18), GridItem(.flexible(), spacing: 18)],
                                      alignment: .leading, spacing: 4) {
                                ForEach(apps, id: \.id) { info in AppRow(app: info.id) }
                            }
                        }
                    }
                }
                if AppID.allCases.map(\.info).filter(matches).isEmpty {
                    BrandEmptyState(title: String(localized: "No Apps Match"), message: nil)
                }
            }
            .padding(.horizontal, 36)
            .padding(.vertical, 26)
            .frame(maxWidth: 980, alignment: .leading)
        }
    }

    private func matches(_ info: AppInfo) -> Bool {
        let q = search.trimmingCharacters(in: .whitespaces)
        return q.isEmpty || info.name.localizedCaseInsensitiveContains(q) || info.blurb.localizedCaseInsensitiveContains(q)
    }
}

private struct AppRow: View {
    @Environment(AppModel.self) private var model
    let app: AppID
    @State private var hovering = false

    var body: some View {
        let info = app.info
        let connections = model.connections(for: app)
        HStack(spacing: 12) {
            AppMark(app: app, size: 40)
            VStack(alignment: .leading, spacing: 2) {
                Text(info.name).font(.system(size: 14, weight: .semibold))
                Text(connections.isEmpty ? info.blurb : connections.map(model.connectionLabel).joined(separator: ", "))
                    .font(.system(size: 12.5))
                    .foregroundStyle(connections.isEmpty ? Theme.muted : Theme.accentText)
                    .lineLimit(1).truncationMode(.tail)
                    .help(connections.isEmpty ? info.blurb : connections.map(model.connectionLabel).joined(separator: "\n"))
            }
            Spacer(minLength: 8)
            if connections.isEmpty {
                Button(String(localized: "+ Connect")) { model.mainSheet = .connectApp(app, spaceId: nil) }
                    .buttonStyle(.cb(.secondary, .small))
                    .accessibilityLabel("Connect \(info.name)")
            } else {
                Button {
                    model.mainSheet = .connectApp(app, spaceId: nextScope(connections))
                } label: {
                    Image(systemName: "plus")
                }
                .buttonStyle(CBIconButtonStyle(size: 30))
                .help(app.allowsSeveralAccounts ? "Connect another \(info.name) account" : "Connect \(info.name) for another space")
                .accessibilityLabel(app.allowsSeveralAccounts ? "Connect Another \(info.name) Account"
                                                              : "Connect \(info.name) for Another Space")
                if connections.count == 1, let only = connections.first {
                    Button(String(localized: "Disconnect")) { model.mainSheet = .disconnectApp(only) }
                        .buttonStyle(.cb(.ghost, .small))
                        .accessibilityLabel("Disconnect \(info.name)")
                } else {
                    CBMenuButton(accessibilityLabel: String(localized: "Disconnect \(info.name)")) {
                        HStack(spacing: 5) {
                            Text("Disconnect")
                            Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
                        }
                        .font(.system(size: 13, weight: .medium))
                        .padding(.horizontal, 11)
                        .frame(height: 30)
                        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Theme.lineStrong))
                        .contentShape(Rectangle())
                    } menu: {
                        CBMenu(width: 240) {
                            CBMenuGroupLabel(String(localized: "Disconnect"))
                            ForEach(connections) { connection in
                                CBMenuRow(title: model.scopeName(connection.spaceId), subtitle: connection.account) {
                                    model.mainSheet = .disconnectApp(connection)
                                }
                            }
                        }
                    }
                }
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(hovering ? Theme.card : .clear))
        .onHover { hovering = $0 }
        .accessibilityElement(children: .contain)
    }

    /// The Connect sheet opens on the first scope without a connection. Apps with several accounts open
    /// on the space the sidebar shows (else Global), where another account can be added.
    private func nextScope(_ connections: [AppConnection]) -> String? {
        if app.allowsSeveralAccounts {
            if case .space(let id) = model.spaceFilter { return id }
            return nil
        }
        let used = Set(connections.map { $0.spaceId ?? "" })
        if !used.contains("") { return nil }
        if case .space(let id) = model.spaceFilter, !used.contains(id) { return id }
        return model.activeSpaces.first { !used.contains($0.id) }?.id
    }
}

// MARK: - Connect sheet

/// Setup help, the app's fields, "Connect For" (Global or a space), then a verification call. Gmail and
/// Google Chat sign in through the browser instead, and list the scope's accounts with their own
/// Disconnect.
struct ConnectAppSheet: View {
    @Environment(AppModel.self) private var model
    let app: AppID
    let close: () -> Void
    @State private var scope: String
    @State private var values: [String: String] = [:]
    @State private var working = false
    @State private var error: String?
    @State private var task: Task<Void, Never>?
    @State private var confirmDisconnect: String?

    init(app: AppID, spaceId: String?, close: @escaping () -> Void) {
        self.app = app
        self.close = close
        _scope = State(initialValue: spaceId ?? "")
    }

    var body: some View {
        let info = app.info
        let spaceId = scope.isEmpty ? nil : scope
        let existing = model.connections(app, spaceId: spaceId)
        CBSheetPanel(title: String(localized: "Connect \(info.name)"), width: 520, close: cancelAndClose) {
            HStack(spacing: 12) {
                AppMark(app: app, size: 36)
                VStack(alignment: .leading, spacing: 2) {
                    Text(info.name).font(.system(size: 14, weight: .semibold))
                    Text(info.blurb).font(.system(size: 12.5)).foregroundStyle(Theme.muted)
                }
            }
            VStack(alignment: .leading, spacing: 6) {
                Text(info.help).font(.system(size: 12.5)).foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
                Button(String(localized: "Open Setup Page")) {
                    if let url = URL(string: info.helpURL) { NSWorkspace.shared.open(url) }
                }
                .buttonStyle(CBLinkButtonStyle())
            }
            CBFieldLabel(title: String(localized: "Connect For")) {
                CBSelect(label: String(localized: "Connect For"), selection: $scope,
                         options: [("", String(localized: "Global (every space without its own)"))]
                            + model.activeSpaces.map { ($0.id, $0.name) })
            }
            ForEach(info.fields) { field in
                CBFieldLabel(title: field.label) {
                    CBTextField(placeholder: field.placeholder, text: binding(field.key), secure: field.secret,
                                monospaced: field.secret, onSubmit: submit)
                }
            }
            if app.allowsSeveralAccounts {
                if !existing.isEmpty {
                    CBFieldLabel(title: String(localized: "Connected Accounts")) {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(existing) { connection in accountRow(connection, isDefault: connection.id == existing.first?.id) }
                        }
                    }
                    Text("Signing in adds another account to \(model.scopeName(spaceId)). Choose an account that's already connected to sign it in again.")
                        .font(.system(size: 12)).foregroundStyle(Theme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else if let current = existing.first {
                Text("Replaces the current \(model.scopeName(spaceId)) connection (\(current.account ?? info.name)).")
                    .font(.system(size: 12)).foregroundStyle(Theme.waiting)
            }
            Text("Saved only in your Mac's Keychain. Agents get tools for: \(info.tools.joined(separator: ", ")).")
                .font(.system(size: 12)).foregroundStyle(Theme.faint)
                .fixedSize(horizontal: false, vertical: true)
            if let error {
                ErrorCard(title: String(localized: "Couldn't Connect \(info.name)"), message: error)
            }
        } footer: {
            if working, info.usesOAuth {
                Text("Waiting for Google in your browser…").font(.system(size: 12)).foregroundStyle(Theme.muted)
                Spacer()
            }
            Button("Cancel", action: cancelAndClose).buttonStyle(.cbGhost)
            Button(working ? (info.usesOAuth ? String(localized: "Signing In…") : String(localized: "Checking…"))
                   : (info.usesOAuth ? String(localized: "Sign In with Google") : String(localized: "Connect")),
                   action: submit)
                .buttonStyle(.cbPrimary)
                .disabled(working || !filled)
                .keyboardShortcut(.defaultAction)
        }
        .onAppear {
            prefill()
            #if DEBUG
            if let token = model.debugConnectToken {
                model.debugConnectToken = nil
                values = Self.debugValues(app, token: token)
                submit()
            }
            #endif
        }
        .onChange(of: scope) {
            confirmDisconnect = nil
            prefill()
        }
    }

    /// One connected account with its own Disconnect, confirmed in place.
    @ViewBuilder private func accountRow(_ connection: AppConnection, isDefault: Bool) -> some View {
        HStack(spacing: 8) {
            Text(connection.account ?? app.info.name).font(.system(size: 13))
            if isDefault {
                Text("Default").font(.system(size: 11, weight: .medium)).foregroundStyle(Theme.faint)
                    .help("Agents use this account unless they name another")
            }
            Spacer(minLength: 6)
            if confirmDisconnect == connection.id {
                Button("Cancel") { confirmDisconnect = nil }.buttonStyle(.cb(.ghost, .small))
                Button("Disconnect") {
                    model.disconnectApp(connection)
                    confirmDisconnect = nil
                }
                .buttonStyle(.cb(.danger, .small))
                .accessibilityLabel("Confirm Disconnect \(connection.account ?? app.info.name)")
            } else {
                Button(String(localized: "Disconnect")) { confirmDisconnect = connection.id }
                    .buttonStyle(.cb(.ghost, .small))
                    .accessibilityLabel("Disconnect \(connection.account ?? app.info.name)")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.card))
    }

    private var filled: Bool {
        app.info.fields.allSatisfy { !(values[$0.key] ?? "").trimmingCharacters(in: .whitespaces).isEmpty }
    }

    private func binding(_ key: String) -> Binding<String> {
        Binding(get: { values[key] ?? "" }, set: { values[key] = $0; error = nil })
    }

    /// Non-secret fields (site, email, client ID) come back from an existing connection. Google apps
    /// share one OAuth client, so its ID and secret come from any Google connection.
    private func prefill() {
        let spaceId = scope.isEmpty ? nil : scope
        if app.usesGoogleOAuth, let client = model.savedGoogleClient(preferring: spaceId) {
            if (values["clientId"] ?? "").isEmpty { values["clientId"] = client.id }
            if (values["clientSecret"] ?? "").isEmpty { values["clientSecret"] = client.secret }
            return
        }
        guard let connection = model.connection(app, spaceId: spaceId),
              let saved = AppCredentials.load(model.secrets, connection: connection) else { return }
        for field in app.info.fields where !field.secret && (values[field.key] ?? "").isEmpty {
            values[field.key] = saved[field.key]
        }
    }

    private func submit() {
        guard filled, !working else { return }
        working = true
        error = nil
        let spaceId = scope.isEmpty ? nil : scope
        let snapshot = values
        task = Task {
            do {
                if app.info.usesOAuth {
                    _ = try await model.signInGoogle(app, clientId: snapshot["clientId"] ?? "",
                                                     clientSecret: snapshot["clientSecret"] ?? "", spaceId: spaceId)
                } else {
                    _ = try await model.connectApp(app, values: snapshot, spaceId: spaceId)
                }
                working = false
                close()
            } catch is CancellationError {
                working = false
            } catch {
                working = false
                self.error = error.localizedDescription
                log.info("Connect \(app.rawValue, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    private func cancelAndClose() {
        task?.cancel()
        close()
    }

    #if DEBUG
    /// Debug automation: fill the fields and submit as if typed.
    static func debugValues(_ app: AppID, token: String) -> [String: String] {
        switch app {
        case .jira: ["site": "https://example-team.atlassian.net", "email": "someone@example.com", "token": token]
        case .gmail, .googleChat: ["clientId": "example.apps.googleusercontent.com", "clientSecret": token]
        default: ["token": token]
        }
    }
    #endif
}

struct DisconnectAppSheet: View {
    @Environment(AppModel.self) private var model
    let connection: AppConnection
    let close: () -> Void

    var body: some View {
        let name = connection.app.info.name
        let others = model.connections(connection.app, spaceId: connection.spaceId).filter { $0.id != connection.id }
        CBSheetPanel(title: String(localized: "Disconnect \(name)"), width: 440, close: close) {
            Text("Disconnect \(name) (\(model.connectionLabel(connection)))?").font(.system(size: 14, weight: .medium))
            Text(!others.isEmpty
                 ? String(localized: "Agents keep the \(name) tools with the other \(model.scopeName(connection.spaceId)) accounts (\(others.compactMap(\.account).joined(separator: ", "))). The saved credentials for this account are removed from your Keychain.")
                 : connection.isGlobal
                 ? String(localized: "Agents lose the \(name) tools, except in spaces with their own \(name) connection. The saved credentials are removed from your Keychain.")
                 : String(localized: "Agents in \(model.scopeName(connection.spaceId)) fall back to the Global \(name) connection if there is one and fallback is on. The saved credentials are removed from your Keychain."))
                .font(.system(size: 12.5)).foregroundStyle(Theme.muted)
                .fixedSize(horizontal: false, vertical: true)
        } footer: {
            Button("Cancel", action: close).buttonStyle(.cbGhost)
            Button("Disconnect") {
                model.disconnectApp(connection)
                close()
            }
            .buttonStyle(.cbDanger)
        }
    }
}
