import Foundation

/// Google Calendar API v3 with a stored refresh token (the same Desktop app OAuth client as Gmail).
/// Lists calendars and events, checks free/busy, and creates, updates and deletes events. Guests are
/// only emailed when the agent asks for it (`sendUpdates=all`).
public actor GoogleCalendarClient {
    public static let defaultBase = "https://www.googleapis.com"
    public static let scopes = ["https://www.googleapis.com/auth/calendar.readonly",
                                "https://www.googleapis.com/auth/calendar.events",
                                GmailOAuth.emailScope]
    private let transport: any HTTPTransport
    private let base: URL
    private let tokens: GoogleTokenSource
    private let timeZone: TimeZone
    private let now: @Sendable () -> Int64

    public init(credentials: AppCredentials, transport: any HTTPTransport = URLSessionTransport(),
                tokenCache: (any GmailTokenCache)? = nil, cacheScope: String = "gcal.global",
                timeZone: TimeZone = .current, now: @escaping @Sendable () -> Int64 = nowMillis) {
        self.transport = transport
        base = BaseURL.resolve(credentials["baseURL"], default: Self.defaultBase)
        tokens = GoogleTokenSource(credentials: credentials, transport: transport, tokenCache: tokenCache,
                                   cacheScope: cacheScope, appName: "Google Calendar", now: now)
        self.timeZone = timeZone
        self.now = now
    }

    private func client() async throws -> HTTPClient {
        HTTPClient(app: "Google Calendar", base: base,
                   headers: ["Authorization": "Bearer \(try await tokens.accessToken())"], transport: transport)
    }

    // MARK: Reading

    /// One line per calendar: `id | name | role (primary)`.
    public func listCalendars() async throws -> String {
        let r = try await client().object("GET", "/calendar/v3/users/me/calendarList", query: [("maxResults", "250")])
        let lines = r.list("items").compactMap { item -> String? in
            guard let id = item.str("id") else { return nil }
            let primary = (item["primary"] as? Bool) == true ? " (primary)" : ""
            return "\(id) | \(item.str("summaryOverride") ?? item.str("summary") ?? "") | \(item.str("accessRole") ?? "")\(primary)"
        }
        return lines.isEmpty ? "No calendars." : lines.joined(separator: "\n")
    }

    /// Events in a window (default: now to 7 days ahead), recurring events expanded, by start time.
    public func listEvents(calendar: String?, timeMin: String?, timeMax: String?, query: String?, limit: Int) async throws -> String {
        let id = try Self.calendarId(calendar)
        let start = try timeMin.map { try rfc3339($0) } ?? rfc3339(Date(timeIntervalSince1970: TimeInterval(now()) / 1000))
        let end = try timeMax.map { try rfc3339($0) }
            ?? rfc3339(Date(timeIntervalSince1970: TimeInterval(now()) / 1000 + 7 * 86_400))
        var params = [("timeMin", start), ("timeMax", end), ("singleEvents", "true"), ("orderBy", "startTime"),
                      ("maxResults", String(min(max(limit, 1), 250)))]
        if let query, !query.isEmpty { params.append(("q", query)) }
        let r = try await client().object("GET", "/calendar/v3/calendars/\(id)/events", query: params)
        let lines = r.list("items").map(Self.eventLine)
        return lines.isEmpty ? "No events between \(start) and \(end)." : lines.joined(separator: "\n")
    }

    /// Busy blocks per calendar between two times.
    public func freeBusy(calendars: [String], timeMin: String, timeMax: String) async throws -> String {
        let ids = try (calendars.isEmpty ? ["primary"] : calendars).map { try Self.calendarId($0) }
        let body: [String: Any] = ["timeMin": try rfc3339(timeMin), "timeMax": try rfc3339(timeMax), "timeZone": timeZone.identifier,
                                   "items": ids.map { ["id": $0] }]
        let r = try await client().object("POST", "/calendar/v3/freeBusy", json: body)
        let result = r.dict("calendars") ?? [:]
        return ids.map { id in
            let entry = result[id] as? [String: Any]
            if let errors = entry?.list("errors"), !errors.isEmpty {
                return "\(id): \(errors.compactMap { $0.str("reason") }.joined(separator: ", "))"
            }
            let busy = entry?.list("busy").map { "\($0.str("start") ?? "?") – \($0.str("end") ?? "?")" } ?? []
            return busy.isEmpty ? "\(id): free" : "\(id) busy:\n" + busy.map { "  \($0)" }.joined(separator: "\n")
        }.joined(separator: "\n")
    }

    // MARK: Writing

    public struct EventFields: Sendable {
        public var summary: String?
        public var start: String?
        public var end: String?
        public var description: String?
        public var location: String?
        public var attendees: [String]?

        public init(summary: String? = nil, start: String? = nil, end: String? = nil, description: String? = nil,
                    location: String? = nil, attendees: [String]? = nil) {
            self.summary = summary
            self.start = start
            self.end = end
            self.description = description
            self.location = location
            self.attendees = attendees
        }
    }

    public func createEvent(calendar: String?, _ fields: EventFields, notify: Bool) async throws -> String {
        let id = try Self.calendarId(calendar)
        guard fields.start != nil, fields.end != nil else { throw AppError.message("Give start and end.") }
        let r = try await client().object("POST", "/calendar/v3/calendars/\(id)/events",
                                          query: [("sendUpdates", notify ? "all" : "none")], json: try body(fields))
        return "Created: " + Self.eventLine(r)
    }

    public func updateEvent(calendar: String?, eventId: String, _ fields: EventFields, notify: Bool) async throws -> String {
        let id = try Self.calendarId(calendar)
        let event = try Self.eventId(eventId)
        let patch = try body(fields)
        guard !patch.isEmpty else { throw AppError.message("Nothing to change.") }
        let r = try await client().object("PATCH", "/calendar/v3/calendars/\(id)/events/\(event)",
                                          query: [("sendUpdates", notify ? "all" : "none")], json: patch)
        return "Updated: " + Self.eventLine(r)
    }

    public func deleteEvent(calendar: String?, eventId: String, notify: Bool) async throws -> String {
        let id = try Self.calendarId(calendar)
        let event = try Self.eventId(eventId)
        let http = try await client()
        _ = try await http.send(http.request("DELETE", "/calendar/v3/calendars/\(id)/events/\(event)",
                                             query: [("sendUpdates", notify ? "all" : "none")]))
        return "Deleted event \(event)."
    }

    // MARK: Helpers

    private nonisolated func body(_ fields: EventFields) throws -> [String: Any] {
        var out: [String: Any] = [:]
        if let summary = fields.summary { out["summary"] = summary }
        if let description = fields.description { out["description"] = description }
        if let location = fields.location { out["location"] = location }
        if let start = fields.start { out["start"] = try time(start) }
        if let end = fields.end { out["end"] = try time(end) }
        if let attendees = fields.attendees { out["attendees"] = attendees.map { ["email": $0] } }
        return out
    }

    /// `{"date": …}` for an all-day value, else `{"dateTime": …, "timeZone": …}`.
    nonisolated func time(_ raw: String) throws -> [String: String] {
        let value = raw.trimmingCharacters(in: .whitespaces)
        if Self.isDate(value) { return ["date": value] }
        return ["dateTime": try rfc3339(value), "timeZone": timeZone.identifier]
    }

    /// RFC 3339 with an offset. Accepts `2026-11-24`, `2026-11-24T10:00`, `2026-11-24T10:00:00` (local time)
    /// or a full timestamp with `Z` or an offset.
    nonisolated func rfc3339(_ raw: String) throws -> String {
        let value = raw.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: " ", with: "T")
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime]
        if iso.date(from: value) != nil { return value }
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if iso.date(from: value) != nil { return value }
        let local = DateFormatter()
        local.locale = Locale(identifier: "en_US_POSIX")
        local.timeZone = timeZone
        for format in ["yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd'T'HH:mm", "yyyy-MM-dd"] {
            local.dateFormat = format
            if let date = local.date(from: value) { return rfc3339(date) }
        }
        throw AppError.message("Use a date like 2026-11-24 or a time like 2026-11-24T10:00 (got \(raw)).")
    }

    nonisolated func rfc3339(_ date: Date) -> String {
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime]
        iso.timeZone = timeZone
        return iso.string(from: date)
    }

    static func isDate(_ value: String) -> Bool {
        value.count == 10 && value.range(of: #"^\d{4}-\d{2}-\d{2}$"#, options: .regularExpression) != nil
    }

    /// `primary` by default. Calendar ids are emails or `…@group.calendar.google.com`; anything that could
    /// leave the path is refused.
    static func calendarId(_ raw: String?) throws -> String {
        let id = (raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if id.isEmpty { return "primary" }
        guard id.count < 256, !id.contains("/"), !id.contains("%"), !id.contains(".."), !id.contains("?"),
              id.allSatisfy({ !$0.isWhitespace && !$0.isNewline }) else {
            throw AppError.message("Use a calendar id from gcal_list_calendars, or primary.")
        }
        return id
    }

    static func eventId(_ raw: String) throws -> String {
        let id = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty, id.count < 1024, id.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_") }) else {
            throw AppError.message("Use an event id from gcal_list_events.")
        }
        return id
    }

    /// `id | start – end | summary | location | attendees`.
    static func eventLine(_ event: [String: Any]) -> String {
        func when(_ key: String) -> String {
            let t = event.dict(key)
            return t?.str("dateTime") ?? t?.str("date") ?? "?"
        }
        var parts = [event.str("id") ?? "?", "\(when("start")) – \(when("end"))", event.str("summary") ?? "(no title)"]
        if let location = event.str("location") { parts.append(location) }
        let guests = event.list("attendees").compactMap { a -> String? in
            guard let email = a.str("email") else { return nil }
            return a.str("responseStatus").map { "\(email) (\($0))" } ?? email
        }
        if !guests.isEmpty { parts.append("guests: " + guests.joined(separator: ", ")) }
        if let status = event.str("status"), status == "cancelled" { parts.append("cancelled") }
        return parts.joined(separator: " | ")
    }
}
