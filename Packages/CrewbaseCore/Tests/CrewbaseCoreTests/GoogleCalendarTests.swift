import GRDB
import XCTest
@testable import CrewbaseCore

/// Google Calendar: catalog entry, the v14 migration and the client's requests. No network.
final class GoogleCalendarTests: XCTestCase {
    /// 2026-11-23T00:00:00Z.
    private let fixedNow: Int64 = 1_795_392_000_000
    private let manila = TimeZone(identifier: "Asia/Manila")!

    private func credentials() -> AppCredentials {
        AppCredentials(["clientId": "id", "clientSecret": "s", "refreshToken": "r", "accessToken": "tok",
                        "expiresAt": String(Int64.max / 2), "baseURL": "http://127.0.0.1:3"])
    }

    private func client(_ stub: StubTransport) -> GoogleCalendarClient {
        let now = fixedNow
        return GoogleCalendarClient(credentials: credentials(), transport: stub, timeZone: manila, now: { now })
    }

    func testCatalogScopesAndSeveralAccounts() throws {
        let info = AppID.googleCalendar.info
        XCTAssertEqual(AppID.googleCalendar.rawValue, "gcal")
        XCTAssertEqual(info.category, "Productivity")
        XCTAssertTrue(info.usesOAuth)
        XCTAssertTrue(AppID.googleCalendar.allowsSeveralAccounts)
        XCTAssertEqual(AppTools.specs(for: .googleCalendar).map(\.name), info.tools)
        XCTAssertEqual(AppCatalog.app(forTool: "gcal_create_event"), .googleCalendar)
        XCTAssertEqual(AppID.googleCalendar.googleScopes, [
            "https://www.googleapis.com/auth/calendar.readonly",
            "https://www.googleapis.com/auth/calendar.events",
            "https://www.googleapis.com/auth/userinfo.email",
        ])
        let create = try XCTUnwrap(AppTools.specs(for: .googleCalendar).first { $0.name == "gcal_create_event" })
        XCTAssertEqual(create.parameters.filter(\.required).map(\.name), ["title", "start", "end"])
        let several = AppTools.specs(for: .googleCalendar, accounts: ["a@x.com", "b@x.com"])
        XCTAssertTrue(several.allSatisfy { $0.parameters.contains { $0.name == "account" } })
    }

    func testMigrationAllowsSeveralCalendarAccountsOnAnUpgradedDatabase() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("crewbase-gcal-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let queue = try DatabaseQueue(path: dir.appendingPathComponent("db.sqlite").path)
        try AppDatabase.migrator.migrate(queue, upTo: "v13-several-accounts")
        try queue.write { db in
            try AppConnection(app: .gmail, spaceId: nil, account: "a@x.com").insert(db)
            try AppConnection(app: .gmail, spaceId: nil, account: "b@x.com").insert(db)
        }
        try AppDatabase.migrator.migrate(queue)
        try queue.write { db in
            try AppConnection(app: .googleCalendar, spaceId: nil, account: "a@x.com").insert(db)
            try AppConnection(app: .googleCalendar, spaceId: nil, account: "b@x.com").insert(db)
            XCTAssertThrowsError(try AppConnection(app: .googleCalendar, spaceId: nil, account: "A@x.com").insert(db))
            try AppConnection(app: .slack, spaceId: nil, account: "one").insert(db)
            XCTAssertThrowsError(try AppConnection(app: .slack, spaceId: nil, account: "two").insert(db), "others stay one per scope")
            XCTAssertEqual(try AppConnection.fetchCount(db), 5)
        }
    }

