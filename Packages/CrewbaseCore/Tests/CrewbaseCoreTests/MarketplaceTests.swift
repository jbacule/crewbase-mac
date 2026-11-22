import XCTest
@testable import CrewbaseCore

/// Phase 7: skill import and Create Skill, the agent catalog and the vault.
final class MarketplaceTests: XCTestCase {
    var tempDir: URL!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("crewbase-market-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tempDir)
    }

    private func makeDatabase() throws -> AppDatabase {
        try AppDatabase.inMemory(paths: AppPaths(supportDir: tempDir.appendingPathComponent("Support"),
                                                 workspaceRoot: tempDir.appendingPathComponent("Crewbase")))
    }

    // MARK: Skill import

    func testGitHubLinksBecomeRawSkillURLs() throws {
        let cases: [(String, String)] = [
            ("https://github.com/anthropics/skills/blob/main/skills/pdf/SKILL.md",
             "https://raw.githubusercontent.com/anthropics/skills/main/skills/pdf/SKILL.md"),
            ("https://github.com/anthropics/skills/tree/main/skills/pdf",
             "https://raw.githubusercontent.com/anthropics/skills/main/skills/pdf/SKILL.md"),
            ("https://github.com/anthropics/skills/tree/main/skills/pdf/",
             "https://raw.githubusercontent.com/anthropics/skills/main/skills/pdf/SKILL.md"),
            ("github.com/acme/tools/blob/v1.2/docs/review.md?plain=1#L3",
             "https://raw.githubusercontent.com/acme/tools/v1.2/docs/review.md"),
            ("https://raw.githubusercontent.com/acme/tools/main/skills/review",
             "https://raw.githubusercontent.com/acme/tools/main/skills/review/SKILL.md"),
            ("https://raw.githubusercontent.com/acme/tools/main/skills/review/SKILL.md",
             "https://raw.githubusercontent.com/acme/tools/main/skills/review/SKILL.md"),
            ("https://github.com/acme/one-skill", "https://raw.githubusercontent.com/acme/one-skill/HEAD/SKILL.md"),
        ]
        for (link, expected) in cases {
            XCTAssertEqual(try SkillImport.rawURL(from: link).absoluteString, expected, link)
        }
        for bad in ["https://gitlab.com/a/b/blob/main/SKILL.md", "http://github.com/a/b/blob/main/SKILL.md",
                    "https://github.com/a", "https://github.com/a/b/issues/1", "https://github.com/a/b/blob/main/../x.md",
                    "https://evilgithub.com/a/b/blob/main/SKILL.md"] {
            XCTAssertThrowsError(try SkillImport.rawURL(from: bad), bad)
        }
        XCTAssertTrue(SkillImport.looksLikeLink(" https://github.com/a/b "))
        XCTAssertFalse(SkillImport.looksLikeLink("code review"))
    }

