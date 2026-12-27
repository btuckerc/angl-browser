import XCTest
import WebKit
@testable import Angl

final class BrowserModelTests: XCTestCase {
    private func temporaryDirectory() -> URL {
        URL.temporaryDirectory.appending(path: "angl-tests-" + UUID().uuidString, directoryHint: .isDirectory)
    }

    @MainActor
    func testRegularSessionRoundTripRestoresTreeSelectionSharingAndSettings() throws {
        let root = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let model = BrowserModel(directory: root)
        XCTAssertNil(model.storageError)
        let parent = model.current
        parent.url = URL(string: "https://example.org/")
        let child = model.newTab(url: URL(string: "https://example.org/docs"), parent: parent)
        child.title = "Docs"
        model.toggleBookmark(try XCTUnwrap(child.url))
        let pin = model.newTab(url: URL(string: "https://example.com/"))
        model.tree.pin(pin)
        model.select(child)
        let original = model.space.info.containerID
        model.addSpace(name: "Shared", isolated: false)
        model.addSpace(name: "Work", isolated: true)
        let isolated = model.space.info.containerID
        XCTAssertNotEqual(original, isolated)
        model.preferences.search = .kagi
        model.editPolicy(for: try XCTUnwrap(child.url)) { $0.javascript = false }
        model.flush()

        let result = BrowserModel(directory: root)
        XCTAssertEqual(result.spaces.map(\.info.name), ["Main", "Shared", "Work"])
        XCTAssertEqual(result.space.info.containerID, isolated)
        XCTAssertEqual(result.spaces[1].info.containerID, original)
        XCTAssertEqual(result.storeID(for: original), model.storeID(for: original))
        XCTAssertNotEqual(result.storeID(for: original), result.storeID(for: isolated))
        XCTAssertEqual(result.preferences.search, .kagi)
        result.switchTo(result.spaces[0])
        XCTAssertEqual(result.tree.pinned.map(\.id), [pin.id])
        XCTAssertEqual(result.current.id, child.id)
        XCTAssertEqual(result.current.parent?.id, parent.id)
        XCTAssertEqual(result.bookmarks.flattened().first?.title, "Docs")
        XCTAssertFalse(result.policy(for: try XCTUnwrap(child.url), in: result.space).javascript)
        result.flush()
    }

    @MainActor
    func testPrivateTabsNeverEnterSessionBookmarksSitesOrClosedRecords() throws {
        let root = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let model = BrowserModel(directory: root)
        let regular = model.newTab(url: URL(string: "https://public.example/"))
        model.enterPrivate()
        let secret = try XCTUnwrap(URL(string: "https://private.example/secret"))
        let page = model.newTab(url: secret)
        model.toggleBookmark(secret)
        model.editPolicy(for: secret) { $0.blocker = false }
        model.addSpace(name: "Secret", isolated: false)
        model.close(page)
        model.newTab(url: secret)
        model.flush()
        XCTAssertTrue(model.bookmarks.flattened().isEmpty)
        XCTAssertTrue(try XCTUnwrap(model.history).recovery(reason: .closed).isEmpty)
        XCTAssertFalse(model.policy(for: secret, in: model.space).blocker)
        let data = try String(contentsOf: root.appending(path: "browser.json"), encoding: .utf8)
        XCTAssertFalse(data.contains("private.example"))
        XCTAssertFalse(data.contains("Secret"))
        let restored = BrowserModel(directory: root)
        XCTAssertEqual(restored.current.id, regular.id)
        XCTAssertEqual(restored.spaces.count, 1)
        model.leavePrivate()
        XCTAssertTrue(model.policy(for: secret, in: model.space).blocker)
        XCTAssertEqual(model.current.id, regular.id)
    }

    @MainActor
    func testCloseReopenAndArchivePreserveTreeWithoutDuplicatingChildren() throws {
        let root = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let model = BrowserModel(directory: root)
        let parent = model.newTab(url: URL(string: "https://a.example/"))
        let child = model.newTab(url: URL(string: "https://b.example/"), parent: parent)
        let grandchild = model.newTab(url: URL(string: "https://c.example/"), parent: child)
        model.close(child)
        XCTAssertTrue(grandchild.parent === parent)
        XCTAssertTrue(model.reopen())
        XCTAssertEqual(model.current.id, child.id)
        XCTAssertEqual(model.tree.allTabs.filter { $0.id == grandchild.id }.count, 1)
        model.close(parent, subtree: true, archive: true)
        let record = try XCTUnwrap(model.history?.recovery(reason: .archived).first)
        XCTAssertEqual(model.tree.allTabs.count, 1)
        XCTAssertTrue(model.reopen(record.id))
        XCTAssertEqual(model.tree.allTabs.count, 4)
        XCTAssertNil(model.history?.recovery(id: record.id))
        XCTAssertFalse(model.reopen(record.id))
        model.flush()
    }

    @MainActor
    func testReopeningFromDeletedSpaceUsesFreshContainerAndNeverAnotherLogin() throws {
        let root = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let model = BrowserModel(directory: root)
        let old = model.space.info.containerID
        model.addSpace(name: "Second", isolated: true)
        let deleted = model.space.info.containerID
        let tab = model.newTab(url: URL(string: "https://example.org/"))
        model.close(tab)
        XCTAssertEqual(model.removeSpace(), model.storeID(for: deleted))
        XCTAssertTrue(model.reopen())
        XCTAssertEqual(model.current.url, tab.url)
        XCTAssertNotEqual(model.space.info.containerID, old)
        XCTAssertNotEqual(model.space.info.containerID, deleted)
        model.addSpace(name: "Shared", isolated: false)
        XCTAssertNil(model.removeSpace())
        model.flush()
    }

