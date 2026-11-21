import GRDB
import XCTest
@testable import CrewbaseCore

/// Records every request and answers from a handler with synthetic JSON. No network.
final class StubTransport: HTTPTransport, @unchecked Sendable {
    typealias Handler = @Sendable (URLRequest) -> (Int, Any)
    private let lock = NSLock()
    private var recorded: [URLRequest] = []
    private let handler: Handler

    init(_ handler: @escaping Handler) {
        self.handler = handler
    }

    var requests: [URLRequest] { lock.withLock { recorded } }
    var last: URLRequest? { requests.last }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        lock.withLock { recorded.append(request) }
        let (status, body) = handler(request)
        let data: Data
        if let string = body as? String {
            data = Data(string.utf8)
        } else if let raw = body as? Data {
            data = raw
        } else {
            data = try JSONSerialization.data(withJSONObject: body)
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: nil)!
        return (data, response)
    }
}

extension URLRequest {
    var jsonBody: [String: Any] {
        (httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]) ?? [:]
    }

    var formBody: [String: String] {
        let text = String(decoding: httpBody ?? Data(), as: UTF8.self)
        var out: [String: String] = [:]
        for pair in text.split(separator: "&") {
            let kv = pair.split(separator: "=", maxSplits: 1).map { String($0).removingPercentEncoding ?? String($0) }
            if kv.count == 2 { out[kv[0]] = kv[1] }
        }
        return out
    }

    var query: [String: [String]] {
        var out: [String: [String]] = [:]
        for item in URLComponents(url: url!, resolvingAgainstBaseURL: false)?.queryItems ?? [] {
            out[item.name, default: []].append(item.value ?? "")
        }
        return out
    }
}

// MARK: - Resolution and the tool server

final class AppResolutionTests: XCTestCase {
    var tempDir: URL!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("crewbase-apps-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tempDir)
    }

    private func makeDatabase() throws -> AppDatabase {
        try AppDatabase.inMemory(paths: AppPaths(supportDir: tempDir.appendingPathComponent("Support"),
                                                 workspaceRoot: tempDir.appendingPathComponent("Crewbase")))
    }

    private func c(_ app: AppID, _ space: String?, _ account: String) -> AppConnection {
        AppConnection(app: app, spaceId: space, account: account)
    }

    func testSpaceConnectionWinsThenGlobalFallback() {
        let all = [c(.github, nil, "me"), c(.github, "A", "acme-bot"), c(.jira, nil, "mine.atlassian.net"), c(.slack, "A", "Acme")]
        let a = AppResolution.resolve(all, spaceId: "A")
        XCTAssertEqual(a[.github]?.account, "acme-bot")
        XCTAssertEqual(a[.jira]?.account, "mine.atlassian.net", "falls back to Global")
        XCTAssertEqual(a[.slack]?.account, "Acme")
        XCTAssertNil(a[.gmail])

        let personal = AppResolution.resolve(all, spaceId: nil)
        XCTAssertEqual(personal[.github]?.account, "me")
        XCTAssertNil(personal[.slack], "Personal agents never see a space's connections")

        let b = AppResolution.resolve(all, spaceId: "B")
        XCTAssertEqual(b[.github]?.account, "me")
        XCTAssertNil(b[.slack], "space B never sees space A's connections")
    }

    func testFallbackOffUsesOnlyTheSpacesConnection() {
        let all = [c(.github, nil, "me"), c(.jira, nil, "mine"), c(.jira, "A", "acme")]
        let a = AppResolution.resolve(all, spaceId: "A", fallbackOff: ["github", "jira"])
        XCTAssertNil(a[.github], "no Global fallback for GitHub")
        XCTAssertEqual(a[.jira]?.account, "acme", "the space's own connection still works")
        // Fallback-off is per space: Personal agents still use Global.
        XCTAssertEqual(AppResolution.resolve(all, spaceId: nil, fallbackOff: ["github"])[.github]?.account, "me")
        XCTAssertEqual(AppResolution.promptLines(a), ["Jira (acme)"])
    }

    func testStoreUpsertsPerAppAndSpaceAndCascadesWithTheSpace() throws {
        let db = try makeDatabase()
        let acme = try db.createSpace(name: "Acme")
        try db.saveAppConnection(app: .github, spaceId: nil, account: "first")
        try db.saveAppConnection(app: .github, spaceId: nil, account: "second")
        try db.saveAppConnection(app: .github, spaceId: acme.id, account: "acme-bot")
        let rows = try db.appConnections()
        XCTAssertEqual(rows.count, 2)
        XCTAssertEqual(rows.first { $0.isGlobal }?.account, "second")
        // The unique index also holds for raw inserts of a second Global row.
        XCTAssertThrowsError(try db.writer.write { try AppConnection(app: .github, spaceId: nil, account: "x").insert($0) })

        try db.setGlobalFallback(off: true, app: .jira, spaceId: acme.id)
        XCTAssertEqual(try db.space(id: acme.id)?.globalFallbackOff, ["jira"])
        try db.setGlobalFallback(off: false, app: .jira, spaceId: acme.id)
        XCTAssertEqual(try db.space(id: acme.id)?.globalFallbackOff, [])

        try db.deleteSpace(id: acme.id)
        XCTAssertEqual(try db.appConnections().map(\.account), ["second"])
        try db.deleteAppConnection(app: .github, spaceId: nil)
        XCTAssertTrue(try db.appConnections().isEmpty)
    }

