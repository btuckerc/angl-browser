import Foundation
import WebKit

extension URL {
    /// Only persist and offer web destinations. In particular, a web link cannot
    /// invoke a native command by navigating to one of the palette's shortcuts.
    var isWebPage: Bool {
        guard let scheme = scheme?.lowercased(), scheme == "https" || scheme == "http",
              let host = host(percentEncoded: true), !host.isEmpty else { return false }
        return user == nil && password == nil
    }

    /// Use the ASCII representation for domain names in the compact trust indicator.
    var displayHost: String {
        guard let host = host(percentEncoded: true) else { return "" }
        if let port, port != (scheme?.lowercased() == "https" ? 443 : 80) { return host + ":" + String(port) }
        return host
    }
}

extension TabNode {
    var displayName: String {
        if !title.isEmpty { return title }
        return url.map(Omnibox.display) ?? "New Tab"
    }
}

@MainActor
final class BrowserSpace {
    var info: Workspace
    let tree: TabTree
    var current: TabNode
    let isPrivate: Bool

    init(_ info: Workspace, saved: SavedTree? = nil, isPrivate: Bool = false) {
        self.info = info
        self.isPrivate = isPrivate
        let tree = saved?.makeTree() ?? TabTree()
        self.tree = tree
        if let active = saved?.activeTab.flatMap(tree.node), !active.isFolder {
            current = active
        } else if let first = tree.allTabs.first {
            current = first
        } else {
            current = .tab(nil)
            tree.insert(current)
        }
    }
}

enum BrowserSearch: String, CaseIterable, Codable, Sendable {
    case duckDuckGo = "DuckDuckGo", google = "Google", kagi = "Kagi", bing = "Bing"

    var settings: Settings.Search {
        var search = Settings.Search()
        switch self {
        case .duckDuckGo: break
        case .google: search.engine = search.keywords["g"] ?? search.engine
        case .kagi: search.engine = search.keywords["k"] ?? search.engine
        case .bing: search.engine = "https://www.bing.com/search?q=%s"
        }
        return search
    }
}

struct BrowserPreferences: Codable, Sendable {
    var search = BrowserSearch.duckDuckGo
    var javascript = true
    var blocker = true
    var cleanURLs = true
    var appearance = Theme.Appearance.system
    var sites = SiteStore()
}

/// Only the regular session can be serialized. Ephemeral WebKit state, private
/// trees, form contents and per-tab playback state never get written to this file.
private struct BrowserFile: Codable, Sendable {
    var profile = UUID()
    var workspaces = WorkspaceConfig.initial().workspaces
    var trees: [SavedTree] = []
    var active: UUID?
    var bookmarks = BookmarkStore()
    var preferences = BrowserPreferences()
}

@MainActor
final class BrowserModel {
    private let destination: URL
    private let profile: UUID
    private let writer = DispatchQueue(label: "angl.save", qos: .utility)
    private var pendingSave: Task<Void, Never>?
    private var maySave = true
    private(set) var storageError: String?
    var onStorageError: (() -> Void)?
    let history: HistoryStore?
    private(set) var spaces: [BrowserSpace]
    private(set) var privateSpace: BrowserSpace?
    private var regular: BrowserSpace
    private var privateSites = SiteStore()
    private var privateStore: WKWebsiteDataStore?
    private var stores: [UUID: WKWebsiteDataStore] = [:]
    var bookmarks: BookmarkStore { didSet { changed() } }
    var preferences: BrowserPreferences { didSet { changed() } }
    var space: BrowserSpace { privateSpace ?? regular }
    var current: TabNode { space.current }
    var isPrivate: Bool { privateSpace != nil }
    var tree: TabTree { space.tree }

