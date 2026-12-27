#if targetEnvironment(simulator)
import UIKit
import WebKit
import XCTest
@testable import Angl

/// Installs a real browser in a separate window. No test route, mock WebKit, or
/// special launch mode is compiled into the application.
@MainActor
final class BrowserFixture {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
    let window: UIWindow
    let browser: BrowserViewController

    init(test: XCTestCase) throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        window = UIWindow(windowScene: scene)
        browser = BrowserViewController(model: BrowserModel(directory: directory))
        window.rootViewController = browser
        window.makeKeyAndVisible()
        browser.view.layoutIfNeeded()
        // Leave the connection's files alone until the model has gone away.
        test.addTeardownBlock { [directory, weak history = browser.model.history] in
            if history == nil { try FileManager.default.removeItem(at: directory) }
        }
    }

    func finish() {
        browser.model.flush()
        UIView.performWithoutAnimation { window.isHidden = true }
    }

    func load(_ url: URL, title: String) async throws -> WKWebView {
        browser.navigate(url)
        let page = try XCTUnwrap(browser.currentPage)
        let view = page.webView
        try await waitUntil { page.failure != nil || (!view.isLoading && view.url == url && view.title == title) }
        XCTAssertNil(page.failure?.message)
        XCTAssertEqual(view.url, url)
        XCTAssertEqual(view.title, title)
        return view
    }
}

@MainActor
func waitUntil(file: StaticString = #filePath, line: UInt = #line, _ ready: () -> Bool) async throws {
    let deadline = ContinuousClock.now + .seconds(12)
    while !ready() {
        if ContinuousClock.now >= deadline {
            XCTFail("Timed out waiting for browser state", file: file, line: line)
            throw URLError(.timedOut)
        }
        try await Task.sleep(for: .milliseconds(5))
    }
}

final class BrowserIntegrationTests: XCTestCase {
    @MainActor
    func testScriptWrittenPopupShowsCreatorWithoutLeakingItsAddress() async throws {
        let server = try LoopbackServer()
        defer { server.stop() }
        let home = try await server.start()
        let fixture = try BrowserFixture(test: self)
        defer { fixture.finish() }
        let browser = fixture.browser
        let source = try XCTUnwrap(URL(string: "print?document=123", relativeTo: home)?.absoluteURL)
        let opener = try await fixture.load(source, title: "First page")
        let opened = try await opener.evaluateJavaScript("""
            const preview = window.open('about:blank', '_blank');
            if (preview) {
              preview.document.write('<title>Print preview</title><p>Preview content</p>');
              preview.document.close();
            }
            preview !== null
            """)
        XCTAssertEqual(opened as? Bool, true)
        try await waitUntil { browser.currentPage?.webView.title == "Print preview" }
        let popup = try XCTUnwrap(browser.currentPage)
        XCTAssertFalse(popup.webView === opener)
        XCTAssertNil(popup.address)
        XCTAssertEqual(popup.displayOrigin?.displayHost, home.displayHost)
        XCTAssertEqual(browser.strip.address.currentTitle, "Opened by " + home.displayHost)
        XCTAssertEqual(browser.strip.address.accessibilityValue, "Opened by http://" + home.displayHost)
        XCTAssertFalse(browser.strip.site.isEnabled)
        XCTAssertFalse(browser.available(.copy))
        XCTAssertFalse(browser.available(.share))
        XCTAssertFalse(browser.available(.save))
        popup.releaseDownloadPlaceholder()
        try await Task.sleep(for: .milliseconds(120))
        XCTAssertTrue(browser.currentPage === popup)
        XCTAssertEqual(popup.webView.title, "Print preview")
        let next = home.appending(path: "next")
        _ = try await fixture.load(next, title: "Second page")
        XCTAssertEqual(browser.strip.address.accessibilityValue, next.absoluteString)
        XCTAssertEqual(browser.actionAddress, next)
    }

