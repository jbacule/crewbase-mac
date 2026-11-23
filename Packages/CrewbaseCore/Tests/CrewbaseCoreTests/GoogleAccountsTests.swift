import GRDB
import XCTest
@testable import CrewbaseCore

/// Several Gmail (and Google Chat) accounts per scope, and the Google Chat client. No network: every
/// request goes to a `StubTransport`.
final class GoogleAccountsTests: XCTestCase {
    var tempDir: URL!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("crewbase-google-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tempDir)
    }

    private func makeDatabase() throws -> AppDatabase {
        try AppDatabase.inMemory(paths: AppPaths(supportDir: tempDir.appendingPathComponent("Support"),
                                                 workspaceRoot: tempDir.appendingPathComponent("Crewbase")))
    }

    private func c(_ app: AppID, _ space: String?, _ account: String, at time: Int64) -> AppConnection {
        AppConnection(app: app, spaceId: space, account: account, connectedAt: time)
    }

    /// Credentials with a valid access token, so no refresh happens and the token names the account.
    private func google(_ token: String) -> AppCredentials {
        AppCredentials(["clientId": "id", "clientSecret": "s", "refreshToken": "r", "accessToken": token,
                        "expiresAt": String(nowMillis() + 3_600_000), "baseURL": "http://127.0.0.1:1"])
    }

    // MARK: Resolution

    func testResolveAllKeepsEveryAccountAndSpaceOverridesGlobal() {
        let all = [c(.gmail, nil, "joshuebacule12@gmail.com", at: 1), c(.gmail, nil, "baculejosh@gmail.com", at: 2),
                   c(.gmail, "V", "support@veritrustglobal.com", at: 4), c(.gmail, "V", "joshue.bacule@veritrustglobal.com", at: 3),
                   c(.gmail, "G", "josh@globalultrasoundinstitute.com", at: 5), c(.googleChat, "G", "josh@globalultrasoundinstitute.com", at: 6),
                   c(.github, nil, "me", at: 7)]
        let personal = AppResolution.resolveAll(all, spaceId: nil)
        XCTAssertEqual(personal[.gmail]?.map(\.account), ["joshuebacule12@gmail.com", "baculejosh@gmail.com"])
        XCTAssertNil(personal[.googleChat], "Personal never sees a space's Chat")

        let veritrust = AppResolution.resolveAll(all, spaceId: "V")
        XCTAssertEqual(veritrust[.gmail]?.map(\.account), ["joshue.bacule@veritrustglobal.com", "support@veritrustglobal.com"],
                       "the space's own accounts, oldest first, replace Global's")
        XCTAssertEqual(veritrust[.github]?.map(\.account), ["me"])
        XCTAssertEqual(AppResolution.resolve(all, spaceId: "V")[.gmail]?.account, "joshue.bacule@veritrustglobal.com",
                       "resolve gives the default (first) account")

        let other = AppResolution.resolveAll(all, spaceId: "X")
        XCTAssertEqual(other[.gmail]?.count, 2, "a space without its own Gmail falls back to both Global accounts")
        XCTAssertNil(AppResolution.resolveAll(all, spaceId: "X", fallbackOff: ["gmail"])[.gmail],
                     "Only Use This Space's Connection still turns Global off")
        XCTAssertEqual(AppResolution.resolveAll(all, spaceId: "V", fallbackOff: ["gmail"])[.gmail]?.count, 2)

        XCTAssertEqual(AppResolution.promptLines(AppResolution.resolveAll(all, spaceId: "G")),
                       ["Gmail (josh@globalultrasoundinstitute.com)", "Google Chat (josh@globalultrasoundinstitute.com)", "GitHub (me)"])
        XCTAssertEqual(AppResolution.promptLines(personal),
                       ["Gmail (joshuebacule12@gmail.com, baculejosh@gmail.com)", "GitHub (me)"])
    }

