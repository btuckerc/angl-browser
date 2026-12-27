import Foundation
import XCTest
@testable import AnglCore

final class SettingsTests: XCTestCase {
    func testCleaningPreservesQueryEncodingAndOrder() throws {
        let url = try XCTUnwrap(URL(string: "https://example.org/search?q=C%2B%2B&utm_source=email&q=a+b&%67clid=12&v=%26%3d&flag#item"))
        XCTAssertEqual(CleanURL.clean(url).absoluteString,
                       "https://example.org/search?q=C%2B%2B&q=a+b&v=%26%3d&flag#item")
        let tracking = try XCTUnwrap(URL(string: "https://example.org/?gclid=12&UTM_campaign=one#item"))
        XCTAssertEqual(CleanURL.clean(tracking).absoluteString, "https://example.org/#item")
        let untouched = try XCTUnwrap(URL(string: "https://example.org/?a=&b=%20&&a=%2f&token=%252B&"))
        XCTAssertEqual(CleanURL.clean(untouched), untouched)
    }

    func testSiteIconsAndPreviewsAreIndependentAndBackwardsCompatible() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json")
        defer { try? FileManager.default.removeItem(at: file) }
        try Data(#"{"tabs":{"favorites":true}}"#.utf8).write(to: file)
        let old = try Settings.load(from: file)
        XCTAssertEqual(old.tabs.siteIcons, .favicons)
        XCTAssertFalse(old.tabs.hoverPreviews)
        XCTAssertFalse(old.tabs.hideNotificationCounts)
        try Data(#"{"tabs":{"siteIcons":"letters","hoverPreviews":true}}"#.utf8).write(to: file)
        let custom = try Settings.load(from: file)
        XCTAssertEqual(custom.tabs.siteIcons, .letters)
        XCTAssertTrue(custom.tabs.hoverPreviews)
        XCTAssertTrue(custom.tabs.restoreOnLaunch)
        try Data(#"{"tabs":{"siteIcons":"symbols"}}"#.utf8).write(to: file)
        XCTAssertEqual(try Settings.load(from: file).tabs.siteIcons, .symbols)
        XCTAssertFalse(try Settings.load(from: file).tabs.hoverPreviews)
    }

    func testTabCountPreferenceOnlyHidesLeadingStandaloneCounts() {
        var tabs = Settings().tabs
        XCTAssertEqual(tabs.tabTitle("(134) YouTube"), "(134) YouTube")
        tabs.hideNotificationCounts = true
        XCTAssertEqual(tabs.tabTitle("(134) YouTube"), "YouTube")
        XCTAssertEqual(tabs.tabTitle("(99+)   Inbox (Work)"), "Inbox (Work)")
        XCTAssertEqual(tabs.tabTitle("(2) 📫 Mail"), "📫 Mail")
        XCTAssertEqual(tabs.tabTitle("(7) (8) Mail"), "(8) Mail")
        for title in ["", "(1)", "(1) ", "()", "(+) Mail", "(live) Radio", "Live (3)", "(42)nd", "(1.0) Beta"] {
            XCTAssertEqual(tabs.tabTitle(title), title)
        }
    }

    func testOmniboxScopesBeforeAndAfterTyping() {
        let settings = Settings().search
        for scope: OmniboxInput.Scope in [.tabs, .bookmarks, .history, .archive, .closed] {
            let prefix = scope.rawValue + " "
            XCTAssertEqual(Omnibox.parse(prefix, settings: settings), .filter(scope, ""))
            XCTAssertEqual(Omnibox.parse("  " + prefix + " one two  ", settings: settings), .filter(scope, "one two"))
            XCTAssertEqual(Omnibox.parse(scope.rawValue, settings: settings),
                           .navigate(Settings.searchURL(template: settings.engine, query: scope.rawValue)!))
        }
        XCTAssertEqual(Omnibox.parse("  \n", settings: settings), .empty)
        XCTAssertEqual(Omnibox.parse(" > tabs ", settings: settings), .command("tabs"))
        XCTAssertEqual(Omnibox.parse(" g abc ", settings: settings), .navigate(URL(string: "https://www.google.com/search?q=abc")!))
    }

    func testClosedTabsRespectCustomSearchKeyword() {
        var settings = Settings().search
        settings.keywords["c"] = "https://example.org/?q=%s"
        XCTAssertEqual(Omnibox.parse("c grid", settings: settings), .navigate(URL(string: "https://example.org/?q=grid")!))
        XCTAssertEqual(OmniboxInput.Scope.closed.prefix(in: settings), ":c")
        XCTAssertEqual(Omnibox.parse(":c grid", settings: settings), .filter(.closed, "grid"))
    }

    /// Search keywords are the user's map whole (a removed default stays removed); other
    /// sections still layer key by key over the defaults.
    func testUserKeywordsReplaceDefaultsWhileOtherSectionsMerge() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json")
        defer { try? FileManager.default.removeItem(at: file) }
        try Data(#"{"search":{"keywords":{"k":"https://kagi.com/search?q=%s"}},"content":{"zoom":1.25}}"#.utf8).write(to: file)
        let s = try Settings.load(from: file)
        XCTAssertEqual(s.search.keywords, ["k": "https://kagi.com/search?q=%s"])
        XCTAssertEqual(s.search.engine, Settings().search.engine)
        XCTAssertEqual(s.content.zoom, 1.25)
        XCTAssertEqual(s.content.javascript, Settings().content.javascript)
    }

    func testOnlyPlainHTTPAcrossTheInternetIsInsecure() {
        for bad in ["http://example.com/", "http://8.8.8.8/", "http://172.32.0.1/", "http://sub.example.org:8080/a", "http://[2606:4700::1111]/"] {
            XCTAssertTrue(Omnibox.isInsecure(URL(string: bad)!), bad)
        }
        for fine in ["https://example.com/", "http://localhost:3000/", "http://127.0.0.1/", "http://192.168.1.1/", "http://10.0.0.2/",
                     "http://172.16.0.1/", "http://100.100.1.2/", "http://nas.local/", "http://nous/", "http://box.tail1234.ts.net/",
                     "http://stats.i2p/", "http://abc.onion/", "http://[::1]/", "http://[fd7a:115c::1]/", "angl://settings", "file:///tmp/a.html"] {
            XCTAssertFalse(Omnibox.isInsecure(URL(string: fine)!), fine)
        }
    }

    func testMarkdownLinkEscapesWhatWouldEndIt() {
        XCTAssertEqual(Omnibox.markdownLink(title: "a [b]\nc \\", url: URL(string: "https://en.wikipedia.org/wiki/Swift_(bird)")!),
                       "[a \\[b\\] c \\\\](https://en.wikipedia.org/wiki/Swift_%28bird%29)")
    }
}