    @MainActor
    func testPopupPreviewKeepsCreatorUntilFirstDestinationCommits() async throws {
        let server = try LoopbackServer()
        let destination = try LoopbackServer()
        defer { server.stop(); destination.stop() }
        let home = try await server.start()
        let other = try await destination.start()
        let fixture = try BrowserFixture(test: self)
        defer { fixture.finish() }
        let browser = fixture.browser
        let opener = try await fixture.load(home, title: "First page")
        let opened = try await opener.evaluateJavaScript("""
            const report = window.open('/hold', '_blank');
            if (report) {
              report.document.write('<title>Pending preview</title><p>Preview</p>');
              report.document.close();
            }
            report !== null
            """)
        XCTAssertEqual(opened as? Bool, true)
        try await waitUntil { browser.currentPage?.webView.title == "Pending preview" }
        let page = try XCTUnwrap(browser.currentPage)
        let next = other.appending(path: "delayed")
        browser.navigate(next)
        try await waitUntil { page.webView.isLoading }
        try await Task.sleep(for: .milliseconds(120))
        XCTAssertTrue(page.webView.isLoading)
        XCTAssertEqual(page.webView.title, "Pending preview")
        XCTAssertNil(page.node.url)
        XCTAssertNil(page.address)
        XCTAssertNil(browser.actionAddress)
        XCTAssertEqual(browser.strip.address.accessibilityValue, "Opened by http://" + home.displayHost)
        XCTAssertFalse(browser.strip.site.isEnabled)
        XCTAssertFalse(browser.available(.copy))
        XCTAssertFalse(browser.available(.share))
        XCTAssertFalse(browser.available(.save))
        try await waitUntil { !page.webView.isLoading && page.address == next }
        XCTAssertEqual(browser.strip.address.accessibilityValue, next.absoluteString)
        XCTAssertEqual(browser.actionAddress, next)
    }

    @MainActor
    func testBackThenPushWhileAnImageIsLoadingUsesTheSelectedProduct() async throws {
        let server = try LoopbackServer()
        defer { server.stop() }
        let home = try await server.start()
        let fixture = try BrowserFixture(test: self)
        defer { fixture.finish() }
        let browser = fixture.browser
        browser.navigate(home.appending(path: "waiting"))
        let page = try XCTUnwrap(browser.currentPage)
        let view = page.webView
        try await waitUntil { view.title == "Catalog" }
        func push(_ id: Int, _ title: String) async throws {
            _ = try await view.evaluateJavaScript("history.pushState({}, '', '/product/\(id)'); document.title = '\(title)'; true")
            try await waitUntil { browser.actionAddress == home.appending(path: "product/\(id)") && page.node.title == title }
            XCTAssertTrue(view.isLoading)
        }
        try await push(1, "Camera")
        try await push(2, "Tripod")
        XCTAssertTrue(browser.strip.back.isEnabled)
        page.back()
        try await waitUntil { browser.actionAddress == home.appending(path: "product/1") }
        try await push(3, "Film")
        let selected = home.appending(path: "product/3")
        XCTAssertEqual(browser.strip.address.accessibilityValue, selected.absoluteString)
        browser.execute(.save)
        XCTAssertEqual(browser.model.bookmark(for: selected)?.title, "Film")
        XCTAssertNil(browser.model.bookmark(for: home.appending(path: "product/2")))
        XCTAssertEqual(browser.model.history?.query("product/3", limit: 10, offset: 0).first?.visits, 1)
        XCTAssertTrue(view.isLoading)
    }

    @MainActor
    func testInactivePlaybackRepliesCannotEvictTheSelectedPage() async throws {
        let server = try LoopbackServer()
        defer { server.stop() }
        let home = try await server.start()
        let fixture = try BrowserFixture(test: self)
        defer { fixture.finish() }
        let browser = fixture.browser
        _ = try await fixture.load(home, title: "First page")
        let first = try XCTUnwrap(browser.currentPage)
        browser.openTab()
        _ = try await fixture.load(home.appending(path: "next"), title: "Second page")
        let second = try XCTUnwrap(browser.currentPage)
        try await waitUntil { first.activity == .idle }
        // Switch back before WebKit can complete the intervening checks.
        for _ in 1...4 {
            browser.cycleTabs(offset: 1)
            browser.cycleTabs(offset: 1)
        }
        browser.didReceiveMemoryWarning()
        try await waitUntil { first.browser == nil }
        XCTAssertTrue(browser.currentPage === second)
        XCTAssertEqual(second.activity, .visible)
        XCTAssertEqual(second.webView.title, "Second page")
        XCTAssertTrue(second.browser === browser)
    }

