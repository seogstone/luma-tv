import XCTest

final class LumaTVUITests: XCTestCase {
    @MainActor
    func testOfflineGuideAndPlayback() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-offline-ui-test", "-AppleLanguages", "(en)", "-AppleLocale", "en_GB"]
        app.launch()
        func tap(_ id: String) {
            let button = app.buttons[id]
            XCTAssertTrue(button.waitForExistence(timeout: 12), "Expected \(id)")
            button.tap()
        }
        func capture(_ name: String) {
            let attachment = XCTAttachment(screenshot: app.screenshot())
            attachment.name = name
            attachment.lifetime = .keepAlways
            add(attachment)
        }

        XCTAssertTrue(app.buttons["sample"].waitForExistence(timeout: 15))
        capture("Welcome")
        tap("sample")
        XCTAssertTrue(app.buttons["watch.sample-0"].waitForExistence(timeout: 10))
        capture("Sample guide")
        tap("favourite.sample-0")
        tap("filter.Favourites")
        XCTAssertTrue(app.buttons["watch.sample-0"].exists)
        XCTAssertFalse(app.buttons["watch.sample-1"].exists)
        tap("filter.All channels")
        tap("service")
        XCTAssertTrue(app.buttons["Refresh channels"].waitForExistence(timeout: 5))
        capture("Service menu")
        tap("TV guide")
        tap("Close")
        tap("watch.sample-0")
        let player = app.buttons["player.expand"]
        XCTAssertTrue(player.waitForExistence(timeout: 12))
        let ready = NSPredicate(format: "value == 'Aurora watch'")
        let playing = XCTNSPredicateExpectation(predicate: ready, object: player)
        XCTAssertEqual(XCTWaiter.wait(for: [playing], timeout: 15), .completed)
        capture("Playing preview")
        tap("player.expand")
        XCTAssertTrue(app.buttons["player.collapse"].waitForExistence(timeout: 10))
        capture("Full screen")
        tap("player.collapse")
        tap("Stop preview")
        tap("search")
        let query = app.textFields["query"]
        XCTAssertTrue(query.waitForExistence(timeout: 5))
        query.tap()
        query.typeText("Relay")
        XCTAssertTrue(app.buttons["watch.sample-4"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["watch.sample-0"].exists)
    }
}
