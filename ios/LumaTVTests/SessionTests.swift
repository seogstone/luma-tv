#if os(iOS) && !SWIFT_PACKAGE
import Foundation
import XCTest
@testable import LumaTV

/// Exercise the real session and both parsers without opening a socket, opening
/// the player's URLs, or reading/writing a developer's Keychain.
private actor SessionHousehold {
    private var revoked: String?
    private var failSecond = true
    private(set) var playlists: [String] = []

    func revoke(_ viewer: String) { revoked = viewer }

    func respond(_ request: URLRequest) throws -> (Data, Int) {
        guard let data = request.httpBody,
              let body = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let action = body["action"] as? String else { throw ProfileError.malformed }
        if action == "start" {
            let name = (body["code"] as? String) == "000001" ? "Alex" : "Blair"
            return (Data(#"{"ticket":"\#(name)","phrase":"quiet moon","expiresIn":300}"#.utf8), 200)
        }
        guard ["poll", "sync"].contains(action),
              let name = body[action == "poll" ? "ticket" : "token"] as? String,
              ["Alex", "Blair"].contains(name) else { throw ProfileError.malformed }
        if name == revoked { return (Data("{}".utf8), 401) }
        let colour = name == "Alex" ? "Sky" : "Gold"
        let snapshot = """
        {"status":"approved","token":"\(name)","revision":1,
         "profile":{"id":"\(name)","name":"\(name)","accent":"\(colour)","preview":false},
         "source":{"id":"list-\(name)","kind":"M3U","url":"https://tv.invalid/\(name).m3u"}}
        """
        return (Data(snapshot.utf8), 200)
    }

    func fetch(_ url: URL) throws -> Data {
        guard url.host == "tv.invalid" else { throw ServiceError.invalidAddress }
        let name = url.deletingPathExtension().lastPathComponent
        playlists.append(name)
        if name == "Blair", failSecond {
            failSecond = false
            throw ServiceError.connection
        }
        return Data("#EXTM3U\n#EXTINF:-1 group-title=\"News\",\(name) News\nhttps://tv.invalid/\(name).m3u8\n".utf8)
    }
}

final class SessionTests: XCTestCase {
    @MainActor
    private func makeSession(_ fixture: SessionHousehold) -> Session {
        let session = Session(
            profiles: ProfileClient { try await fixture.respond($0) },
            provider: Provider { url, _ in try await fixture.fetch(url) },
            isolated: true
        )
        session.open()
        return session
    }

    @MainActor
    private func settle(_ session: Session) async throws {
        for _ in 0..<500 {
            if !session.busy { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTFail("Session did not finish opening the fixture playlist within ten seconds.")
        session.reset()
    }

    @MainActor
    private func link(_ code: String, to session: Session) async throws {
        let challenge = try await session.profiles.start(
            code: code, device: "iPhone", installation: session.library.installation
        )
        XCTAssertEqual(challenge.phrase, "quiet moon")
        let approved = try await session.profiles.poll(challenge)
        try session.link(XCTUnwrap(approved))
        try await settle(session)
    }

    @MainActor
    func testFailedSwitchRetriesOnlyTheRequestedViewer() async throws {
        let fixture = SessionHousehold()
        let session = makeSession(fixture)
        try await link("000001", to: session)
        XCTAssertEqual(session.library.selection, .profile("Alex"))
        XCTAssertEqual(session.preferences.accent, "Sky")
        XCTAssertFalse(session.preferences.preview)
        XCTAssertEqual(session.catalogue?.channels.first?.name, "Alex News")
        XCTAssertNil(session.library.viewer?.source)

        try await link("000002", to: session)
        XCTAssertNotNil(session.failure)
        XCTAssertNil(session.library.selection)
        XCTAssertNil(session.catalogue)
        XCTAssertNil(session.playback.channel)
        let retry = try XCTUnwrap(session.retrySelection)
        XCTAssertEqual(retry, .profile("Blair"))
        session.select(retry)
        try await settle(session)
        XCTAssertNil(session.failure)
        XCTAssertNil(session.retrySelection)
        XCTAssertEqual(session.library.selection, .profile("Blair"))
        XCTAssertEqual(session.catalogue?.channels.first?.name, "Blair News")
        XCTAssertEqual(session.preferences.accent, "Gold")

        session.select(.profile("Alex"))
        try await settle(session)
        XCTAssertEqual(session.preferences.accent, "Sky")
        XCTAssertEqual(session.library.profiles.count, 2)
        let requested = await fixture.playlists
        XCTAssertEqual(requested, ["Alex", "Blair", "Blair", "Alex"])
    }

    @MainActor
    func testRevocationDuringRefreshClearsViewerAndDismissesControls() async throws {
        let fixture = SessionHousehold()
        let session = makeSession(fixture)
        try await link("000001", to: session)
        XCTAssertNotNil(session.catalogue)
        session.page = .guide
        session.query = "News"
        await fixture.revoke("Alex")
        do {
            try await session.update()
            XCTFail("Revocation should interrupt the refresh")
        } catch ProfileError.revoked {
            // Expected for the fixture's 401.
        }
        XCTAssertFalse(session.syncing)
        XCTAssertNil(session.page)
        XCTAssertNil(session.library.selection)
        XCTAssertTrue(session.library.profiles.isEmpty)
        XCTAssertNil(session.catalogue)
        XCTAssertNil(session.retrySelection)
        XCTAssertTrue(session.query.isEmpty)
        XCTAssertTrue(session.history.isEmpty)
        let requested = await fixture.playlists
        XCTAssertEqual(requested, ["Alex"])
    }
}
#endif
