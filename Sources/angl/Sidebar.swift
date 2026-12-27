import AnglCore
import AppKit

extension NSPasteboard.PasteboardType {
    static let anglTab = NSPasteboard.PasteboardType("dev.btuckerc.angl.tab")
}

/// Space squares, favourites, pinned rows, the tab tree and the downloads footer.
@MainActor
final class SidebarView: MaterialView, NSOutlineViewDataSource, NSOutlineViewDelegate, NSMenuDelegate, NSTextFieldDelegate {
    unowned let owner: BrowserWindowController
    var onEnter: (() -> Void)?
    var onExit: (() -> Void)?

    private let strip: WorkspaceStrip
    private let favorites: FavoriteStrip
    private let pinned: PinnedRows
    private(set) var preview: TabPreview?
    private let scroll = SidebarScrollView()
    let outline = TabOutlineView()
    private let newTab = GlyphButton()
    private var belowTabs: NSTrackingArea?
    private let footer: DownloadsFooter
    let player: MiniPlayer
    /// 1 pt right border or seam outline as a layer-backed strip so SidebarView needs no IOSurface.
    private let seam = PassiveFlatView()
    private var outlineColorOverride: NSColor?
    private var outlineWidth: CGFloat = 1
    private var outlineVisible = false
    private var renaming: TabNode?
    var isInUse: Bool {
        guard renaming == nil, let window else { return renaming != nil }
        return bounds.insetBy(dx: -16, dy: 0).contains(convert(window.mouseLocationOutsideOfEventStream, from: nil))
    }
    /// The tab last scrolled to: a list scrolled elsewhere stays there until another tab is shown.
    private weak var scrolledTo: TabNode?
    private var renameStart = ""
    /// True while reloadData re-expands rows; expand/collapse callbacks must not persist it.
    private var syncing = false
    /// The tree and `TabTree.revision` the outline's rows were last built from.
    private weak var syncedTree: TabTree?
    private var syncedRevision = -1

    var tree: TabTree { owner.tree }
    private let paletteHeader = SidebarPaletteHeader()
    var paletteHeaderVisible = false {
        didSet {
            guard paletteHeaderVisible != oldValue else { return }
            paletteHeader.isHidden = !paletteHeaderVisible
            updatePaletteHeader()
            needsLayout = true
        }
    }
    var siteButtonRectOnScreen: NSRect { paletteHeader.siteButtonRectOnScreen }

    var style: Style { owner.style }

    init(owner: BrowserWindowController) {
        self.owner = owner
        strip = WorkspaceStrip(owner: owner)
        favorites = FavoriteStrip(owner: owner)
        pinned = PinnedRows(owner: owner)
        footer = DownloadsFooter(owner: owner)
        player = MiniPlayer(owner: owner)
        super.init(frame: .zero)
        let col = NSTableColumn(identifier: .init("tab"))
        outline.addTableColumn(col)
        outline.outlineTableColumn = col
        outline.headerView = nil
        outline.style = .plain
        outline.rowSizeStyle = .custom
        outline.intercellSpacing = .zero
        outline.backgroundColor = .clear
        outline.focusRingType = .none
        outline.allowsMultipleSelection = true
        outline.autoresizesOutlineColumn = false
        outline.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        outline.dataSource = self
        outline.delegate = self
        outline.target = self
        outline.action = #selector(rowClicked)
        outline.doubleAction = #selector(rowDoubleClicked)
        outline.registerForDraggedTypes([.anglTab, .URL, .string])
        outline.setDraggingSourceOperationMask(.move, forLocal: true)
        outline.setDraggingSourceOperationMask(.copy, forLocal: false)
        outline.owner = owner
        outline.sidebar = self
        let menu = NSMenu()
        menu.delegate = self
        outline.menu = menu
        scroll.documentView = outline
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.owner = owner
        paletteHeader.owner = owner
        paletteHeader.isHidden = true
        newTab.text = "New Tab"
        newTab.toolTip = "New Tab"
        newTab.isHidden = true
        newTab.action = { [weak owner] in owner?.newTab() }
        for v: NSView in [seam, paletteHeader, favorites, strip, pinned, scroll, newTab, player, footer] { addSubview(v) }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
        applyStyle(reload: false)
    }

    required init?(coder: NSCoder) { fatalError() }
    func updateOutline(color: NSColor, width: CGFloat, visible: Bool) {
        if outlineWidth != width || outlineVisible != visible { needsLayout = true }
        outlineColorOverride = color
        outlineWidth = width
        outlineVisible = visible
        seam.fill = visible ? color : style.border
    }

    func applyStyle(reload shouldReload: Bool = true) {
        // Peeking puts a live page behind the sidebar. Give glass the same backing as when pinned.
        fill = style.glass ? style.base : style.sidebar
        setMaterial(style.glass, tint: style.sidebar.withAlphaComponent(0.68), radius: 0)
        seam.fill = outlineVisible ? (outlineColorOverride ?? style.border) : style.border
        outline.indentationPerLevel = style.indent
        newTab.image = style.symbol("plus")
        newTab.leadingImageInset = style.smallRadius > 0 ? 7 : 8
        newTab.font = style.ui
        newTab.tint = style.secondary
        newTab.hoverFill = style.rowHover
        newTab.cornerRadius = style.smallRadius
        footer.applyStyle()
        player.applyStyle()
        updatePaletteHeader()
        needsLayout = true
        if shouldReload { reload() }
    }

    override func layout() {
        super.layout()
        let seamW = outlineVisible ? outlineWidth : 1
        seam.frame = NSRect(x: bounds.width - seamW, y: 0, width: seamW, height: bounds.height)
        let w = bounds.width - 1
        let headerH: CGFloat = paletteHeaderVisible ? paletteHeader.height(for: w) : 0
        paletteHeader.frame = NSRect(x: 0, y: 0, width: w, height: headerH)
        if paletteHeaderVisible { paletteHeader.needsLayout = true }
        let top = headerH
        let downloadsH: CGFloat = footer.isHidden ? 0 : 24, playerH: CGFloat = player.isHidden ? 0 : MiniPlayer.height
        let fh = downloadsH + playerH
        footer.frame = NSRect(x: 0, y: bounds.height - downloadsH, width: w, height: downloadsH)
        player.frame = NSRect(x: 0, y: bounds.height - fh, width: w, height: playerH)
        let selector = owner.browser.theme.sidebar.spaces
        let stripAtBottom = selector == .bottom
        let stripH: CGFloat = selector == .hidden ? 0 : 28
        strip.isHidden = selector == .hidden
        let favoritesH: CGFloat = owner.browser.settings.tabs.favorites && !owner.browser.favoriteBookmarks.isEmpty ? 28 : 0
        favorites.isHidden = favoritesH == 0
        favorites.frame = NSRect(x: 0, y: top, width: w, height: favoritesH)
        let selectorY = top + favoritesH
        strip.frame = NSRect(x: 0, y: stripAtBottom ? bounds.height - fh - stripH : selectorY, width: w, height: stripH)
        let ph = pinned.height(for: w)
        let pinnedY = stripAtBottom ? selectorY : selectorY + stripH
        pinned.frame = NSRect(x: 0, y: pinnedY, width: w, height: ph)
        let treeY = pinnedY + ph
        scroll.frame = NSRect(x: 0, y: treeY, width: w, height: max(0, bounds.height - treeY - fh - stripH * (stripAtBottom ? 1 : 0)))
        outline.tableColumns.first?.width = scroll.contentSize.width
        layoutNewTab()
    }