    @MainActor
    func testPausedMediaStaysProtectedWhenTrimmingHiddenTabs() async throws {
        let server = try LoopbackServer()
        defer { server.stop() }
        let home = try await server.start()
        let fixture = try BrowserFixture(test: self)
        defer { fixture.finish() }
        let browser = fixture.browser
        let view = try await fixture.load(home, title: "First page")
        let original = try XCTUnwrap(browser.currentPage)
        // One second of silent 8-bit PCM. Pause a real WebKit media element
        // after it starts so it can resume independently of tab selection.
        _ = try await view.evaluateJavaScript("""
            const header = atob('UklGRmQfAABXQVZFZm10IBAAAAABAAEAQB8AAEAfAAABAAgAZGF0YUAfAAA=');
            const sound = btoa(header + String.fromCharCode(128).repeat(8000));
            const track = new Audio('data:audio/wav;base64,' + sound);
            track.loop = true;
            document.body.append(track);
            track.play().then(() => { track.pause(); document.title = 'Paused'; });
            true
            """)
        try await waitUntil { view.title == "Paused" }
        browser.openTab()
        _ = try await fixture.load(home.appending(path: "next"), title: "Second page")
        try await waitUntil { original.activity != .checking }
        XCTAssertEqual(original.activity, .media)
        browser.didReceiveMemoryWarning()
        try await waitUntil { original.activity != .checking }
        XCTAssertEqual(original.activity, .media)
        XCTAssertTrue(original.browser === browser)
        XCTAssertFalse(browser.currentPage === original)
    }

    @MainActor
    func testOfflineRestoreWithoutInteractionStateKeepsSavedMetadata() async throws {
        let server = try LoopbackServer()
        defer { server.stop() }
        let home = try await server.start()
        let fixture = try BrowserFixture(test: self)
        defer { fixture.finish() }
        let browser = fixture.browser
        let original = browser.model.current
        _ = try await fixture.load(home, title: "First page")
        let selected = home.appending(path: "next")
        _ = try await fixture.load(selected, title: "Second page")
        let first = try XCTUnwrap(browser.currentPage)
        browser.openTab(url: home)
        try await waitUntil { browser.currentPage?.webView.title == "First page" }
        browser.didReceiveMemoryWarning()
        try await waitUntil { first.browser == nil }
        server.stop()
        browser.model.select(original)
        browser.showCurrent()
        let restored = try XCTUnwrap(browser.currentPage)
        try await waitUntil { restored.failure != nil }
        XCTAssertFalse(restored.webView.canGoBack)
        XCTAssertFalse(restored.canGoBack)
        XCTAssertFalse(browser.strip.back.isEnabled)
        restored.back()
        XCTAssertTrue(browser.currentPage === restored)
        XCTAssertEqual(original.url, selected)
        XCTAssertEqual(original.title, "Second page")
        browser.model.flush()
        let persisted = BrowserModel(directory: fixture.directory)
        XCTAssertEqual(persisted.current.url, selected)
        XCTAssertEqual(persisted.current.title, "Second page")
    }

    @MainActor
    func testEvictedOfflineTabRetriesItsSavedURLWhenBackOnline() async throws {
        let server = try LoopbackServer()
        defer { server.stop() }
        let home = try await server.start()
        let fixture = try BrowserFixture(test: self)
        defer { fixture.finish() }
        let browser = fixture.browser
        let original = browser.model.current
        let saved = home.appending(path: "next")
        original.url = saved
        original.title = "Saved title"
        server.setOffline(true)
        browser.showCurrent()
        let first = try XCTUnwrap(browser.currentPage)
        try await waitUntil { first.failure != nil && !first.webView.isLoading }
        XCTAssertNil(first.webView.backForwardList.currentItem)
        XCTAssertEqual(original.url, saved)
        server.setOffline(false)
        for index in 1...4 {
            browser.openTab()
            _ = try await fixture.load(home.appending(path: "online-\(index)"), title: "First page")
        }
        try await waitUntil { first.browser == nil }
        browser.model.select(original)
        browser.showCurrent()
        let replacement = try XCTUnwrap(browser.currentPage)
        XCTAssertFalse(replacement === first)
        try await waitUntil { replacement.webView.title == "Second page" && !replacement.webView.isLoading }
        XCTAssertNil(replacement.failure)
        XCTAssertEqual(replacement.webView.url, saved)
        XCTAssertEqual(replacement.address, saved)
        XCTAssertEqual(original.title, "Second page")
    }

