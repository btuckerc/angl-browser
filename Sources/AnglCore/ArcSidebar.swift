import Foundation

/// Arc's sidebar (Application Support/Arc/StorableSidebar.json): Spaces with their pinned tabs, folders
/// and open tabs, and the favourites shared by a profile's Spaces.
public struct ArcSidebar {
    public struct Space {
        public var id: UUID
        public var name: String
        public var color: String?
        /// Arc's profile folder: "Default", "Profile 1"… Spaces of one profile share its logins.
        public var profile: String
        public var tree: TabTree
    }

    public var spaces: [Space] = []
    public var favorites: [Bookmark] = []

    /// More pinned tabs than this would leave the tab tree no room; the rest go in a folder.
    public static let maxPins = 10

    public struct Unreadable: Error {}

    public init(_ data: Data) throws {
        typealias Object = [String: Any]
        guard let top = try? JSONSerialization.jsonObject(with: data) as? Object,
              let containers = (top["sidebar"] as? Object)?["containers"] as? [Any] else { throw Unreadable() }
        // One of the containers holds the real sidebar; the others are markers ("global", "littleBrowser").
        guard let main = containers.compactMap({ $0 as? Object }).first(where: { $0["spaces"] is [Any] && $0["items"] is [Any] }) else { return }
        // Items and Spaces are stored as id, object, id, object…
        var items: [String: Object] = [:]
        var adopted: [String: [String]] = [:]
        for case let item as Object in main["items"] as? [Any] ?? [] {
            guard let id = item["id"] as? String, items.updateValue(item, forKey: id) == nil else { continue }
            if let parent = item["parentID"] as? String { adopted[parent, default: []].append(id) }
        }
        var seen: Set<String> = []
        let now = Date()

        func children(_ id: String) -> [String] {
            let listed = items[id]?["childrenIds"] as? [String] ?? []
            let known = Set(listed)
            return listed + (adopted[id] ?? []).filter { !known.contains($0) }
        }
        /// Tabs and folders under `id`; anything else (a split view, a note) gives its tabs in place.
        func nodes(_ id: String, folders: Bool, depth: Int = 0) -> [TabNode] {
            guard depth < 64 else { return [] }
            return children(id).flatMap { child -> [TabNode] in
                guard let item = items[child], seen.insert(child).inserted else { return [] }
                let data = item["data"] as? Object ?? [:]
                let name = (item["title"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                if let tab = data["tab"] as? Object {
                    guard let url = (tab["savedURL"] as? String).flatMap(URL.init(string:)),
                          ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return [] }
                    // Used now, not when Arc last showed it: archiving idle tabs would take them all at once.
                    let node = TabNode(kind: .tab, title: tab["savedTitle"] as? String ?? "", url: url, lastActive: now)
                    node.customTitle = name
                    return [node]
                }
                let inside = nodes(child, folders: folders, depth: depth + 1)
                guard folders, data["list"] != nil, !inside.isEmpty else { return inside }
                let tree = TabTree()
                let folder = TabNode(kind: .folder, title: name ?? "Folder", collapsed: true)
                tree.insert(folder)
                for n in inside { tree.insert(n, under: folder) }
                return [folder]
            }
        }

        for case let space as Object in main["spaces"] as? [Any] ?? [] {
            guard let raw = space["id"] as? String else { continue }
            var roots: [String: [String]] = [:]
            for (key, id) in Self.pairs(space["newContainerIDs"]) {
                if let key = (key as? Object)?.keys.first, let id = id as? String { roots[key, default: []].append(id) }
            }
            for (key, id) in Self.pairs(space["containerIDs"]) {
                if let key = key as? String, let id = id as? String, roots[key]?.contains(id) != true { roots[key, default: []].append(id) }
            }
            let tree = TabTree()
            let pinned = (roots["pinned"] ?? []).flatMap { nodes($0, folders: true) }
            let tabs = pinned.filter { !$0.isFolder }
            for n in tabs.prefix(Self.maxPins) { tree.pin(n) }
            if tabs.count > Self.maxPins {
                let more = TabNode(kind: .folder, title: "More pinned", collapsed: true)
                tree.insert(more)
                for n in tabs.dropFirst(Self.maxPins) { tree.insert(n, under: more) }
            }
            for n in pinned where n.isFolder { tree.insert(n) }
            for n in (roots["unpinned"] ?? []).flatMap({ nodes($0, folders: false) }) { tree.insert(n) }
            let info = space["customInfo"] as? Object
            spaces.append(Space(id: UUID(uuidString: raw) ?? UUID(), name: (space["title"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "Space \(spaces.count + 1)",
                                color: Self.color((info?["windowTheme"] as? Object)?["primaryColorPalette"]),
                                profile: Self.profile(space["profile"]), tree: tree))
        }
        for (_, id) in Self.pairs(main["topAppsContainerIDs"]) {
            guard let id = id as? String else { continue }
            favorites += nodes(id, folders: false).map { Bookmark(title: $0.customTitle ?? $0.title, url: $0.url?.absoluteString, favorite: true) }
        }
    }

    private static func pairs(_ value: Any?) -> [(Any, Any)] {
        let list = value as? [Any] ?? []
        return stride(from: 0, to: list.count - 1, by: 2).map { (list[$0], list[$0 + 1]) }
    }

    private static func profile(_ value: Any?) -> String {
        let custom = (value as? [String: Any])?["custom"] as? [String: Any]
        return (custom?["_0"] as? [String: Any])?["directoryBasename"] as? String ?? "Default"
    }

    private static func color(_ palette: Any?) -> String? {
        guard let c = (palette as? [String: Any])?["midTone"] as? [String: Any],
              let r = c["red"] as? Double, let g = c["green"] as? Double, let b = c["blue"] as? Double else { return nil }
        let hex = [r, g, b].map { String(format: "%02x", Int(min(1, max(0, $0)) * 255 + 0.5)) }
        return "#" + hex.joined()
    }
}
