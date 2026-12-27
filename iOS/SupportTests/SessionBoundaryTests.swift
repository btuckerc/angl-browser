#if targetEnvironment(simulator)
import UIKit
import WebKit
import XCTest
@testable import Angl

final class SessionBoundaryTests: XCTestCase {
    @MainActor
    private func makeLastPrivatePopup(in fixture: BrowserFixture, at home: URL) async throws -> BrowserPage {
        let browser = fixture.browser
        browser.enterPrivate()
        let opener = try await fixture.load(home, title: "First page")
        let parent = browser.model.current
        _ = try await opener.evaluateJavaScript("window.open('/child') !== null")
        try await waitUntil { browser.currentPage?.webView.title == "Child page" }
        let popup = try XCTUnwrap(browser.currentPage)
        browser.close(parent)
        XCTAssertTrue(browser.currentPage === popup)
        XCTAssertEqual(browser.model.tree.allTabs.count, 1)
        return popup
    }

    @MainActor
    func testPopupClosingWhileEditingRetiresPrivateAddress() async throws {
        let server = try LoopbackServer()
        defer { server.stop() }
        let home = try await server.start()
        let fixture = try BrowserFixture(test: self)
        defer { fixture.finish() }
        let browser = fixture.browser
        let regular = try await fixture.load(home, title: "First page")
        let popup = try await makeLastPrivatePopup(in: fixture, at: home)
        let privateSpace = browser.model.space
        let pending = home.appending(path: "private-draft")
        browser.showPalette(with: pending.absoluteString, focus: false)
        let editor = try XCTUnwrap(browser.presentedViewController as? PaletteController)
        try await waitUntil { !editor.isBeingPresented && editor.view.window != nil }
        let field = try XCTUnwrap(editor.view.subviews.flatMap(\.subviews).compactMap { $0 as? UITextField }.first)
        XCTAssertEqual(field.text, pending.absoluteString)
        // The JS context may be torn down before its reply arrives.
        _ = try? await popup.webView.evaluateJavaScript("window.close()")
        try await waitUntil { browser.model.current !== popup.node && browser.canPresent }
        XCTAssertTrue(browser.model.space === privateSpace)
        XCTAssertEqual(browser.model.tree.allTabs.count, 1)
        XCTAssertNil(browser.model.current.url)
        XCTAssertNil(browser.currentPage)
        XCTAssertTrue(field.text?.isEmpty == true)
        browser.close(browser.model.current)
        XCTAssertFalse(browser.model.isPrivate, "Manual final close should still leave Private")
        _ = editor.textFieldShouldReturn(field)
        XCTAssertTrue(browser.currentPage?.webView === regular)
        XCTAssertEqual(browser.actionAddress, home)
        browser.model.flush()
        let saved = try String(contentsOf: fixture.directory.appending(path: "browser.json"), encoding: .utf8)
        XCTAssertFalse(saved.contains("private-draft"))
        XCTAssertTrue(try XCTUnwrap(browser.model.history).query("private-draft", limit: 5, offset: 0).isEmpty)
    }

    @MainActor
    func testEditorSubmissionDuringDismissalCannotReachReplacementSession() async throws {
        let server = try LoopbackServer()
        defer { server.stop() }
        let home = try await server.start()
        let fixture = try BrowserFixture(test: self)
        defer { fixture.finish() }
        let browser = fixture.browser
        browser.enterPrivate()
        let first = browser.model.space
        browser.showPalette(with: home.absoluteString, focus: false)
        let editor = try XCTUnwrap(browser.presentedViewController as? PaletteController)
        try await waitUntil { !editor.isBeingPresented && editor.view.window != nil }
        _ = editor.textFieldShouldReturn(UITextField())
        browser.leavePrivate()
        browser.enterPrivate()
        try await waitUntil { browser.canPresent }
        XCTAssertFalse(browser.model.space === first)
        XCTAssertNil(browser.model.current.url)
        XCTAssertNil(browser.currentPage)
        browser.leavePrivate()
        XCTAssertNil(browser.model.current.url)
    }

