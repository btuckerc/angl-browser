import XCTest
@testable import AnglCore

final class StoresTests: XCTestCase {
    func testBookmarkSearchStopsInTreeOrder() {
        let first = Bookmark(title: "Example A", url: "https://one.test")
        let second = Bookmark(title: "Example B", url: "https://two.test")
        let last = Bookmark(title: "Last", url: "https://example.test")
        let store = BookmarkStore(root: [Bookmark(title: "Folder", children: [first, second]), last])
        XCTAssertEqual(store.search("", limit: 2), [first, second])
        XCTAssertEqual(store.search("example", limit: 1), [first])
        XCTAssertEqual(store.search("EXAMPLE TEST", limit: 3), [first, second, last])
        XCTAssertEqual(store.search("", limit: -1), [])
    }

    func testBookmarkFolderAndSearch() {
        var store = BookmarkStore()
        store.add(Bookmark(title: "Example", url: "https://example.com"), toFolderNamed: "Work")
        XCTAssertEqual(store.search("example", limit: 10).count, 1)
        XCTAssertEqual(store.root.first?.title, "Work")
    }

    func testBookmarkFavoritesAreLenientAndPersistInBookmarkTreeOrder() throws {
        let legacy = Data(#"{"id":"00000000-0000-4000-8000-000000000001","title":"Old","url":"https://old.test"}"#.utf8)
        let old = try JSONDecoder().decode(Bookmark.self, from: legacy)
        XCTAssertFalse(old.favorite)

        var store = BookmarkStore(root: [
            Bookmark(title: "Folder", children: [
                Bookmark(title: "First", url: "https://first.test"),
                Bookmark(title: "Second", url: "https://second.test"),
            ])
        ])
        store.setFavorite(true, url: "https://second.test")
        XCTAssertEqual(store.favorites().map(\.url), ["https://second.test"])
        let roundTrip = try JSONDecoder().decode(BookmarkStore.self, from: JSONEncoder().encode(store))
        XCTAssertEqual(roundTrip.favorites().map(\.url), ["https://second.test"])
    }

    func testBookmarkUpdateEditsNestedBookmarkOnly() {
        let first = Bookmark(title: "First", url: "https://first.test")
        let second = Bookmark(title: "Second", url: "https://second.test")
        var store = BookmarkStore(root: [Bookmark(title: "Folder", children: [Bookmark(title: "Inner", children: [first, second])])])
        store.update(id: second.id) { $0.title = "Renamed"; $0.url = "https://renamed.test" }
        XCTAssertEqual(store.flattened().map(\.title), ["First", "Renamed"])
        XCTAssertEqual(store.flattened().map(\.url), ["https://first.test", "https://renamed.test"])
        store.remove(id: first.id)
        XCTAssertEqual(store.flattened().map(\.title), ["Renamed"])
    }

    func testSavedTreeWithoutSplitFieldDecodes() throws {
        let data = Data(#"{"workspaceID":"00000000-0000-4000-8000-000000000001","activeTab":null,"pinned":[],"nodes":[]}"#.utf8)
        let tree = try JSONDecoder().decode(SavedTree.self, from: data)
        XCTAssertNil(tree.split)
    }

    func testHTMLBookmarkImport() {
        let bookmarks = Importers.htmlBookmarks("<DL><p><DT><A HREF=\"https://a.test\">A</A></DL>")
        XCTAssertEqual(bookmarks.first?.url, "https://a.test")
    }

    func testQueuedVisitWritesAreVisibleToImmediateReads() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".sqlite")
        defer { try? FileManager.default.removeItem(at: url) }
        let store = try HistoryStore(url: url)
        let page = URL(string: "https://example.test/a")!
        store.record(url: page, title: "Old", typed: false)
        store.record(url: page, title: "Old", typed: true)
        store.updateTitle(url: page, title: "New")
        store.record(url: URL(string: "about:blank")!, title: nil, typed: false)
        let items = store.query("", limit: 10, offset: 0)
        XCTAssertEqual(items.map(\.url), [page.absoluteString])
        XCTAssertEqual(items.first?.title, "New")
        XCTAssertEqual(items.first?.visits, 2)
        XCTAssertEqual(store.suggest("example", limit: 5).map(\.url), [page.absoluteString])
    }