    // Track the whole empty area, but only the first row is a button. Leave the rest to
    // the outline for drops, double-clicks and context menus.
    private func layoutNewTab() {
        let count = outline.numberOfRows
        let bottom = count == 0 ? 0 : outline.rect(ofRow: count - 1).maxY
        let remaining = scroll.frame.height - bottom
        let space = NSRect(x: scroll.frame.minX, y: scroll.frame.minY + bottom,
                           width: scroll.frame.width, height: max(0, remaining))
        guard remaining >= style.row else {
            if let belowTabs { removeTrackingArea(belowTabs); self.belowTabs = nil }
            newTab.isHidden = true
            return
        }
        let inset: CGFloat = style.smallRadius > 0 ? 5 : 0
        newTab.frame = NSRect(x: space.minX, y: space.minY, width: space.width, height: style.row)
            .insetBy(dx: inset, dy: inset > 0 ? 1 : 0)
        if belowTabs?.rect == space { return }
        if let belowTabs { removeTrackingArea(belowTabs) }
        if let window, window.isKeyWindow {
            newTab.isHidden = !space.contains(convert(window.mouseLocationOutsideOfEventStream, from: nil))
        } else {
            newTab.isHidden = true
        }
        let area = NSTrackingArea(rect: space, options: [.mouseEnteredAndExited, .activeInKeyWindow], owner: self)
        belowTabs = area
        addTrackingArea(area)
    }

    override func mouseEntered(with event: NSEvent) {
        if event.trackingArea === belowTabs { newTab.isHidden = false } else { onEnter?() }
    }

    override func mouseExited(with event: NSEvent) {
        if event.trackingArea === belowTabs { newTab.isHidden = true } else { onExit?() }
    }

    // MARK: Reload

    func tabAppearanceChanged() {
        updatePreviews()
        pinned.needsDisplay = true
        favorites.needsDisplay = true
        outline.enumerateAvailableRowViews { row, _ in
            if let cell = row.view(atColumn: 0) as? TabCell, let node = cell.node, !node.isFolder {
                self.configure(cell, node)
            }
        }
    }

    private func updatePreviews() {
        preview?.cancel()
        if owner.browser.settings.tabs.hoverPreviews != (preview != nil) {
            preview = owner.browser.settings.tabs.hoverPreviews ? TabPreview(owner: owner) : nil
            pinned.updateTrackingAreas()
        }
    }

    func reload() {
        updatePreviews()
        favorites.needsDisplay = true
        strip.needsDisplay = true
        pinned.needsDisplay = true
        needsLayout = true
        updatePaletteHeader()
        guard renaming == nil else { return }
        syncing = true
        outline.reloadData()
        func expand(_ n: TabNode) {
            guard !n.children.isEmpty || n.isFolder else { return }
            if n.collapsed { outline.collapseItem(n) } else { outline.expandItem(n) }
            n.children.forEach(expand)
        }
        tree.root.children.forEach(expand)
        syncing = false
        syncedTree = tree
        syncedRevision = TabTree.revision
        if let a = owner.shownNode {
            let row = outline.row(forItem: a)
            if row >= 0 {
                if !outline.selectedRowIndexes.contains(row) || outline.selectedRowIndexes.count > 1 {
                    outline.selectRowIndexes([row], byExtendingSelection: false)
                }
                if scrolledTo !== a { outline.scrollRowToVisible(row) }
            } else {
                outline.deselectAll(nil)
            }
        }
        scrolledTo = owner.shownNode
        updateFooter()
    }

    /// After something that may have reloaded it already.
    func reloadIfStale() {
        if syncedTree !== tree || syncedRevision != TabTree.revision { reload() }
    }

    /// After a tab switch with no structural change since the last reload: restyle the two rows and
    /// move the selection instead of rebuilding every row. Anything else takes the full reload.
    func activeChanged(from previous: TabNode?) {
        preview?.cancel()
        guard renaming == nil, syncedTree === tree, syncedRevision == TabTree.revision,
              let a = owner.shownNode else { reload(); return }
        let row = outline.row(forItem: a)
        guard row >= 0 || tree.isPinned(a) else { reload(); return }
        if tree.isPinned(a) || previous.map(tree.isPinned) == true { pinned.needsDisplay = true }
        updatePaletteHeader()
        if let previous, previous !== a { reload(node: previous) }
        reload(node: a)
        if row < 0 {
            outline.deselectAll(nil)
        } else {
            if !outline.selectedRowIndexes.contains(row) || outline.selectedRowIndexes.count > 1 {
                outline.selectRowIndexes([row], byExtendingSelection: false)
            }
            outline.scrollRowToVisible(row)
        }
        updateFooter()
    }

    func reload(node: TabNode) {
        preview?.changed(node)
        let row = outline.row(forItem: node)
        if row >= 0, renaming == nil {
            if let cell = outline.view(atColumn: 0, row: row, makeIfNecessary: false) as? TabCell { configure(cell, node) }
            (outline.rowView(atRow: row, makeIfNecessary: false) as? TabRowView).map { configure($0, node) }
        } else if tree.isPinned(node) {
            pinned.needsDisplay = true
        }
    }
    func updatePaletteHeader() { if paletteHeaderVisible { paletteHeader.applyStyle() } }

    func updateFooter() {
        let was = footer.isHidden
        footer.update()
        if was != footer.isHidden { needsLayout = true }
    }

    func focusTree() {
        window?.makeFirstResponder(outline)
        if outline.selectedRow < 0, outline.numberOfRows > 0 { outline.selectRowIndexes([0], byExtendingSelection: false) }
    }

