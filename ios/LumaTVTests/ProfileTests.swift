import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import LumaTV

/// All requests terminate here. The fixtures represent fictitious viewers and
/// services on reserved domains, and require no household, network or Keychain.
private actor ProfileFixture {
    private var responses: [(Int, String)]
    private(set) var requests: [URLRequest] = []

    init(_ responses: [(Int, String)]) { self.responses = responses }

    func send(_ request: URLRequest) throws -> (Data, Int) {
        requests.append(request)
        guard !responses.isEmpty else { throw ProfileError.connection }
        let (status, body) = responses.removeFirst()
        return (Data(body.utf8), status)
    }

    nonisolated var client: ProfileClient {
        ProfileClient { try await self.send($0) }
    }
}

final class ProfileTests: XCTestCase {
    private let install = UUID().uuidString.lowercased()
    private let challenge = (200, #"{"ticket":"waiting","phrase":"silver kite","expiresIn":360}"#)
    private let a = String(repeating: "a", count: 64)
    private let b = String(repeating: "b", count: 64)
    private let c = String(repeating: "c", count: 64)
    private let service = #"""
    {"id":"station-list","version":4,"kind":"Xtream","url":"https://tv.invalid",
     "username":"test-viewer","password":"placeholder","epg":"https://tv.invalid/guide"}
    """#

    private func reply(revision: Int = 1, favourites: [String] = [], source: String = "null") -> String {
        let ids = favourites.map { "\"\($0)\"" }.joined(separator: ",")
        let grant = revision == 1 ? #""token":"synthetic-grant","# : ""
        return """
        {"status":"approved",\(grant)"revision":\(revision),"source":\(source),
         "profile":{"id":"viewer1","name":"Ari","favourites":[\(ids)],"hidden":["Drama"],
                    "preview":false,"accent":"Sky","quality":"Steady start"}}
        """
    }

    private func begin(_ client: ProfileClient) async throws -> PendingLink {
        try await client.start(code: "012345", device: "iPhone", installation: install)
    }

    private func approve(_ client: ProfileClient) async throws -> LinkedProfile {
        let link = try await begin(client)
        let result = try await client.poll(link)
        return try XCTUnwrap(result)
    }

    private func body(_ request: URLRequest) throws -> [String: Any] {
        let data = try XCTUnwrap(request.httpBody)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private func expect(_ error: ProfileError, _ work: () async throws -> Void) async {
        do {
            try await work()
            XCTFail("Expected a profile error")
        } catch let received as ProfileError {
            XCTAssertEqual(received, error)
        } catch {
            XCTFail("Unexpected error type")
        }
    }

    func testApprovalPullServiceReassignmentAndUnlink() async throws {
        let playlist = #"{"id":"new-list","kind":"M3U","url":"https://play.invalid/list.m3u","epg":null}"#
        let fixture = ProfileFixture([
            challenge, (200, #"{"status":"pending"}"#),
            (200, reply(favourites: [a], source: service)),
            (200, reply(revision: 2, source: playlist)), (200, "{}")
        ])
        let client = fixture.client
        let link = try await begin(client)
        XCTAssertEqual(link.phrase, "silver kite")
        XCTAssertLessThanOrEqual(link.expiresAt.timeIntervalSinceNow, 300)
        let pending = try await client.poll(link)
        XCTAssertNil(pending)
        let approved = try await client.poll(link)
        let profile = try XCTUnwrap(approved)
        XCTAssertEqual(profile.id, "viewer1")
        XCTAssertEqual(profile.name, "Ari")
        XCTAssertEqual(profile.favourites, [a])
        XCTAssertEqual(profile.hidden, ["Drama"])
        XCTAssertEqual(profile.accent, "Sky")
        XCTAssertFalse(profile.preview)
        XCTAssertEqual(profile.source?.kind, "Xtream")
        XCTAssertEqual(profile.source?.epg, "https://tv.invalid/guide")
        XCTAssertEqual(profile.sourceVersion, 4)
        let login = try Service(source: profile.source)
        XCTAssertEqual(login.kind, .xtream)
        XCTAssertEqual(login.guideURL?.host, "tv.invalid")

        let persisted = try JSONEncoder().encode(profile)
        let grant = try JSONDecoder().decode(LinkedProfile.self, from: persisted)
        XCTAssertEqual(grant, profile.grantOnly)
        XCTAssertNil(grant.source)
        XCTAssertFalse(String(decoding: persisted, as: UTF8.self).contains("placeholder"))
        let updated = try await client.sync(grant)
        XCTAssertEqual(updated.source?.kind, "M3U")
        XCTAssertEqual(try Service(source: updated.source).kind, .playlist)
        XCTAssertEqual(updated.source?.epg, "")
        XCTAssertEqual(updated.sourceID, "new-list")
        XCTAssertEqual(updated.sourceVersion, 1)
        try await client.unlink(updated)

        let requests = await fixture.requests
        guard requests.count == 5 else { return XCTFail("Wrong request count") }
        for request in requests {
            XCTAssertEqual(request.url?.absoluteString, "https://luma.grwst.one/api/tv")
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Cache-Control"), "no-store")
            XCTAssertFalse(String(decoding: try XCTUnwrap(request.httpBody), as: UTF8.self).contains("tv.invalid"))
        }
        XCTAssertEqual(try body(requests[0]) as? [String: String], [
            "action": "start", "code": "012345", "device": "iPhone", "installation": install
        ])
        XCTAssertEqual(try body(requests[1]) as? [String: String], ["action": "poll", "ticket": "waiting"])
        let pull = try body(requests[3])
        XCTAssertEqual(Set(pull.keys), ["action", "token", "revision", "changes"])
        XCTAssertEqual((pull["changes"] as? [String: Any])?.count, 0)
        XCTAssertEqual(try body(requests[4]) as? [String: String], ["action": "unlink", "token": "synthetic-grant"])
    }

    func testConflictPreservesAnotherDevicesFavourites() async throws {
        let fixture = ProfileFixture([
            challenge, (200, reply(favourites: [a], source: service)),
            (409, reply(revision: 2, favourites: [a, b], source: service)),
            (200, reply(revision: 3, favourites: [b, c], source: service))
        ])
        let original = try await approve(fixture.client)
        let merged = try await fixture.client.sync(original, favourites: [c])
        XCTAssertEqual(merged.favourites, [b, c])
        let requests = await fixture.requests
        let retry = try body(XCTUnwrap(requests.last))
        XCTAssertEqual(retry["revision"] as? Int, 2)
        XCTAssertEqual(retry["changes"] as? [String: [String]], ["favourites": [b, c]])
        XCTAssertEqual((retry["favouriteLabels"] as? [String: String])?.count, 0)
    }

    func testPushSendsOnlyEditedFieldsAndSafeLabels() async throws {
        let updated = reply(revision: 2, favourites: [a, b], source: service)
            .replacingOccurrences(of: "Sky", with: "Rose")
            .replacingOccurrences(of: "Drama", with: "Music")
            .replacingOccurrences(of: "false", with: "true")
        let fixture = ProfileFixture([
            challenge, (200, reply(source: service)), (200, updated), (200, updated)
        ])
        let original = try await approve(fixture.client)
        let edits = ProfileChanges(
            hidden: ["Music"], preview: true, accent: "Rose",
            favouriteLabels: [a: "Nightly News", b: "https://tv.invalid/list", c: "Not a favourite"]
        )
        let saved = try await fixture.client.sync(original, favourites: [a, b], settings: edits)
        XCTAssertEqual(saved.accent, "Rose")
        XCTAssertTrue(saved.preview)
        XCTAssertEqual(saved.hidden, ["Music"])
        _ = try await fixture.client.sync(saved, favourites: [a, b], settings: edits)
        let requests = await fixture.requests
        guard requests.count == 4 else { return XCTFail("Wrong request count") }
        let payload = try body(requests[2])
        XCTAssertEqual(payload["favouriteLabels"] as? [String: String], [a: "Nightly News"])
        let changes = try XCTUnwrap(payload["changes"] as? [String: Any])
        XCTAssertEqual(Set(changes.keys), ["favourites", "hidden", "accent", "preview"])
        XCTAssertEqual(changes["hidden"] as? [String], ["Music"])
        XCTAssertEqual(changes["preview"] as? Bool, true)
        XCTAssertEqual(changes["accent"] as? String, "Rose")
        XCTAssertEqual((try body(requests[3])["changes"] as? [String: Any])?.count, 0)
    }

    func testOverlappingAccentEditsAndUnsafeGroupsAreRejected() async throws {
        let conflicting = reply(revision: 2, source: service).replacingOccurrences(of: "Sky", with: "Gold")
        let fixture = ProfileFixture([challenge, (200, reply(source: service)), (409, conflicting)])
        let original = try await approve(fixture.client)
        await expect(.malformed) {
            _ = try await fixture.client.sync(original, settings: .init(hidden: ["token=example"]))
        }
        await expect(.conflict) {
            _ = try await fixture.client.sync(original, settings: .init(accent: "Mint"))
        }
        let count = await fixture.requests.count
        XCTAssertEqual(count, 3)
    }

    func testRevocationAndUnassignedViewer() async throws {
        let client = ProfileFixture([challenge, (200, reply()), (401, "{}")]).client
        let viewer = try await approve(client)
        XCTAssertNil(viewer.source)
        await expect(.revoked) { _ = try await client.sync(viewer) }
    }

    func testSwitchingViewersKeepsTheirPreferencesSeparateAndForgetsRemovedGrants() async throws {
        let first = reply(favourites: [a], source: service)
        let second = reply(favourites: [b], source: service)
            .replacingOccurrences(of: "viewer1", with: "viewer2")
            .replacingOccurrences(of: "synthetic-grant", with: "alternate-grant")
        let client = ProfileFixture([challenge, (200, first), challenge, (200, second)]).client
        var library = Library()
        library.store(try await approve(client))
        library.store(try await approve(client))
        library.selection = .profile("viewer2")
        XCTAssertEqual(library.preferences.favourites, [b])
        XCTAssertNil(library.viewer?.source)
        library.selection = .profile("viewer1")
        XCTAssertEqual(library.preferences.favourites, [a])
        library.remove(.profile("viewer1"))
        XCTAssertNil(library.selection)
        XCTAssertTrue(library.preferences.favourites.isEmpty)
        let encoded = String(decoding: try JSONEncoder().encode(library), as: UTF8.self)
        XCTAssertFalse(encoded.contains("synthetic-grant"))
        XCTAssertFalse(encoded.contains("tv.invalid"))
        XCTAssertTrue(encoded.contains("alternate-grant"))
    }

    func testInsecureTVServiceOrGuideIsDetectedWithoutConnecting() async throws {
        for key in ["url", "epg"] {
            let insecure = service.replacingOccurrences(of: "\"\(key)\":\"https:", with: "\"\(key)\":\"http:")
            let fixture = ProfileFixture([challenge, (200, reply(source: insecure))])
            let profile = try await approve(fixture.client)
            XCTAssertEqual(profile.source?.usesHTTP, true)
            XCTAssertThrowsError(try Service(source: profile.source)) {
                XCTAssertEqual($0 as? ServiceError, .invalidAddress)
            }
            let requests = await fixture.requests
            XCTAssertEqual(requests.map { $0.url?.host }, ["luma.grwst.one", "luma.grwst.one"])
        }
    }

    func testRevisionRaceStopsAfterOneRetryAndNeverReplaysToAnotherService() async throws {
        let initial = (200, reply(favourites: [a], source: service))
        let retry = (409, reply(revision: 2, favourites: [a, b], source: service))
        let race = ProfileFixture([challenge, initial, retry, retry])
        let profile = try await approve(race.client)
        await expect(.conflict) {
            _ = try await race.client.sync(profile, favourites: [self.c])
        }
        let count = await race.requests.count
        XCTAssertEqual(count, 4)

        let replacement = service.replacingOccurrences(of: "station-list", with: "alternate")
        let changed = ProfileFixture([(409, reply(revision: 3, favourites: [b], source: replacement))])
        let result = try await changed.client.sync(profile, favourites: [c])
        XCTAssertEqual(result.sourceID, "alternate")
        XCTAssertEqual(result.favourites, [b])
        let requests = await changed.requests.count
        XCTAssertEqual(requests, 1)
    }

    func testInvalidCodeAndDeniedOrExpiredApprovals() async throws {
        let fixture = ProfileFixture([challenge, (200, #"{"status":"declined"}"#)])
        let client = fixture.client
        for code in ["12345", "1234567", "12345x", "１２３４５６"] {
            await expect(.invalidCode) {
                _ = try await client.start(code: code, device: "iPhone", installation: self.install)
            }
        }
        let count = await fixture.requests.count
        XCTAssertEqual(count, 0)
        await expect(.expired) { _ = try await self.approve(client) }
        await expect(.otherHousehold) { _ = try await self.begin(ProfileFixture([(403, "{}")]).client) }
        await expect(.throttled) { _ = try await self.begin(ProfileFixture([(429, "{}")]).client) }
        await expect(.connection) { _ = try await self.begin(ProfileFixture([(307, "{}")]).client) }
    }

    func testRejectsBadSnapshotsAndViewerSubstitution() async throws {
        let unsafe = service.replacingOccurrences(of: "https://tv.invalid", with: "file:///example")
        for response in [reply(source: unsafe), reply(favourites: ["invalid"]), reply(revision: 2),
                         reply().replacingOccurrences(of: #""source":null,"#, with: "")] {
            await expect(.malformed) {
                _ = try await self.approve(ProfileFixture([self.challenge, (200, response)]).client)
            }
        }
        let wrong = reply(revision: 2).replacingOccurrences(of: "viewer1", with: "viewer2")
        let client = ProfileFixture([challenge, (200, reply()), (200, wrong)]).client
        let viewer = try await approve(client)
        await expect(.malformed) { _ = try await client.sync(viewer) }
        await expect(.tooLarge) {
            _ = try await self.begin(ProfileFixture([(200, String(repeating: " ", count: 1_048_577))]).client)
        }
    }
}
