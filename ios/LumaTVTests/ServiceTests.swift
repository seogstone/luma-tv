import Foundation
import XCTest
@testable import LumaTV

final class ServiceTests: XCTestCase {
    private let address = "https://tv.example.org:8443/path"
    private let playlist = Data("""
    #EXTM3U url-tvg="guide.xml"
    #EXTINF:-1 tvg-id="channel-1",Coast
    https://cdn.example.org/one.m3u8
    """.utf8)

    func testXtreamEndpointsKeepServerPathAndEncodeQueryFields() throws {
        let login = try Service(kind: .xtream, address: address + "/player_api.php",
                                username: "a+b &c", password: "a#b&x=true%")
        for endpoint: Service.Endpoint in [.streams, .categories, .playlist, .xmltv] {
            let url = try login.endpoint(endpoint)
            let parts = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false))
            let query = try XCTUnwrap(parts.queryItems)
            XCTAssertEqual(parts.host, "tv.example.org")
            XCTAssertEqual(parts.port, 8443)
            XCTAssertTrue(parts.percentEncodedQuery?.contains("a%2Bb%20%26c") == true)
            XCTAssertEqual(query.first { $0.name == "username" }?.value, login.username)
            XCTAssertEqual(query.first { $0.name == "password" }?.value, login.password)
            XCTAssertFalse(query.contains { $0.name == "x" })
            switch endpoint {
            case .streams, .categories:
                XCTAssertEqual(parts.path, "/path/player_api.php")
                XCTAssertEqual(query.first { $0.name == "action" }?.value,
                               endpoint == .streams ? "get_live_streams" : "get_live_categories")
            case .playlist:
                XCTAssertEqual(parts.path, "/path/get.php")
                XCTAssertEqual(query.first { $0.name == "type" }?.value, "m3u_plus")
                XCTAssertEqual(query.first { $0.name == "output" }?.value, "m3u8")
            case .xmltv:
                XCTAssertEqual(parts.path, "/path/xmltv.php")
                XCTAssertEqual(query.count, 2)
            }
        }
    }

    func testInvalidDetailsAreRejectedBeforeNetworkUse() throws {
        for address in ["", "missing-scheme.example.org", "http://tv.example.org", "https://tv.example.org/a b",
                        "https://person@tv.example.org", "https://tv.example.org/#fragment", "file:///invalid"] {
            XCTAssertThrowsError(try Service(kind: .playlist, address: address))
        }
        XCTAssertThrowsError(try Service(kind: .xtream, address: address, username: "guest"))
        XCTAssertThrowsError(try Service(kind: .xtream, address: address + "?bad=x", username: "a", password: "b"))
        XCTAssertThrowsError(try Service(kind: .playlist, address: address, epg: "http://guide.example.org"))
        XCTAssertThrowsError(try Service(source: nil)) { error in
            XCTAssertEqual(error as? ServiceError, .noService)
        }
        let m3u = try Service(kind: .playlist, address: address, username: "ignore", password: "ignore")
        XCTAssertTrue(m3u.username.isEmpty && m3u.password.isEmpty)
    }

    func testSameOriginComparesSchemeHostAndEffectivePort() {
        let original = URL(string: "https://tv.example.org/list")!
        XCTAssertTrue(Provider.sameOrigin(original, URL(string: "https://TV.example.org:443/new?x=1")!))
        for next in ["http://tv.example.org", "https://tv.example.org:8443",
                     "https://tv.example.org.other.example.org", "https://tv.example.org@other.example.org"] {
            XCTAssertFalse(Provider.sameOrigin(original, URL(string: next)!))
        }
    }

    func testLinkedXtreamUsesAPIAndDefaultXMLTVWithoutCategorySupport() async throws {
        let source = ProfileSource(id: "example", version: 1, kind: "Xtream", url: address,
                                   username: "demo", password: "example", epg: "")
        let service = try Service(source: source)
        let provider = Provider { url, _ in
            if url == (try service.endpoint(.categories)) { throw ServiceError.connection }
            XCTAssertEqual(url, try service.endpoint(.streams))
            return Data(#"[{"name":"Coast","stream_id":7,"category_name":"Travel"}]"#.utf8)
        }
        let result = try await provider.load(service)
        XCTAssertEqual(result.channels.map(\.category), ["Travel"])
        XCTAssertEqual(result.channels.first?.url.path, "/path/live/demo/example/7.m3u8")
        XCTAssertEqual(result.guideURL, try service.endpoint(.xmltv))
    }

    func testPlaylistFallbackAfterUnavailableXtreamAPI() async throws {
        let service = try Service(kind: .xtream, address: address, username: "demo", password: "example")
        let provider = Provider { [playlist] url, _ in
            if url == (try service.endpoint(.streams)) { throw ServiceError.connection }
            XCTAssertEqual(url, try service.endpoint(.playlist))
            return playlist
        }
        let result = try await provider.load(service)
        XCTAssertEqual(result.channels.map(\.name), ["Coast"])
        XCTAssertEqual(result.guideURL?.absoluteString, address + "/guide.xml")
    }

    func testNoCredentialRetryAfterAccessDeniedOrUnsafeRedirect() async throws {
        let service = try Service(kind: .xtream, address: address, username: "demo", password: "example")
        for failure: ServiceError in [.denied, .redirect] {
            let provider = Provider { url, _ in
                XCTAssertEqual(url, try service.endpoint(.streams))
                throw failure
            }
            do {
                _ = try await provider.load(service)
                XCTFail("Expected a service error.")
            } catch {
                XCTAssertEqual(error as? ServiceError, failure)
            }
        }
    }

    func testM3UAutomaticAndManualListings() async throws {
        let list = address + "/list.m3u"
        let otherOrigin = "https://guide.example.org/guide.xml"
        for (embedded, manual, expected) in [
            ("guide.xml", "", Optional(address + "/guide.xml")),
            (otherOrigin, "", nil),
            ("guide.xml", otherOrigin, Optional(otherOrigin))
        ] {
            let service = try Service(kind: .playlist, address: list, epg: manual)
            let provider = Provider { url, _ in
                if url == service.server {
                    return Data("""
                    #EXTM3U url-tvg="\(embedded)"
                    #EXTINF:-1 tvg-id="channel-1",Coast
                    https://cdn.example.org/one.m3u8
                    """.utf8)
                }
                XCTAssertEqual(url.absoluteString, expected)
                return Data("""
                <tv><programme channel="channel-1" start="20260101090000 +0000" stop="20260101100000 +0000">
                <title>Field notes</title></programme></tv>
                """.utf8)
            }
            let catalogue = try await provider.load(service)
            XCTAssertEqual(catalogue.guideURL?.absoluteString, expected)
            if let guideURL = catalogue.guideURL {
                let guide = try await provider.listings(guideURL)
                let channel = try XCTUnwrap(catalogue.channels.first)
                XCTAssertEqual(guide.schedule(for: channel, at: .distantPast).first?.title, "Field notes")
            }
        }
    }

    func testSampleHasCurrentAndNextListingsAndNoRemoteMedia() throws {
        let now = Date(timeIntervalSince1970: 1_800_001_000)
        let file = URL(fileURLWithPath: "/sample.mp4")
        let demo = Catalogue.sample(file: file, now: now)
        XCTAssertNil(demo.guideURL)
        XCTAssertFalse(demo.channels.isEmpty)
        XCTAssertEqual(Set(demo.channels.map(\.id)).count, demo.channels.count)
        for channel in demo.channels {
            XCTAssertEqual(channel.url, file)
            let schedule = demo.guide.schedule(for: channel, at: now)
            let current = try XCTUnwrap(schedule.first)
            XCTAssertLessThanOrEqual(current.start, now)
            XCTAssertGreaterThan(current.end, now)
            XCTAssertEqual(schedule.dropFirst().first?.start, current.end)
        }
    }
}