    init(directory: URL) {
        destination = directory.appending(path: "browser.json")
        var file = BrowserFile()
        var database: HistoryStore?
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let data: Data?
            do { data = try Data(contentsOf: destination) }
            catch CocoaError.fileReadNoSuchFile { data = nil }
            if let data {
                file = try JSONFile.decoder().decode(BrowserFile.self, from: data)
            }
        } catch {
            // A failed read must never result in silently replacing the old session.
            maySave = false
            storageError = "Couldn’t open the saved session. Changes will only last until you quit angl."
        }
        do {
            database = try HistoryStore(url: directory.appending(path: "history.sqlite"))
        } catch {
            if storageError == nil { storageError = "History and closed tabs are unavailable." }
        }
        history = database
        profile = file.profile
        bookmarks = file.bookmarks
        preferences = file.preferences
        let restored = file.workspaces.isEmpty ? WorkspaceConfig.initial().workspaces : file.workspaces
        let spaces = restored.map { workspace in
            BrowserSpace(workspace, saved: file.trees.first { $0.workspaceID == workspace.id })
        }
        self.spaces = spaces
        regular = spaces.first { $0.info.id == file.active } ?? spaces[0]
    }

    /// Coalesce title changes, SPA route changes and structural edits. Encode
    /// immutable model snapshots on one queue so an older save cannot win.
    func changed() {
        guard maySave, pendingSave == nil else { return }
        pendingSave = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
            self?.save()
        }
    }

    private func snapshot() -> BrowserFile {
        BrowserFile(profile: profile, workspaces: spaces.map(\.info),
                    trees: spaces.map { SavedTree(workspaceID: $0.info.id, tree: $0.tree, activeTab: $0.current.id) },
                    active: regular.info.id, bookmarks: bookmarks, preferences: preferences)
    }

    private func save() {
        pendingSave = nil
        guard maySave else { return }
        let file = snapshot()
        writer.async { [weak self, destination] in
            do {
                try JSONFile.write(file, to: destination)
            } catch {
                Task { @MainActor in
                    guard let self, self.storageError == nil else { return }
                    self.storageError = "Couldn’t save this session. Check your available storage."
                    self.onStorageError?()
                }
            }
        }
    }

    func flush() {
        if let pendingSave {
            pendingSave.cancel()
            save()
        }
        writer.sync {}
        history?.flush()
    }

    func store(for space: BrowserSpace) -> WKWebsiteDataStore {
        if space.isPrivate {
            if let privateStore { return privateStore }
            let store = WKWebsiteDataStore.nonPersistent()
            privateStore = store
            return store
        }
        let id = space.info.containerID
        if let existing = stores[id] { return existing }
        let store = WKWebsiteDataStore(forIdentifier: storeID(for: id))
        stores[id] = store
        return store
    }

    func storeID(for container: UUID) -> UUID {
        UUID.dataStore(profile: profile.uuidString, container: container)
    }

    func policy(for url: URL, in space: BrowserSpace) -> SitePolicy {
        var content = Settings.Content()
        content.javascript = preferences.javascript
        content.blocker = preferences.blocker
        let sites = space.isPrivate ? privateSites : preferences.sites
        return sites.policy(for: url, defaults: content)
    }

    func editPolicy(for url: URL, _ edit: (inout SiteOverrides) -> Void) {
        if isPrivate { privateSites.update(url, edit) }
        else { preferences.sites.update(url, edit) }
    }

    func enterPrivate() {
        guard !isPrivate else { return }
        privateSpace = BrowserSpace(Workspace(name: "Private", color: "#bf9bff", containerID: UUID()), isPrivate: true)
    }

    /// The controller first releases every live private WKWebView and download.
    func leavePrivate() {
        privateSpace = nil
        privateStore = nil
        privateSites = SiteStore()
    }

    func switchTo(_ target: BrowserSpace) {
        guard !isPrivate, spaces.contains(where: { $0 === target }) else { return }
        regular = target
        select(target.current)
    }

    func addSpace(name: String, isolated: Bool) {
        guard !isPrivate, let name = Self.validName(name) else { return }
        regular = makeSpace(name: name, isolated: isolated)
        spaces.append(regular)
        changed()
    }

    private func makeSpace(name: String, isolated: Bool) -> BrowserSpace {
        let colors = Theme().color.workspaces
        let info = Workspace(name: name, color: colors[spaces.count % colors.count],
                             containerID: isolated ? UUID() : regular.info.containerID)
        return BrowserSpace(info)
    }

    func renameSpace(_ name: String) {
        guard !isPrivate, let name = Self.validName(name) else { return }
        regular.info.name = name
        changed()
    }

    static func validName(_ raw: String) -> String? {
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? nil : String(name.prefix(60))
    }

    /// Called after dropping this Space's live pages. A shared container stays
    /// in use until its last Space is removed.
    func removeSpace() -> UUID? {
        guard !isPrivate, spaces.count > 1 else { return nil }
        let old = regular
        spaces.removeAll { $0 === old }
        regular = spaces[0]
        changed()
        let id = old.info.containerID
        guard !spaces.contains(where: { $0.info.containerID == id }) else { return nil }
        stores[id] = nil
        return storeID(for: id)
    }

    @discardableResult
    func newTab(url: URL? = nil, parent: TabNode? = nil) -> TabNode {
        let node = TabNode.tab(url?.isWebPage == true ? url : nil)
        if let parent, tree.node(parent.id) === parent, !tree.isPinned(parent), parent.depth < 48 {
            tree.insert(node, under: parent)
        } else {
            tree.insert(node)
        }
        select(node)
        return node
    }

    func select(_ node: TabNode) {
        guard !node.isFolder, tree.node(node.id) === node else { return }
        space.current = node
        var ancestor = node.parent
        while let item = ancestor {
            item.collapsed = false
            ancestor = item.parent
        }
        node.lastActive = Date()
        if !isPrivate { changed() }
    }

    @discardableResult
    func close(_ node: TabNode, subtree: Bool = false, archive: Bool = false) -> [TabNode] {
        guard tree.node(node.id) === node, node !== tree.root else { return [] }
        let removesCurrent = node === current || (subtree && node.isAncestor(of: current))
        let next = removesCurrent ? tree.successor(of: node, closingSubtree: subtree) : nil
        if !isPrivate, let history, node.url != nil || (subtree && !node.children.isEmpty) {
            let parent = node.parent
            let index = parent?.children.firstIndex { $0 === node } ?? 0
            var saved = SavedNode(node)
            if !subtree { saved.children = nil }
            let record = RecoveryRecord(saved: saved, workspaceID: space.info.id,
                                        parentID: parent === tree.root ? nil : parent?.id,
                                        index: index, reason: archive ? .archived : .closed)
            do { try history.addRecovery(record) }
            catch {
                storageError = "This tab couldn’t be saved for recovery."
                onStorageError?()
                if archive { return [] }
            }
        } else if archive {
            return []
        }
        let removed = subtree ? tree.removeSubtree(node) : tree.remove(node)
        if removesCurrent {
            if let next { select(next) }
            else { newTab() }
        }
        if !isPrivate { changed() }
        return removed
    }

    @discardableResult
    func reopen(_ id: UUID? = nil) -> Bool {
        guard !isPrivate, let history else { return false }
        guard maySave else {
            onStorageError?()
            return false
        }
        let record = id.map { history.recovery(id: $0) } ?? history.latestClosedRecovery()
        guard let record else { return false }
        // A deleted Space may have had its own login. Never silently restore
        // that page into an unrelated signed-in container.
        let original = spaces.first { $0.info.id == record.workspaceID }
        let target = original ?? makeSpace(name: "Recovered", isolated: true)
        // A crash between writes can leave a tab and a recovery record with
        // the same ID. Preserve both the live page and the archived address.
        var used = Set(spaces.flatMap { ($0.tree.pinned + $0.tree.root.subtree).map(\.id) })
        var restored = record.saved
        restored.resolveIDCollisions(used: &used)
        let parent = record.parentID.flatMap(target.tree.node)
        let root = restored.makeNode(into: target.tree,
            under: parent.flatMap { target.tree.isPinned($0) ? nil : $0 }, at: record.index)
        let tab = root.subtree.first(where: { !$0.isFolder }) ?? target.current
        // Stage the selection in the file. The UI cannot load or redirect the
        // tab until the session write has committed after all earlier saves.
        var file = snapshot()
        if let index = file.trees.firstIndex(where: { $0.workspaceID == target.info.id }) {
            file.trees[index].activeTab = tab.id
        } else {
            file.workspaces.append(target.info)
            file.trees.append(SavedTree(workspaceID: target.info.id, tree: target.tree, activeTab: tab.id))
        }
        file.active = target.info.id
        do {
            try writer.sync { try JSONFile.write(file, to: destination) }
        } catch {
            _ = target.tree.removeSubtree(root)
            storageError = "Couldn’t save the reopened tab. The recovery copy was kept."
            onStorageError?()
            return false
        }
        if original == nil { spaces.append(target) }
        regular = target
        select(tab)
        history.deleteRecovery(id: record.id)
        return true
    }

    func toggleBookmark(_ url: URL) {
        guard !isPrivate, url.isWebPage else { return }
        if let existing = bookmark(for: url) {
            bookmarks.remove(id: existing.id)
        } else {
            let title = current.url == url ? current.displayName : Omnibox.display(url)
            bookmarks.add(Bookmark(title: title, url: url.absoluteString))
        }
    }

    func bookmark(for url: URL) -> Bookmark? {
        bookmarks.flattened().first { $0.url == url.absoluteString }
    }
}