    @MainActor
    func testFailedRestoreKeepsTabMetadataWhenBackAlsoFails() async throws {
        let server = try LoopbackServer()
        defer { server.stop() }
        let home = try await server.start()
        let fixture = try BrowserFixture(test: self)
        defer { fixture.finish() }
        let browser = fixture.browser
        let original = browser.model.current
        _ = try await fixture.load(home, title: "First page")
        let selected = home.appending(path: "next")
        let old = try await fixture.load(selected, title: "Second page")
        let firstPage = try XCTUnwrap(browser.currentPage)
        for index in 1...5 {
            browser.openTab()
            _ = try await fixture.load(home.appending(path: "tab-\(index)"), title: "First page")
        }
        try await waitUntil { firstPage.browser == nil }
        server.stop()
        browser.model.select(original)
        browser.showCurrent()
        let restored = try XCTUnwrap(browser.currentPage)
        XCTAssertFalse(restored.webView === old)
        try await waitUntil { restored.failure != nil }
        XCTAssertTrue(restored.canGoBack)
        restored.back()
        try await waitUntil { restored.failure?.url == home && !restored.webView.isLoading }
        XCTAssertTrue(browser.currentPage === restored)
        XCTAssertEqual(original.url, selected)
        XCTAssertEqual(original.title, "Second page")
        browser.model.flush()
        let persisted = BrowserModel(directory: fixture.directory)
        XCTAssertEqual(persisted.current.url, selected)
        XCTAssertEqual(persisted.current.title, "Second page")
    }

    @MainActor
    func testSameDocumentVisitsWhileResourcesAreLoading() async throws {
        let server = try LoopbackServer()
        defer { server.stop() }
        let home = try await server.start()
        let fixture = try BrowserFixture(test: self)
        defer { fixture.finish() }
        let browser = fixture.browser
        browser.navigate(home.appending(path: "catalog"))
        let view = try XCTUnwrap(browser.currentPage?.webView)
        try await waitUntil { view.title == "Catalog" }
        XCTAssertTrue(view.isLoading)
        for (path, title) in [("product/1", "Camera"), ("product/2", "Tripod")] {
            _ = try await view.evaluateJavaScript("history.pushState({}, '', '/\(path)'); document.title = '\(title)'; true")
            try await waitUntil { browser.model.current.url == home.appending(path: path) && browser.model.current.title == title }
        }
        try await waitUntil { !view.isLoading }
        let history = try XCTUnwrap(browser.model.history)
        let matches = history.query("product/", limit: 10, offset: 0)
        XCTAssertEqual(matches.map(\.title), ["Tripod", "Camera"])
        XCTAssertEqual(matches.map(\.visits), [1, 1])
        _ = try await view.evaluateJavaScript("history.back(); true")
        try await waitUntil { browser.actionAddress == home.appending(path: "product/1") }
        view.goForward()
        try await waitUntil { browser.actionAddress == home.appending(path: "product/2") }
        XCTAssertEqual(history.query("product/", limit: 10, offset: 0).map(\.visits), [2, 2])
    }

    @MainActor
    func testHistoryBackDuringSubresourceLoadKeepsTheVisiblePage() async throws {
        let server = try LoopbackServer()
        defer { server.stop() }
        let home = try await server.start()
        let fixture = try BrowserFixture(test: self)
        defer { fixture.finish() }
        let browser = fixture.browser
        let slow = home.appending(path: "delayed")
        let view = try await fixture.load(slow, title: "First page")
        let catalog = home.appending(path: "catalog")
        browser.navigate(catalog)
        try await waitUntil { view.title == "Catalog" && view.isLoading }
        _ = try await view.evaluateJavaScript("history.back(); true")
        try await waitUntil { view.url == slow }
        if view.isLoading && view.title == "Catalog" {
            XCTAssertEqual(browser.actionAddress, catalog)
            XCTAssertEqual(browser.model.current.url, catalog)
        }
        try await waitUntil { !view.isLoading && view.title == "First page" }
        XCTAssertEqual(browser.actionAddress, slow)
        let history = try XCTUnwrap(browser.model.history)
        XCTAssertEqual(history.query("delayed", limit: 10, offset: 0).first?.visits, 2)
    }

