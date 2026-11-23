import XCTest
@testable import CrewbaseCore

final class UpdateFeedTests: XCTestCase {
    private func v(_ s: String) -> SemanticVersion {
        guard let version = SemanticVersion(s) else {
            XCTFail("couldn't parse \(s)")
            return SemanticVersion(major: 0, minor: 0, patch: 0)
        }
        return version
    }

    func testParsing() {
        XCTAssertEqual(v("1.2.3"), SemanticVersion(major: 1, minor: 2, patch: 3))
        XCTAssertEqual(v("v0.2.0"), SemanticVersion(major: 0, minor: 2, patch: 0))
        XCTAssertEqual(v(" 0.2 "), SemanticVersion(major: 0, minor: 2, patch: 0))
        XCTAssertEqual(v("1.0.0-beta.2").prerelease, ["beta", "2"])
        XCTAssertEqual(v("1.0.0+20261123"), SemanticVersion(major: 1, minor: 0, patch: 0))
        XCTAssertEqual(v("1.0.0-rc.1+build.5").description, "1.0.0-rc.1")
        for bad in ["", "v", "1.2.3.4", "1..2", "a.b.c", "1.2.x", "1.2.3-", "1.2.3-beta..1", "-1.2.3", "１.2.3"] {
            XCTAssertNil(SemanticVersion(bad), bad)
        }
    }

    func testOrdering() {
        XCTAssertLessThan(v("0.1.0"), v("0.2.0"))
        XCTAssertLessThan(v("0.9.0"), v("0.10.0")) // numeric, not string, comparison
        XCTAssertLessThan(v("1.9.9"), v("2.0.0"))
        XCTAssertLessThan(v("1.0.0"), v("1.0.1"))
        XCTAssertEqual(v("v1.0.0"), v("1.0.0"))
        XCTAssertFalse(v("1.0.0") < v("1.0.0+5"))
        XCTAssertFalse(v("1.0.0+5") < v("1.0.0"))
        // The Semantic Versioning spec's own precedence example.
        let chain = ["1.0.0-alpha", "1.0.0-alpha.1", "1.0.0-alpha.beta", "1.0.0-beta", "1.0.0-beta.2",
                     "1.0.0-beta.11", "1.0.0-rc.1", "1.0.0"].map(v)
        for (a, b) in zip(chain, chain.dropFirst()) {
            XCTAssertLessThan(a, b, "\(a) < \(b)")
            XCTAssertFalse(b < a, "\(b) !< \(a)")
        }
        XCTAssertEqual(chain.shuffled().sorted(), chain)
    }

    func testFeedParsing() throws {
        let json = """
        {
          "version": "0.2.0",
          "date": "2026-11-24",
          "minimumSystemVersion": "14.0",
          "downloadUrl": "https://crewbase.jbacule.com/download/0.2.0",
          "sha256": "abc123",
          "notesUrl": "https://crewbase.jbacule.com/changelog/#v0.2.0",
          "somethingNew": true
        }
        """
        let feed = try UpdateFeed.parse(Data(json.utf8))
        XCTAssertEqual(feed.version, "0.2.0")
        XCTAssertEqual(feed.date, "2026-11-24")
        XCTAssertEqual(feed.minimumSystemVersion, "14.0")
        XCTAssertEqual(feed.downloadUrl?.absoluteString, "https://crewbase.jbacule.com/download/0.2.0")
        XCTAssertEqual(feed.sha256, "abc123")
        XCTAssertEqual(feed.notesUrl?.fragment, "v0.2.0")
    }

    func testFeedWithNullsAndOnlyAVersion() throws {
        // Today's placeholder feed: nothing published yet.
        let placeholder = #"{"version":"0.1.0","date":"2026-11-23","minimumSystemVersion":"14.0","downloadUrl":null,"sha256":null,"notesUrl":"https://crewbase.jbacule.com/changelog/#v0.1.0"}"#
        let feed = try UpdateFeed.parse(Data(placeholder.utf8))
        XCTAssertNil(feed.downloadUrl)
        XCTAssertNil(feed.sha256)
        XCTAssertEqual(try UpdateFeed.parse(Data(#"{"version":"1.0.0"}"#.utf8)), UpdateFeed(version: "1.0.0"))
    }

    func testFeedErrors() {
        XCTAssertThrowsError(try UpdateFeed.parse(Data("<html>404</html>".utf8))) {
            XCTAssertEqual($0 as? UpdateFeed.ParseError, .invalidJSON)
        }
        XCTAssertThrowsError(try UpdateFeed.parse(Data(#"{"date":"2026-11-24"}"#.utf8))) {
            XCTAssertEqual($0 as? UpdateFeed.ParseError, .invalidJSON)
        }
        XCTAssertThrowsError(try UpdateFeed.parse(Data(#"{"version":"latest"}"#.utf8))) {
            XCTAssertEqual($0 as? UpdateFeed.ParseError, .invalidVersion("latest"))
        }
    }

    func testEvaluate() {
        let sonoma = OperatingSystemVersion(majorVersion: 14, minorVersion: 5, patchVersion: 0)
        let feed = UpdateFeed(version: "0.2.0", minimumSystemVersion: "14.0")
        XCTAssertEqual(UpdateCheck.evaluate(feed, currentVersion: "0.1.0", systemVersion: sonoma), .available(feed))
        XCTAssertEqual(UpdateCheck.evaluate(feed, currentVersion: "0.2.0", systemVersion: sonoma), .upToDate(latest: "0.2.0"))
        XCTAssertEqual(UpdateCheck.evaluate(feed, currentVersion: "0.3.0", systemVersion: sonoma), .upToDate(latest: "0.2.0"))
        XCTAssertEqual(UpdateCheck.evaluate(feed, currentVersion: "0.2.0-beta.1", systemVersion: sonoma), .available(feed))
        // An unreadable bundle version still hears about a release.
        XCTAssertEqual(UpdateCheck.evaluate(feed, currentVersion: "garbage", systemVersion: sonoma), .available(feed))

        let needsTahoe = UpdateFeed(version: "1.0.0", minimumSystemVersion: "26.0")
        XCTAssertEqual(UpdateCheck.evaluate(needsTahoe, currentVersion: "0.1.0", systemVersion: sonoma),
                       .requiresNewerSystem(needsTahoe))
    }

    func testIsDue() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertTrue(UpdateCheck.isDue(lastCheck: nil, now: now))
        XCTAssertFalse(UpdateCheck.isDue(lastCheck: now.addingTimeInterval(-3600), now: now))
        XCTAssertTrue(UpdateCheck.isDue(lastCheck: now.addingTimeInterval(-UpdateCheck.interval), now: now))
        XCTAssertTrue(UpdateCheck.isDue(lastCheck: now.addingTimeInterval(3600), now: now))
    }
}