    // MARK: Data source

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        ((item as? TabNode) ?? tree.root).children.count
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        ((item as? TabNode) ?? tree.root).children[index]
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        guard let n = item as? TabNode else { return false }
        return n.isFolder || !n.children.isEmpty
    }

    func outlineView(_ outlineView: NSOutlineView, pasteboardWriterForItem item: Any) -> (any NSPasteboardWriting)? {
        guard let n = item as? TabNode else { return nil }
        let p = NSPasteboardItem()
        p.setString(n.id.uuidString, forType: .anglTab)
        if let u = n.url { p.setString(u.absoluteString, forType: .URL); p.setString(u.absoluteString, forType: .string) }
        return p
    }

    func outlineView(_ outlineView: NSOutlineView, validateDrop info: any NSDraggingInfo, proposedItem item: Any?,
                     proposedChildIndex index: Int) -> NSDragOperation {
        let target = item as? TabNode
        let dragged = draggedNodes(info)
        if !dragged.isEmpty {
            for d in dragged where target === d || (target.map { d.isAncestor(of: $0) } ?? false) { return [] }
            if target == nil, index == NSOutlineViewDropOnItemIndex {
                outlineView.setDropItem(nil, dropChildIndex: tree.root.children.count)
            }
            return .move
        }
        return droppedURLs(info).isEmpty ? [] : .copy
    }

    func outlineView(_ outlineView: NSOutlineView, acceptDrop info: any NSDraggingInfo, item: Any?, childIndex index: Int) -> Bool {
        var parent = item as? TabNode
        if !draggedNodes(info).isEmpty {
            // Tabs from another window arrive at the end of the tree and can take an empty tab's place,
            // even that of the one dropped on.
            let ahead = (parent ?? tree.root).children.prefix(max(0, index))
            let dragged = adoptDragged(info)
            if let p = parent, tree.node(p.id) !== p { parent = nil }
            var i = index
            if i != NSOutlineViewDropOnItemIndex {
                i = ahead.filter { n in (parent ?? tree.root).children.contains { $0 === n } }.count
            }
            for n in dragged {
                let container = parent ?? tree.root
                if i != NSOutlineViewDropOnItemIndex, n.parent === container,
                   let old = container.children.firstIndex(where: { $0 === n }), old < i {
                    i -= 1
                }
                tree.insert(n, under: parent, at: i == NSOutlineViewDropOnItemIndex ? nil : i)
                if i != NSOutlineViewDropOnItemIndex { i += 1 }
            }
            parent?.collapsed = false
            owner.browser.markSessionDirty()
            reload()
            return true
        }
        let urls = droppedURLs(info)
        guard !urls.isEmpty else { return false }
        for u in urls {
            if let p = parent, !p.isFolder { owner.openChild(of: owner.tab(p), url: u, configuration: nil, activate: false) }
            else {
                let n = TabNode.tab(u)
                tree.insert(n, under: parent, at: index == NSOutlineViewDropOnItemIndex ? nil : index)
                owner.tab(n).load()
            }
        }
        reload()
        return true
    }

    /// The window the drag started in.
    private func source(_ info: any NSDraggingInfo) -> BrowserWindowController {
        (info.draggingSource as? NSView)?.window?.windowController as? BrowserWindowController ?? owner
    }

    /// Dragged tabs, brought into this window and Space first when they come from another one.
    func adoptDragged(_ info: any NSDraggingInfo) -> [TabNode] {
        let from = source(info), nodes = draggedNodes(info)
        guard from !== owner else { return nodes }
        let space = owner.workspaceID
        return nodes.compactMap { from.move($0, to: owner, space: space) }
    }

    func draggedNodes(_ info: any NSDraggingInfo) -> [TabNode] {
        guard info.draggingSource as? NSView != nil else { return [] }
        let ids = info.draggingPasteboard.pasteboardItems?.compactMap { $0.string(forType: .anglTab) } ?? []
        // Drop children whose ancestor is also dragged: they travel with it.
        let from = source(info)
        let nodes = ids.compactMap { UUID(uuidString: $0) }.compactMap { from.tree.node($0) }
        return nodes.filter { n in !nodes.contains { $0 !== n && $0.isAncestor(of: n) } }
    }

    private func droppedURLs(_ info: any NSDraggingInfo) -> [URL] {
        let pb = info.draggingPasteboard
        if let urls = pb.readObjects(forClasses: [NSURL.self]) as? [URL], !urls.isEmpty { return urls }
        if let s = pb.string(forType: .string), let u = Omnibox.urlIfAddress(s.trimmingCharacters(in: .whitespacesAndNewlines)) {
            return [u]
        }
        return []
    }

    // MARK: Delegate

    func outlineView(_ outlineView: NSOutlineView, heightOfRowByItem item: Any) -> CGFloat { style.row }

    func outlineView(_ outlineView: NSOutlineView, rowViewForItem item: Any) -> NSTableRowView? {
        let rv = (outlineView.makeView(withIdentifier: TabRowView.id, owner: nil) as? TabRowView) ?? TabRowView()
        rv.identifier = TabRowView.id
        if let n = item as? TabNode { configure(rv, n) }
        return rv
    }

    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        guard let n = item as? TabNode else { return nil }
        let cell = (outlineView.makeView(withIdentifier: TabCell.id, owner: nil) as? TabCell) ?? TabCell()
        cell.sidebar = self
        configure(cell, n)
        return cell
    }

    private func configure(_ rv: TabRowView, _ n: TabNode) {
        rv.style = style
        rv.isActiveTab = owner.shownNode === n
        rv.isSplitPartner = !rv.isActiveTab && owner.isSplitMember(n)
        rv.needsDisplay = true
    }

    func configure(_ cell: TabCell, _ n: TabNode) {
        let s = style
        cell.node = n
        cell.title.font = owner.shownNode === n ? s.emphasis : s.ui
        cell.badge.font = s.monoSmall
        cell.badge.textColor = s.secondary
        cell.close.tint = s.secondary
        cell.close.hoverFill = s.primary.withAlphaComponent(0.12)
        cell.close.cornerRadius = s.tinyRadius
        cell.close.image = s.symbol("xmark", size: 9, weight: .semibold)
        if n.isFolder {
            cell.title.stringValue = n.title
            cell.title.textColor = s.secondary
            cell.icon.image = s.symbol("folder", tint: s.secondary)
            cell.icon.alphaValue = 1
            let count = n.collapsed ? n.descendantCount(tabsOnly: true) : 0
            cell.badge.stringValue = count > 0 ? "\(count)" : ""
            cell.audio.isHidden = true
        } else {
            let t = owner.liveTab(n)
            cell.title.stringValue = owner.titleForTab(n, live: t)
            let loaded = t?.isLoaded == true || owner.shownNode === n
            cell.title.textColor = loaded ? s.primary : s.muted
            cell.icon.image = s.siteIcon(for: n.url, tab: t)
            cell.icon.alphaValue = loaded ? 1 : s.inactiveIconAlpha
            if owner.browser.settings.tabs.siteIcons == .favicons {
                Tab.warmFavicon(for: n.url) { [weak cell, weak n, weak self] in
                    guard let self, let cell, let n, cell.node === n else { return }
                    cell.icon.image = self.style.siteIcon(for: n.url, tab: self.owner.liveTab(n))
                    if self.owner.shownNode === n { self.owner.navBar.update() }
                }
            }
            cell.badge.stringValue = n.collapsed && !n.children.isEmpty ? "\(n.descendantCount(tabsOnly: false))" : ""
            if let id = n.containerID, id != owner.workspace.containerID, let container = owner.browser.workspaces.container(id) {
                if cell.badge.stringValue.isEmpty { cell.badge.stringValue = "●" }
                cell.badge.textColor = s.workspaceColor(container.color)
            }
            let muted = t?.muted ?? false
            cell.audio.isHidden = !muted && !(t?.isPlaying ?? false)
            if !cell.audio.isHidden {
                cell.audio.image = s.symbol(muted ? "speaker.slash" : "speaker.wave.2", size: 10)
                cell.audio.tint = s.secondary
                cell.audio.hoverFill = cell.close.hoverFill
                cell.audio.cornerRadius = s.tinyRadius
                cell.audio.toolTip = muted ? "Unmute tab (⌥ mutes other tabs)" : "Mute tab (⌥ mutes other tabs)"
            }
        }
        cell.needsLayout = true
    }

    func outlineViewItemDidExpand(_ notification: Notification) {
        guard !syncing, let n = notification.userInfo?["NSObject"] as? TabNode else { return }
        n.collapsed = false
        needsLayout = true
        reload(node: n)
        owner.browser.markSessionDirty()
    }

    func outlineViewItemDidCollapse(_ notification: Notification) {
        guard !syncing, let n = notification.userInfo?["NSObject"] as? TabNode else { return }
        n.collapsed = true
        needsLayout = true
        reload(node: n)
        owner.browser.markSessionDirty()
    }

    @objc private func rowClicked() {
        let row = outline.clickedRow
        guard row >= 0, let n = outline.item(atRow: row) as? TabNode else { return }
        let flags = NSApp.currentEvent?.modifierFlags ?? []
        if flags.contains(.command) || flags.contains(.shift) { return } // building a selection
        if n.isFolder {
            // The second click of a double-click renames it instead.
            if NSApp.currentEvent?.clickCount ?? 1 < 2 { n.collapsed ? outline.animator().expandItem(n) : outline.animator().collapseItem(n) }
            return
        }
        owner.activate(owner.tab(n))
        // The click is about reading that page: Space and the arrows belong to it (⇧⌘E for the tree).
        owner.focusContent()
    }

    @objc private func rowDoubleClicked() {
        let row = outline.clickedRow
        if row < 0 { owner.newTab(); return }
        guard let n = outline.item(atRow: row) as? TabNode, n.isFolder else { return }
        // Undo the first click's folding.
        n.collapsed ? outline.expandItem(n) : outline.collapseItem(n)
        beginRename(n)
    }

    var selectedNodes: [TabNode] {
        outline.selectedRowIndexes.compactMap { outline.item(atRow: $0) as? TabNode }
    }

    /// Two or more rows picked with ⇧ or ⌘, while the keyboard is still on them; a click into the page ends that.
    var pickedNodes: [TabNode] {
        let nodes = selectedNodes
        return nodes.count > 1 && !isHidden && window?.firstResponder === outline ? nodes : []
    }

    func activateSelection() {
        if let n = selectedNodes.first(where: { !$0.isFolder }) { owner.activate(owner.tab(n)); owner.focusContent() }
    }

    func closeSelection() {
        owner.close(selectedNodes, subtree: false, ask: true)
    }

    // MARK: Rename inline

    @discardableResult
    func beginRename(_ node: TabNode) -> Bool {
        // Another row's name still being typed is kept first.
        if renaming != nil { window?.makeFirstResponder(outline) }
        let row = outline.row(forItem: node)
        guard row >= 0 else { return false }
        outline.scrollRowToVisible(row)
        guard let cell = outline.view(atColumn: 0, row: row, makeIfNecessary: true) as? TabCell else { return false }
        renaming = node
        renameStart = cell.title.stringValue
        cell.title.isEditable = true
        cell.title.delegate = self
        window?.makeFirstResponder(cell.title)
        cell.title.currentEditor()?.selectAll(nil)
        return true
    }

    /// Esc puts the old name back.
    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard selector == #selector(NSResponder.cancelOperation(_:)), renaming != nil else { return false }
        textView.string = renameStart
        window?.makeFirstResponder(outline)
        return true
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        guard let field = obj.object as? NSTextField, let n = renaming else { return }
        field.isEditable = false
        renaming = nil
        // Unchanged says nothing about a name: the page's title keeps following the page.
        if field.stringValue == renameStart { reload() } else { owner.setName(field.stringValue, of: n) }
        // Done naming a tab: the keyboard goes back to its page.
        if !n.isFolder { DispatchQueue.main.async { [weak self] in
            guard let self, window?.firstResponder === window || window?.firstResponder === outline else { return }
            owner.focusContent()
        } }
    }

    // MARK: Context menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        preview?.cancel()
        menu.removeAllItems()
        let row = outline.clickedRow
        guard row >= 0, let n = outline.item(atRow: row) as? TabNode else {
            menu.addItem(ClosureMenuItem("New Tab") { [weak owner] in owner?.newTab() })
            return
        }
        var selection = selectedNodes
        if !selection.contains(where: { $0 === n }) { selection = [n] }
        contextMenu(for: n, selection: selection, into: menu)
    }

    /// The outline keeps its menu after it closes, so items hold the window weakly: a closed window is freed.
    func contextMenu(for n: TabNode, selection: [TabNode], into menu: NSMenu) {
        let o = owner
        if n.isFolder {
            menu.addItem(ClosureMenuItem("Rename") { [weak self] in self?.beginRename(n) })
            menu.addItem(ClosureMenuItem("Load All") { [weak o] in o?.load(n) })
            menu.addItem(ClosureMenuItem("Unload All") { [weak o] in o?.unload(n) })
            menu.addItem(ClosureMenuItem("Ungroup") { [weak o] in o?.ungroup(n) })
        } else {
            let t = o.tab(n)
            menu.addItem(ClosureMenuItem("Reload") { t.reload(fromOrigin: false) })
            menu.addItem(ClosureMenuItem("Duplicate") { [weak o] in o?.duplicate(t) })
            menu.addItem(ClosureMenuItem("Rename…") { [weak o] in o?.rename(n) })
            let links = selection.compactMap(\.url)
            if !links.isEmpty {
                menu.addItem(ClosureMenuItem(links.count > 1 ? "Copy \(links.count) Links" : "Copy Link") { [weak o] in o?.copyLinks(links) })
            }
            menu.addItem(ClosureMenuItem(o.tree.isPinned(n) ? "Unpin" : "Pin") { [weak o] in o?.togglePin(t) })
            if o.browser.settings.tabs.favorites, n.url != nil {
                let isFavorite = o.browser.bookmarks.flattened().contains { $0.url == n.url?.absoluteString && $0.favorite }
                menu.addItem(ClosureMenuItem(isFavorite ? "Remove from Favorites" : "Add to Favorites") { [weak o] in o?.toggleFavorite(n) })
            }
            if o.browser.settings.tabs.splitView {
                if o.isSplitMember(n) { menu.addItem(ClosureMenuItem("Exit Split") { [weak o] in o?.exitSplit() }) }
                else if o.active !== t, o.workspaceID(of: n) == o.workspaceID {
                    menu.addItem(ClosureMenuItem("Split with Active Tab") { [weak o] in o?.split(with: n) })
                }
            }
            menu.addItem(ClosureMenuItem(t.muted ? "Unmute" : "Mute") { t.toggleMute() })
            if t.isLoaded, o.active !== t { menu.addItem(ClosureMenuItem("Unload") { [weak o] in o?.unload(n) }) }
            let containers = NSMenu()
            for c in o.browser.workspaces.containers {
                containers.addItem(ClosureMenuItem(c.name, state: o.container(for: n).id == c.id ? .on : .off) { [weak o] in
                    o?.move(t, toContainer: c.id)
                })
            }
            let ci = NSMenuItem(title: "Move to Container", action: nil, keyEquivalent: "")
            ci.submenu = containers
            menu.addItem(ci)
            if let url = n.url, url.scheme == "http" || url.scheme == "https" {
                let engines = NSMenu()
                for e in Handoff.installed { engines.addItem(ClosureMenuItem(e.name) { Task { _ = await Handoff.open(url, in: e) } }) }
                let ei = NSMenuItem(title: "Open in", action: nil, keyEquivalent: "")
                ei.submenu = engines
                if !Handoff.installed.isEmpty { menu.addItem(ei) }
            }
        }
        let spaces = NSMenu()
        for w in o.browser.workspaces.workspaces {
            spaces.addItem(ClosureMenuItem(w.name, state: w.id == o.workspaceID ? .on : .off, enabled: w.id != o.workspaceID) { [weak o] in
                for s in selection { o?.move(s, toWorkspace: w.id) }
            })
        }
        let si = NSMenuItem(title: "Move to Space", action: nil, keyEquivalent: "")
        si.submenu = spaces
        menu.addItem(si)
        let windows = NSMenu()
        windows.addItem(ClosureMenuItem("New Window") { [weak o] in o?.moveToNewWindow(selection) })
        let others = o.browser.windows.filter { $0 !== o }
        if !others.isEmpty { windows.addItem(.separator()) }
        for w in others {
            windows.addItem(ClosureMenuItem(String((w.window?.title ?? "angl").prefix(60))) { [weak o, weak w] in
                guard let o, let w else { return }
                for s in selection { o.move(s, to: w) }
            })
        }
        let wi = NSMenuItem(title: "Move to Window", action: nil, keyEquivalent: "")
        wi.submenu = windows
        menu.addItem(wi)
        menu.addItem(.separator())
        if !o.tree.isPinned(n) {
            menu.addItem(ClosureMenuItem(selection.count > 1 ? "Group \(selection.count) into Folder" : "Group into Folder", key: "") { [weak o] in
                o?.group(selection)
            })
        }
        menu.addItem(.separator())
        menu.addItem(ClosureMenuItem(n.isFolder ? "Close Folder (keep tabs)" : "Close") { [weak o] in
            o?.close(selection, subtree: false, ask: true)
        })
        if !n.children.isEmpty || n.isFolder {
            menu.addItem(ClosureMenuItem("Close with Children") { [weak o] in o?.close([n], subtree: true, ask: true) })
        }
        if !n.isFolder { menu.addItem(ClosureMenuItem("Close Others") { [weak o] in o?.closeOthers(n) }) }
    }
}