    func testListCalendarsAndEventsDefaultWindow() async throws {
        let stub = StubTransport { request in
            switch request.url!.path {
            case "/calendar/v3/users/me/calendarList":
                return (200, ["items": [["id": "josh@gusi.test", "summary": "Josh", "accessRole": "owner", "primary": true],
                                        ["id": "en.philippines#holiday@group.v.calendar.google.com", "summary": "Holidays",
                                         "accessRole": "reader"]]])
            default:
                return (200, ["items": [["id": "ev1", "summary": "Standup", "start": ["dateTime": "2026-11-24T09:00:00+08:00"],
                                         "end": ["dateTime": "2026-11-24T09:15:00+08:00"], "location": "Meet",
                                         "attendees": [["email": "dana@gusi.test", "responseStatus": "accepted"]]],
                                        ["id": "ev2", "summary": "Holiday", "start": ["date": "2026-11-30"], "end": ["date": "2026-12-01"]]]])
            }
        }
        let calendar = client(stub)
        let calendars = try await calendar.listCalendars()
        XCTAssertEqual(calendars, "josh@gusi.test | Josh | owner (primary)\nen.philippines#holiday@group.v.calendar.google.com | Holidays | reader")
        XCTAssertEqual(stub.last?.value(forHTTPHeaderField: "Authorization"), "Bearer tok")

        let events = try await calendar.listEvents(calendar: nil, timeMin: nil, timeMax: nil, query: nil, limit: 999)
        XCTAssertEqual(events, """
            ev1 | 2026-11-24T09:00:00+08:00 – 2026-11-24T09:15:00+08:00 | Standup | Meet | guests: dana@gusi.test (accepted)
            ev2 | 2026-11-30 – 2026-12-01 | Holiday
            """)
        let request = try XCTUnwrap(stub.last)
        XCTAssertEqual(request.url?.path, "/calendar/v3/calendars/primary/events")
        XCTAssertEqual(request.query["timeMin"], ["2026-11-23T08:00:00+08:00"], "now, in the local time zone")
        XCTAssertEqual(request.query["timeMax"], ["2026-11-30T08:00:00+08:00"], "a week ahead")
        XCTAssertEqual(request.query["singleEvents"], ["true"])
        XCTAssertEqual(request.query["orderBy"], ["startTime"])
        XCTAssertEqual(request.query["maxResults"], ["250"])

        _ = try await calendar.listEvents(calendar: "en.philippines#holiday@group.v.calendar.google.com", timeMin: "2026-12-01",
                                          timeMax: "2026-12-02T18:30", query: "board", limit: 5)
        let second = try XCTUnwrap(stub.last)
        XCTAssertEqual(second.url?.absoluteString.contains("/calendars/en.philippines%23holiday@group.v.calendar.google.com/events"), true)
        XCTAssertEqual(second.query["timeMin"], ["2026-12-01T00:00:00+08:00"])
        XCTAssertEqual(second.query["timeMax"], ["2026-12-02T18:30:00+08:00"])
        XCTAssertEqual(second.query["q"], ["board"])
    }

    func testCreateUpdateDeleteAndFreeBusy() async throws {
        let stub = StubTransport { request in
            switch request.httpMethod {
            case "DELETE": return (204, "")
            case "POST" where request.url!.path == "/calendar/v3/freeBusy":
                return (200, ["calendars": ["primary": ["busy": [["start": "2026-11-24T01:00:00Z", "end": "2026-11-24T02:00:00Z"]]],
                                            "x@y.z": ["errors": [["reason": "notFound"]]]]])
            default:
                return (200, ["id": "new1", "summary": "Review", "start": ["dateTime": "2026-11-24T10:00:00+08:00"],
                              "end": ["dateTime": "2026-11-24T11:00:00+08:00"]])
            }
        }
        let calendar = client(stub)
        let created = try await calendar.createEvent(calendar: nil, .init(summary: "Review", start: "2026-11-24T10:00",
                                                                          end: "2026-11-24T11:00", description: "Q4",
                                                                          attendees: ["dana@gusi.test"]), notify: false)
        XCTAssertTrue(created.hasPrefix("Created: new1 | 2026-11-24T10:00:00+08:00"))
        var request = try XCTUnwrap(stub.last)
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.url?.path, "/calendar/v3/calendars/primary/events")
        XCTAssertEqual(request.query["sendUpdates"], ["none"], "guests aren't emailed unless asked")
        let body = request.jsonBody
        XCTAssertEqual(body["summary"] as? String, "Review")
        XCTAssertEqual(body["start"] as? [String: String], ["dateTime": "2026-11-24T10:00:00+08:00", "timeZone": "Asia/Manila"])
        XCTAssertEqual((body["attendees"] as? [[String: String]])?.first?["email"], "dana@gusi.test")

