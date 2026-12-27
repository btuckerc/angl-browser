import SQLite3
import XCTest
@testable import AnglCore

final class ImportAndStateTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    func testChromeBookmarksAsChromeWritesThem() throws {
        let file = dir.appendingPathComponent("Bookmarks")
        try Data(#"{"roots":{"bookmark_bar":{"type":"folder","name":"Bookmarks bar","children":[{"type":"url","name":"A","url":"https://a.test/"},{"type":"folder","name":"Work","children":[{"type":"url","name":"B","url":"https://b.test/"}]}]},"other":{"type":"folder","name":"Other","children":[]}}}"#.utf8).write(to: file)
        let marks = try Importers.chromeBookmarks(json: file)
        XCTAssertEqual(BookmarkStore(root: marks).flattened().map(\.url), ["https://a.test/", "https://b.test/"])
    }

    func testHTMLBookmarksDecodeEntities() {
        let marks = Importers.htmlBookmarks("<DL><p>\n<DT><A HREF=\"https://a.test/?x=1&amp;y=2\">Q&amp;A</A>\n</DL>")
        XCTAssertEqual(marks.first?.url, "https://a.test/?x=1&y=2")
        XCTAssertEqual(marks.first?.title, "Q&A")
    }

    func testImportingBookmarksAgainAddsOnlyNewOnes() {
        var store = BookmarkStore(root: [Bookmark(title: "Mine", url: "https://mine.test/")])
        let first = [Bookmark(title: "Bar", children: [Bookmark(title: "A", url: "https://a.test/")])]
        XCTAssertEqual(store.merge(first, intoFolderNamed: "Chrome"), 1)
        XCTAssertEqual(store.merge(first, intoFolderNamed: "Chrome"), 0)
        let more = [Bookmark(title: "Bar", children: [Bookmark(title: "A", url: "https://a.test/"), Bookmark(title: "B", url: "https://b.test/")])]
        XCTAssertEqual(store.merge(more, intoFolderNamed: "Chrome"), 1)
        XCTAssertEqual(store.root.count, 2)
        XCTAssertEqual(store.root[1].children?.count, 1)
        XCTAssertEqual(store.root[1].children?[0].children?.map(\.title), ["A", "B"])
    }