    func testJiraInSpaceAIsNotAvailableToSpaceB() async throws {
        let db = try makeDatabase()
        let a = try db.createSpace(name: "Acme")
        let b = try db.createSpace(name: "Northwind")
        let agentA = try db.createAgent(name: "Planner", spaceId: a.id)
        let agentB = try db.createAgent(name: "Writer", spaceId: b.id)
        let personal = try db.createAgent(name: "Me")
        let secrets = MemorySecretStore()
        try db.saveAppConnection(app: .jira, spaceId: a.id, account: "acme.atlassian.net (Dana)")
        try AppCredentials(["site": "https://acme.atlassian.net", "email": "d@acme.test", "token": "t"])
            .save(secrets, app: .jira, spaceId: a.id)
        let stub = StubTransport { _ in (200, ["issues": [["key": "ACME-1", "fields": ["summary": "Fix login", "status": ["name": "To Do"]]]]]) }

        let toolsA = AppTools(database: db, secrets: secrets, agentId: agentA.id, transport: stub)
        XCTAssertEqual(toolsA.tools().map(\.name), AppID.jira.info.tools)
        let reply = await toolsA.call("jira_search", arguments: ["jql": "project = ACME"])
        XCTAssertFalse(reply.isError)
        XCTAssertTrue(reply.text.contains("ACME-1 [To Do] Fix login"))

        let toolsB = AppTools(database: db, secrets: secrets, agentId: agentB.id, transport: stub)
        XCTAssertTrue(toolsB.tools().isEmpty)
        let refused = await toolsB.call("jira_search", arguments: ["jql": "project = ACME"])
        XCTAssertTrue(refused.isError)
        XCTAssertTrue(refused.text.contains("not connected"))
        XCTAssertTrue(AppTools(database: db, secrets: secrets, agentId: personal.id, transport: stub).tools().isEmpty)
        XCTAssertEqual(stub.requests.count, 1, "the refused call never reached Jira")

        // The system prompt lists usable apps with their account, only for the right agents.
        XCTAssertTrue(db.assemblePrompt(for: agentA, toolServerAvailable: true).system
            .contains("- Jira (acme.atlassian.net (Dana))"))
        XCTAssertFalse(db.assemblePrompt(for: agentB, toolServerAvailable: true).system.contains("Connected apps"))
    }

    func testToolsNeedStoredCredentialsAndGlobalFallback() throws {
        let db = try makeDatabase()
        let space = try db.createSpace(name: "Acme")
        let agent = try db.createAgent(name: "Coder", spaceId: space.id)
        let secrets = MemorySecretStore()
        try db.saveAppConnection(app: .github, spaceId: nil, account: "me")
        let tools = AppTools(database: db, secrets: secrets, agentId: agent.id)
        XCTAssertTrue(tools.tools().isEmpty, "a row without Keychain credentials registers nothing")
        try AppCredentials(["token": "t"]).save(secrets, app: .github, spaceId: nil)
        XCTAssertEqual(tools.tools().map(\.name), AppID.github.info.tools)
        try db.setGlobalFallback(off: true, app: .github, spaceId: space.id)
        XCTAssertTrue(tools.tools().isEmpty, "Only Use This Space's Connection turns the Global one off")
    }

    func testOptionalParametersAreNotRequiredInTheSchema() {
        let spec = AppTools.specs(for: .github).first { $0.name == "github_list_issues" }!
        XCTAssertEqual(spec.parameters.filter(\.required).map(\.name), ["repo"])
        XCTAssertEqual(AppTools.specs(for: .github).first?.parameters.first?.type, "integer")
        for app in AppID.allCases {
            XCTAssertEqual(AppTools.specs(for: app).map(\.name), app.info.tools)
        }
    }

    func testMigrationRebuildsAppConnection() throws {
        let db = try makeDatabase()
        try db.writer.read { db in
            let columns = try db.columns(in: "appConnection").map(\.name)
            XCTAssertEqual(columns, ["id", "app", "spaceId", "account", "connectedAt"])
            XCTAssertEqual(try db.foreignKeys(on: "appConnection").first?.destinationTable, "space")
        }
    }
}

