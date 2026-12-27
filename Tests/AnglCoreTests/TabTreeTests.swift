import AnglCore
import XCTest

final class TabTreeTests: XCTestCase {
    private func tab(_ title: String) -> TabNode { TabNode.tab(URL(string: "https://\(title).test")!, title: title) }

    func testRecoveryAvoidsWindowWideIDCollisions() {
        let original = TabTree(), destination = TabTree()
        let a = tab("a"), b = tab("b"), c = tab("c")
        original.insert(a)
        original.insert(b, under: a)
        original.insert(c, under: a)
        var saved = SavedNode(a)
        var used: Set<UUID> = [a.id, b.id]
        saved.resolveIDCollisions(used: &used)
        let restored = saved.makeNode(into: destination, under: nil)
        XCTAssertNotEqual(restored.id, a.id)
        XCTAssertNotEqual(restored.children[0].id, b.id)
        XCTAssertEqual(restored.children[1].id, c.id)
        XCTAssertEqual(restored.subtree.map(\.url), a.subtree.map(\.url))
        XCTAssertEqual(used.count, 5)
    }

    /// The sidebar skips rebuilding rows when the revision is unchanged, so every structural edit,
    /// in any tree, must move it.
    func testEveryStructuralChangeBumpsRevision() {
        let t = TabTree(), other = TabTree()
        let a = tab("a"), b = tab("b"), c = tab("c")
        var last = TabTree.revision
        func changed(_ what: String, _ edit: () -> Void) {
            edit()
            XCTAssertNotEqual(TabTree.revision, last, what)
            last = TabTree.revision
        }
        changed("insert") { t.insert(a) }
        changed("insert under") { t.insert(b, under: a) }
        changed("insert after") { t.insert(c, after: a) }
        changed("pin") { t.pin(c) }
        changed("unpin") { t.unpin(c) }
        changed("group") { _ = t.group([a], name: "F") }
        changed("ungroup") { t.ungroup(a.parent!) }
        changed("remove") { t.remove(c) }
        changed("move to another tree") { other.insert(b) }
        changed("remove subtree") { t.removeSubtree(a) }
        _ = t.node(a.id); _ = t.allTabs
        XCTAssertEqual(TabTree.revision, last, "reads leave it alone")
    }

    func testTraversalAndRestoringAChildUnderACollapsedTab() {
        let tree = TabTree(), folder = TabNode(kind: .folder, title: "group")
        let a = tab("a"), b = tab("b"), c = tab("c"), pin = tab("pin")
        tree.insert(a)
        tree.insert(folder, under: a)
        tree.insert(c, under: folder)
        tree.insert(pin)
        tree.pin(pin)
        a.collapsed = true
        let restored = SavedNode(b).makeNode(into: tree, under: a, at: 0)
        XCTAssertTrue(tree.node(b.id) === restored)
        XCTAssertTrue(restored.parent === a)
        XCTAssertEqual(tree.visibleNodes.map(\.title), ["a"])
        XCTAssertEqual(tree.allTabs.map(\.title), ["pin", "a", "b", "c"])
        XCTAssertEqual(a.descendantCount(tabsOnly: true), 2)
        XCTAssertEqual(a.descendantCount(tabsOnly: false), 3)
        a.collapsed = false
        XCTAssertEqual(tree.visibleNodes.map(\.title), ["a", "b", "group", "c"])
    }

    func testClosingParentPromotesChildrenInPlace() {
        let t = TabTree()
        let a = tab("a"), b = tab("b"), c = tab("c"), d = tab("d")
        t.insert(a); t.insert(b, under: a); t.insert(c, under: a); t.insert(d)
        t.remove(a)
        XCTAssertEqual(t.root.children.map(\.title), ["b", "c", "d"])
        XCTAssertTrue(b.parent === t.root)
    }

    func testRemoveSubtreeReturnsEveryTab() {
        let t = TabTree()
        let a = tab("a"), b = tab("b"), c = tab("c")
        t.insert(a); t.insert(b, under: a); t.insert(c, under: b)
        XCTAssertEqual(Set(t.removeSubtree(a).map(\.title)), ["a", "b", "c"])
        XCTAssertTrue(t.isEmpty)
    }

    func testSuccessorPrefersPreviousSiblingThenChildThenNextThenParent() {
        let t = TabTree()
        let p = tab("p"), x = tab("x"), y = tab("y"), yk = tab("yk"), z = tab("z")
        t.insert(p); t.insert(x, under: p); t.insert(y, under: p); t.insert(yk, under: y); t.insert(z, under: p)
        XCTAssertTrue(t.successor(of: y) === x)
        XCTAssertTrue(t.successor(of: x) === y)
        t.removeSubtree(x)
        XCTAssertTrue(t.successor(of: y) === yk, "promoted child is next")
        XCTAssertTrue(t.successor(of: y, closingSubtree: true) === z)
        t.removeSubtree(y); t.removeSubtree(z)
        XCTAssertTrue(t.successor(of: p) == nil)
    }

    func testGroupKeepsSubtreesAndPosition() {
        let t = TabTree()
        let a = tab("a"), b = tab("b"), bk = tab("bk"), c = tab("c")
        t.insert(a); t.insert(b); t.insert(bk, under: b); t.insert(c)
        let f = t.group([b, bk, c], name: "f")!
        XCTAssertEqual(t.root.children.map(\.title), ["a", "f"])
        XCTAssertEqual(f.children.map(\.title), ["b", "c"])
        XCTAssertEqual(b.children.map(\.title), ["bk"])
        t.ungroup(f)
        XCTAssertEqual(t.root.children.map(\.title), ["a", "b", "c"])
    }