        _ = try await calendar.createEvent(calendar: "team@group.calendar.google.com",
                                           .init(summary: "Offsite", start: "2026-12-01", end: "2026-12-03"), notify: true)
        request = try XCTUnwrap(stub.last)
        XCTAssertEqual(request.jsonBody["start"] as? [String: String], ["date": "2026-12-01"], "all-day")
        XCTAssertEqual(request.query["sendUpdates"], ["all"])

        _ = try await calendar.updateEvent(calendar: nil, eventId: "new1", .init(summary: "Review (moved)", start: "2026-11-24T14:00:00Z"),
                                           notify: false)
        request = try XCTUnwrap(stub.last)
        XCTAssertEqual(request.httpMethod, "PATCH")
        XCTAssertEqual(request.url?.path, "/calendar/v3/calendars/primary/events/new1")
        XCTAssertEqual(Set(request.jsonBody.keys), ["summary", "start"], "only the given fields change")
        XCTAssertEqual(request.jsonBody["start"] as? [String: String], ["dateTime": "2026-11-24T14:00:00Z", "timeZone": "Asia/Manila"])

        let deleted = try await calendar.deleteEvent(calendar: nil, eventId: "new1", notify: false)
        XCTAssertEqual(deleted, "Deleted event new1.")
        XCTAssertEqual(stub.last?.httpMethod, "DELETE")
        XCTAssertEqual(stub.last?.query["sendUpdates"], ["none"])

        let busy = try await calendar.freeBusy(calendars: ["primary", "x@y.z"], timeMin: "2026-11-24", timeMax: "2026-11-25")
        XCTAssertEqual(busy, "primary busy:\n  2026-11-24T01:00:00Z – 2026-11-24T02:00:00Z\nx@y.z: notFound")
        XCTAssertEqual((stub.last?.jsonBody["items"] as? [[String: String]])?.map { $0["id"] }, ["primary", "x@y.z"])

        await XCTAssertThrowsErrorAsync(try await calendar.updateEvent(calendar: nil, eventId: "new1", .init(), notify: false))
        await XCTAssertThrowsErrorAsync(try await calendar.deleteEvent(calendar: nil, eventId: "../x", notify: false))
        await XCTAssertThrowsErrorAsync(try await calendar.listEvents(calendar: "a/b", timeMin: nil, timeMax: nil, query: nil, limit: 1))
        await XCTAssertThrowsErrorAsync(try await calendar.listEvents(calendar: nil, timeMin: "tomorrow", timeMax: nil, query: nil, limit: 1))
    }

    func testToolsMapArgumentsToTheClient() async throws {
        let stub = StubTransport { _ in (200, ["id": "e9", "summary": "Call", "start": ["date": "2026-11-25"], "end": ["date": "2026-11-26"]]) }
        let reply = try await AppTools.run("gcal_create_event",
                                           ToolArguments(["title": "Call", "start": "2026-11-25", "end": "2026-11-26",
                                                          "attendees": "a@x.com, b@x.com ,", "notify": "TRUE"]),
                                           credentials: credentials(), transport: stub)
        XCTAssertTrue(reply.hasPrefix("Created: e9"))
        XCTAssertEqual((stub.last?.jsonBody["attendees"] as? [[String: String]])?.compactMap { $0["email"] }, ["a@x.com", "b@x.com"])
        XCTAssertEqual(stub.last?.query["sendUpdates"], ["all"])
        await XCTAssertThrowsErrorAsync(try await AppTools.run("gcal_create_event", ToolArguments(["start": "2026-11-25", "end": "2026-11-26"]),
                                                               credentials: self.credentials(), transport: stub))
    }
}