    @MainActor
    func testProvisionalOriginAndFailedLoadPreserveTheVisibleDocument() async throws {
        let server = try LoopbackServer()
        let destination = try LoopbackServer()
        defer { server.stop(); destination.stop() }
        let home = try await server.start()
        let other = try await destination.start()
        let fixture = try BrowserFixture(test: self)
        defer { fixture.finish() }
        let browser = fixture.browser
        let view = try await fixture.load(home, title: "First page")
        let page = try XCTUnwrap(browser.currentPage)
        let next = other.appending(path: "delayed")
        browser.navigate(next)
        try await waitUntil { view.isLoading && view.url == next }
        XCTAssertEqual(page.address, home)
        XCTAssertEqual(browser.strip.address.accessibilityValue, home.absoluteString)
        XCTAssertEqual(browser.model.current.url, home)
        XCTAssertEqual(view.title, "First page")
        try await waitUntil { !view.isLoading && page.address == next }
        XCTAssertEqual(browser.strip.address.accessibilityValue, next.absoluteString)

        let failed = home.appending(path: "aborted")
        browser.navigate(failed)
        try await waitUntil { page.failure != nil }
        XCTAssertTrue(view.isHidden)
        XCTAssertEqual(browser.actionAddress, failed)
        XCTAssertTrue(browser.available(.copy))
        XCTAssertTrue(browser.available(.share))
        browser.execute(.save)
        XCTAssertNotNil(browser.model.bookmark(for: failed))
        XCTAssertNotEqual(browser.model.bookmark(for: failed)?.title, "First page")
        XCTAssertNil(browser.model.bookmark(for: next))
        XCTAssertTrue(browser.available(.remove))
        browser.execute(.remove)
        page.back()
        XCTAssertFalse(view.isHidden)
        XCTAssertEqual(page.address, next)
        XCTAssertEqual(browser.actionAddress, next)
        let detail = other.appending(path: "item/42")
        _ = try await view.evaluateJavaScript("history.pushState({}, '', '/item/42'); document.title = 'Product 42'; true")
        try await waitUntil { browser.model.current.url == detail && browser.model.current.title == "Product 42" }
        XCTAssertEqual(browser.strip.address.accessibilityValue, detail.absoluteString)
        browser.execute(.save)
        XCTAssertNotNil(browser.model.bookmark(for: detail))
        browser.model.flush()
        XCTAssertTrue(try XCTUnwrap(browser.model.history).query("item/42", limit: 10, offset: 0)
            .contains { $0.url == detail.absoluteString })
    }

    @MainActor
    func testNavigationPolicyAndPrivateStorage() async throws {
        let server = try LoopbackServer()
        defer { server.stop() }
        let home = try await server.start()
        let fixture = try BrowserFixture(test: self)
        defer { fixture.finish() }
        let browser = fixture.browser
        let model = browser.model
        let regular = model.space
        let first = try await fixture.load(home, title: "First page")
        let ran = try await first.evaluateJavaScript("document.body.dataset.ran || 'no'")
        XCTAssertEqual(ran as? String, "yes")
        _ = try await first.evaluateJavaScript("localStorage.setItem('color','blue')")
        let next = home.appending(path: "next")
        model.editPolicy(for: next) { $0.javascript = false }
        let second = try await fixture.load(next, title: "Second page")
        let disabled = try await second.evaluateJavaScript("document.body.dataset.ran || 'no'")
        XCTAssertEqual(disabled as? String, "no")
        XCTAssertTrue(second.canGoBack)
        model.editPolicy(for: next) { $0.javascript = nil }
        second.goBack()
        try await waitUntil { second.url == home && !second.isLoading }

        model.addSpace(name: "Isolated", isolated: true)
        browser.showCurrent()
        let isolated = try await fixture.load(home, title: "First page")
        let isolatedValue = try await isolated.evaluateJavaScript("localStorage.getItem('color') || 'empty'")
        XCTAssertEqual(isolatedValue as? String, "empty")
        model.switchTo(regular)
        browser.showCurrent()
        XCTAssertTrue(browser.currentPage?.webView === first)
        let regularValue = try await first.evaluateJavaScript("localStorage.getItem('color')")
        XCTAssertEqual(regularValue as? String, "blue")

        browser.enterPrivate()
        let privateURL = home.appending(path: "private-only")
        let hidden = try await fixture.load(privateURL, title: "First page")
        XCTAssertFalse(hidden.configuration.websiteDataStore.isPersistent)
        let hiddenValue = try await hidden.evaluateJavaScript("localStorage.getItem('color') || 'empty'")
        XCTAssertEqual(hiddenValue as? String, "empty")
        _ = try await hidden.evaluateJavaScript("localStorage.setItem('color','red')")
        browser.leavePrivate()
        browser.enterPrivate()
        let fresh = try await fixture.load(privateURL, title: "First page")
        let freshValue = try await fresh.evaluateJavaScript("localStorage.getItem('color') || 'empty'")
        XCTAssertEqual(freshValue as? String, "empty")
        model.flush()
        let history = try XCTUnwrap(model.history)
        XCTAssertTrue(history.query("private-only", limit: 10, offset: 0).isEmpty)
        XCTAssertFalse(history.query("127.0.0.1", limit: 10, offset: 0).isEmpty)
        let saved = try String(contentsOf: fixture.directory.appending(path: "browser.json"), encoding: .utf8)
        XCTAssertFalse(saved.contains("private-only"))
        browser.leavePrivate()
    }