    func testPickChoosesTheAccountCaseInsensitivelyAndRejectsUnknownOnes() throws {
        let list = [c(.gmail, nil, "a@x.com", at: 1), c(.gmail, nil, "b@x.com", at: 2)]
        XCTAssertEqual(try AppResolution.pick(list, account: nil)?.account, "a@x.com")
        XCTAssertEqual(try AppResolution.pick(list, account: " ")?.account, "a@x.com")
        XCTAssertEqual(try AppResolution.pick(list, account: "B@X.com")?.account, "b@x.com")
        XCTAssertThrowsError(try AppResolution.pick(list, account: "c@x.com")) { error in
            XCTAssertTrue(error.localizedDescription.contains("a@x.com, b@x.com"))
        }
    }

    func testConnectionListSortsGlobalFirstThenSpacesThenOldest() {
        let names = ["V": "Veritrust", "G": "GUSI", "A": "acme"]
        let scopeName = { (id: String?) in id.map { names[$0] ?? "Deleted Space" } ?? "Global" }
        let all = [c(.github, "V", "v", at: 5), c(.github, "G", "g", at: 1), c(.github, nil, "me", at: 9),
                   c(.gmail, "V", "support@veritrustglobal.com", at: 4), c(.gmail, "V", "joshue.bacule@veritrustglobal.com", at: 3),
                   c(.gmail, "A", "a@acme.test", at: 2)]
        XCTAssertEqual(AppConnectionList.sorted(all, scopeName: scopeName).map(\.account),
                       ["me", "a@acme.test", "g", "joshue.bacule@veritrustglobal.com", "support@veritrustglobal.com", "v"],
                       "Global first, spaces by name (case-insensitive), oldest first within a scope")
        XCTAssertEqual(AppConnectionList.scopes(all.filter { $0.app == .github }, scopeName: scopeName), ["Global", "GUSI", "Veritrust"])
        XCTAssertEqual(AppConnectionList.scopes(all.filter { $0.app == .gmail }, scopeName: scopeName), ["acme", "Veritrust"],
                       "each scope once, even with several accounts in it")
        XCTAssertEqual(AppConnectionList.scopes([], scopeName: scopeName), [])
    }

    // MARK: Migration and store

    func testMigrationAllowsSeveralAccountsOnlyForGmailAndChat() throws {
        let db = try makeDatabase()
        let space = try db.createSpace(name: "Veritrust")
        let first = try db.saveAppConnection(app: .gmail, spaceId: nil, account: "joshuebacule12@gmail.com")
        try db.saveAppConnection(app: .gmail, spaceId: nil, account: "baculejosh@gmail.com")
        let again = try db.saveAppConnection(app: .gmail, spaceId: nil, account: "JoshueBacule12@gmail.com")
        XCTAssertEqual(again.id, first.id, "the same account (any case) replaces its row and keeps its id")
        try db.saveAppConnection(app: .gmail, spaceId: space.id, account: "joshue.bacule@veritrustglobal.com")
        try db.saveAppConnection(app: .gmail, spaceId: space.id, account: "support@veritrustglobal.com")
        try db.saveAppConnection(app: .googleChat, spaceId: space.id, account: "a@veritrustglobal.com")
        try db.saveAppConnection(app: .googleChat, spaceId: space.id, account: "b@veritrustglobal.com")
        try db.saveAppConnection(app: .github, spaceId: nil, account: "first")
        try db.saveAppConnection(app: .github, spaceId: nil, account: "second")
        let rows = try db.appConnections()
        XCTAssertEqual(rows.filter { $0.app == .gmail }.count, 4)
        XCTAssertEqual(rows.filter { $0.app == .googleChat }.count, 2)
        XCTAssertEqual(rows.filter { $0.app == .github }.map(\.account), ["second"], "other apps stay one per scope")

        // The indexes hold for raw inserts too.
        XCTAssertThrowsError(try db.writer.write { try AppConnection(app: .github, spaceId: nil, account: "x").insert($0) })
        XCTAssertThrowsError(try db.writer.write {
            try AppConnection(app: .gmail, spaceId: nil, account: "BACULEJOSH@gmail.com").insert($0)
        })
        XCTAssertNoThrow(try db.writer.write { try AppConnection(app: .gmail, spaceId: nil, account: "third@gmail.com").insert($0) })
        try db.writer.read { db in
            let indexes = try String.fetchAll(db, sql: "SELECT name FROM sqlite_master WHERE type = 'index' AND tbl_name = 'appConnection'")
            XCTAssertTrue(indexes.contains("appConnection_on_app_space"))
            XCTAssertTrue(indexes.contains("appConnection_on_app_space_account"))
        }

        try db.deleteAppConnection(id: first.id)
        XCTAssertEqual(try db.appConnections().filter { $0.app == .gmail && $0.isGlobal }.map(\.account),
                       ["baculejosh@gmail.com", "third@gmail.com"], "disconnecting one account keeps the others")
        XCTAssertEqual(AppID.severalAccounts.map(\.rawValue).sorted(), ["gcal", "gchat", "gmail"],
                       "matches the migration's partial indexes")
    }

