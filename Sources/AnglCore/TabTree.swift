import Foundation

/// A node in a workspace's tab tree: a tab or a named folder. Reference type so the sidebar's
/// outline view can use nodes as stable items. Main-thread only.
public final class TabNode: Identifiable {
    public enum Kind: String, Codable, Sendable { case tab, folder }

    public let id: UUID
    public let kind: Kind
    public var title: String
    /// Tabs only: a name the user gave the tab; the page's own title stays in `title`.
    public var customTitle: String?
    public var url: URL?
    /// Tabs only: overrides the workspace's container (set when a URL rule or "open in container" moved it).
    public var containerID: UUID?
    public var collapsed: Bool
    /// WKWebView.interactionState (back/forward list, scroll) captured when a tab unloads.
    public var interactionState: Data?
    public var lastActive: Date
    public internal(set) weak var parent: TabNode?
    public internal(set) var children: [TabNode] = []

    public init(id: UUID = UUID(), kind: Kind, title: String, url: URL? = nil, containerID: UUID? = nil,
                collapsed: Bool = false, interactionState: Data? = nil, lastActive: Date = Date()) {
        self.id = id; self.kind = kind; self.title = title; self.url = url; self.containerID = containerID
        self.collapsed = collapsed; self.interactionState = interactionState; self.lastActive = lastActive
    }

    public static func tab(_ url: URL?, title: String = "", containerID: UUID? = nil) -> TabNode {
        TabNode(kind: .tab, title: title, url: url, containerID: containerID)
    }

    public var isFolder: Bool { kind == .folder }

    public var depth: Int {
        var d = 0, p = parent
        while let n = p, n.parent != nil { d += 1; p = n.parent }
        return d
    }

    /// Self and every descendant, depth-first.
    public var subtree: [TabNode] {
        var result: [TabNode] = []
        collect(into: &result)
        return result
    }

    fileprivate func collect(into result: inout [TabNode], tabsOnly: Bool = false, visibleOnly: Bool = false) {
        if !tabsOnly || !isFolder { result.append(self) }
        if visibleOnly && collapsed { return }
        for child in children { child.collect(into: &result, tabsOnly: tabsOnly, visibleOnly: visibleOnly) }
    }

    public func descendantCount(tabsOnly: Bool) -> Int {
        var count = 0
        for child in children {
            if !tabsOnly || !child.isFolder { count += 1 }
            count += child.descendantCount(tabsOnly: tabsOnly)
        }
        return count
    }

    fileprivate func find(_ id: UUID) -> TabNode? {
        if self.id == id { return self }
        for child in children {
            if let match = child.find(id) { return match }
        }
        return nil
    }

    public func isAncestor(of node: TabNode) -> Bool {
        var p = node.parent
        while let n = p { if n === self { return true }; p = n.parent }
        return false
    }

    func detach() {
        parent?.children.removeAll { $0 === self }
        parent = nil
    }
}

/// One workspace's tabs in one window: a pinned row plus a tree.
public final class TabTree {
    public let root = TabNode(kind: .folder, title: "")
    public private(set) var pinned: [TabNode] = []

    public init() {}

    /// Bumped by every structural change to any tree (a node can move between trees), so a view can
    /// tell whether the rows it built still match. Main-thread only, like the trees.
    nonisolated(unsafe) public private(set) static var revision = 0

    public var isEmpty: Bool { root.children.isEmpty && pinned.isEmpty }

    /// Every tab (not folder), pinned first, then tree order.
    public var allTabs: [TabNode] {
        var result = pinned
        root.collect(into: &result, tabsOnly: true)
        return result
    }

    public func node(_ id: UUID) -> TabNode? { pinned.first { $0.id == id } ?? root.find(id) }

    public func isPinned(_ node: TabNode) -> Bool { pinned.contains { $0 === node } }

    /// Visible rows in tree order (collapsed subtrees hidden).
    public var visibleNodes: [TabNode] {
        var result: [TabNode] = []
        for child in root.children { child.collect(into: &result, visibleOnly: true) }
        return result
    }

    /// Insert `node` under `parent` (nil = top level) at `index` (nil = end).
    public func insert(_ node: TabNode, under parent: TabNode? = nil, at index: Int? = nil) {
        let p = parent ?? root
        precondition(node !== p && !node.isAncestor(of: p), "cycle")
        unlink(node)
        Self.revision += 1
        let i = min(max(index ?? p.children.count, 0), p.children.count)
        p.children.insert(node, at: i)
        node.parent = p
    }

    /// Insert right after `sibling`, at the same level.
    public func insert(_ node: TabNode, after sibling: TabNode) {
        guard node !== sibling else { return }
        unlink(node)
        guard let p = sibling.parent, let i = p.children.firstIndex(where: { $0 === sibling }) else {
            insert(node); return
        }
        insert(node, under: p === root ? nil : p, at: i + 1)
    }

    public func pin(_ node: TabNode, at index: Int? = nil) {
        guard !node.isFolder else { return }
        // Children of a pinned tab stay in the tree where the tab was.
        promoteChildren(of: node)
        unlink(node)
        Self.revision += 1
        pinned.insert(node, at: min(index ?? pinned.count, pinned.count))
    }