    @MainActor
    func testPrivateClearAfterPopupClosurePreservesRegularStorage() async throws {
        let server = try LoopbackServer()
        defer { server.stop() }
        let home = try await server.start()
        let fixture = try BrowserFixture(test: self)
        defer { fixture.finish() }
        let browser = fixture.browser
        let regular = try await fixture.load(home, title: "First page")
        _ = try await regular.evaluateJavaScript("localStorage.session = 'regular'")
        let popup = try await makeLastPrivatePopup(in: fixture, at: home)
        _ = try await popup.webView.evaluateJavaScript("localStorage.session = 'private'")
        browser.execute(.settings)
        let nav = try XCTUnwrap(browser.presentedViewController as? UINavigationController)
        let settings = try XCTUnwrap(nav.viewControllers.first as? SettingsController)
        try await waitUntil { !nav.isBeingPresented && settings.view.window != nil }
        settings.tableView(settings.tableView, didSelectRowAt: IndexPath(row: 0, section: 2))
        let prompt = try XCTUnwrap(settings.presentedViewController as? UIAlertController)
        try await waitUntil { !prompt.isBeingPresented }
        XCTAssertEqual(prompt.title, "Clear Website Data?")
        _ = try? await popup.webView.evaluateJavaScript("window.close()")
        try await waitUntil { browser.model.current !== popup.node }
        XCTAssertTrue(browser.model.space === popup.space)
        XCTAssertTrue(settings.isCurrent)
        XCTAssertTrue(settings.presentedViewController === prompt)
        prompt.dismiss(animated: false)
        settings.clearConfirmedWebsiteData()
        try await waitUntil { browser.canPresent }
        let cleared = try await fixture.load(home, title: "First page")
        let absent = try await cleared.evaluateJavaScript("localStorage.getItem('session') === null")
        XCTAssertEqual(absent as? Bool, true)
        browser.leavePrivate()
        XCTAssertFalse(settings.isCurrent)
        settings.clearConfirmedWebsiteData()
        browser.clearWebsiteData(in: popup.space)
        XCTAssertTrue(browser.canPresent)
        XCTAssertTrue(browser.currentPage?.webView === regular)
        let value = try await regular.evaluateJavaScript("localStorage.session")
        XCTAssertEqual(value as? String, "regular")
    }

    @MainActor
    func testClearConfirmationDuringDismissalCannotReachRegularStore() async throws {
        let server = try LoopbackServer()
        defer { server.stop() }
        let home = try await server.start()
        let fixture = try BrowserFixture(test: self)
        defer { fixture.finish() }
        let browser = fixture.browser
        let regular = try await fixture.load(home, title: "First page")
        _ = try await regular.evaluateJavaScript("localStorage.session = 'regular'")
        browser.enterPrivate()
        browser.execute(.settings)
        let nav = try XCTUnwrap(browser.presentedViewController as? UINavigationController)
        let settings = try XCTUnwrap(nav.viewControllers.first as? SettingsController)
        try await waitUntil { !nav.isBeingPresented && settings.view.window != nil }
        settings.clearConfirmedWebsiteData()
        browser.leavePrivate()
        try await waitUntil { browser.canPresent }
        XCTAssertTrue(browser.currentPage?.webView === regular)
        let value = try await regular.evaluateJavaScript("localStorage.session")
        XCTAssertEqual(value as? String, "regular")
    }

    @MainActor
    func testOldSpaceCannotClearDeleteOrCloseInAnotherSpace() throws {
        let fixture = try BrowserFixture(test: self)
        defer { fixture.finish() }
        let browser = fixture.browser
        let source = browser.model.space
        let target = BrowserTarget(browser)
        browser.model.addSpace(name: "Other", isolated: false)
        browser.showCurrent()
        let other = browser.model.space
        let current = browser.model.current
        let count = browser.model.spaces.count
        XCTAssertFalse(source === other)
        browser.clearWebsiteData(in: source)
        browser.deleteSpace(source)
        target.execute(.close, in: browser)
        XCTAssertTrue(browser.canPresent)
        XCTAssertEqual(browser.model.spaces.count, count)
        XCTAssertTrue(browser.model.space === other)
        XCTAssertTrue(browser.model.current === current)
    }
}
#endif