    func testMigrationKeepsExistingRowsFromBeforeSeveralAccounts() throws {
        let url = tempDir.appendingPathComponent("old.sqlite")
        let queue = try DatabaseQueue(path: url.path)
        let migrator = AppDatabase.migrator
        try migrator.migrate(queue, upTo: "v12-coding")
        try queue.write { db in
            try db.execute(sql: "INSERT INTO appConnection (id, app, spaceId, account, connectedAt) VALUES ('old', 'gmail', NULL, 'a@x.com', 1)")
        }
        try migrator.migrate(queue)
        try queue.write { db in
            XCTAssertEqual(try AppConnection.fetchAll(db).map(\.id), ["old"])
            try AppConnection(app: .gmail, spaceId: nil, account: "b@x.com").insert(db)
            XCTAssertEqual(try AppConnection.fetchCount(db), 2)
        }
    }

    // MARK: Keychain

    func testCredentialsAreKeyedPerConnectionAndReadTheLegacyKey() throws {
        let secrets = MemorySecretStore()
        let legacy = AppConnection(app: .gmail, spaceId: nil, account: "a@x.com")
        try google("A").save(secrets, app: .gmail, spaceId: nil)  // saved before several accounts
        XCTAssertEqual(AppCredentials.load(secrets, connection: legacy)?["accessToken"], "A", "old items still work")
        XCTAssertTrue(AppCredentials.usesLegacyKey(secrets, connection: legacy))

        let second = AppConnection(app: .gmail, spaceId: nil, account: "b@x.com")
        try google("B").save(secrets, connection: second, legacyOwner: false)
        XCTAssertEqual(AppCredentials.key(second), "app.gmail.global.\(second.id)")
        XCTAssertEqual(AppCredentials.load(secrets, connection: second)?["accessToken"], "B")
        try AppCredentials.remove(secrets, connection: second)
        XCTAssertNil(secrets.secret(AppCredentials.key(second)))
        XCTAssertEqual(AppCredentials.load(secrets, connection: legacy)?["accessToken"], "A",
                       "removing another account leaves the legacy item alone")

        // Reconnecting the legacy account moves it to its own key.
        try google("A2").save(secrets, connection: legacy, legacyOwner: true)
        XCTAssertNil(secrets.secret(AppCredentials.key(app: .gmail, spaceId: nil)))
        XCTAssertEqual(AppCredentials.load(secrets, connection: legacy)?["accessToken"], "A2")
        try AppCredentials.remove(secrets, connection: legacy)
        XCTAssertNil(AppCredentials.load(secrets, connection: legacy))

        XCTAssertNotEqual(GmailTokenScope.key(legacy), GmailTokenScope.key(second), "one token cache entry per account")
    }

    // MARK: Tools