    @MainActor
    func testTrimmedTabKeepsCurrentAddressUntilSameOriginHistoryBackCommits() async throws {
        let server = try LoopbackServer()
        defer { server.stop() }
        let home = try await server.start()
        let fixture = try BrowserFixture(test: self)
        defer { fixture.finish() }
        let browser = fixture.browser
        let original = browser.model.current
        let slow = home.appending(path: "delayed")
        _ = try await fixture.load(slow, title: "First page")
        let next = home.appending(path: "next")
        weak var firstView: WKWebView?
        weak var firstPage: BrowserPage?
        firstView = try await fixture.load(next, title: "Second page")
        firstPage = browser.currentPage
        XCTAssertTrue(firstView?.canGoBack == true)

        for index in 1...5 {
            browser.openTab()
            _ = try await fixture.load(home.appending(path: "tab-\(index)"), title: "First page")
        }
        // WebKit may retain a detached view. Verify that the browser
        // disconnects it, then restores its interaction state into a new one.
        try await waitUntil { firstPage?.browser == nil }
        browser.model.select(original)
        browser.showCurrent()
        let restored = try XCTUnwrap(browser.currentPage?.webView)
        XCTAssertFalse(restored === firstView)
        try await waitUntil { restored.title == "Second page" && !restored.isLoading }
        XCTAssertEqual(restored.url, next)
        XCTAssertTrue(restored.canGoBack)
        // Restoring the tab keeps the history list but forces WebKit to
        // request the destination again instead of using the page cache.
        let history = try XCTUnwrap(browser.model.history)
        let page = try XCTUnwrap(browser.currentPage)
        func visits() -> Int {
            history.query("delayed", limit: 10, offset: 0).first { $0.url == slow.absoluteString }?.visits ?? 0
        }
        XCTAssertEqual(visits(), 1)
        _ = try await restored.evaluateJavaScript("history.back(); true")
        try await waitUntil { restored.isLoading && restored.url == slow }
        try await Task.sleep(for: .milliseconds(120))
        XCTAssertTrue(restored.isLoading)
        XCTAssertEqual(restored.title, "Second page")
        XCTAssertEqual(page.address, next)
        XCTAssertEqual(browser.model.current.url, next)
        XCTAssertEqual(browser.strip.address.accessibilityValue, next.absoluteString)
        XCTAssertEqual(visits(), 1)
        browser.execute(.save)
        XCTAssertNotNil(browser.model.bookmark(for: next))
        XCTAssertNil(browser.model.bookmark(for: slow))
        try await waitUntil { restored.url == slow && restored.title == "First page" && !restored.isLoading }
        XCTAssertEqual(page.address, slow)
        XCTAssertEqual(browser.model.current.url, slow)
        XCTAssertEqual(visits(), 2)
        XCTAssertEqual(history.query("delayed", limit: 10, offset: 0).first?.title, "First page")
        XCTAssertEqual(browser.model.tree.allTabs.count, 6)
    }

    @MainActor
    func testCompiledRulesBlockScriptsAndPreserveTopLevelNavigation() async throws {
        let server = try LoopbackServer()
        defer { server.stop() }
        let url = try await server.start()
        let store = try XCTUnwrap(WKContentRuleListStore.default())
        let compiled = try await store.compileContentRuleList(forIdentifier: "angl-test-loopback",
                                                          encodedContentRuleList: ContentBlocker.encode("127.0.0.1"))
        let list = try XCTUnwrap(compiled)
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 350, height: 400), configuration: config)
        for (round, blocked) in [false, true, false].enumerated() {
            if blocked { config.userContentController.add(list) }
            // The title and loading KVO notifications can arrive out of order.
            // Report completion only after the parser has passed the external script.
            let marker = "finished-\(round)"
            view.loadHTMLString("""
                <title>Blocked</title><script src="/pixel.js"></script>
                <script>window.outcome = document.title; document.title = "\(marker)"</script>
                """, baseURL: url)
            try await waitUntil { !view.isLoading && view.title == marker }
            let outcome = try await view.evaluateJavaScript("window.outcome")
            XCTAssertEqual(outcome as? String, blocked ? "Blocked" : "Script loaded")
            if blocked {
                view.load(URLRequest(url: url))
                try await waitUntil { !view.isLoading && view.title == "First page" }
                config.userContentController.remove(list)
            }
        }
    }
}
#endif