    func testChromeHistoryKeepsDatesAndCountsAndSurvivesMissingTitles() throws {
        let file = dir.appendingPathComponent("History")
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(file.path, &db), SQLITE_OK)
        // 2024-01-01 in microseconds since 1601.
        let at = Int64(1_704_067_200 + 11_644_473_600) * 1_000_000
        XCTAssertEqual(sqlite3_exec(db, """
            CREATE TABLE urls (url TEXT, title TEXT, visit_count INTEGER, last_visit_time INTEGER, hidden INTEGER);
            INSERT INTO urls VALUES ('https://a.test/', NULL, 7, \(at), 0), ('https://hidden.test/', 'x', 1, \(at), 1), ('chrome://settings/', 's', 1, \(at), 0);
            """, nil, nil, nil), SQLITE_OK)
        sqlite3_close(db)
        let visits = try Importers.chromeHistory(sqlite: file)
        XCTAssertEqual(Set(visits.map(\.url)), ["https://a.test/", "chrome://settings/"])
        let store = try HistoryStore(url: dir.appendingPathComponent("h.db"))
        store.importVisits(visits)
        store.importVisits(visits)
        let items = store.query("", limit: 9, offset: 0)
        XCTAssertEqual(items, [HistoryItem(url: "https://a.test/", title: "", lastVisit: Date(timeIntervalSince1970: 1_704_067_200), visits: 7)])
    }

    func testClearingHistoryForgetsClosedTabsOfThatTimeOnly() throws {
        let store = try HistoryStore(url: dir.appendingPathComponent("h.db"))
        let node = SavedNode(TabNode.tab(URL(string: "https://a.test/")))
        func add(_ age: TimeInterval, _ reason: RecoveryReason) throws {
            try store.addRecovery(RecoveryRecord(saved: node, workspaceID: UUID(), parentID: nil, index: 0, reason: reason, createdAt: Date(timeIntervalSinceNow: -age)))
        }
        try add(10, .closed); try add(9_000, .closed); try add(10, .archived)
        store.clearClosed(since: Date(timeIntervalSinceNow: -3600))
        XCTAssertEqual(store.recovery(reason: .closed).count, 1)
        XCTAssertEqual(store.recovery(reason: .archived).count, 1)
        store.clearClosed(since: nil)
        XCTAssertEqual(store.recovery(reason: .closed).count, 0)
        XCTAssertEqual(store.recovery(reason: .archived).count, 1)
    }

    func testSuggestionsMatchEveryWordInAnyOrder() throws {
        let store = try HistoryStore(url: dir.appendingPathComponent("h.db"))
        store.record(url: URL(string: "https://a.test/swift")!, title: "The Swift Book", typed: false)
        store.record(url: URL(string: "https://b.test/")!, title: "A book", typed: false)
        XCTAssertEqual(store.suggest("book swift", limit: 5).map(\.url), ["https://a.test/swift"])
    }

    func testUnreadableStateIsKeptAside() throws {
        let file = dir.appendingPathComponent("session.json")
        XCTAssertNil(try JSONFile.read(SessionState.self, from: file))
        try Data("{oops".utf8).write(to: file)
        XCTAssertThrowsError(try JSONFile.read(SessionState.self, from: file))
        let name = try XCTUnwrap(JSONFile.setAside(file))
        XCTAssertTrue(name.hasPrefix("session.unreadable-") && name.hasSuffix(".json"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        XCTAssertEqual(try String(contentsOf: dir.appendingPathComponent(name), encoding: .utf8), "{oops")
    }

    func testRecoveryRecordWithoutPinnedStillDecodes() throws {
        let old = RecoveryRecord(saved: SavedNode(TabNode.tab(nil)), workspaceID: UUID(), parentID: nil, index: 0, reason: .closed)
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(old)) as? [String: Any])
        object["pinned"] = nil
        XCTAssertNil(try JSONDecoder().decode(RecoveryRecord.self, from: JSONSerialization.data(withJSONObject: object)).pinned)
    }

    func testSuccessorIsOutsideEverythingThatCloses() {
        let t = TabTree()
        func tab(_ n: String) -> TabNode { .tab(URL(string: "https://\(n).test/"), title: n) }
        let a = tab("a"), b = tab("b"), c = tab("c"), d = tab("d"), folder = TabNode(kind: .folder, title: "f"), e = tab("e")
        t.insert(a); t.insert(b); t.insert(c, under: b); t.insert(d, under: c); t.insert(folder); t.insert(e, under: folder)
        // The one shown is deep in what closes.
        XCTAssertTrue(t.successor(of: d, closing: [b.id, c.id, d.id]) === a)
        XCTAssertTrue(t.successor(of: d, closing: [a.id, b.id, c.id, d.id]) === e)
        XCTAssertTrue(t.successor(of: e, closing: [e.id, folder.id]) === d)
        XCTAssertNil(t.successor(of: d, closing: Set(t.allTabs.map(\.id))))
        // Only the parent closes: its child moves up and is next.
        XCTAssertTrue(t.successor(of: b, closing: [a.id, b.id]) === c)
    }

    func testAddressesOfThisNetworkAndOtherAlphabets() {
        func parsed(_ s: String) -> String? { Omnibox.urlIfAddress(s)?.absoluteString }
        for host in ["nas.lan", "printer.home.arpa", "app.internal", "x.test", "box.home", "mac.local", "10.0.0.1"] { XCTAssertEqual(parsed(host), "http://\(host)") }
        XCTAssertEqual(parsed("example.com/x"), "https://example.com/x")
        XCTAssertNil(parsed("999.1.1.1"))
        XCTAssertNil(parsed("1.2.3.4.5"))
        XCTAssertEqual(parsed("münchen.de"), "https://xn--mnchen-3ya.de")
        XCTAssertEqual(Omnibox.display(URL(string: "https://bank.test:pw@evil.test/a")!), "evil.test/a")
    }

    func testCleanLinksBySite() {
        func clean(_ s: String) -> String { CleanURL.clean(URL(string: s)!).absoluteString }
        XCTAssertEqual(clean("https://youtu.be/x?si=abc&t=9"), "https://youtu.be/x?t=9")
        XCTAssertEqual(clean("https://www.youtube.com/watch?v=x&t=9&si=a"), "https://www.youtube.com/watch?v=x&t=9")
        XCTAssertEqual(clean("https://x.com/a/status/1?s=20&t=zz"), "https://x.com/a/status/1")
        XCTAssertEqual(clean("https://notx.com/?s=20&si=1"), "https://notx.com/?s=20&si=1")
        XCTAssertEqual(clean("https://a.test/unsubscribe?mkt_tok=1&utm_source=b"), "https://a.test/unsubscribe?mkt_tok=1")
        XCTAssertEqual(clean("https://a.test/?mkt_tok=1"), "https://a.test/")
        let signed = "https://urldefense.com/v3/__https://a.test__;!!x?utm_source=1"
        XCTAssertEqual(clean(signed), signed)
    }

    func testHiddenElementsApplyFromTheParentSiteAndIgnoreUnsafeSelectors() {
        var store = SiteStore()
        store.update(URL(string: "https://a.test/")!) { $0.hidden = ["#ad", "x{}body{color:red"] }
        store.update(URL(string: "https://www2.a.test/")!) { $0.hidden = [".promo"] }
        XCTAssertEqual(Set(store.policy(for: URL(string: "https://www2.a.test/")!, defaults: Settings().content).hidden), ["#ad", ".promo"])
        XCTAssertEqual(store.policy(for: URL(string: "https://b.test/")!, defaults: Settings().content).hidden, [])
    }

    func testAnEditorsConfigKeepsWhatItNeverSaw() {
        let start = WorkspaceConfig.initial()
        var now = start
        let jar = Container(name: "Arc", color: "#55c3e8")
        let old = Workspace(id: UUID(), name: "Old", color: "#55c3e8", containerID: start.containers[0].id)
        now.containers.append(jar)
        now.workspaces += [old, Workspace(id: UUID(), name: "Arc", color: "#55c3e8", containerID: jar.id)]
        var edited = start
        edited.workspaces[0].name = "Renamed"
        // It was told of `old` and left it out: deleted there.
        edited.keepNew(from: now, known: Set([start.workspaces[0].id, start.containers[0].id, old.id]))
        XCTAssertEqual(edited.workspaces.map(\.name), ["Renamed", "Arc"])
        XCTAssertEqual(edited.containers.count, 2)
    }

    func testAnEmptyAnswerOrAWebPageIsNoBlockList() {
        XCTAssertFalse(FilterListManifest.isList(""))
        XCTAssertFalse(FilterListManifest.isList(" \n"))
        XCTAssertFalse(FilterListManifest.isList("\n<!DOCTYPE html><html>"))
        XCTAssertTrue(FilterListManifest.isList("[Adblock Plus 2.0]\n||ads.test^"))
        XCTAssertTrue(FilterListManifest.isList("! Title: x"))
    }
}
