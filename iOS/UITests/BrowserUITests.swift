#if targetEnvironment(simulator)
import XCTest

/// Drive a disposable private session so the UI tests also work on repeat
/// runs without erasing other saved tabs or leaving a stale test URL.
final class BrowserUITests: XCTestCase {
    @MainActor
    func testBrowseAndManageTabs() async throws {
        continueAfterFailure = false
        let server = try LoopbackServer()
        defer { server.stop() }
        let url = try await server.start()
        let app = XCUIApplication()
        app.launch()
        let menu = app.buttons["menu"]
        XCTAssertTrue(menu.waitForExistence(timeout: 15))
        menu.tap()
        let privateMode = app.buttons["Private Browsing"]
        XCTAssertTrue(privateMode.waitForExistence(timeout: 8))
        privateMode.tap()
        let start = app.buttons["startSearch"]
        XCTAssertTrue(start.waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["startHistory"].exists)
        start.tap()
        let field = app.textFields["addressField"]
        XCTAssertTrue(field.waitForExistence(timeout: 8))
        field.tap()
        field.typeText(url.absoluteString + "\n")
        let web = app.webViews["webPage"]
        XCTAssertTrue(web.links["Next page"].waitForExistence(timeout: 25))
        web.links["Next page"].tap()
        let address = app.buttons["address"]
        func waitForAddress(_ target: URL) async {
            let loaded = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", target.absoluteString), object: address)
            await fulfillment(of: [loaded], timeout: 15)
        }
        await waitForAddress(url.appending(path: "next"))
        app.buttons["back"].tap()
        await waitForAddress(url)
        XCTAssertTrue(web.links["Open child"].waitForExistence(timeout: 10))
        web.links["Open child"].tap()
        await waitForAddress(url.appending(path: "child"))
        let tree = app.tables["tabTree"]
        if !tree.exists { app.buttons["tabs"].tap() }
        XCTAssertTrue(tree.waitForExistence(timeout: 8))
        let parent = tree.cells["tab-0"]
        XCTAssertTrue(parent.waitForExistence(timeout: 8))
        XCTAssertTrue(tree.cells["tab-1"].exists)
        parent.tap()
        await waitForAddress(url)

        // WebKit can report an invalid AX hit point after reattaching a page
        // even when the native link frame is visible. Tap its actual center.
        func tapVisibleLink(_ label: String) {
            let link = web.links[label]
            XCTAssertTrue(link.waitForExistence(timeout: 8))
            let frame = link.frame
            XCTAssertTrue(web.frame.contains(frame))
            app.coordinate(withNormalizedOffset: .zero).withOffset(
                CGVector(dx: frame.midX - app.frame.minX, dy: frame.midY - app.frame.minY)
            ).tap()
        }
        // Exercise both the download attribute and an ordinary link with a
        // Content-Disposition attachment, then use the original page again.
        for label in ["Download file", "Attachment"] {
            tapVisibleLink(label)
            XCTAssertTrue(app.alerts.firstMatch.waitForExistence(timeout: 8))
            app.alerts.buttons["Cancel"].tap()
            await waitForAddress(url)
            XCTAssertFalse(app.buttons["Try Again"].exists)
        }
        // An attachment in a new tab has no committed document. Cancelling
        // must release the empty view while leaving its parent usable.
        for _ in 1...4 {
            tapVisibleLink("New report")
            XCTAssertTrue(app.alerts.firstMatch.waitForExistence(timeout: 8))
            app.alerts.buttons["Cancel"].tap()
            XCTAssertTrue(start.waitForExistence(timeout: 8))
            XCTAssertFalse(web.exists)
            if !tree.exists { app.buttons["tabs"].tap() }
            XCTAssertTrue(parent.waitForExistence(timeout: 8))
            parent.tap()
            await waitForAddress(url)
        }
        tapVisibleLink("Next page")
        await waitForAddress(url.appending(path: "next"))
        menu.tap()
        // Wide iPads also expose a "Leave Private" button in the sidebar.
        let leave = app.buttons.matching(NSPredicate(format: "label == %@ AND identifier != %@",
                                                      "Leave Private", "privacy")).firstMatch
        XCTAssertTrue(leave.waitForExistence(timeout: 5))
        leave.tap()
        XCTAssertTrue(menu.waitForExistence(timeout: 5))
        XCTAssertFalse((app.buttons["tabs"].value as? String)?.contains("Private") ?? false)
    }

    @MainActor
    func testSpacesAndCommands() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launch()
        let tabs = app.buttons["tabs"]
        XCTAssertTrue(tabs.waitForExistence(timeout: 15))
        if app.frame.width > 650 {
            XCUIDevice.shared.orientation = .landscapeLeft
        }
        defer { XCUIDevice.shared.orientation = .portrait }
        let tree = app.tables["tabTree"]
        if !tree.exists { tabs.tap() }
        XCTAssertTrue(tree.waitForExistence(timeout: 6))
        let spaces = app.buttons["spaces"]
        spaces.tap()
        app.buttons["New Space"].tap()
        let name = app.textFields["spaceName"]
        XCTAssertTrue(name.waitForExistence(timeout: 6))
        name.typeText("Reading")
        app.alerts.buttons["Create Isolated Space"].tap()
        XCTAssertEqual(spaces.value as? String, "Reading")
        if app.buttons["closeTabs"].exists { app.buttons["closeTabs"].tap() }
        app.buttons["startCommands"].tap()
        let field = app.textFields["addressField"]
        XCTAssertTrue(field.waitForExistence(timeout: 8))
        field.typeText("settings\n")
        let settings = app.navigationBars["Settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 8))
        settings.buttons.firstMatch.tap()
        if !tree.exists { tabs.tap() }
        spaces.tap()
        app.buttons["Delete Space"].tap()
        app.alerts.buttons["Delete Space"].tap()
        XCTAssertTrue(tree.waitForExistence(timeout: 8))
        XCTAssertNotEqual(spaces.value as? String, "Reading")
    }
}
#endif