// MARK: - Clients

final class AppClientTests: XCTestCase {
    func testGitHubRequestsAndParsing() async throws {
        let stub = StubTransport { request in
            switch (request.httpMethod ?? "", request.url!.path) {
            case ("GET", "/user"): return (200, ["login": "octo"])
            case ("GET", "/user/repos"):
                return (200, [["full_name": "octo/app", "private": true, "description": "The app"],
                              ["full_name": "octo/site", "private": false, "description": NSNull()]])
            case ("GET", "/repos/octo/app/issues"):
                return (200, [["number": 3, "title": "Bug", "user": ["login": "a"], "html_url": "u3"],
                              ["number": 4, "title": "Feature", "user": ["login": "b"], "html_url": "u4", "pull_request": ["url": "x"]]])
            case ("POST", "/repos/octo/app/issues"): return (201, ["number": 9, "html_url": "https://github.com/octo/app/issues/9"])
            case ("POST", "/repos/octo/app/issues/9/comments"): return (201, ["html_url": "c1"])
            default: return (404, ["message": "Not Found"])
            }
        }
        let gh = GitHubClient(token: "tok", transport: stub)
        let login = try await gh.verify()
        XCTAssertEqual(login, "octo")
        let first = try XCTUnwrap(stub.last)
        XCTAssertEqual(first.url?.absoluteString, "https://api.github.com/user")
        XCTAssertEqual(first.value(forHTTPHeaderField: "Authorization"), "Bearer tok")
        XCTAssertEqual(first.value(forHTTPHeaderField: "Accept"), "application/vnd.github+json")
        XCTAssertNotNil(first.value(forHTTPHeaderField: "User-Agent"))

        let repos = try await gh.listRepos(limit: 500)
        XCTAssertEqual(repos, "octo/app (private) — The app\nocto/site")
        XCTAssertEqual(stub.last?.query["per_page"], ["100"])
        XCTAssertEqual(stub.last?.query["sort"], ["updated"])

        let prs = try await gh.listIssues(repo: "octo/app", state: "all", type: "pr")
        XCTAssertEqual(prs, "#4 [PR] Feature (by b) u4")
        XCTAssertEqual(stub.last?.query["state"], ["all"])
        let issues = try await gh.listIssues(repo: "octo/app", type: "issue")
        XCTAssertEqual(issues, "#3 [issue] Bug (by a) u3")

        let created = try await gh.createIssue(repo: "octo/app", title: "T", body: "B")
        XCTAssertEqual(created, "Created #9: https://github.com/octo/app/issues/9")
        XCTAssertEqual(stub.last?.jsonBody["title"] as? String, "T")
        XCTAssertEqual(stub.last?.value(forHTTPHeaderField: "Content-Type"), "application/json")
        let commented = try await gh.comment(repo: "octo/app", number: "#9", body: "Hi")
        XCTAssertEqual(commented, "Commented: c1")

        XCTAssertThrowsError(try GitHubClient.repoPath("../../user"))
        XCTAssertThrowsError(try GitHubClient.repoPath("octo"))
        XCTAssertEqual(try GitHubClient.repoPath("octo/app.js"), "/repos/octo/app.js")
    }

    func testGitHubBadTokenGivesACleanError() async {
        let stub = StubTransport { _ in (401, ["message": "Bad credentials"]) }
        do {
            _ = try await AppConnector.verify(.github, credentials: AppCredentials(["token": "nope"]), transport: stub)
            XCTFail("expected an error")
        } catch {
            XCTAssertEqual(error.localizedDescription, "GitHub rejected the credentials (401: Bad credentials). Check the token and try again.")
        }
    }

    func testBaseURLOverrideOnlyForLoopback() async throws {
        let stub = StubTransport { _ in (200, ["login": "stub"]) }
        _ = try await GitHubClient(credentials: AppCredentials(["token": "t", "baseURL": "http://127.0.0.1:9999"]), transport: stub).verify()
        XCTAssertEqual(stub.last?.url?.absoluteString, "http://127.0.0.1:9999/user")
        _ = try await GitHubClient(credentials: AppCredentials(["token": "t", "baseURL": "https://evil.example"]), transport: stub).verify()
        XCTAssertEqual(stub.last?.url?.host, "api.github.com", "a non-loopback override is ignored")
    }

