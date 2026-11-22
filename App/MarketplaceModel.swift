import AppKit
import CrewbaseCore
import Foundation

enum MarketplacePage: String, CaseIterable, Identifiable {
    case apps, agents, skills
    var id: String { rawValue }

    var title: String {
        switch self {
        case .apps: String(localized: "Apps")
        case .agents: String(localized: "Agents")
        case .skills: String(localized: "Skills")
        }
    }

    var symbol: String {
        switch self {
        case .apps: "square.grid.2x2"
        case .agents: "person.2"
        case .skills: "sparkles"
        }
    }
}

extension AppModel {
    // MARK: Observation

    func observeMarketplace(_ db: AppDatabase) {
        Task { [weak self] in
            do {
                for try await rows in db.observeAppConnections() { self?.appConnections = rows }
            } catch {
                log.error("App connection observation failed: \(error.localizedDescription, privacy: .public)")
            }
        }
        Task { [weak self] in
            do {
                for try await items in db.observeVaultItems() { self?.vaultItems = items }
            } catch {
                log.error("Vault observation failed: \(error.localizedDescription, privacy: .public)")
            }
        }
        Task { [weak self] in
            do {
                for try await counts in db.observeSkillAgentCounts() { self?.skillAgentCounts = counts }
            } catch {
                log.error("Skill count observation failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    func openMarketplace(_ page: MarketplacePage) {
        marketplacePage = page
        area = .marketplace
    }

    // MARK: Apps

    func connections(for app: AppID) -> [AppConnection] {
        appConnections.filter { $0.app == app }
            .sorted { ($0.spaceId == nil ? 0 : 1, space(id: $0.spaceId)?.name ?? "") < ($1.spaceId == nil ? 0 : 1, space(id: $1.spaceId)?.name ?? "") }
    }

    func connection(_ app: AppID, spaceId: String?) -> AppConnection? {
        appConnections.first { $0.app == app && $0.spaceId == spaceId }
    }

    /// "Global" or the space's name.
    func scopeName(_ spaceId: String?) -> String {
        guard let spaceId else { return String(localized: "Global") }
        return space(id: spaceId)?.name ?? String(localized: "Deleted Space")
    }

    /// "Global · jbacule", "Acme · acme-bot".
    func connectionLabel(_ connection: AppConnection) -> String {
        [scopeName(connection.spaceId), connection.account].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    /// Verifies pasted credentials, then saves them in the Keychain and the connection row.
    func connectApp(_ app: AppID, values: [String: String], spaceId: String?) async throws -> AppConnection {
        guard let db = database else { throw AppError.message(String(localized: "Crewbase's data isn't open.")) }
        let credentials = try AppConnector.clean(app, values)
        let account = try await AppConnector.verify(app, credentials: credentials)
        return try save(app, credentials: credentials, account: account, spaceId: spaceId, db: db)
    }

    /// Gmail: opens Google's consent page in the browser and waits for the loopback redirect.
    func signInGmail(clientId: String, clientSecret: String, spaceId: String?) async throws -> AppConnection {
        guard let db = database else { throw AppError.message(String(localized: "Crewbase's data isn't open.")) }
        let credentials = try await GmailOAuth.signIn(clientId: clientId, clientSecret: clientSecret) { url in
            await MainActor.run { _ = NSWorkspace.shared.open(url) }
        }
        return try save(.gmail, credentials: credentials, account: credentials["email"], spaceId: spaceId, db: db)
    }

    private func save(_ app: AppID, credentials: AppCredentials, account: String?, spaceId: String?,
                      db: AppDatabase) throws -> AppConnection {
        try credentials.save(secrets, app: app, spaceId: spaceId)
        if app == .gmail { KeychainGmailTokenCache().clear(GmailTokenScope.key(spaceId: spaceId)) }
        let connection = try db.saveAppConnection(app: app, spaceId: spaceId, account: account)
        log.info("App connected app=\(app.rawValue, privacy: .public) scope=\(spaceId ?? "global", privacy: .public)")
        return connection
    }

    func disconnectApp(_ connection: AppConnection) {
        do {
            try AppCredentials.remove(secrets, app: connection.app, spaceId: connection.spaceId)
            if connection.app == .gmail { KeychainGmailTokenCache().clear(GmailTokenScope.key(spaceId: connection.spaceId)) }
            try database?.deleteAppConnection(app: connection.app, spaceId: connection.spaceId)
            log.info("App disconnected app=\(connection.app.rawValue, privacy: .public) scope=\(connection.spaceId ?? "global", privacy: .public)")
        } catch {
            sendError = error.localizedDescription
        }
    }

    /// Removes the Keychain items of a deleted space's connections (its rows cascade with the space).
    func removeAppSecrets(_ connections: [AppConnection]) {
        for connection in connections {
            try? AppCredentials.remove(secrets, app: connection.app, spaceId: connection.spaceId)
            if connection.app == .gmail { KeychainGmailTokenCache().clear(GmailTokenScope.key(spaceId: connection.spaceId)) }
        }
    }

    func setGlobalFallback(off: Bool, app: AppID, space: Space) {
        do {
            try database?.setGlobalFallback(off: off, app: app, spaceId: space.id)
        } catch {
            sendError = error.localizedDescription
        }
    }

    // MARK: Agents catalog

    /// Adds a catalog agent to the space the agents list shows and opens its chat.
    @discardableResult
    func addCatalogAgent(_ entry: CatalogAgent) -> Agent? {
        guard let db = database else { return nil }
        do {
            let provider = providerSettings.defaultProvider
            let agent = try db.addCatalogAgent(entry, provider: provider, model: providerSettings.defaultModel(provider),
                                               spaceId: spaceFilter.spaceId)
            if spaceFilter == .personal, agent.spaceId != nil { spaceFilter = .all }
            selectedAgentId = agent.id
            selectedThreadByAgent[agent.id] = nil
            area = .agents
            composerFocusToken += 1
            if entry.isCoding {
                // A coding agent needs its project first (PRD 7.18).
                inspectorPage = .code
                inspectorOpen = true
            }
            log.info("Catalog agent added key=\(entry.key, privacy: .public) id=\(agent.id, privacy: .public)")
            return agent
        } catch {
            sendError = error.localizedDescription
            return nil
        }
    }

    /// Where Marketplace "Add" puts new agents.
    var catalogTargetName: String {
        space(id: spaceFilter.spaceId)?.name ?? String(localized: "Personal")
    }

    // MARK: Skills

    func installSkill(slug: String, assignTo agentId: String?) -> String? {
        guard let db = database else { return nil }
        do {
            guard let skill = try skills.first(where: { $0.slug == slug }) ?? db.installCatalogSkill(slug: slug) else {
                return String(localized: "That skill isn't in the catalog.")
            }
            if let agentId { try db.setSkillAssigned(true, agentId: agentId, skillId: skill.id) }
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    func createSkill(name: String, summary: String, body: String) -> Result<Skill, Error> {
        guard let db = database else { return .failure(AppError.message("No database")) }
        return Result { try db.createSkill(name: name, summary: summary, body: body) }
    }

    func updateSkill(id: String, name: String, summary: String, body: String) -> String? {
        do {
            try database?.updateSkill(id: id, name: name, summary: summary, body: body)
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    func deleteSkill(id: String) {
        do {
            try database?.deleteSkill(id: id)
        } catch {
            sendError = error.localizedDescription
        }
    }

    /// Fetches a SKILL.md from a GitHub link and adds it to Your Skills.
    func importSkill(link: String) async throws -> Skill {
        guard let db = database else { throw AppError.message("No database") }
        let (url, parsed) = try await SkillImport.fetch(link)
        let skill = try db.importSkill(parsed)
        log.info("Skill imported slug=\(skill.slug, privacy: .public) from=\(url.absoluteString, privacy: .public)")
        return skill
    }

    // MARK: Vault

    func createVaultItem(name: String, kind: VaultKind, value: String) -> String? {
        guard let db = database else { return nil }
        do {
            try db.createVaultItem(name: name, kind: kind, value: value, secrets: secrets)
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    func deleteVaultItem(_ item: VaultItem) {
        do {
            try database?.deleteVaultItem(id: item.id, secrets: secrets)
        } catch {
            sendError = error.localizedDescription
        }
    }
}