    func testSuggestRanksPrefixMatchesBeforeVisitsWithinLimit() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".sqlite")
        defer { try? FileManager.default.removeItem(at: url) }
        let store = try HistoryStore(url: url)
        func visit(_ s: String, _ n: Int, title: String = "") { for _ in 0..<n { store.record(url: URL(string: s)!, title: title, typed: false) } }
        visit("https://busy.test/youtube", 9)
        visit("https://other.test/", 7, title: "YouTube mirror")
        visit("https://www.youtube.com/", 1)
        visit("http://youtube.com/watch", 3)
        visit("https://you.test/", 5)
        XCTAssertEqual(store.suggest("youtube", limit: 3).map(\.url),
                       ["http://youtube.com/watch", "https://www.youtube.com/", "https://busy.test/youtube"])
        XCTAssertEqual(store.suggest("YOU", limit: 2).map(\.url), ["https://you.test/", "http://youtube.com/watch"])
        XCTAssertEqual(store.suggest("youtube", limit: 0), [])
    }

    /// `%` and `_` typed into the palette or History search match themselves, not any text.
    func testSearchTreatsLikeWildcardsLiterally() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".sqlite")
        defer { try? FileManager.default.removeItem(at: url) }
        let store = try HistoryStore(url: url)
        store.record(url: URL(string: "https://a_b.test/100%25")!, title: "", typed: false)
        store.record(url: URL(string: "https://axb.test/100x25")!, title: "", typed: false)
        XCTAssertEqual(store.suggest("a_b", limit: 5).map(\.url), ["https://a_b.test/100%25"])
        XCTAssertEqual(store.query("a_b", limit: 5, offset: 0).map(\.url), ["https://a_b.test/100%25"])
        XCTAssertEqual(store.query("100%", limit: 5, offset: 0).map(\.url), ["https://a_b.test/100%25"])
        XCTAssertEqual(store.query("A_B", limit: 5, offset: 0).map(\.url), ["https://a_b.test/100%25"])
        XCTAssertEqual(store.suggest("%", limit: 5).map(\.url), ["https://a_b.test/100%25"])
        // `_` + U+0301 is one Character; SQLite still sees the `_`.
        store.record(url: URL(string: "https://cafe.test/")!, title: "cafe\u{301}", typed: false)
        XCTAssertEqual(store.query("caf_\u{301}", limit: 5, offset: 0).map(\.url), [])
        XCTAssertEqual(store.query("cafe\u{301}", limit: 5, offset: 0).map(\.url), ["https://cafe.test/"])
    }

    func testRecoveryTableRoundTripsAndConsumesRecords() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".sqlite")
        defer { try? FileManager.default.removeItem(at: url) }
        let store = try HistoryStore(url: url)
        let node = TabNode.tab(URL(string: "https://example.test/path")!, title: "Example",
                               containerID: UUID())
        node.interactionState = Data([1, 2, 3])
        let record = RecoveryRecord(saved: SavedNode(node), workspaceID: UUID(), parentID: UUID(),
                                    index: 4, reason: .archived, createdAt: Date(timeIntervalSince1970: 123))
        try store.addRecovery(record)
        XCTAssertEqual(store.recovery(id: record.id), record)
        let summary = try XCTUnwrap(store.recovery(reason: .archived, text: "example").first)
        XCTAssertEqual(summary.id, record.id)
        XCTAssertEqual(summary.title, node.title)
        XCTAssertEqual(summary.url, node.url?.absoluteString)
        XCTAssertEqual(summary.createdAt, record.createdAt)
        XCTAssertEqual(store.recovery(reason: .closed), [])
        XCTAssertTrue(store.deleteRecovery(id: record.id))
        XCTAssertEqual(store.recovery(reason: .archived), [])
    }

    func testClosedSearchReturnsSummariesAndRestoresOnlySelectedState() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try HistoryStore(url: dir.appendingPathComponent("history.sqlite"))
        let node = TabNode.tab(URL(string: "https://example.test/")!, title: "First 100%")
        node.interactionState = Data(repeating: 12, count: 32768)
        let older = RecoveryRecord(saved: SavedNode(node), workspaceID: UUID(), parentID: nil,
                                   index: 0, reason: .closed, createdAt: Date(timeIntervalSince1970: 100))
        node.title = "Second"
        let newer = RecoveryRecord(saved: SavedNode(node), workspaceID: UUID(), parentID: nil,
                                   index: 1, reason: .closed, createdAt: Date(timeIntervalSince1970: 200))
        try store.addRecovery(newer)
        try store.addRecovery(older)
        XCTAssertEqual(store.recovery(reason: .closed).map(\.id), [newer.id, older.id])
        let matches = store.recovery(reason: .closed, text: "%")
        XCTAssertEqual(matches.map(\.id), [older.id])
        XCTAssertLessThan(try JSONFile.encoder().encode(matches).count, 512)
        XCTAssertEqual(store.latestClosedRecovery(), newer)
        XCTAssertEqual(store.recovery(id: older.id), older)
    }

    func testClosedFolderComesBackWithItsTabs() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".sqlite")
        defer { try? FileManager.default.removeItem(at: url) }
        let store = try HistoryStore(url: url)
        let tree = TabTree(), folder = TabNode(kind: .folder, title: "Trip")
        tree.insert(folder)
        tree.insert(TabNode.tab(URL(string: "https://a.test/")!, title: "A"), under: folder)
        tree.insert(TabNode.tab(URL(string: "https://b.test/")!, title: "B"), under: folder)
        try store.addRecovery(RecoveryRecord(saved: SavedNode(folder), workspaceID: UUID(), parentID: nil, index: 0, reason: .closed))
        tree.removeSubtree(folder)
        let back = try XCTUnwrap(store.latestClosedRecovery()).saved.makeNode(into: tree, under: nil)
        XCTAssertTrue(back.isFolder)
        XCTAssertEqual(tree.allTabs.map(\.title), ["A", "B"])
    }

    func testAppLinkChoicesSurviveAndOlderSitesFilesStillLoad() throws {
        let old = try JSONDecoder().decode(SiteStore.self, from: Data(#"{"sites":{"a.test":{"zoom":1.5}}}"#.utf8))
        XCTAssertNil(old.sites["a.test"]?.apps)
        var store = old
        store.update(URL(string: "https://a.test/")!) { $0.apps = ["zoommtg": true, "slack": false] }
        let back = try JSONDecoder().decode(SiteStore.self, from: JSONEncoder().encode(store))
        XCTAssertEqual(back.sites["a.test"]?.apps, ["zoommtg": true, "slack": false])
        XCTAssertEqual(back.sites["a.test"]?.zoom, 1.5)
    }

    func testSnapshotListReflectsReplacementAndDeletion() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = SnapshotStore(dir: dir)
        let config = WorkspaceConfig.initial()
        var snapshot = Snapshot(workspaces: config, session: SessionState(windows: []))
        let info = try store.save(snapshot)
        XCTAssertEqual(store.list().first?.windows, 0)
        XCTAssertEqual(store.list().first?.windows, 0)
        snapshot.session.windows = [SavedWindow(frame: nil, activeWorkspace: config.workspaces[0].id,
                                                trees: [], sidebarHidden: nil, sidebarWidth: nil)]
        _ = try SnapshotStore(dir: dir).save(snapshot)
        XCTAssertEqual(store.list().first?.windows, 1)
        XCTAssertEqual(try store.load(id: info.id).session.windows.count, 1)
        store.delete(id: info.id)
        XCTAssertTrue(store.list().isEmpty)
    }

    func testPruningGoesByNameAndLeavesOtherFilesAlone() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = SnapshotStore(dir: dir), now = Date(), config = WorkspaceConfig.initial()
        func save(daysAgo: Double, minutes: Double = 0, auto: Bool = true) throws -> String {
            let date = Calendar.current.startOfDay(for: now).addingTimeInterval(43_200 - daysAgo * 86_400 - minutes * 60)
            return try store.save(Snapshot(date: date, auto: auto, workspaces: config, session: SessionState(windows: []))).id
        }
        let recent = try [save(daysAgo: 1), save(daysAgo: 1, minutes: 5)]
        let newestOfItsDay = try save(daysAgo: 3), olderThatDay = try save(daysAgo: 3, minutes: 5)
        let old = try save(daysAgo: 40), taken = try save(daysAgo: 40, auto: false)
        try Data("{}".utf8).write(to: dir.appendingPathComponent("mine-auto.json"))
        store.prune(keepAuto: 2, now: now)
        let left = Set(try FileManager.default.contentsOfDirectory(atPath: dir.path).map { String($0.dropLast(5)) })
        XCTAssertEqual(left, Set(recent + [newestOfItsDay, taken, "mine-auto"]))
        XCTAssertFalse(left.contains(olderThatDay) || left.contains(old))
    }

    func testClosedTabsAreThereToReopenAtOnce() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try HistoryStore(url: dir.appendingPathComponent("history.sqlite"))
        for i in 0..<30 {
            store.addClosed(RecoveryRecord(saved: SavedNode(TabNode.tab(URL(string: "https://a.test/\(i)")!)), workspaceID: UUID(),
                                           parentID: nil, index: i, reason: .closed, createdAt: Date(timeIntervalSinceNow: Double(i))))
        }
        XCTAssertEqual(store.latestClosedRecovery()?.index, 29)
        XCTAssertEqual(store.recovery(reason: .closed).count, 30)
    }

    func testHistoryFlushCheckpointsAndTruncatesWAL() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let db = dir.appendingPathComponent("history.sqlite")
        let wal = dir.appendingPathComponent("history.sqlite-wal")
        let store = try HistoryStore(url: db)
        for i in 0..<50 {
            store.record(url: URL(string: "https://example.test/\(i)")!, title: "Page \(i)", typed: false)
        }
        store.flush()
        let walSize = (try? FileManager.default.attributesOfItem(atPath: wal.path)[.size] as? Int) ?? 0
        XCTAssertEqual(walSize, 0)
        XCTAssertEqual(store.query("example.test", limit: 100, offset: 0).count, 50)
    }
}