    func testFrontMatterParsing() {
        let text = """
        ---
        name: pdf-tools
        description: "Extract text: from PDFs, \\"fast\\""
        license: MIT
        ---

        # PDF Tools

        Use pdftotext.
        """
        let parsed = SkillImport.parse(text)
        XCTAssertEqual(parsed.name, "pdf-tools")
        XCTAssertEqual(parsed.description, #"Extract text: from PDFs, "fast""#)
        XCTAssertEqual(parsed.body, "# PDF Tools\n\nUse pdftotext.")

        let folded = SkillImport.parse("---\r\nname: 'it''s'\r\ndescription: >\r\n  Two lines\r\n  joined\r\n---\r\nBody")
        XCTAssertEqual(folded.name, "it's")
        XCTAssertEqual(folded.description, "Two lines joined")
        XCTAssertEqual(folded.body, "Body")

        let bare = SkillImport.parse("# Review\nSteps", url: URL(string: "https://raw.githubusercontent.com/a/b/main/skills/review/SKILL.md"))
        XCTAssertEqual(bare.name, "review", "falls back to the folder name")
        XCTAssertEqual(bare.description, "")
        XCTAssertEqual(bare.body, "# Review\nSteps")
        XCTAssertEqual(SkillImport.parse("No heading").name, "Imported Skill")
    }

    func testFetchUsesTheRawURLAndReportsMissingFiles() async throws {
        let stub = StubTransport { request in
            request.url?.path.hasSuffix("/pdf/SKILL.md") == true
                ? (200, "---\nname: pdf\ndescription: PDFs\n---\nDo it.") : (404, "404: Not Found")
        }
        let (url, parsed) = try await SkillImport.fetch("https://github.com/anthropics/skills/tree/main/skills/pdf", transport: stub)
        XCTAssertEqual(url.host, "raw.githubusercontent.com")
        XCTAssertEqual(parsed, SkillImport.Parsed(name: "pdf", description: "PDFs", body: "Do it."))
        do {
            _ = try await SkillImport.fetch("https://github.com/anthropics/skills/tree/main/skills/nope", transport: stub)
            XCTFail("expected an error")
        } catch {
            XCTAssertTrue(error.localizedDescription.hasPrefix("No SKILL.md at https://raw.githubusercontent.com/"))
        }
    }

    func testCreateEditImportAndDeleteSkills() throws {
        let db = try makeDatabase()
        let mine = try db.createSkill(name: "Weekly Report", summary: " Sums up the week ", body: "# Weekly\nDo it.")
        XCTAssertEqual(mine.slug, "weekly-report")
        XCTAssertEqual(mine.summary, "Sums up the week")
        XCTAssertEqual(mine.source, .custom)
        XCTAssertEqual(try db.createSkill(name: "Weekly Report", summary: "", body: "").slug, "weekly-report-2")
        XCTAssertEqual(try db.createSkill(name: "Code Review", summary: "", body: "").slug, "code-review-2",
                       "catalog slugs stay free for the catalog skill")
        XCTAssertThrowsError(try db.createSkill(name: "  ", summary: "", body: ""))

        let imported = try db.importSkill(SkillImport.Parsed(name: "pdf", description: "PDFs", body: "Do it."))
        XCTAssertEqual(imported.source, .github)
        XCTAssertEqual(try db.importSkill(SkillImport.Parsed(name: "pdf", description: "PDFs", body: "Do it.")).id, imported.id,
                       "importing the same skill again keeps one copy")

        try db.updateSkill(id: mine.id, name: "Weekly Recap", summary: "New", body: "Body")
        let agent = try db.createAgent(name: "Writer")
        try db.setSkillAssigned(true, agentId: agent.id, skillId: mine.id)
        XCTAssertEqual(try db.assignedSkills(agentId: agent.id).map(\.name), ["Weekly Recap"])
        XCTAssertEqual(try db.skillAgentCounts()[mine.id], 1)
        // SKILL.md delivery uses the slug and the summary.
        XCTAssertTrue(SkillSync.fileContents(for: try db.assignedSkills(agentId: agent.id)[0])
            .hasPrefix("---\nname: weekly-report\ndescription: New\n---\n\nBody"))
        try db.deleteSkill(id: mine.id)
        XCTAssertTrue(try db.assignedSkills(agentId: agent.id).isEmpty)
    }

    // MARK: Agent catalog

    func testCatalogHasEightAgentsWithBundledSkills() {
        XCTAssertEqual(AgentCatalog.all.count, 8)
        XCTAssertEqual(AgentCatalog.featured.map(\.key), ["builder", "researcher", "reviewer", "planner"])
        XCTAssertEqual(Set(AgentCatalog.all.map(\.category)), Set([AgentCatalog.featuredCategory] + AgentCatalog.categories))
        for entry in AgentCatalog.all {
            XCTAssertEqual(entry.skillNames.count, entry.skills.count, "\(entry.key) uses only bundled skills")
        }
        XCTAssertEqual(SkillCatalog.all.count, 10)
    }

    func testAddingACatalogAgentCreatesItInTheSpaceWithItsSkills() throws {
        let db = try makeDatabase()
        let space = try db.createSpace(name: "Acme")
        let entry = try XCTUnwrap(AgentCatalog.entry(key: "researcher"))
        let agent = try db.addCatalogAgent(entry, provider: .claude, model: "claude-haiku-5-5", spaceId: space.id)
        XCTAssertEqual(agent.name, "Researcher")
        XCTAssertEqual(agent.spaceId, space.id)
        XCTAssertEqual(agent.avatar, "🔭")
        XCTAssertEqual(agent.title, entry.title)
        XCTAssertEqual(agent.summary, entry.summary)
        XCTAssertEqual(agent.instructions, entry.instructions)
        XCTAssertEqual(agent.model, "claude-haiku-5-5")
        XCTAssertTrue(agent.workspaceDir.hasPrefix(db.paths.spaceDir(slug: space.slug).path))
        XCTAssertEqual(Set(try db.assignedSkills(agentId: agent.id).map(\.slug)), ["research-brief", "self-check"])
        XCTAssertTrue(try db.assignedSkills(agentId: agent.id).allSatisfy { $0.source == .marketplace })

        // A second catalog agent reuses installed skills.
        let reviewer = try db.addCatalogAgent(try XCTUnwrap(AgentCatalog.entry(key: "reviewer")), provider: .claude,
                                              model: nil, spaceId: nil)
        XCTAssertNil(reviewer.spaceId)
        XCTAssertEqual(try db.skills().filter { $0.slug == "self-check" }.count, 1)
        XCTAssertEqual(try db.skillAgentCounts()[try db.skills().first { $0.slug == "self-check" }!.id], 2)
    }

    // MARK: Vault

    func testVaultEnvNamesAndStorage() throws {
        XCTAssertEqual(VaultItem.envName(for: "github token"), "CREWBASE_SECRET_GITHUB_TOKEN")
        XCTAssertEqual(VaultItem.envName(for: " Stripe-Key.v2 "), "CREWBASE_SECRET_STRIPE_KEY_V2")
        XCTAssertEqual(VaultItem.envName(for: "café"), "CREWBASE_SECRET_CAF_")

        let db = try makeDatabase()
        let secrets = MemorySecretStore()
        let item = try db.createVaultItem(name: "Stripe Key", kind: .apiKey, value: "  sk_test_1  ", secrets: secrets)
        XCTAssertEqual(secrets.secret(VaultItem.secretKey(id: item.id)), "sk_test_1", "values live only in the secret store")
        XCTAssertThrowsError(try db.createVaultItem(name: "stripe-key", kind: .token, value: "x", secrets: secrets)) {
            XCTAssertEqual($0 as? VaultError, .duplicate("CREWBASE_SECRET_STRIPE_KEY"))
        }
        XCTAssertThrowsError(try db.createVaultItem(name: "---", kind: .token, value: "x", secrets: secrets))
        XCTAssertThrowsError(try db.createVaultItem(name: "Empty", kind: .token, value: " ", secrets: secrets))
        let note = try db.createVaultItem(name: "Notes", kind: .note, value: " keep spacing\n", secrets: secrets)
        XCTAssertEqual(try db.vaultItems().map(\.name), ["Notes", "Stripe Key"])

        let values = db.vaultValues(secrets: secrets)
        let env = RunEnvironment.assemble(base: ["PATH": "/bin"], provider: .claude, account: nil, apiKey: nil,
                                          agentId: "A", vault: values)
        XCTAssertEqual(env["CREWBASE_SECRET_STRIPE_KEY"], "sk_test_1")
        XCTAssertEqual(env["CREWBASE_SECRET_NOTES"], " keep spacing\n")

        try db.deleteVaultItem(id: note.id, secrets: secrets)
        XCTAssertNil(secrets.secret(VaultItem.secretKey(id: note.id)))
        XCTAssertEqual(try db.vaultItems().count, 1)
    }

    func testAppCredentialsKeyIncludesTheSpace() throws {
        XCTAssertEqual(AppCredentials.key(app: .jira, spaceId: nil), "app.jira.global")
        XCTAssertEqual(AppCredentials.key(app: .jira, spaceId: "S1"), "app.jira.S1")
        let secrets = MemorySecretStore()
        try AppCredentials(["token": "a"]).save(secrets, app: .github, spaceId: nil)
        try AppCredentials(["token": "b"]).save(secrets, app: .github, spaceId: "S1")
        XCTAssertEqual(AppCredentials.load(secrets, app: .github, spaceId: nil)?["token"], "a")
        XCTAssertEqual(AppCredentials.load(secrets, app: .github, spaceId: "S1")?["token"], "b")
        try AppCredentials.remove(secrets, app: .github, spaceId: "S1")
        XCTAssertNil(AppCredentials.load(secrets, app: .github, spaceId: "S1"))
        XCTAssertEqual(try AppConnector.clean(.jira, ["site": " acme.atlassian.net/ ", "email": "e ", "token": " t"]).values,
                       ["site": "https://acme.atlassian.net", "email": "e", "token": "t"])
    }
}