// MARK: - Outline pieces

/// Keyboard: Return activates, Delete closes, Esc returns to content; ⌘G groups, ⇧⌘G ungroups;
/// middle-click closes.
final class TabOutlineView: NSOutlineView {
    weak var owner: BrowserWindowController?
    weak var sidebar: SidebarView?

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 36, 76: MainActor.assumeIsolated { sidebar?.activateSelection() }
        case 51, 117: MainActor.assumeIsolated { sidebar?.closeSelection() }
        case 53: MainActor.assumeIsolated { owner?.focusContent() }
        case 49: MainActor.assumeIsolated { sidebar?.activateSelection() }
        default: super.keyDown(with: event)
        }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard window?.firstResponder === self, event.charactersIgnoringModifiers?.lowercased() == "g",
              event.modifierFlags.contains(.command) else { return super.performKeyEquivalent(with: event) }
        return MainActor.assumeIsolated {
            if Commands.isClaimedByOverride(event) { return false }
            guard let sidebar, let owner else { return false }
            if event.modifierFlags.contains(.shift) {
                for n in sidebar.selectedNodes where n.isFolder { owner.ungroup(n) }
            } else {
                owner.group(sidebar.selectedNodes)
            }
            return true
        }
    }

    override func otherMouseDown(with event: NSEvent) {
        let row = self.row(at: convert(event.locationInWindow, from: nil))
        guard event.buttonNumber == 2, row >= 0, let n = item(atRow: row) as? TabNode else {
            super.otherMouseDown(with: event); return
        }
        MainActor.assumeIsolated { owner?.close([n], subtree: false, ask: true) }
    }

    private var roundedRows: Bool { (sidebar?.style.smallRadius ?? 0) > 0 }

    // Leave room for disclosure, favicon and both trailing actions at deep nesting levels.
    private func indent(at row: Int, width: CGFloat) -> CGFloat {
        min(CGFloat(level(forRow: row)) * indentationPerLevel, max(0, width - 100))
    }

    override func frameOfOutlineCell(atRow row: Int) -> NSRect {
        guard row >= 0, row < numberOfRows, let item = item(atRow: row), isExpandable(item) else { return .zero }
        let rowRect = rect(ofRow: row)
        let indentX = indent(at: row, width: rowRect.width)
        let baseX: CGFloat = roundedRows ? 8 : 4
        return NSRect(x: baseX + indentX, y: rowRect.minY, width: 12, height: rowRect.height)
    }

    override func frameOfCell(atColumn column: Int, row: Int) -> NSRect {
        guard column == 0, row >= 0, row < numberOfRows else { return super.frameOfCell(atColumn: column, row: row) }
        let rowRect = rect(ofRow: row)
        let indentX = indent(at: row, width: rowRect.width)
        let expandable = item(atRow: row).map { isExpandable($0) } ?? false
        let baseX: CGFloat = roundedRows ? (expandable ? 21 : 12) : (expandable ? 17 : 8)
        let x = baseX + indentX
        return NSRect(x: x, y: rowRect.minY, width: max(0, rowRect.width - x), height: rowRect.height)
    }

    override func validateProposedFirstResponder(_ responder: NSResponder, for event: NSEvent?) -> Bool { true }
}