    func testSlack() async throws {
        let stub = StubTransport { request in
            switch request.url!.lastPathComponent {
            case "auth.test": return (200, ["ok": true, "team": "Acme", "user": "crewbase-bot"])
            case "conversations.list":
                return (200, ["ok": true, "channels": [["name": "general", "id": "C1", "is_member": true],
                                                       ["name": "random", "id": "C2", "is_member": false]]])
            case "conversations.history":
                return (200, ["ok": true, "messages": [["ts": "1700000060.0", "user": "U2", "text": "second"],
                                                       ["ts": "1700000000.0", "user": "U1", "text": "first"]]])
            case "chat.postMessage": return (200, ["ok": true, "ts": "123.4"])
            default: return (200, ["ok": false, "error": "unknown_method"])
            }
        }
        let slack = SlackClient(token: "xoxb-1", transport: stub)
        let team = try await slack.verify()
        XCTAssertEqual(team, "Acme (crewbase-bot)")
        XCTAssertEqual(stub.last?.url?.absoluteString, "https://slack.com/api/auth.test")
        let channels = try await slack.listChannels()
        XCTAssertEqual(channels, "#general (C1)\n#random (C2) — bot not a member")
        let history = try await slack.readChannel("#C1", limit: 5)
        XCTAssertEqual(history.components(separatedBy: "\n").map { $0.components(separatedBy: "] ").last! },
                       ["U1: first", "U2: second"], "oldest first")
        XCTAssertEqual(stub.last?.query["channel"], ["C1"])
        XCTAssertEqual(stub.last?.query["limit"], ["5"])
        let posted = try await slack.postMessage(channel: "C1", text: "Hello")
        XCTAssertEqual(posted, "Posted to C1 (ts 123.4)")
        XCTAssertEqual(stub.last?.jsonBody as? [String: String], ["channel": "C1", "text": "Hello"])

        let bad = StubTransport { _ in (200, ["ok": false, "error": "invalid_auth"]) }
        do {
            _ = try await SlackClient(token: "x", transport: bad).verify()
            XCTFail("expected an error")
        } catch {
            XCTAssertEqual(error.localizedDescription, "Slack said invalid_auth. Check the bot token (it starts with xoxb-).")
        }
    }

    func testNotion() async throws {
        let pageId = "0123456789abcdef0123456789abcdef"
        let stub = StubTransport { request in
            switch (request.httpMethod ?? "", request.url!.path) {
            case ("GET", "/v1/users/me"): return (200, ["name": "Crewbase", "bot": ["workspace_name": "Acme"]])
            case ("POST", "/v1/search"):
                return (200, ["results": [
                    ["object": "page", "id": "p1", "url": "https://notion.so/p1",
                     "properties": ["Name": ["type": "title", "title": [["plain_text": "Road"], ["plain_text": "map"]]]]],
                    ["object": "database", "id": "d1", "url": "https://notion.so/d1", "title": [["plain_text": "Tasks"]]],
                ]])
            case ("GET", "/v1/blocks/\(pageId)/children"):
                return (200, ["results": [
                    ["type": "heading_1", "heading_1": ["rich_text": [["plain_text": "Plan"]]]],
                    ["type": "paragraph", "paragraph": ["rich_text": [["plain_text": "Ship it."]]]],
                    ["type": "to_do", "to_do": ["checked": true, "rich_text": [["plain_text": "Write"]]]],
                    ["type": "bulleted_list_item", "bulleted_list_item": ["rich_text": [["plain_text": "One"]]]],
                    ["type": "image", "image": [:]],
                ]])
            case ("POST", "/v1/pages"): return (200, ["url": "https://notion.so/new"])
            default: return (404, ["message": "not found"])
            }
        }
        let notion = NotionClient(token: "ntn_1", transport: stub)
        let name = try await notion.verify()
        XCTAssertEqual(name, "Crewbase")
        XCTAssertEqual(stub.last?.value(forHTTPHeaderField: "Notion-Version"), "2022-06-28")
        let results = try await notion.search("road")
        XCTAssertEqual(results, "page p1 — Roadmap https://notion.so/p1\ndatabase d1 — Tasks https://notion.so/d1")
        XCTAssertEqual(stub.last?.jsonBody["query"] as? String, "road")
        let page = try await notion.readPage("https://www.notion.so/acme/Plan-0123456789abcdef0123456789abcdef")
        XCTAssertEqual(page, "# Plan\nShip it.\n[x] Write\n- One")
        let created = try await notion.createPage(parentPageId: "01234567-89ab-cdef-0123-456789abcdef", title: "Notes",
                                                  content: "Line one\n\nLine two")
        XCTAssertEqual(created, "Created page: https://notion.so/new")
        let body = try XCTUnwrap(stub.last?.jsonBody)
        XCTAssertEqual((body["parent"] as? [String: String])?["page_id"], pageId)
        XCTAssertEqual((body["children"] as? [[String: Any]])?.count, 2)
        XCTAssertThrowsError(try NotionClient.pageId("not-a-page"))
    }

    // MARK: Jira

