import AnglCore
import XCTest

final class ArcSidebarTests: XCTestCase {
    private func tab(_ id: String, _ parent: String, _ url: String, _ title: String = "", name: String? = nil) -> [String: Any] {
        var o: [String: Any] = ["id": id, "parentID": parent, "childrenIds": [String](),
                                "data": ["tab": ["savedURL": url, "savedTitle": title, "timeLastActiveAt": 1.0]]]
        if let name { o["title"] = name }
        return o
    }
    private func list(_ id: String, _ children: [String], title: String? = nil, data: [String: Any] = ["list": [String: Any]()]) -> [String: Any] {
        var o: [String: Any] = ["id": id, "childrenIds": children, "data": data]
        if let title { o["title"] = title }
        return o
    }
    private func sidebar(_ items: [[String: Any]], spaces: [[String: Any]], top: [Any] = []) throws -> ArcSidebar {
        let main: [String: Any] = ["items": items.flatMap { [$0["id"]!, $0] }, "spaces": spaces.flatMap { [$0["id"]!, $0] },
                                   "topAppsContainerIDs": top]
        return try ArcSidebar(JSONSerialization.data(withJSONObject: ["sidebar": ["containers": [["global": [String: Any]()], main]]]))
    }
    private let home = "0B1C2D3E-0000-4000-8000-00000000000A"

    func testSpacesKeepPinsFoldersNamesAndOpenTabs() throws {
        let s = try sidebar([
            list("PIN", ["T1", "F1", "SP"], data: ["itemContainer": [String: Any]()]),
            tab("T1", "PIN", "https://mail.example/", "Inbox (3)", name: "Mail"),
            list("F1", ["T2", "F2"], title: "Projects"), tab("T2", "F1", "https://a.example/"),
            list("F2", ["T3"], title: "Deep"), tab("T3", "F2", "https://b.example/"),
            list("SP", ["T4", "T5"], data: ["splitView": [String: Any]()]), tab("T4", "SP", "https://l.example/"), tab("T5", "SP", "https://r.example/"),
            tab("T6", "PIN", "https://orphan.example/"),
            list("OPEN", ["T7", "T8", "T9"], data: ["itemContainer": [String: Any]()]), tab("T7", "OPEN", "https://news.example/"),
            tab("T8", "OPEN", "arc://settings"), tab("T9", "OPEN", "javascript:alert(1)"),
            list("TOP", ["T10"]), tab("T10", "TOP", "https://music.example/", "Music"),
        ], spaces: [[
            "id": home, "title": "Home", "profile": ["custom": ["_0": ["directoryBasename": "Profile 2"]]],
            "newContainerIDs": [["pinned": [String: Any]()], "PIN", ["unpinned": [String: Any]()], "OPEN"], "containerIDs": ["pinned", "PIN"],
            "customInfo": ["windowTheme": ["primaryColorPalette": ["midTone": ["red": 1.0, "green": 0.5, "blue": 0.0, "alpha": 1.0]]]],
        ]], top: [["default": true], "TOP"])
        XCTAssertEqual(s.spaces.count, 1)
        let space = s.spaces[0]
        XCTAssertEqual(space.id.uuidString, home)
        XCTAssertEqual([space.name, space.profile, space.color], ["Home", "Profile 2", "#ff8000"])
        XCTAssertEqual(space.tree.pinned.map(\.url?.host), ["mail.example", "l.example", "r.example", "orphan.example"])
        XCTAssertEqual(space.tree.pinned[0].customTitle, "Mail")
        XCTAssertEqual(space.tree.pinned[0].title, "Inbox (3)")
        let roots = space.tree.root.children
        XCTAssertEqual(roots.map(\.title), ["Projects", ""])
        XCTAssertEqual(roots[0].children.map(\.isFolder), [false, true])
        XCTAssertEqual(roots[0].children[1].children.first?.url?.host, "b.example")
        XCTAssertEqual(roots[1].url?.host, "news.example")
        XCTAssertGreaterThan(space.tree.pinned[0].lastActive, Date().addingTimeInterval(-60))
        XCTAssertEqual(s.favorites.map(\.url), ["https://music.example/"])
        XCTAssertTrue(s.favorites.allSatisfy(\.favorite))
    }

    func testManyPinsLeaveRoomForTheTree() throws {
        let ids = (0..<25).map { "T\($0)" }
        let s = try sidebar([list("PIN", ids)] + ids.map { tab($0, "PIN", "https://\($0.lowercased()).example/") },
                            spaces: [["id": home, "containerIDs": ["pinned", "PIN"]]])
        XCTAssertEqual(s.spaces[0].tree.pinned.count, ArcSidebar.maxPins)
        XCTAssertEqual(s.spaces[0].tree.root.children.first?.children.count, 25 - ArcSidebar.maxPins)
        XCTAssertEqual(s.spaces[0].tree.allTabs.count, 25)
        XCTAssertEqual(s.spaces[0].name, "Space 1")
    }

    func testLoopsAndOtherFilesAreHarmless() throws {
        let s = try sidebar([list("PIN", ["F1", "F1"]), list("F1", ["F2", "T1"], title: "A"), list("F2", ["F1", "PIN"], title: "B"),
                             tab("T1", "F1", "https://loop.example/")],
                            spaces: [["id": home, "containerIDs": ["pinned", "PIN", "odd"]]])
        XCTAssertEqual(s.spaces[0].tree.allTabs.count, 1)
        XCTAssertThrowsError(try ArcSidebar(Data("{}".utf8)))
        XCTAssertThrowsError(try ArcSidebar(Data("nope".utf8)))
        XCTAssertTrue(try ArcSidebar(Data(#"{"sidebar":{"containers":[]}}"#.utf8)).spaces.isEmpty)
    }
}