final class TabRowView: NSTableRowView {
    static let id = NSUserInterfaceItemIdentifier("row")
    var style: Style?
    var isActiveTab = false
    /// The other visible pane of a split: shown, not focused.
    var isSplitPartner = false
    private var hovering = false {
        didSet {
            guard hovering != oldValue else { return }
            (view(atColumn: 0) as? TabCell)?.hovering = hovering
            needsDisplay = true
        }
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        hovering = false
    }

    /// Show the tree's keyboard selection independently of the active tab's fill.
    private var keyboardFocus = false { didSet { if keyboardFocus != oldValue { needsDisplay = true } } }
    override var isEmphasized: Bool { get { false } set { keyboardFocus = newValue } }

    override func updateTrackingAreas() {
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    override func mouseEntered(with event: NSEvent) {
        hovering = true
        if let cell = view(atColumn: 0) as? TabCell, let node = cell.node {
            cell.sidebar?.preview?.hover(node, in: self, rect: bounds)
        }
    }
    override func mouseExited(with event: NSEvent) {
        hovering = false
        (view(atColumn: 0) as? TabCell)?.sidebar?.preview?.cancel(from: self)
    }

    override func drawBackground(in dirtyRect: NSRect) {
        // AppKit calls drawSelection separately. Never composite a translucent row twice.
        guard !isSelected, let s = style else { return }
        if isActiveTab {
            s.drawSelectedRow(bounds)
        } else if isSplitPartner {
            fillRowPill(bounds, fill: s.rowPartner, radius: s.smallRadius)
        } else if hovering {
            fillRowPill(bounds, fill: s.rowHover, radius: s.smallRadius)
        }
    }

    override func drawSelection(in dirtyRect: NSRect) {
        style?.drawSelectedRow(bounds, focused: keyboardFocus)
    }
}

final class TabCell: NSTableCellView {
    static let id = NSUserInterfaceItemIdentifier("TabCell")
    weak var sidebar: SidebarView?
    var node: TabNode?
    let icon = NSImageView()
    let title = NSTextField(labelWithString: "")
    let badge = NSTextField(labelWithString: "")
    let audio = GlyphButton(size: 18)
    let close = GlyphButton(size: 16)
    var hovering = false {
        didSet {
            guard hovering != oldValue else { return }
            if !audio.isHidden && badge.stringValue.isEmpty {
                close.isHidden = !hovering
            } else {
                needsLayout = true
            }
        }
    }

    // Pinned rows share the speaker column, including their click and VoiceOver frames.
    static func speakerFrame(in row: NSRect, trail: CGFloat) -> NSRect {
        NSRect(x: row.maxX - trail - 38, y: row.midY - 9, width: 18, height: 18)
    }

    init() {
        super.init(frame: .zero)
        identifier = TabCell.id
        title.lineBreakMode = .byTruncatingTail
        title.cell?.truncatesLastVisibleLine = true
        title.isBordered = false
        title.drawsBackground = false
        title.focusRingType = .none
        badge.alignment = .right
        close.translatesAutoresizingMaskIntoConstraints = true
        icon.imageScaling = .scaleProportionallyDown
        for v: NSView in [icon, title, badge, audio, close] { addSubview(v) }
        textField = title
        imageView = icon
        audio.action = { [weak self] in
            guard let self, let node, let owner = sidebar?.owner, let tab = owner.liveTab(node) else { return }
            owner.toggleAudio(tab, others: NSEvent.modifierFlags.contains(.option))
        }
        close.action = { [weak self] in
            MainActor.assumeIsolated {
                guard let self, let n = self.node, let o = self.sidebar?.owner else { return }
                o.close([n], subtree: NSEvent.modifierFlags.contains(.option), ask: true)
            }
        }
        close.toolTip = "Close (⌥ closes children)"
    }

    required init?(coder: NSCoder) { fatalError() }

    override func prepareForReuse() {
        super.prepareForReuse()
        hovering = false
        node = nil
    }

    override func layout() {
        super.layout()
        let h = bounds.height
        let rounded = (sidebar?.style.smallRadius ?? 0) > 0
        // Pill insets by 5 pt on each side when rounded, so trail = 10 leaves 5 pt inside the pill
        // (matching the 3 pt vertical button inset and keeping the × glyph optically balanced with the favicon).
        let trail: CGFloat = rounded ? 10 : 6
        icon.frame = NSRect(x: 0, y: (h - 16) / 2, width: 16, height: 16)
        close.isHidden = !hovering
        badge.isHidden = hovering || badge.stringValue.isEmpty
        // Reserve the same close target even before hover on a playing or muted tab.
        // Neither action moves under the pointer as playback starts and stops.
        let right = bounds.width - trail
        close.frame = NSRect(x: right - 16, y: (h - 16) / 2, width: 16, height: 16)
        var cursor = hovering ? close.frame.minX - 4 : right
        if !audio.isHidden {
            audio.frame = Self.speakerFrame(in: bounds, trail: trail)
            cursor = audio.frame.minX - 4
        }
        if !badge.isHidden {
            let bw = min(30, ceil(badge.intrinsicContentSize.width))
            let bh = ceil(badge.intrinsicContentSize.height)
            // A short count or container dot fits in the vacant close slot.
            let end = !audio.isHidden && bw <= 16 ? right : cursor
            badge.isHidden = end - bw < 20
            badge.frame = NSRect(x: end - bw, y: (h - bh) / 2, width: bw, height: bh)
            if !badge.isHidden { cursor = min(cursor, badge.frame.minX - 4) }
        }
        let hasTrailing = hovering || !badge.isHidden || !audio.isHidden
        let titleMaxX = hasTrailing ? cursor - 2 : bounds.width - trail
        let th = ceil(title.intrinsicContentSize.height)
        title.frame = NSRect(x: 22, y: (h - th) / 2, width: max(0, titleMaxX - 22), height: th)
    }
}

/// Horizontal two-finger swipes over the sidebar cycle workspaces.
final class SidebarScrollView: NSScrollView {
    weak var owner: BrowserWindowController?
    private var accum: CGFloat = 0
    private var fired = false

    override func scrollWheel(with event: NSEvent) {
        owner?.sidebar?.preview?.cancel()
        let horizontal = abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) * 1.5
        if event.phase == .began { accum = 0; fired = false }
        guard horizontal || (accum != 0 && event.phase != .began) else { super.scrollWheel(with: event); return }
        guard event.phase != [] || event.momentumPhase == [] else { return }
        accum += event.scrollingDeltaX
        if !fired, abs(accum) >= 40 {
            fired = true
            let delta = accum > 0 ? -1 : 1
            MainActor.assumeIsolated { owner?.cycleWorkspace(by: delta) }
        }
        if event.phase == .ended || event.phase == .cancelled { accum = 0 }
    }
}