    func testPinningLiftsChildrenIntoTree() {
        let t = TabTree()
        let a = tab("a"), b = tab("b")
        t.insert(a); t.insert(b, under: a)
        t.pin(a)
        XCTAssertEqual(t.pinned.map(\.title), ["a"])
        XCTAssertEqual(t.root.children.map(\.title), ["b"])
        XCTAssertEqual(t.allTabs.map(\.title), ["a", "b"])
    }

    func testInsertAfterSiblingWhenMovingDownwardKeepsOrder() {
        let t = TabTree()
        let a = tab("a"), b = tab("b"), c = tab("c")
        t.insert(a); t.insert(b); t.insert(c)
        t.insert(a, after: b)
        XCTAssertEqual(t.root.children.map(\.title), ["b", "a", "c"])
    }

    func testRoundTripPreservesStructure() throws {
        let t = TabTree()
        let a = tab("a"), b = tab("b"), pin = tab("pin")
        t.insert(a); t.insert(b, under: a); t.pin(pin)
        a.collapsed = true
        let saved = SavedTree(workspaceID: UUID(), tree: t, activeTab: b.id)
        let data = try JSONEncoder().encode(saved)
        let back = try JSONDecoder().decode(SavedTree.self, from: data).makeTree()
        XCTAssertEqual(back.pinned.map(\.title), ["pin"])
        XCTAssertEqual(back.root.children.first?.children.map(\.title), ["b"])
        XCTAssertEqual(back.root.children.first?.collapsed, true)
        XCTAssertEqual(saved.tabCount, 3)
    }

    func testOnlyAWindowWithPagesIsWorthReopening() {
        let t = TabTree()
        t.insert(TabNode.tab(nil))
        XCTAssertFalse(SavedTree(workspaceID: UUID(), tree: t, activeTab: nil).hasPages)
        let folder = TabNode(kind: .folder, title: "f")
        t.insert(folder)
        XCTAssertFalse(SavedTree(workspaceID: UUID(), tree: t, activeTab: nil).hasPages)
        t.insert(TabNode.tab(URL(string: "https://a.test/")!), under: folder)
        XCTAssertTrue(SavedTree(workspaceID: UUID(), tree: t, activeTab: nil).hasPages)
    }

    func testATabsOwnNameSurvivesAndOlderSessionsStillLoad() throws {
        let t = TabTree()
        let a = tab("a"), pin = tab("pin")
        a.customTitle = "Taxes"; pin.customTitle = "Mail"
        t.insert(a); t.pin(pin)
        let data = try JSONEncoder().encode(SavedTree(workspaceID: UUID(), tree: t, activeTab: nil))
        let back = try JSONDecoder().decode(SavedTree.self, from: data).makeTree()
        XCTAssertEqual(back.root.children.first?.customTitle, "Taxes")
        XCTAssertEqual(back.root.children.first?.title, "a")
        XCTAssertEqual(back.pinned.first?.customTitle, "Mail")
        let old = try JSONDecoder().decode(SavedNode.self, from: Data(#"{"id":"\#(UUID().uuidString)","kind":"tab","title":"x"}"#.utf8))
        XCTAssertNil(old.customTitle)
        let window = try JSONDecoder().decode(SavedWindow.self, from: Data(#"{"activeWorkspace":"\#(UUID().uuidString)","trees":[]}"#.utf8))
        XCTAssertNil(window.little)
    }

    func testDuplicatesKeepThePinnedShownOrLatestTab() {
        let t = TabTree()
        func page(_ path: String, age: TimeInterval, container: UUID? = nil) -> TabNode {
            let n = TabNode.tab(URL(string: "https://a.test/\(path)")!, containerID: container)
            n.lastActive = Date(timeIntervalSince1970: 1000 - age)
            t.insert(n)
            return n
        }
        let old = page("x", age: 9), latest = page("x", age: 1), other = page("x", age: 20, container: UUID())
        let alone = page("y", age: 5)
        let pin = page("z", age: 50), copy = page("z", age: 1)
        t.pin(pin)
        t.insert(TabNode.tab(nil)); t.insert(TabNode.tab(nil))
        XCTAssertEqual(t.duplicates().map(\.id), [old.id, copy.id])
        XCTAssertEqual(t.duplicates(keeping: [old.id]).map(\.id), [latest.id, copy.id])
        XCTAssertFalse(t.duplicates().contains { $0 === other || $0 === alone })
    }

    func testClearedContainersLeaveNothingInAClosedWindow() {
        let secret = UUID(), plain = UUID(), t = TabTree()
        let parent = TabNode.tab(URL(string: "https://secret.test/")!, title: "secret", containerID: secret)
        let child = TabNode.tab(URL(string: "https://a.test/")!, title: "a")
        t.insert(parent); t.insert(child, under: parent)
        let saved = SavedTree(workspaceID: UUID(), tree: t, activeTab: parent.id)
        let kept = saved.removing(containers: [secret], spaceContainer: plain)
        XCTAssertEqual(kept.nodes.map(\.title), ["a"])
        XCTAssertFalse(saved.removing(containers: [secret, plain], spaceContainer: plain).hasPages)
        XCTAssertEqual(saved.removing(containers: [], spaceContainer: plain), saved)
        // A container that no longer exists: the tab is in its Space's.
        let gone = saved.naming(onlyContainers: [plain])
        XCTAssertFalse(gone.removing(containers: [plain], spaceContainer: plain).hasPages)
        XCTAssertEqual(saved.naming(onlyContainers: [secret]), saved)
    }
}
