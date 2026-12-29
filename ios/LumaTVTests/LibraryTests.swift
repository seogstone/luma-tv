import XCTest
@testable import LumaTV

final class LibraryTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private var catalogue: Catalogue {
        .sample(file: URL(fileURLWithPath: "/synthetic/Sample.mp4"), now: now)
    }

    func testFavouritesAreIndependentAndRemoveOnlyTheSelectedService() throws {
        var state = Library()
        state.service = try Service(kind: .playlist, address: "https://playlist.invalid/example")
        state.local.favourites = ["one"]
        state.sample.favourites = ["sample-2"]
        state.selection = .sample
        let copy = try JSONDecoder().decode(Library.self, from: JSONEncoder().encode(state))
        XCTAssertEqual(copy.preferences.favourites, ["sample-2"])
        state.remove(.local)
        XCTAssertNil(state.service)
        XCTAssertEqual(state.preferences.favourites, ["sample-2"])
        XCTAssertEqual(state.selection, .sample)
        state.remove(.sample)
        XCTAssertNil(state.selection)
        XCTAssertTrue(state.local.favourites.isEmpty)
    }

    func testSearchMatchesUpcomingProgrammesAndHonoursCategoryVisibility() {
        var prefs = Preferences()
        let guide = catalogue
        func search(_ query: String, in section: SectionFilter = .all) -> [String] {
            section.channels(in: guide, preferences: prefs, history: Array(guide.channels.reversed()),
                             query: query, now: now).map(\.name)
        }
        XCTAssertEqual(search("  ICEBOUND "), ["Northlight"])
        XCTAssertEqual(search("", in: .sports), ["Stadium", "Relay"])
        XCTAssertEqual(search("relay", in: .category("News")), [])
        XCTAssertEqual(search("", in: .recent).first, "Front Page")
        prefs.favourites = ["sample-0", "sample-1"]
        prefs.hidden = ["Documentary"]
        XCTAssertEqual(search("", in: .favourites), ["Stadium"])
        XCTAssertEqual(search("icebound", in: .recent), [])
        XCTAssertEqual(search("northlight"), [])
    }

    func testNoFutureShowIsPresentedAsLive() throws {
        let item = try XCTUnwrap(catalogue.channels.first)
        let guide = Guide(programmes: [Programme(channelID: item.id, title: "Tomorrow",
            start: now.addingTimeInterval(600), end: now.addingTimeInterval(1800), summary: nil)])
        XCTAssertNil(guide.current(item, at: now))
        XCTAssertEqual(guide.current(item, at: now.addingTimeInterval(600))?.title, "Tomorrow")
        XCTAssertNil(guide.current(item, at: now.addingTimeInterval(1800)))
    }
}