// MARK: - Workspace squares

final class WorkspaceStrip: NSView, NSViewToolTipOwner {
    unowned let owner: BrowserWindowController
    private var dropIndex: Int?
    private let size: CGFloat = 12, gap: CGFloat = 7, left: CGFloat = 11

    init(owner: BrowserWindowController) {
        self.owner = owner
        super.init(frame: .zero)
        registerForDraggedTypes([.anglTab])
    }

    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }

    private var workspaces: [Workspace] { MainActor.assumeIsolated { owner.browser.workspaces.workspaces } }

    private func rect(_ i: Int) -> NSRect {
        NSRect(x: left + CGFloat(i) * (size + gap), y: (bounds.height - size) / 2, width: size, height: size)
    }

    private func index(at p: NSPoint) -> Int? {
        let i = Int((p.x - left + gap / 2) / (size + gap))
        return i >= 0 && i <= workspaces.count ? i : nil
    }

    override func draw(_ dirtyRect: NSRect) {
        MainActor.assumeIsolated {
            let s = owner.style
            let all = workspaces
            let cr = s.tinyRadius
            for (i, w) in all.enumerated() {
                let r = rect(i).insetBy(dx: 1, dy: 1)
                let active = w.id == owner.workspaceID
                s.workspaceColor(w.color).withAlphaComponent(active || dropIndex == i ? 1 : 0.72).setFill()
                if cr > 0 { NSBezierPath(roundedRect: r, xRadius: cr, yRadius: cr).fill() } else { r.fill() }
                if active || dropIndex == i {
                    s.secondary.setStroke()
                    let ring = r.insetBy(dx: -2, dy: -2)
                    let p = cr > 0 ? NSBezierPath(roundedRect: ring, xRadius: cr + 1, yRadius: cr + 1) : NSBezierPath(rect: ring)
                    p.lineWidth = 1
                    p.stroke()
                }
            }
            let box = rect(all.count)
            s.symbol("plus", size: 11, tint: s.secondary)?.draw(in: box, from: .zero,
                operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            let name = owner.workspace.name
            let attrs: [NSAttributedString.Key: Any] = [.font: s.uiSmall, .foregroundColor: s.secondary]
            let x = rect(all.count).maxX + 10
            let size = (name as NSString).size(withAttributes: attrs)
            if bounds.width - x - 6 > 20 {
                (name as NSString).draw(with: NSRect(x: x, y: (bounds.height - size.height) / 2, width: bounds.width - x - 6, height: size.height),
                                        options: [.truncatesLastVisibleLine, .usesLineFragmentOrigin], attributes: attrs)
            }
        }
    }

    override func mouseDown(with event: NSEvent) {
        MainActor.assumeIsolated {
            guard let i = index(at: convert(event.locationInWindow, from: nil)) else { return }
            if i == workspaces.count { owner.newWorkspace() } else { owner.switchWorkspace(index: i) }
            needsDisplay = true
        }
    }

    override func rightMouseDown(with event: NSEvent) {
        MainActor.assumeIsolated {
            let menu = NSMenu()
            let o = owner
            if let i = index(at: convert(event.locationInWindow, from: nil)), i < workspaces.count {
                let w = workspaces[i]
                menu.addItem(ClosureMenuItem("Switch to \(w.name)") { o.switchWorkspace(id: w.id) })
                menu.addItem(ClosureMenuItem("Rename \(w.name)…") { o.renameWorkspace(w.id) })
                menu.addItem(ClosureMenuItem("Delete \(w.name)…", enabled: workspaces.count > 1) { o.confirmDeleteWorkspace(w.id) })
                menu.addItem(.separator())
            }
            menu.addItem(ClosureMenuItem("New Space") { o.newWorkspace() })
            menu.addItem(ClosureMenuItem("Edit Spaces…") { o.openInternal(InternalPages.url("spaces")) })
            NSMenu.popUpContextMenu(menu, with: event, for: self)
        }
    }

    func view(_ view: NSView, stringForToolTip tag: NSView.ToolTipTag, point: NSPoint, userData data: UnsafeMutableRawPointer?) -> String {
        guard let i = index(at: point) else { return "" }
        guard i < workspaces.count else { return "New Space" }
        let label = i < 9 ? MainActor.assumeIsolated { Commands.chord("ws.\(i + 1)")?.label } : nil
        return label.flatMap { $0.isEmpty ? nil : "\(workspaces[i].name) (\($0))" } ?? workspaces[i].name
    }

    override func layout() {
        super.layout()
        removeAllToolTips()
        addToolTip(bounds, owner: self, userData: nil)
        axItems = nil
    }

    // MARK: Accessibility: each Space a radio button, then New Space.

    private var axItems: [PressableElement]?
    /// Whatever redraws the strip may have changed its Spaces.
    override var needsDisplay: Bool { didSet { if needsDisplay { axItems = nil } } }
    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .group }
    override func accessibilityLabel() -> String? { "Spaces" }
    override func accessibilityChildren() -> [Any]? {
        if let axItems { return axItems }
        let o = owner
        var items = workspaces.enumerated().map { i, w in
            let e = PressableElement(.radioButton, w.name, in: self)
            e.setAccessibilityValue(w.id == o.workspaceID ? 1 : 0)
            if i < 9, let label = Commands.chord("ws.\(i + 1)")?.label, !label.isEmpty { e.setAccessibilityHelp(label) }
            // Weak: the cache lives in this view, so a strong owner here keeps a closed window alive.
            e.press = { [weak self] in self?.owner.switchWorkspace(index: i); return self != nil }
            return e
        }
        let add = PressableElement(.button, "New Space", in: self)
        add.press = { [weak self] in self?.owner.newWorkspace(); return self != nil }
        items.append(add)
        for (i, e) in items.enumerated() { e.place(rect(i), in: self) }
        axItems = items
        return items
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        let i = index(at: convert(sender.draggingLocation, from: nil))
        dropIndex = i.flatMap { $0 < workspaces.count ? $0 : nil }
        needsDisplay = true
        return dropIndex == nil ? [] : .move
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) { dropIndex = nil; needsDisplay = true }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        defer { dropIndex = nil; needsDisplay = true }
        return MainActor.assumeIsolated {
            guard let i = dropIndex, let nodes = owner.sidebar?.adoptDragged(sender), !nodes.isEmpty else { return false }
            let id = workspaces[i].id
            for n in nodes { owner.move(n, toWorkspace: id) }
            return true
        }
    }
}

// MARK: - Pinned rows

/// Pinned tabs: titled rows like the tree's, above it, closed off by a hairline.
final class PinnedRows: NSView, NSViewToolTipOwner {
    unowned let owner: BrowserWindowController
    private var rowHeight: CGFloat { owner.style.row }