    func testGmailToolsTakeAnAccountWhenThereAreSeveral() async throws {
        let db = try makeDatabase()
        let space = try db.createSpace(name: "Veritrust")
        let agent = try db.createAgent(name: "Ops", spaceId: space.id)
        let secrets = MemorySecretStore()
        let stub = StubTransport { request in
            if request.url!.path == "/gmail/v1/users/me/messages" { return (200, ["messages": []]) }
            return (404, [:])
        }
        let tools = AppTools(database: db, secrets: secrets, agentId: agent.id, transport: stub)

        let main = try db.saveAppConnection(app: .gmail, spaceId: space.id, account: "joshue.bacule@veritrustglobal.com")
        try google("main-token").save(secrets, connection: main, legacyOwner: false)
        let one = try XCTUnwrap(tools.tools().first { $0.name == "gmail_search" })
        XCTAssertFalse(one.parameters.contains { $0.name == "account" }, "one account behaves as before")
        var reply = await tools.call("gmail_search", arguments: ["query": "is:unread"])
        XCTAssertEqual(reply.text, "No messages.", "no Account line with one account")

        try await Task.sleep(for: .milliseconds(2))
        let support = try db.saveAppConnection(app: .gmail, spaceId: space.id, account: "support@veritrustglobal.com")
        try google("support-token").save(secrets, connection: support, legacyOwner: false)
        let specs = tools.tools().filter { $0.name.hasPrefix("gmail_") }
        XCTAssertEqual(specs.map(\.name), AppID.gmail.info.tools)
        for spec in specs {
            let account = try XCTUnwrap(spec.parameters.first { $0.name == "account" })
            XCTAssertFalse(account.required)
            XCTAssertTrue(spec.description.contains("joshue.bacule@veritrustglobal.com, support@veritrustglobal.com"))
        }

        reply = await tools.call("gmail_search", arguments: ["query": "is:unread", "account": "Support@VeritrustGlobal.com"])
        XCTAssertFalse(reply.isError, reply.text)
        XCTAssertEqual(stub.last?.value(forHTTPHeaderField: "Authorization"), "Bearer support-token")
        XCTAssertTrue(reply.text.hasPrefix("Account: support@veritrustglobal.com"))

        reply = await tools.call("gmail_search", arguments: ["query": "x"])
        XCTAssertEqual(stub.last?.value(forHTTPHeaderField: "Authorization"), "Bearer main-token", "the default is the oldest")

        let before = stub.requests.count
        reply = await tools.call("gmail_search", arguments: ["query": "x", "account": "someone@else.com"])
        XCTAssertTrue(reply.isError)
        XCTAssertEqual(stub.requests.count, before, "an unknown account sends nothing")

        // A row whose Keychain item is gone is not offered.
        try AppCredentials.remove(secrets, connection: support)
        XCTAssertFalse(try XCTUnwrap(tools.tools().first { $0.name == "gmail_search" }).parameters.contains { $0.name == "account" })
    }

    // MARK: Google Chat

    func testGoogleChatSignInAsksForChatScopesAndTheAccountChooser() throws {
        let url = try XCTUnwrap(GmailOAuth.authorizationURL(clientId: "id", redirectURI: "http://127.0.0.1:5", state: "s",
                                                            pkce: .init(verifier: String(repeating: "a", count: 43)),
                                                            scopes: AppID.googleChat.googleScopes))
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let scope = try XCTUnwrap(items.first { $0.name == "scope" }?.value)
        XCTAssertEqual(scope.split(separator: " ").map(String.init), [
            "https://www.googleapis.com/auth/chat.spaces.readonly",
            "https://www.googleapis.com/auth/chat.messages.readonly",
            "https://www.googleapis.com/auth/userinfo.email",
        ])
        XCTAssertFalse(scope.contains("chat.messages.create"), "read-only")
        XCTAssertEqual(items.first { $0.name == "prompt" }?.value, "select_account consent")
        XCTAssertTrue(AppID.googleChat.info.usesOAuth)
        XCTAssertEqual(AppID.googleChat.info.category, "Productivity")
        XCTAssertEqual(AppTools.specs(for: .googleChat).map(\.name), AppID.googleChat.info.tools)
        XCTAssertEqual(AppCatalog.app(forTool: "gchat_read_space"), .googleChat)
    }