    @MainActor
    func testRecoverySurvivesBothUnavailableAndFailedSessionWrites() throws {
        let root = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appending(path: "browser.json")
        let model = BrowserModel(directory: root)
        model.addSpace(name: "Temporary", isolated: true)
        let tab = model.newTab(url: URL(string: "https://example.org/important"))
        model.close(tab, subtree: true, archive: true)
        XCTAssertNotNil(model.removeSpace())
        let history = try XCTUnwrap(model.history)
        let record = try XCTUnwrap(history.recovery(reason: .archived).first)
        model.flush()
        try Data("malformed".utf8).write(to: file)
        let readOnly = BrowserModel(directory: root)
        XCTAssertNotNil(readOnly.storageError)
        XCTAssertFalse(readOnly.reopen(record.id))
        XCTAssertNotNil(history.recovery(id: record.id))
        try FileManager.default.removeItem(at: file)
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)
        let selected = model.current
        let container = model.space.info.containerID
        let count = model.spaces.count
        XCTAssertFalse(model.reopen(record.id))
        XCTAssertTrue(model.current === selected)
        XCTAssertEqual(model.spaces.count, count)
        XCTAssertFalse(model.spaces.contains { $0.tree.node(tab.id) != nil })
        XCTAssertNotNil(model.storageError)
        XCTAssertNotNil(history.recovery(id: record.id))

        try FileManager.default.removeItem(at: file)
        XCTAssertTrue(model.reopen(record.id))
        XCTAssertNotEqual(model.space.info.containerID, container)
        XCTAssertNil(history.recovery(id: record.id))
        let restored = BrowserModel(directory: root)
        XCTAssertEqual(restored.current.id, tab.id)
        XCTAssertEqual(restored.current.url, tab.url)
        XCTAssertEqual(restored.spaces.flatMap { $0.tree.allTabs }.filter { $0.id == tab.id }.count, 1)
    }

    @MainActor
    func testArchiveRetryPreservesBothAnExistingRedirectAndTheSavedSubtree() throws {
        let root = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let model = BrowserModel(directory: root)
        let address = try XCTUnwrap(URL(string: "https://example.org/important"))
        let login = try XCTUnwrap(URL(string: "https://example.org/login"))
        let tab = model.newTab(url: address)
        let child = model.newTab(url: URL(string: "https://example.org/details"), parent: tab)
        model.close(tab, subtree: true, archive: true)
        let history = try XCTUnwrap(model.history)
        let record = try XCTUnwrap(history.recovery(reason: .archived).first)
        // Reproduce an interrupted earlier restore whose UUID is now live
        // but points to the login redirect in place of the saved page.
        let savedNode = try XCTUnwrap(history.recovery(id: record.id)?.saved)
        let existing = savedNode.makeNode(into: model.tree, under: nil)
        existing.url = login
        model.select(existing)
        model.flush()
        let file = root.appending(path: "browser.json")
        try FileManager.default.removeItem(at: file)
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)
        XCTAssertFalse(model.reopen(record.id))
        XCTAssertTrue(model.current === existing)
        XCTAssertEqual(model.tree.allTabs.count, 3)
        XCTAssertNotNil(history.recovery(id: record.id))
        try FileManager.default.removeItem(at: file)
        XCTAssertTrue(model.reopen(record.id))
        XCTAssertNil(history.recovery(id: record.id))
        let saved = BrowserModel(directory: root)
        XCTAssertEqual(saved.current.url, address)
        XCTAssertNotEqual(saved.current.id, tab.id)
        XCTAssertEqual(saved.current.children.first?.url, child.url)
        XCTAssertNotEqual(saved.current.children.first?.id, child.id)
        XCTAssertEqual(saved.tree.node(tab.id)?.url, login)
        XCTAssertEqual(Set(saved.tree.allTabs.map(\.id)).count, 5)
        model.flush()
    }

    @MainActor
    func testMalformedFileIsNotOverwritten() throws {
        let root = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appending(path: "browser.json")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let malformed = Data("broken".utf8)
        try malformed.write(to: url)
        let model = BrowserModel(directory: root)
        XCTAssertNotNil(model.storageError)
        model.newTab(url: URL(string: "https://example.org/"))
        model.flush()
        XCTAssertEqual(try Data(contentsOf: url), malformed)
    }

    @MainActor
    func testOnlyHTTPAddressesAndSafeBoundedFilenamesAreAccepted() throws {
        for value in ["file:///tmp/book", "javascript:1", "https://user:pass@foo.example/", "angl://settings",
                      "data:text/html,x", "blob:https://example.org/a", "http:///x"] {
            XCTAssertFalse(try XCTUnwrap(URL(string: value)).isWebPage, value)
        }
        XCTAssertTrue(try XCTUnwrap(URL(string: "https://example.com/")).isWebPage)
        XCTAssertTrue(try XCTUnwrap(URL(string: "http://127.0.0.1:8050/")).isWebPage)
        XCTAssertEqual(Downloads.filename(".."), "Download")
        XCTAssertEqual(Downloads.filename("..\\path/to:bad.txt"), "_path_to_bad.txt")
        XCTAssertEqual(Downloads.filename("foo\u{202e}.zip"), "foo_.zip")
        XCTAssertLessThanOrEqual(Downloads.filename(String(repeating: "🗺️", count: 100)).utf8.count, 200)
    }
}