    init(owner: BrowserWindowController) {
        self.owner = owner
        super.init(frame: .zero)
        clipsToBounds = true
        registerForDraggedTypes([.anglTab])
    }

    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }

    private var nodes: [TabNode] { owner.tree.pinned }

    func height(for width: CGFloat) -> CGFloat { nodes.isEmpty ? 0 : CGFloat(nodes.count) * rowHeight + 5 }

    private func rect(_ i: Int) -> NSRect {
        NSRect(x: 0, y: 2 + CGFloat(i) * rowHeight, width: bounds.width, height: rowHeight)
    }

    private func node(at p: NSPoint) -> TabNode? {
        nodes.indices.first { rect($0).contains(p) }.map { nodes[$0] }
    }

    private func speaker(_ row: NSRect) -> NSRect {
        let trail: CGFloat = owner.style.smallRadius > 0 ? 10 : 6
        return TabCell.speakerFrame(in: row, trail: trail)
    }

    override func draw(_ dirtyRect: NSRect) {
        MainActor.assumeIsolated {
            guard !nodes.isEmpty else { return }
            let s = owner.style
            for (i, n) in nodes.enumerated() {
                let r = rect(i)
                guard r.intersects(dirtyRect) else { continue }
                let t = owner.liveTab(n)
                let active = owner.shownNode === n
                if active { s.drawSelectedRow(r) }
                let rounded = s.smallRadius > 0
                let leftX: CGFloat = rounded ? 12 : 8
                let trail: CGFloat = rounded ? 10 : 6
                let loaded = t?.isLoaded == true || active
                let img = s.siteIcon(for: n.url, tab: t)
                img?.draw(in: NSRect(x: leftX, y: r.midY - 8, width: 16, height: 16), from: .zero, operation: .sourceOver,
                          fraction: loaded ? 1 : s.inactiveIconAlpha,
                          respectFlipped: true, hints: nil)
                if owner.browser.settings.tabs.siteIcons == .favicons {
                    Tab.warmFavicon(for: n.url) { [weak self, weak n] in
                        guard let self, let n else { return }
                        self.setNeedsDisplay(r)
                        if self.owner.shownNode === n { self.owner.navBar.update() }
                    }
                }
                let attrs: [NSAttributedString.Key: Any] = [.font: active ? s.emphasis : s.ui, .foregroundColor: loaded ? s.primary : s.muted]
                let title = self.title(n, t) as NSString
                let th = ceil(title.size(withAttributes: attrs).height)
                var titleRight: CGFloat = trail
                if let t, t.muted || t.isPlaying,
                   let glyph = s.symbol(t.muted ? "speaker.slash" : "speaker.wave.2", size: 10, tint: s.muted) {
                    glyph.draw(in: speaker(r).insetBy(dx: 3, dy: 3), from: .zero,
                               operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
                    titleRight = r.maxX - speaker(r).minX + 6
                }
                let titleX = leftX + 22
                title.draw(with: NSRect(x: titleX, y: r.midY - th / 2, width: max(0, r.width - titleX - titleRight), height: th),
                           options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: attrs)
            }
            s.border.setFill()
            NSRect(x: 8, y: bounds.height - 2, width: bounds.width - 16, height: 1).fill()
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.filter { $0.owner === self }.forEach(removeTrackingArea)
        guard owner.browser.settings.tabs.hoverPreviews else { return }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited,
            .inVisibleRect, .activeInKeyWindow], owner: self))
    }

    override func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }
    override func mouseMoved(with event: NSEvent) {
        guard let preview = owner.sidebar?.preview else { return }
        let point = convert(event.locationInWindow, from: nil)
        let i = Int(floor((point.y - 2) / rowHeight))
        if nodes.indices.contains(i) { preview.hover(nodes[i], in: self, rect: rect(i)) }
        else { preview.cancel() }
    }
    override func mouseExited(with event: NSEvent) { owner.sidebar?.preview?.cancel(from: self) }

    override func mouseDown(with event: NSEvent) {
        MainActor.assumeIsolated {
            owner.sidebar?.preview?.cancel()
            let point = convert(event.locationInWindow, from: nil)
            guard let i = nodes.indices.first(where: { rect($0).contains(point) }) else { return }
            let tab = owner.tab(nodes[i])
            if (tab.muted || tab.isPlaying) && speaker(rect(i)).contains(point) {
                owner.toggleAudio(tab, others: event.modifierFlags.contains(.option))
            } else { owner.activate(tab) }
        }
    }

    override func otherMouseDown(with event: NSEvent) {
        MainActor.assumeIsolated {
            guard event.buttonNumber == 2, let n = node(at: convert(event.locationInWindow, from: nil)) else { return }
            owner.close([n], subtree: false, ask: true)
        }
    }

    override func rightMouseDown(with event: NSEvent) {
        MainActor.assumeIsolated {
            guard let n = node(at: convert(event.locationInWindow, from: nil)), let sb = owner.sidebar else { return }
            sb.preview?.cancel()
            let menu = NSMenu()
            sb.contextMenu(for: n, selection: [n], into: menu)
            NSMenu.popUpContextMenu(menu, with: event, for: self)
        }
    }

    func view(_ view: NSView, stringForToolTip tag: NSView.ToolTipTag, point: NSPoint, userData data: UnsafeMutableRawPointer?) -> String {
        guard let i = nodes.indices.first(where: { rect($0).contains(point) }) else { return "" }
        let node = nodes[i], tab = owner.liveTab(node)
        if let tab, (tab.muted || tab.isPlaying) && speaker(rect(i)).contains(point) {
            return tab.muted ? "Unmute tab (⌥ mutes other tabs)" : "Mute tab (⌥ mutes other tabs)"
        }
        return owner.sidebar?.preview != nil && owner.shownNode !== node ? "" : title(node, tab)
    }

    override func layout() {
        super.layout()
        removeAllToolTips()
        addToolTip(bounds, owner: self, userData: nil)
        axRows = nil
    }

    // MARK: Accessibility: a list of rows, like the tree's outline rows.

    private var axRows: [PressableElement]?
    /// Whatever redraws the rows may have changed the pinned tabs or the active one.
    override var needsDisplay: Bool { didSet { if needsDisplay { axRows = nil } } }
    override func isAccessibilityElement() -> Bool { !nodes.isEmpty }
    override func accessibilityRole() -> NSAccessibility.Role? { .list }
    override func accessibilityLabel() -> String? { "Pinned tabs" }
    override func accessibilityChildren() -> [Any]? {
        if let axRows { return axRows }
        let o = owner
        let rows = nodes.enumerated().map { i, n in
            let e = PressableElement(.row, title(n, o.liveTab(n)), in: self, selected: o.shownNode === n)
            e.press = { [weak self, weak n] in
                guard let self, let n else { return false }
                self.owner.activate(self.owner.tab(n))
                return true
            }
            e.place(rect(i), in: self)
            if let tab = o.liveTab(n), tab.muted || tab.isPlaying {
                let audio = PressableElement(.button, tab.muted ? "Unmute tab" : "Mute tab", in: self)
                audio.setAccessibilityParent(e)
                audio.setAccessibilityFrameInParentSpace(speaker(rect(i)).offsetBy(dx: 0, dy: -rect(i).minY))
                audio.press = { [weak tab] in tab?.toggleMute(); return tab != nil }
                e.setAccessibilityChildren([audio])
            }
            return e
        }
        axRows = rows
        return rows
    }

    private func title(_ n: TabNode, _ t: Tab?) -> String {
        owner.titleForTab(n, live: t)
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation { .move }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        MainActor.assumeIsolated {
            guard let nodes = owner.sidebar?.adoptDragged(sender) else { return false }
            for n in nodes where !n.isFolder { owner.tree.pin(n) }
            owner.sidebar?.reload()
            owner.browser.markSessionDirty()
            return true
        }
    }
}

