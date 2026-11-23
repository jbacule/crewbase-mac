import Foundation

/// A Semantic Versioning 2.0 version (`MAJOR.MINOR.PATCH[-prerelease][+build]`), compared by the
/// spec's precedence rules: a prerelease sorts before its release, numeric identifiers compare as
/// numbers and build metadata is ignored. A leading `v` is accepted (`v0.2.0`, as in tags).
public struct SemanticVersion: Comparable, Hashable, Sendable, CustomStringConvertible {
    public var major: Int
    public var minor: Int
    public var patch: Int
    public var prerelease: [String]

    public init(major: Int, minor: Int, patch: Int, prerelease: [String] = []) {
        self.major = major
        self.minor = minor
        self.patch = patch
        self.prerelease = prerelease
    }

    /// Parses `1.2.3`, `v1.2.3-beta.1` or `1.2.3+45`. Missing minor or patch parts (`1.2`) count as 0,
    /// so a bundle version like "0.2" still compares. Anything else is nil.
    public init?(_ string: String) {
        var text = string.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("v") || text.hasPrefix("V") { text.removeFirst() }
        if let plus = text.firstIndex(of: "+") { text = String(text[..<plus]) }
        var pre: [String] = []
        if let dash = text.firstIndex(of: "-") {
            let tail = text[text.index(after: dash)...]
            pre = tail.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
            guard !pre.isEmpty, pre.allSatisfy({ !$0.isEmpty && $0.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" } })
            else { return nil }
            text = String(text[..<dash])
        }
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...3).contains(parts.count) else { return nil }
        var numbers: [Int] = []
        for part in parts {
            guard !part.isEmpty, part.allSatisfy(\.isASCII), part.allSatisfy(\.isNumber), let n = Int(part) else { return nil }
            numbers.append(n)
        }
        while numbers.count < 3 { numbers.append(0) }
        self.init(major: numbers[0], minor: numbers[1], patch: numbers[2], prerelease: pre)
    }

    public var description: String {
        "\(major).\(minor).\(patch)" + (prerelease.isEmpty ? "" : "-" + prerelease.joined(separator: "."))
    }

    public static func < (lhs: SemanticVersion, rhs: SemanticVersion) -> Bool {
        if lhs.major != rhs.major { return lhs.major < rhs.major }
        if lhs.minor != rhs.minor { return lhs.minor < rhs.minor }
        if lhs.patch != rhs.patch { return lhs.patch < rhs.patch }
        // A version without a prerelease has higher precedence than one with.
        switch (lhs.prerelease.isEmpty, rhs.prerelease.isEmpty) {
        case (true, true), (true, false): return false
        case (false, true): return true
        case (false, false): break
        }
        for (a, b) in zip(lhs.prerelease, rhs.prerelease) where a != b {
            switch (Int(a), Int(b)) {
            case let (x?, y?): return x < y
            case (.some, nil): return true // numeric identifiers sort before alphanumeric ones
            case (nil, .some): return false
            case (nil, nil): return a < b
            }
        }
        return lhs.prerelease.count < rhs.prerelease.count
    }
}

/// The update feed at `https://crewbase.jbacule.com/latest.json` (built by `site/src/pages/latest.json.ts`
/// from `site/src/data/release.json`). Unknown fields are ignored and every field but `version` is
/// optional, so the feed can grow without breaking older apps.
public struct UpdateFeed: Codable, Equatable, Sendable {
    public var version: String
    public var date: String?
    public var minimumSystemVersion: String?
    public var downloadUrl: URL?
    public var sha256: String?
    public var notesUrl: URL?

    public init(version: String, date: String? = nil, minimumSystemVersion: String? = nil,
                downloadUrl: URL? = nil, sha256: String? = nil, notesUrl: URL? = nil) {
        self.version = version
        self.date = date
        self.minimumSystemVersion = minimumSystemVersion
        self.downloadUrl = downloadUrl
        self.sha256 = sha256
        self.notesUrl = notesUrl
    }

    public static let url = URL(string: "https://crewbase.jbacule.com/latest.json")!
    /// The website's Download page, which Download opens (it shows the version, size and SHA-256).
    public static let downloadPageURL = URL(string: "https://crewbase.jbacule.com/download/")!

    public enum ParseError: Error, Equatable {
        case invalidJSON
        case invalidVersion(String)
    }

    /// Decodes the feed and checks that its version is a valid Semantic Version.
    public static func parse(_ data: Data) throws -> UpdateFeed {
        let feed: UpdateFeed
        do {
            feed = try JSONDecoder().decode(UpdateFeed.self, from: data)
        } catch {
            throw ParseError.invalidJSON
        }
        guard SemanticVersion(feed.version) != nil else { throw ParseError.invalidVersion(feed.version) }
        return feed
    }

    public var semanticVersion: SemanticVersion? { SemanticVersion(version) }
}

/// What a check found.
public enum UpdateStatus: Equatable, Sendable {
    /// The running app is the feed's version or newer.
    case upToDate(latest: String)
    /// The feed has a newer version that this Mac can run.
    case available(UpdateFeed)
    /// The feed has a newer version, but it needs a newer macOS than this one.
    case requiresNewerSystem(UpdateFeed)
}

public enum UpdateCheck {
    /// Compares the feed with the running app. A version the app can't parse counts as 0.0.0, so a
    /// broken bundle still hears about real releases.
    public static func evaluate(_ feed: UpdateFeed, currentVersion: String,
                                systemVersion: OperatingSystemVersion = ProcessInfo.processInfo.operatingSystemVersion)
        -> UpdateStatus {
        let current = SemanticVersion(currentVersion) ?? SemanticVersion(major: 0, minor: 0, patch: 0)
        guard let latest = feed.semanticVersion, current < latest else { return .upToDate(latest: feed.version) }
        if let minimum = feed.minimumSystemVersion.flatMap(SemanticVersion.init) {
            let system = SemanticVersion(major: systemVersion.majorVersion, minor: systemVersion.minorVersion,
                                         patch: systemVersion.patchVersion)
            if system < minimum { return .requiresNewerSystem(feed) }
        }
        return .available(feed)
    }

    /// The background check runs once a day.
    public static let interval: TimeInterval = 24 * 60 * 60

    /// Whether a background check is due, given when the last one ran.
    public static func isDue(lastCheck: Date?, now: Date = Date()) -> Bool {
        guard let lastCheck else { return true }
        // A clock moved backwards also counts as due.
        return now.timeIntervalSince(lastCheck) >= interval || now < lastCheck
    }

    /// Downloads and parses the feed. Bypasses caches so a fresh release shows up at once.
    public static func fetch(from url: URL = UpdateFeed.url, session: URLSession = .shared) async throws -> UpdateFeed {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await session.data(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw URLError(.badServerResponse)
        }
        return try UpdateFeed.parse(data)
    }
}