    public func unpin(_ node: TabNode) {
        guard isPinned(node) else { return }
        pinned.removeAll { $0 === node }
        insert(node, under: nil, at: 0)
    }

    /// Remove a node, lifting its children into its place (Sidebery behaviour). Returns removed tabs.
    @discardableResult
    public func remove(_ node: TabNode) -> [TabNode] {
        Self.revision += 1
        if isPinned(node) { pinned.removeAll { $0 === node }; return [node] }
        promoteChildren(of: node)
        node.detach()
        return node.isFolder ? [] : [node]
    }

    /// Remove a node and everything under it. Returns removed tabs.
    @discardableResult
    public func removeSubtree(_ node: TabNode) -> [TabNode] {
        if isPinned(node) { return remove(node) }
        let tabs = node.subtree.filter { !$0.isFolder }
        Self.revision += 1
        node.detach()
        return tabs
    }

    /// Wrap `nodes` in a new folder placed where the first of them was. Nodes keep their subtrees;
    /// a node whose ancestor is also selected moves with that ancestor.
    @discardableResult
    public func group(_ nodes: [TabNode], name: String) -> TabNode? {
        let tops = nodes.filter { n in !isPinned(n) && !nodes.contains { $0 !== n && $0.isAncestor(of: n) } }
        guard let first = tops.first, let p = first.parent,
              let i = p.children.firstIndex(where: { $0 === first }) else { return nil }
        let folder = TabNode(kind: .folder, title: name)
        insert(folder, under: p === root ? nil : p, at: i)
        for n in tops { insert(n, under: folder) }
        return folder
    }

    /// Replace a folder with its children.
    public func ungroup(_ folder: TabNode) {
        guard folder.isFolder, folder !== root else { return }
        remove(folder)
    }

    /// Tabs showing a page another tab here already shows in the same container. Of each set the tab in
    /// `keep` or the pinned one stays, else the one used last.
    public func duplicates(keeping keep: Set<UUID> = []) -> [TabNode] {
        struct Page: Hashable { var url: URL, container: UUID? }
        let kept = { (n: TabNode) in keep.contains(n.id) || self.isPinned(n) }
        var sets: [Page: [TabNode]] = [:]
        for n in allTabs { if let u = n.url { sets[Page(url: u, container: n.containerID), default: []].append(n) } }
        let gone = Set(sets.values.filter { $0.count > 1 }.flatMap { tabs -> [UUID] in
            let last = tabs.contains(where: kept) ? nil : tabs.max { $0.lastActive < $1.lastActive }
            return tabs.filter { !kept($0) && $0 !== last }.map(\.id)
        })
        return allTabs.filter { gone.contains($0.id) }
    }

    public func successor(of node: TabNode, closingSubtree: Bool = false) -> TabNode? {
        successor(of: node, closing: Set(closingSubtree ? node.subtree.map(\.id) : [node.id]))
    }

    /// Next tab to show after everything in `gone` closes, looking outward from `node`: the previous
    /// sibling's last tab, else its first child that stays, else the next sibling, else the parent tab,
    /// and the same again around a parent that is a folder or closes too; else any tab.
    public func successor(of node: TabNode, closing gone: Set<UUID>) -> TabNode? {
        let stays = { (n: TabNode) in !n.isFolder && !gone.contains(n.id) }
        if isPinned(node) { return pinned.last(where: stays) ?? allTabs.first(where: stays) }
        var at = node
        while let p = at.parent, let i = p.children.firstIndex(where: { $0 === at }) {
            for s in p.children[..<i].reversed() { if let t = s.subtree.last(where: stays) { return t } }
            if let t = at.subtree.first(where: stays) { return t }
            for s in p.children[(i + 1)...] { if let t = s.subtree.first(where: stays) { return t } }
            if stays(p) { return p }
            at = p
        }
        return allTabs.first(where: stays)
    }

    private func promoteChildren(of node: TabNode) {
        guard let p = node.parent, let i = p.children.firstIndex(where: { $0 === node }) else { return }
        let kids = node.children
        guard !kids.isEmpty else { return }
        node.children = []
        for child in kids { child.parent = p }
        p.children.insert(contentsOf: kids, at: i + 1)
    }

    private func unlink(_ node: TabNode) {
        pinned.removeAll { $0 === node }
        node.detach()
    }
}

// MARK: - Persistence

public struct SavedNode: Codable, Equatable, Sendable {
    public var id: UUID
    public var kind: TabNode.Kind
    public var title: String
    public var url: String?
    public var containerID: UUID?
    public var collapsed: Bool?
    public var state: Data?
    public var lastActive: Date?
    public var children: [SavedNode]?
    public var customTitle: String?

    public init(_ n: TabNode) {
        customTitle = n.customTitle
        id = n.id; kind = n.kind; title = n.title; url = n.url?.absoluteString; containerID = n.containerID
        collapsed = n.collapsed ? true : nil; state = n.interactionState; lastActive = n.lastActive
        children = n.children.isEmpty ? nil : n.children.map(SavedNode.init)
    }