    func testGoogleChatRefreshListAndRead() async throws {
        let stub = StubTransport { request in
            switch request.url!.path {
            case "/token": return (200, ["access_token": "fresh", "expires_in": 3600])
            case "/v1/spaces":
                return (200, ["spaces": [["name": "spaces/AAA1", "displayName": "GUSI Team", "spaceType": "SPACE"],
                                         ["name": "spaces/DM2", "spaceType": "DIRECT_MESSAGE"]]])
            case "/v1/spaces/AAA1/messages":
                // Newest first, as asked with orderBy createTime desc.
                return (200, ["messages": [
                    ["name": "spaces/AAA1/messages/2", "createTime": "2026-11-23T10:05:00Z", "text": "Second\nline",
                     "sender": ["name": "users/2", "displayName": "Dana"]],
                    ["name": "spaces/AAA1/messages/1", "createTime": "2026-11-23T10:00:00Z", "text": "First",
                     "sender": ["name": "users/1"], "thread": ["name": "spaces/AAA1/threads/t1"]],
                ]])
            default: return (404, ["error": ["message": "nope"]])
            }
        }
        let credentials = AppCredentials(["clientId": "id", "clientSecret": "s", "refreshToken": "r", "accessToken": "old",
                                          "expiresAt": "0", "tokenURL": "http://127.0.0.1:1/token", "baseURL": "http://127.0.0.1:2"])
        let cache = MemoryGmailTokenCache()
        let chat = GoogleChatClient(credentials: credentials, transport: stub, tokenCache: cache, cacheScope: "gchat.G.c1")

        let spaces = try await chat.listSpaces(limit: 5000)
        XCTAssertEqual(spaces, "spaces/AAA1 | GUSI Team | SPACE\nspaces/DM2 | Direct message | DIRECT_MESSAGE")
        XCTAssertEqual(stub.requests.first?.url?.absoluteString, "http://127.0.0.1:1/token", "refreshes the expired token first")
        XCTAssertEqual(stub.requests.first?.formBody["grant_type"], "refresh_token")
        XCTAssertEqual(cache.token(for: "gchat.G.c1")?.accessToken, "fresh")
        let list = try XCTUnwrap(stub.requests.last)
        XCTAssertEqual(list.httpMethod, "GET")
        XCTAssertEqual(list.url?.host, "127.0.0.1")
        XCTAssertEqual(list.query["pageSize"], ["1000"], "clamped to the API maximum")
        XCTAssertEqual(list.value(forHTTPHeaderField: "Authorization"), "Bearer fresh")

        let messages = try await chat.readSpace("AAA1", limit: 2)
        XCTAssertEqual(messages, """
            2026-11-23T10:00:00Z | users/1 [spaces/AAA1/threads/t1] | First
            2026-11-23T10:05:00Z | Dana | Second line
            """, "oldest first")
        let read = try XCTUnwrap(stub.last)
        XCTAssertEqual(read.url?.path, "/v1/spaces/AAA1/messages")
        XCTAssertEqual(read.query["pageSize"], ["2"])
        XCTAssertEqual(read.query["orderBy"], ["createTime desc"])
        XCTAssertEqual(stub.requests.filter { $0.url?.path == "/token" }.count, 1, "the refreshed token is reused")

        _ = try await chat.readSpace("spaces/AAA1")
        XCTAssertEqual(stub.last?.query["pageSize"], ["25"])
        XCTAssertEqual(try GoogleChatClient.spaceName(" spaces/AAA1 "), "spaces/AAA1")
        for bad in ["", "spaces/", "AAA1/../../v1/spaces", "AAA1?x=1", "spaces/AAA1/messages"] {
            XCTAssertThrowsError(try GoogleChatClient.spaceName(bad), bad)
        }
    }

    func testGoogleChatToolsRunThroughAppTools() async throws {
        let stub = StubTransport { _ in (200, ["spaces": [["name": "spaces/S1", "displayName": "Ops", "spaceType": "SPACE"]]]) }
        let text = try await AppTools.run("gchat_list_spaces", ToolArguments(["limit": "10"]), credentials: google("t"), transport: stub)
        XCTAssertEqual(text, "spaces/S1 | Ops | SPACE")
        XCTAssertEqual(stub.last?.query["pageSize"], ["10"])
        XCTAssertEqual(stub.last?.value(forHTTPHeaderField: "Authorization"), "Bearer t")
        let verified = try await AppConnector.verify(.googleChat, credentials: AppCredentials(["clientId": "i", "clientSecret": "s",
                                                                                               "refreshToken": "r", "email": "josh@gusi.test"]))
        XCTAssertEqual(verified, "josh@gusi.test")
    }
}