    func testADFFromPlainText() {
        let doc = ADF.document(fromPlainText: "First line\nsecond line\n\nNew paragraph\r\n")
        XCTAssertEqual(doc["type"] as? String, "doc")
        XCTAssertEqual(doc["version"] as? Int, 1)
        let paragraphs = doc["content"] as! [[String: Any]]
        XCTAssertEqual(paragraphs.count, 2)
        let first = paragraphs[0]["content"] as! [[String: Any]]
        XCTAssertEqual(first.map { $0["type"] as! String }, ["text", "hardBreak", "text"])
        XCTAssertEqual(first[2]["text"] as? String, "second line")
        XCTAssertEqual(((paragraphs[1]["content"] as! [[String: Any]])[0])["text"] as? String, "New paragraph")
        XCTAssertEqual((ADF.document(fromPlainText: "  \n")["content"] as? [Any])?.count, 0)
        // Round trip.
        XCTAssertEqual(ADF.plainText(doc), "First line\nsecond line\n\nNew paragraph")
    }

    func testADFToPlainText() {
        let doc: [String: Any] = ["type": "doc", "version": 1, "content": [
            ["type": "heading", "attrs": ["level": 2], "content": [["type": "text", "text": "Steps"]]],
            ["type": "orderedList", "content": [
                ["type": "listItem", "content": [["type": "paragraph", "content": [["type": "text", "text": "Open app"]]]]],
                ["type": "listItem", "content": [["type": "paragraph", "content": [
                    ["type": "text", "text": "Ask "], ["type": "mention", "attrs": ["text": "@Dana"]]]]]],
            ]],
            ["type": "codeBlock", "content": [["type": "text", "text": "x = 1"]]],
            ["type": "paragraph", "content": [["type": "inlineCard", "attrs": ["url": "https://example.com"]]]],
        ]]
        XCTAssertEqual(ADF.plainText(doc), "## Steps\n\n1. Open app\n1. Ask @Dana\n```\nx = 1\n```\n\nhttps://example.com")
        XCTAssertEqual(ADF.plainText(nil), "")
    }