    /// Preserve free IDs so later child recoveries can still find their original parent.
    public mutating func resolveIDCollisions(used: inout Set<UUID>) {
        while !used.insert(id).inserted { id = UUID() }
        for i in children?.indices ?? 0..<0 {
            children?[i].resolveIDCollisions(used: &used)
        }
    }

    @discardableResult
    public func makeNode(into tree: TabTree, under parent: TabNode?, at index: Int? = nil) -> TabNode {
        let n = TabNode(id: id, kind: kind, title: title, url: url.flatMap(URL.init(string:)),
                        containerID: containerID, collapsed: collapsed ?? false, interactionState: state,
                        lastActive: lastActive ?? Date())
        n.customTitle = customTitle
        tree.insert(n, under: parent, at: index)
        for c in children ?? [] { c.makeNode(into: tree, under: n) }
        return n
    }
}

public struct SavedSplit: Codable, Equatable, Sendable {
    public var firstTab: UUID
    public var secondTab: UUID
    public var focusedTab: UUID
    public var ratio: Double

    public init(firstTab: UUID, secondTab: UUID, focusedTab: UUID, ratio: Double) {
        self.firstTab = firstTab
        self.secondTab = secondTab
        self.focusedTab = focusedTab
        self.ratio = min(0.8, max(0.2, ratio))
    }
}

public struct SavedTree: Codable, Equatable, Sendable {
    public var workspaceID: UUID
    public var activeTab: UUID?
    public var pinned: [SavedNode]
    public var nodes: [SavedNode]
    public var split: SavedSplit?

    public init(workspaceID: UUID, tree: TabTree, activeTab: UUID?, split: SavedSplit? = nil) {
        self.workspaceID = workspaceID
        self.activeTab = activeTab
        pinned = tree.pinned.map(SavedNode.init)
        nodes = tree.root.children.map(SavedNode.init)
        self.split = split
    }

    public func makeTree() -> TabTree {
        let t = TabTree()
        for p in pinned {
            let n = TabNode(id: p.id, kind: .tab, title: p.title, url: p.url.flatMap(URL.init(string:)),
                            containerID: p.containerID, interactionState: p.state, lastActive: p.lastActive ?? Date())
            n.customTitle = p.customTitle
            t.pin(n)
        }
        for n in nodes { n.makeNode(into: t, under: nil) }
        return t
    }

    /// Tabs whose own container isn't one of `known` are in their Space's, so say so.
    public func naming(onlyContainers known: Set<UUID>) -> SavedTree {
        func fix(_ n: SavedNode) -> SavedNode {
            var n = n
            if let c = n.containerID, !known.contains(c) { n.containerID = nil }
            n.children = n.children?.map(fix)
            return n
        }
        var t = self
        t.pinned = pinned.map(fix)
        t.nodes = nodes.map(fix)
        return t
    }

    /// Without the tabs in `containers`; their children take their place. `spaceContainer` is where tabs
    /// without a container of their own are.
    public func removing(containers: Set<UUID>, spaceContainer: UUID?) -> SavedTree {
        func keep(_ n: SavedNode) -> [SavedNode] {
            let kids = (n.children ?? []).flatMap(keep)
            if n.kind == .tab, let c = n.containerID ?? spaceContainer, containers.contains(c) { return kids }
            var n = n
            n.children = kids.isEmpty ? nil : kids
            return [n]
        }
        var t = self
        t.pinned = pinned.flatMap(keep)
        t.nodes = nodes.flatMap(keep)
        return t
    }

    /// Anything but empty new tabs.
    public var hasPages: Bool {
        func page(_ n: SavedNode) -> Bool { n.url != nil || (n.children ?? []).contains(where: page) }
        return (pinned + nodes).contains(where: page)
    }

    public var tabCount: Int {
        func count(_ n: SavedNode) -> Int { (n.kind == .tab ? 1 : 0) + (n.children ?? []).map(count).reduce(0, +) }
        return pinned.count + nodes.map(count).reduce(0, +)
    }
}

public struct SavedWindow: Codable, Equatable, Sendable {
    public var frame: String?
    public var activeWorkspace: UUID
    public var trees: [SavedTree]
    public var sidebarHidden: Bool?
    public var sidebarWidth: Double?
    /// A small window opened for a link from another app.
    public var little: Bool?

    public init(frame: String?, activeWorkspace: UUID, trees: [SavedTree], sidebarHidden: Bool?, sidebarWidth: Double?,
                little: Bool? = nil) {
        self.little = little
        self.frame = frame; self.activeWorkspace = activeWorkspace; self.trees = trees
        self.sidebarHidden = sidebarHidden; self.sidebarWidth = sidebarWidth
    }
}

/// session.json and the body of every snapshot.
public struct SessionState: Codable, Equatable, Sendable {
    public var windows: [SavedWindow]
    public init(windows: [SavedWindow]) { self.windows = windows }

    public var tabCount: Int { windows.flatMap(\.trees).map(\.tabCount).reduce(0, +) }
}