/// Favourite bookmarks as icons; a click reuses the Space's matching tab or opens one.
final class FavoriteStrip: NSView, NSViewToolTipOwner {
    unowned let owner: BrowserWindowController
    init(owner: BrowserWindowController) { self.owner = owner; super.init(frame: .zero); clipsToBounds = true }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }

    private var bookmarks: [Bookmark] { owner.browser.favoriteBookmarks }
    private func rect(_ i: Int) -> NSRect { NSRect(x: 6 + CGFloat(i) * 26, y: 2, width: 24, height: 24) }
    private func index(at p: NSPoint) -> Int? {
        let items = bookmarks
        return items.indices.first { rect($0).contains(p) }
    }

    override func draw(_ dirtyRect: NSRect) {
        MainActor.assumeIsolated {
            let style = owner.style
            for (index, bookmark) in bookmarks.enumerated() {
                let r = rect(index)
                if r.minX >= dirtyRect.maxX { break }
                guard r.intersects(dirtyRect) else { continue }
                let url = bookmark.url.flatMap(URL.init(string:))
                let image = style.siteIcon(for: url)
                if owner.browser.settings.tabs.siteIcons == .favicons {
                    Tab.warmFavicon(for: url) { [weak self] in self?.setNeedsDisplay(r) }
                }
                image?.draw(in: NSRect(x: r.midX - 8, y: r.midY - 8, width: 16, height: 16),
                            from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            }
        }
    }

    override func mouseDown(with event: NSEvent) {
        MainActor.assumeIsolated {
            let items = bookmarks
            guard let i = index(at: convert(event.locationInWindow, from: nil)) else { return }
            open(items[i])
        }
    }

    private func open(_ bookmark: Bookmark) {
        guard let url = bookmark.url.flatMap(URL.init(string:)) else { return }
        let containerID = owner.active?.node.containerID
        if let match = owner.tree.allTabs.first(where: { $0.url == url && $0.containerID == containerID }) {
            owner.activate(owner.tab(match))
        } else {
            let node = TabNode.tab(url, containerID: containerID)
            owner.tree.insert(node)
            owner.activate(owner.tab(node))
        }
    }

    override func rightMouseDown(with event: NSEvent) {
        MainActor.assumeIsolated {
            let items = bookmarks
            guard let i = index(at: convert(event.locationInWindow, from: nil)) else { return }
            NSMenu.popUpContextMenu(BookmarkMenu.make(items[i], owner), with: event, for: self)
        }
    }

    func view(_ view: NSView, stringForToolTip tag: NSView.ToolTipTag, point: NSPoint, userData data: UnsafeMutableRawPointer?) -> String {
        MainActor.assumeIsolated {
            let items = bookmarks
            return index(at: point).map { items[$0].title.isEmpty ? items[$0].url ?? "" : items[$0].title } ?? ""
        }
    }

    override func layout() {
        super.layout()
        removeAllToolTips()
        addToolTip(bounds, owner: self, userData: nil)
        axItems = nil
    }

    // MARK: Accessibility: a button per favourite.

    private var axItems: [PressableElement]?
    override var needsDisplay: Bool { didSet { if needsDisplay { axItems = nil } } }
    override func isAccessibilityElement() -> Bool { !isHidden }
    override func accessibilityRole() -> NSAccessibility.Role? { .group }
    override func accessibilityLabel() -> String? { "Favorites" }
    override func accessibilityChildren() -> [Any]? {
        if let axItems { return axItems }
        let items = bookmarks.enumerated().map { i, b in
            let e = PressableElement(.button, b.title.isEmpty ? b.url ?? "" : b.title, in: self)
            e.setAccessibilityHelp(b.url)
            e.press = { [weak self] in self?.open(b); return self != nil }
            e.place(rect(i), in: self)
            return e
        }
        axItems = items
        return items
    }
}

/// Right-click menu for one bookmark: ⌘T/⌘L suggestion rows and the Favorites strip.
@MainActor
enum BookmarkMenu {
    static func make(_ bookmark: Bookmark, _ w: BrowserWindowController) -> NSMenu {
        let menu = NSMenu()
        guard let link = bookmark.url, let url = URL(string: link) else { return menu }
        let browser = w.browser
        menu.addItem(ClosureMenuItem("Open in New Tab") { w.go(url, disposition: .newTab) })
        menu.addItem(ClosureMenuItem("Open in New Window") { w.go(url, disposition: .newWindow) })
        if browser.settings.tabs.splitView, w.active != nil {
            menu.addItem(ClosureMenuItem("Open in Split View") {
                let t = w.openTab(url, activate: false)
                if t !== w.active { w.split(with: t.node) }
            })
        }
        menu.addItem(.separator())
        menu.addItem(ClosureMenuItem("Copy Link") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(link, forType: .string)
        })
        if browser.settings.tabs.favorites {
            menu.addItem(ClosureMenuItem(bookmark.favorite ? "Remove from Favorites" : "Add to Favorites") {
                change(bookmark, w) { $0.favorite.toggle() }
            })
        }
        menu.addItem(ClosureMenuItem("Edit Bookmark…") { edit(bookmark, w) })
        menu.addItem(ClosureMenuItem("Delete Bookmark") {
            var store = browser.bookmarks
            store.remove(id: bookmark.id)
            browser.setBookmarks(store)
        })
        return menu
    }

    private static func change(_ bookmark: Bookmark, _ w: BrowserWindowController, _ f: (inout Bookmark) -> Void) {
        var store = w.browser.bookmarks
        store.update(id: bookmark.id, f)
        w.browser.setBookmarks(store)
    }

    /// Title and address in one sheet; an empty or unparsable address keeps the old one.
    static func edit(_ bookmark: Bookmark, _ w: BrowserWindowController) {
        guard let window = w.window else { return }
        let title = NSTextField(frame: NSRect(x: 0, y: 30, width: 360, height: 22))
        let address = NSTextField(frame: NSRect(x: 0, y: 0, width: 360, height: 22))
        title.stringValue = bookmark.title
        address.stringValue = bookmark.url ?? ""
        title.placeholderString = "Title"
        address.placeholderString = "Address"
        let fields = NSView(frame: NSRect(x: 0, y: 0, width: 360, height: 52))
        fields.addSubview(title)
        fields.addSubview(address)
        let alert = NSAlert()
        alert.messageText = "Edit Bookmark"
        alert.accessoryView = fields
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = title
        alert.beginSheetModal(for: window) { response in
            MainActor.assumeIsolated {
                guard response == .alertFirstButtonReturn else { return }
                let typed = address.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
                let url = URL(string: typed).flatMap { $0.scheme == nil ? nil : $0.absoluteString }
                change(bookmark, w) {
                    $0.title = title.stringValue
                    if let url { $0.url = url }
                }
            }
        }
    }
}

// MARK: - Downloads footer

final class DownloadsFooter: FlatView {
    unowned let owner: BrowserWindowController
    private let text = NSTextField(labelWithString: "")
    private let bar = FlatView()
    private let statusIcon = NSImageView()
    private var flashUntil = Date.distantPast
    private var lastActive = 0

    init(owner: BrowserWindowController) {
        self.owner = owner
        super.init(frame: .zero)
        addSubview(text)
        addSubview(statusIcon)
        addSubview(bar)
        isHidden = true
    }

    required init?(coder: NSCoder) { fatalError() }

    func applyStyle() {
        MainActor.assumeIsolated {
            let s = owner.style
            fill = nil
            borderColor = s.border
            edges = .top
            text.font = s.uiSmall
            bar.fill = s.accent
        }
    }

    func update() {
        MainActor.assumeIsolated {
            let d = owner.browser.downloads
            let active = d.active
            if active.count < lastActive { flashUntil = Date().addingTimeInterval(3) }
            lastActive = active.count
            let s = owner.style
            if !active.isEmpty {
                let got = active.map(\.received).reduce(0, +), total = active.map(\.total).reduce(0, +)
                let frac = total > 0 ? Double(got) / Double(total) : 0
                statusIcon.image = s.symbol("arrow.down.circle", tint: s.secondary)
                text.stringValue = "\(active.count) · \(total > 0 ? "\(Int(frac * 100))%" : ByteCountFormatter.string(fromByteCount: got, countStyle: .file))"
                text.textColor = s.secondary
                bar.isHidden = false
                bar.frame = NSRect(x: 0, y: bounds.height - 2, width: bounds.width * frac, height: 2)
                isHidden = false
            } else if Date() < flashUntil, let item = d.items.first(where: { $0.id == d.lastFinishedID }) {
                let status: (String, String, NSColor) = switch item.state {
                case .failed: ("Failed", "exclamationmark.circle", s.warn)
                case .cancelled: ("Cancelled", "xmark.circle", s.secondary)
                default: ("Done", "checkmark.circle", s.ok)
                }
                statusIcon.image = s.symbol(status.1, tint: status.2)
                text.stringValue = "\(status.0) · \(item.filename)"
                text.textColor = status.2
                bar.isHidden = true
                isHidden = false
                DispatchQueue.main.asyncAfter(deadline: .now() + 3.1) { [weak self] in self?.owner.sidebar?.updateFooter() }
            } else {
                isHidden = true
            }
        }
    }

    override func layout() {
        super.layout()
        let th = ceil(text.intrinsicContentSize.height)
        let x: CGFloat = owner.style.smallRadius > 0 ? 12 : 8
        statusIcon.frame = NSRect(x: x, y: bounds.midY - 8, width: 16, height: 16)
        text.frame = NSRect(x: x + 22, y: (bounds.height - th) / 2, width: max(0, bounds.width - x - 30), height: th)
    }

    override func mouseDown(with event: NSEvent) {
        MainActor.assumeIsolated { owner.openInternal(InternalPages.url("downloads")) }
    }
}