    func testJiraSearchGetCreateCommentTransition() async throws {
        let stub = StubTransport { request in
            switch (request.httpMethod ?? "", request.url!.path) {
            case ("GET", "/rest/api/3/myself"): return (200, ["displayName": "Dana", "emailAddress": "d@acme.test"])
            case ("POST", "/rest/api/3/search/jql"):
                return (200, ["issues": [["key": "ACME-7", "fields": ["summary": "Login fails", "status": ["name": "In Progress"],
                                                                      "issuetype": ["name": "Bug"], "assignee": ["displayName": "Lee"]]]]])
            case ("GET", "/rest/api/3/issue/ACME-7"):
                return (200, ["key": "ACME-7", "fields": [
                    "summary": "Login fails", "status": ["name": "In Progress"], "issuetype": ["name": "Bug"],
                    "assignee": NSNull(), "reporter": ["displayName": "Dana"],
                    "description": ADF.document(fromPlainText: "Steps:\nclick login"),
                    "comment": ["comments": [["author": ["displayName": "Lee"], "created": "2026-11-20T10:00:00.000+0000",
                                              "body": ADF.document(fromPlainText: "Looking now")]]],
                ]])
            case ("POST", "/rest/api/3/issue"): return (201, ["id": "1", "key": "ACME-8"])
            case ("POST", "/rest/api/3/issue/ACME-7/comment"): return (201, ["id": "c1"])
            case ("GET", "/rest/api/3/issue/ACME-7/transitions"):
                return (200, ["transitions": [["id": "11", "name": "Start", "to": ["name": "In Progress"]],
                                              ["id": "31", "name": "Finish", "to": ["name": "Done"]]]])
            case ("POST", "/rest/api/3/issue/ACME-7/transitions"): return (204, "")
            default: return (404, ["errorMessages": ["Issue does not exist"]])
            }
        }
        let jira = try JiraClient(site: "acme.atlassian.net/jira/your-work", email: "d@acme.test", token: "tok", transport: stub)
        XCTAssertEqual(jira.site.absoluteString, "https://acme.atlassian.net")
        let account = try await jira.verify()
        XCTAssertEqual(account, "acme.atlassian.net (Dana)")
        let auth = Data("d@acme.test:tok".utf8).base64EncodedString()
        XCTAssertEqual(stub.last?.value(forHTTPHeaderField: "Authorization"), "Basic \(auth)")

        let found = try await jira.search(jql: "project = ACME", limit: 5)
        XCTAssertEqual(found, "ACME-7 [In Progress] Login fails · Bug · Lee")
        XCTAssertEqual(stub.last?.jsonBody["jql"] as? String, "project = ACME")
        XCTAssertEqual(stub.last?.jsonBody["maxResults"] as? Int, 5)

        let issue = try await jira.getIssue("acme-7")
        XCTAssertTrue(issue.hasPrefix("ACME-7: Login fails\nStatus: In Progress"))
        XCTAssertTrue(issue.contains("Assignee: Unassigned"))
        XCTAssertTrue(issue.contains("Description:\nSteps:\nclick login"))
        XCTAssertTrue(issue.contains("- Lee (2026-11-20T10:00): Looking now"))
        XCTAssertTrue(issue.contains("Link: https://acme.atlassian.net/browse/ACME-7"))

        let created = try await jira.createIssue(project: "acme", issueType: "Bug", summary: "S", description: "Body text")
        XCTAssertEqual(created, "Created ACME-8: https://acme.atlassian.net/browse/ACME-8")
        let fields = try XCTUnwrap(stub.last?.jsonBody["fields"] as? [String: Any])
        XCTAssertEqual((fields["project"] as? [String: String])?["key"], "ACME")
        XCTAssertEqual((fields["issuetype"] as? [String: String])?["name"], "Bug")
        XCTAssertEqual((fields["description"] as? [String: Any])?["type"] as? String, "doc")

        _ = try await jira.comment(key: "ACME-7", body: "On it")
        XCTAssertEqual(ADF.plainText(stub.last?.jsonBody["body"]), "On it")

        let moved = try await jira.transition(key: "ACME-7", status: "done")
        XCTAssertEqual(moved, "Moved ACME-7 to Done.")
        XCTAssertEqual((stub.last?.jsonBody["transition"] as? [String: String])?["id"], "31")
        do {
            _ = try await jira.transition(key: "ACME-7", status: "Blocked")
            XCTFail("expected an error")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("Available: In Progress, Done"))
        }
        XCTAssertThrowsError(try JiraClient.issueKey("ACME-7/../../myself"))
        XCTAssertThrowsError(try JiraClient.normalizeSite("http://acme.atlassian.net"), "Jira Cloud needs https")
        XCTAssertNoThrow(try JiraClient.normalizeSite("http://127.0.0.1:8080"))
    }

    func testJiraErrorMessage() async throws {
        let stub = StubTransport { _ in (400, ["errorMessages": [], "errors": ["project": "valid project is required"]]) }
        let jira = try JiraClient(site: "https://acme.atlassian.net", email: "e", token: "t", transport: stub)
        do {
            _ = try await jira.createIssue(project: "NOPE", issueType: "Task", summary: "S", description: "")
            XCTFail("expected an error")
        } catch {
            XCTAssertEqual(error.localizedDescription, "Jira answered 400: project: valid project is required.")
        }
    }

    // MARK: Gmail

    func testPKCEMatchesRFC7636() {
        XCTAssertEqual(GmailOAuth.challenge(for: "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk"),
                       "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")
        let pkce = GmailOAuth.PKCE.make()
        XCTAssertEqual(pkce.verifier.count, 64)
        XCTAssertTrue(pkce.verifier.allSatisfy { $0.isLetter || $0.isNumber || "-_".contains($0) })
        XCTAssertNotEqual(GmailOAuth.PKCE.make().verifier, pkce.verifier)
    }

    func testAuthorizationURLAndTokenRequests() throws {
        let pkce = GmailOAuth.PKCE(verifier: "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk")
        let url = try XCTUnwrap(GmailOAuth.authorizationURL(clientId: "id.apps.googleusercontent.com",
                                                            redirectURI: "http://127.0.0.1:53682", state: "s1", pkce: pkce))
        XCTAssertEqual(url.host, "accounts.google.com")
        XCTAssertEqual(url.path, "/o/oauth2/v2/auth")
        let q = URLRequest(url: url).query
        XCTAssertEqual(q["client_id"], ["id.apps.googleusercontent.com"])
        XCTAssertEqual(q["redirect_uri"], ["http://127.0.0.1:53682"])
        XCTAssertEqual(q["response_type"], ["code"])
        XCTAssertEqual(q["access_type"], ["offline"])
        XCTAssertEqual(q["code_challenge"], ["E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM"])
        XCTAssertEqual(q["code_challenge_method"], ["S256"])
        XCTAssertEqual(q["state"], ["s1"])
        XCTAssertEqual(q["scope"]?.first?.split(separator: " ").count, 3)
        XCTAssertTrue(url.absoluteString.contains("redirect_uri=http%3A%2F%2F127.0.0.1%3A53682"))

        let token = GmailOAuth.tokenRequest(code: "4/abc", verifier: pkce.verifier, clientId: "id", clientSecret: "sec",
                                            redirectURI: "http://127.0.0.1:53682")
        XCTAssertEqual(token.url?.absoluteString, "https://oauth2.googleapis.com/token")
        XCTAssertEqual(token.httpMethod, "POST")
        XCTAssertEqual(token.formBody, ["code": "4/abc", "client_id": "id", "client_secret": "sec",
                                        "redirect_uri": "http://127.0.0.1:53682", "grant_type": "authorization_code",
                                        "code_verifier": pkce.verifier])
        let refresh = GmailOAuth.refreshRequest(refreshToken: "1//r", clientId: "id", clientSecret: "sec")
        XCTAssertEqual(refresh.formBody["grant_type"], "refresh_token")
        XCTAssertEqual(refresh.formBody["refresh_token"], "1//r")

        let parsed = try GmailOAuth.parseToken(Data(#"{"access_token":"ya29","expires_in":3599,"refresh_token":"1//r"}"#.utf8), status: 200)
        XCTAssertEqual(parsed, GmailOAuth.Token(accessToken: "ya29", refreshToken: "1//r", expiresIn: 3599))
        XCTAssertThrowsError(try GmailOAuth.parseToken(Data(#"{"error":"invalid_grant","error_description":"Bad Request"}"#.utf8), status: 400)) {
            XCTAssertEqual($0.localizedDescription, "Google answered 400: Bad Request.")
        }
    }

    func testOAuthCallbackParsing() {
        XCTAssertEqual(OAuthCallback.parse(requestHead: "GET /?state=s1&code=4%2Fabc&scope=x HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n"),
                       OAuthCallback(code: "4/abc", state: "s1", error: nil))
        XCTAssertEqual(OAuthCallback.parse(requestHead: "GET /?error=access_denied&state=s1 HTTP/1.1\r\n\r\n")?.error, "access_denied")
        XCTAssertNil(OAuthCallback.parse(requestHead: "GET /favicon.ico HTTP/1.1\r\n\r\n"))
        XCTAssertNil(OAuthCallback.parse(requestHead: "POST /?code=1 HTTP/1.1\r\n\r\n"))
    }

    /// The whole sign-in against a real loopback listener, with the browser and Google simulated.
    func testGmailSignInOverLoopback() async throws {
        let google = StubTransport { request in
            if request.url?.path == "/token" {
                return (200, ["access_token": "ya29.x", "refresh_token": "1//refresh", "expires_in": 3600])
            }
            return (200, ["email": "me@example.com"])
        }
        let credentials = try await GmailOAuth.signIn(clientId: " id ", clientSecret: "sec", transport: google,
                                                      timeout: .seconds(10)) { url in
            // The "browser": Google redirects to the loopback address with the code and the same state.
            let q = URLRequest(url: url).query
            let redirect = q["redirect_uri"]!.first!
            let state = q["state"]!.first!
            XCTAssertTrue(redirect.hasPrefix("http://127.0.0.1:"))
            var favicon = URLRequest(url: URL(string: redirect + "/favicon.ico")!)
            favicon.timeoutInterval = 5
            _ = try? await URLSession.shared.data(for: favicon)
            let callback = URL(string: "\(redirect)/?code=4%2Fcode&state=\(state)")!
            let (data, _) = try! await URLSession.shared.data(from: callback)
            XCTAssertTrue(String(decoding: data, as: UTF8.self).contains("signed in"))
        }
        XCTAssertEqual(credentials["refreshToken"], "1//refresh")
        XCTAssertEqual(credentials["email"], "me@example.com")
        XCTAssertEqual(credentials["clientId"], "id")
        let exchange = try XCTUnwrap(google.requests.first)
        XCTAssertEqual(exchange.formBody["code"], "4/code")
        XCTAssertNotNil(exchange.formBody["code_verifier"])
        XCTAssertEqual(google.requests.last?.value(forHTTPHeaderField: "Authorization"), "Bearer ya29.x")
    }

    func testGmailSignInRejectsAMismatchedState() async {
        let google = StubTransport { _ in (200, [:]) }
        do {
            _ = try await GmailOAuth.signIn(clientId: "id", clientSecret: "sec", transport: google, timeout: .seconds(10)) { url in
                let redirect = URLRequest(url: url).query["redirect_uri"]!.first!
                _ = try? await URLSession.shared.data(from: URL(string: "\(redirect)/?code=x&state=forged")!)
            }
            XCTFail("expected an error")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("didn't match"))
        }
        XCTAssertTrue(google.requests.isEmpty, "no code exchange for a forged state")
    }

    func testGmailRefreshSearchReadDraft() async throws {
        let body = GmailOAuth.base64URL(Data("Hello there\nBye".utf8))
        let stub = StubTransport { request in
            let path = request.url!.path
            if path == "/token" { return (200, ["access_token": "fresh", "expires_in": 3600]) }
            if path == "/gmail/v1/users/me/messages" { return (200, ["messages": [["id": "m1"]]]) }
            if path == "/gmail/v1/users/me/messages/m1" {
                return (200, ["snippet": "Hello", "payload": [
                    "mimeType": "multipart/alternative",
                    "headers": [["name": "From", "value": "a@b.c"], ["name": "Subject", "value": "Hi"],
                                ["name": "Date", "value": "Mon"], ["name": "To", "value": "me"]],
                    "parts": [["mimeType": "text/html", "body": ["data": GmailOAuth.base64URL(Data("<b>x</b>".utf8))]],
                              ["mimeType": "text/plain", "body": ["data": body]]],
                ]])
            }
            if path == "/gmail/v1/users/me/drafts" { return (200, ["id": "d1"]) }
            return (404, ["error": ["message": "nope"]])
        }
        let expired = AppCredentials(["clientId": "id", "clientSecret": "s", "refreshToken": "r", "accessToken": "old",
                                      "expiresAt": "0", "tokenURL": "http://127.0.0.1:1/token"])
        let gmail = GmailClient(credentials: expired, transport: stub)
        let found = try await gmail.search(query: "is:unread", limit: 3)
        XCTAssertEqual(found, "m1 | Mon | a@b.c | Hi | Hello")
        XCTAssertEqual(stub.requests.first?.url?.absoluteString, "http://127.0.0.1:1/token", "refreshes the expired token first")
        XCTAssertEqual(stub.requests[1].query["q"], ["is:unread"])
        XCTAssertEqual(stub.requests[1].value(forHTTPHeaderField: "Authorization"), "Bearer fresh")
        XCTAssertEqual(stub.requests[2].query["metadataHeaders"], ["From", "Subject", "Date"])

        let message = try await gmail.read(id: "m1")
        XCTAssertTrue(message.hasPrefix("From: a@b.c\nTo: me\nDate: Mon\nSubject: Hi\n\nHello there\nBye"))
        let refreshes = stub.requests.filter { $0.url?.path == "/token" }.count
        XCTAssertEqual(refreshes, 1, "the refreshed token is reused")

        let draft = try await gmail.createDraft(to: "x@y.z\r\nBcc: evil@z", subject: "Café", body: "Line 1\nLine 2")
        XCTAssertTrue(draft.contains("not sent"))
        XCTAssertEqual(stub.last?.url?.path, "/gmail/v1/users/me/drafts", "drafts only, never messages/send")
        let raw = try XCTUnwrap((stub.last?.jsonBody["message"] as? [String: String])?["raw"])
        let decoded = try XCTUnwrap(GmailClient.decode(raw))
        XCTAssertTrue(decoded.hasPrefix("To: x@y.z  Bcc: evil@z\r\nSubject: =?UTF-8?B?"), "no header injection")
        XCTAssertTrue(decoded.hasSuffix("\r\n\r\nLine 1\r\nLine 2"))
        await XCTAssertThrowsErrorAsync(try await gmail.read(id: "../drafts"))

        // A refreshed token is cached for the next client (the next agent run) until it expires.
        let cache = MemoryGmailTokenCache()
        let scope = GmailTokenScope.key(spaceId: "s1")
        let first = GmailClient(credentials: expired, transport: stub, tokenCache: cache, cacheScope: scope)
        _ = try await first.read(id: "m1")
        XCTAssertEqual(cache.token(for: scope)?.accessToken, "fresh")
        XCTAssertNil(cache.token(for: GmailTokenScope.key(spaceId: nil)), "scoped per connection")
        let before = stub.requests.filter { $0.url?.path == "/token" }.count
        let second = GmailClient(credentials: expired, transport: stub, tokenCache: cache, cacheScope: scope)
        _ = try await second.read(id: "m1")
        XCTAssertEqual(stub.requests.filter { $0.url?.path == "/token" }.count, before, "the cached token skips the refresh")
        cache.save(GmailCachedToken(accessToken: "stale", expiresAt: 0), for: scope)
        _ = try await GmailClient(credentials: expired, transport: stub, tokenCache: cache, cacheScope: scope).read(id: "m1")
        XCTAssertEqual(stub.requests.filter { $0.url?.path == "/token" }.count, before + 1, "an expired cache entry refreshes")
    }

    func testAppToolsFormatsReplies() async throws {
        let stub = StubTransport { _ in (200, [["full_name": "stub/one", "private": false, "description": "Stub repo"]]) }
        let text = try await AppTools.run("github_list_repos", ToolArguments(["limit": "5"]),
                                          credentials: AppCredentials(["token": "t"]), transport: stub)
        XCTAssertEqual(text, "stub/one — Stub repo")
        XCTAssertEqual(stub.last?.query["per_page"], ["5"])
    }
}

func XCTAssertThrowsErrorAsync<T>(_ expression: @autoclosure () async throws -> T, file: StaticString = #filePath, line: UInt = #line) async {
    do {
        _ = try await expression()
        XCTFail("expected an error", file: file, line: line)
    } catch {}
}
