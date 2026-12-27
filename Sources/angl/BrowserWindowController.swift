import AnglCore
import AppKit
import WebKit

/// One browser window: a tab tree per workspace, the nav bar, the sidebar and the content area.
@MainActor
final class BrowserWindowController: NSWindowController, NSWindowDelegate {
    let browser: Browser
    private(set) var trees: [UUID: TabTree] = [:]
    private var activeByWorkspace: [UUID: UUID] = [:]
    private(set) var workspaceID: UUID
    private var tabs: [UUID: Tab] = [:]
    private(set) var active: Tab?

    private struct SplitState {
        var first: UUID
        var second: UUID
        var focused: UUID
        var ratio: CGFloat
        var saved: SavedSplit {
            SavedSplit(firstTab: first, secondTab: second, focusedTab: focused, ratio: Double(ratio))
        }
    }
    private var splits: [UUID: SplitState] = [:]
    private var storedSplits: [UUID: SavedSplit] = [:]
    /// The split view setting as last applied, to notice it being switched off.
    private var splitViewShown = Browser.shared.settings.tabs.splitView
    private var iconMode = Browser.shared.settings.tabs.siteIcons
    private(set) var sidebarHidden: Bool
    private(set) var sidebarWidth: CGFloat
    private(set) var focusMode = false
    private var peeking = false
    private var navForcedVisible = false
    /// The page shown in angl's instant full screen (content.fullscreen), and what to put back.
    var pageFullscreen: PageFullscreenState?

    /// A link open over its page. Its tab is `active` but has no row in the tree until it is kept.
    private(set) var peek: PeekView?
    /// The tab the sidebar marks and tab-to-tab commands start from: the peek's page, else the active one.
    var shownNode: TabNode? { peek?.under ?? active?.node }
    /// Tabs in the order they were shown, latest last.
    private var shownOrder: [UUID] = []
    private lazy var switcher = TabSwitcher(owner: self)
    /// A small window for a link from another app: no sidebar, one strip with the way into a full window.
    private(set) var little = false
    private lazy var littleBar = LittleBar(owner: self)

    let root = RootView()
    private(set) var navBar: NavBar!
    private(set) var sidebar: SidebarView!
    let content = FlatView()
    private let splitDivider = SplitDivider()
    private let paneMarker = PaneOutline()
    private let progressLine = FlatView()
    private var blank: BlankView!
    private(set) var findBar: FindBar!
    private let permissionBar = PermissionBar()
    let agentBar = AgentBar()
    private let status = StatusOverlay()
    private let edge = EdgeTrigger()
    private let resizeHandle = ResizeHandle()
    private let contentFrame = ContentFrameView()
    private var sitePanel: SitePanel?
    private var notes: [NSObjectProtocol] = []
    private var peekTimer: Timer?

    private(set) var palette: PalettePanel!
    var paletteMode: Bool { browser.theme.window.address == .palette }
    var siteButtonRectOnScreen: NSRect { paletteMode ? sidebar.siteButtonRectOnScreen : navBar.siteButtonRectOnScreen }
    var style: Style { browser.style }
    var workspace: Workspace { browser.workspaces.workspace(workspaceID) ?? browser.workspaces.workspaces[0] }
    var tree: TabTree { treeFor(workspaceID) }
    var findVisible: Bool { !findBar.isHidden }

    /// `space`: where a window with nothing saved opens.
    init(browser: Browser, saved: SavedWindow?, space: UUID? = nil) {
        self.browser = browser
        let cfg = browser.workspaces
        workspaceID = (saved?.activeWorkspace ?? space).flatMap { cfg.workspace($0)?.id } ?? cfg.workspaces[0].id
        little = saved?.little ?? false
        sidebarHidden = saved?.sidebarHidden ?? (browser.theme.sidebar.mode == .hidden)
        sidebarWidth = Self.clampedSidebarWidth(CGFloat(saved?.sidebarWidth ?? browser.theme.metrics.sidebarWidth))

        let window = AnglWindow(contentRect: NSRect(x: 0, y: 0, width: 1280, height: 820),
                                styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                                backing: .buffered, defer: false)
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isMovableByWindowBackground = false
        window.minSize = NSSize(width: 480, height: 320)
        window.tabbingMode = .disallowed
        window.isReleasedWhenClosed = false
        window.collectionBehavior.insert(.fullScreenPrimary)
        super.init(window: window)
        window.delegate = self
        window.contentView = root
        root.controller = self
        navBar = NavBar(owner: self)
        sidebar = SidebarView(owner: self)
        palette = PalettePanel(owner: self)
        blank = BlankView(owner: self)
        findBar = FindBar(owner: self)
        for v: NSView in [content, sidebar, navBar, findBar, permissionBar, agentBar, edge, resizeHandle, contentFrame] { root.addSubview(v) }
        if little { root.addSubview(littleBar) }
        content.addSubview(blank)
        content.addSubview(status)
        content.addSubview(progressLine)
        findBar.isHidden = true
        permissionBar.isHidden = true
        agentBar.owner = self
        edge.onEnter = { [weak self] in self?.schedulePeek(true) }
        edge.onExit = { [weak self] in self?.peekTimer?.invalidate() }
        sidebar.onExit = { [weak self] in self?.schedulePeek(false) }
        sidebar.onEnter = { [weak self] in self?.peekTimer?.invalidate() }
        resizeHandle.onDrag = { [weak self] dx in self?.resizeSidebar(by: dx) }
        splitDivider.onDrag = { [weak self] dx in self?.resizeSplit(by: dx) }

        if let saved {
            for t in saved.trees where cfg.workspace(t.workspaceID) != nil {
                trees[t.workspaceID] = t.makeTree()
                if let a = t.activeTab { activeByWorkspace[t.workspaceID] = a }
            }
            // The Space was deleted since: its tabs come back in the first one.
            for lost in saved.trees where cfg.workspace(lost.workspaceID) == nil {
                let t = lost.makeTree(), home = treeFor(cfg.workspaces[0].id)
                for n in t.pinned { home.pin(n) }
                for n in t.root.children { home.insert(n) }
            }
            for savedTree in saved.trees {
                if let s = savedTree.split { storedSplits[savedTree.workspaceID] = s }
                guard browser.settings.tabs.splitView,
                      let s = savedTree.split, let tr = trees[savedTree.workspaceID],
                      s.firstTab != s.secondTab, tr.node(s.firstTab) != nil, tr.node(s.secondTab) != nil else { continue }
                let focused = s.focusedTab == s.secondTab ? s.secondTab : s.firstTab
                splits[savedTree.workspaceID] = SplitState(first: s.firstTab, second: s.secondTab,
                                                             focused: focused, ratio: CGFloat(min(0.8, max(0.2, s.ratio))))
                activeByWorkspace[savedTree.workspaceID] = focused
            }

            if let f = saved.frame { window.setFrame(NSRectFromString(f), display: false) } else { window.center() }
        } else {
            window.center()
        }
        observe()
        applyStyle(reloadSidebar: false)
        showWorkspace(workspaceID)
    }

    required init?(coder: NSCoder) { fatalError() }

    private func observe() {
        let nc = NotificationCenter.default
        func on(_ name: Notification.Name, _ f: @escaping @MainActor (BrowserWindowController) -> Void) {
            notes.append(nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { if let self { f(self) } }
            })
        }
        on(.anglTheme) { $0.applyStyle(); $0.refreshPageThemes() }
        on(.anglTabAppearance) { w in
            w.updateSiteIconMode()
            w.navBar.update()
            w.sidebar.tabAppearanceChanged()
            w.updateWindowTitle()
        }
        on(.anglSettings) { w in
            // Turning split view off hides the unfocused pane: its idle clock starts now.
            let splitView = w.browser.settings.tabs.splitView
            if w.splitViewShown, !splitView { w.stampSplitPanes(in: w.workspaceID) }
            w.splitViewShown = splitView
            w.updateSiteIconMode()
            w.refreshContentPolicies()
            w.attachActive()
            w.sidebar.reload()
        }
        on(.anglUserCSS) { $0.refreshContentPolicies() }
        on(.anglSites) { w in w.active?.invalidatePolicy(); w.navBar.update() }
        on(.anglWorkspaces) { $0.workspacesChanged() }
        on(.anglDownloads) { w in
            w.sidebar.updateFooter()
            // Only attached pages (including either split pane) need live updates.
            for case let page as AnglWebView in w.content.subviews
            where page.isShown && page.url?.scheme == InternalPages.scheme && page.url?.host == "downloads" {
                page.evaluateJavaScript("window.anglEvent?.('downloads')")
            }
        }
        on(.anglBookmarks) { w in
            w.sidebar.reload()
            w.palette.bookmarksChanged()
            w.blank.bookmarksChanged()
            w.navBar.bookmarksChanged()
        }
        on(.anglPower) { w in
            for (_, t) in w.tabs { if let p = t.webView?.configuration.preferences { w.browser.web.applyRenderingRate(to: p) } }
        }
        on(.anglKeys) { w in
            w.navBar.applyStyle()
            w.refreshPageKeys()
        }
    }

    // MARK: Tabs

    func treeFor(_ ws: UUID) -> TabTree {
        if let t = trees[ws] { return t }
        let t = TabTree()
        trees[ws] = t
        return t
    }

    func tab(_ node: TabNode) -> Tab {
        if let t = tabs[node.id] { return t }
        let t = Tab(node: node, owner: self)
        tabs[node.id] = t
        return t
    }

    func liveTab(_ node: TabNode) -> Tab? { tabs[node.id] }

    func titleForTab(_ node: TabNode, live: Tab?) -> String {
        if let name = node.customTitle { return name }
        if !node.title.isEmpty { return browser.settings.tabs.tabTitle(node.title) }
        return live?.displayTitle ?? node.url.map(Omnibox.display) ?? "New Tab"
    }

    func workspaceID(of node: TabNode) -> UUID? {
        // Ordinary tabs already point to their Space's root. Pinned tabs have no parent.
        var root = node
        while let parent = root.parent { root = parent }
        return trees.first { $0.value.root === root || (root === node && $0.value.isPinned(node)) }?.key
    }

    func container(for node: TabNode) -> Container {
        let ws = workspaceID(of: node).flatMap { browser.workspaces.workspace($0) } ?? workspace
        return browser.container(for: node, in: ws)
    }

    /// New top-level tab at the end of the current workspace.
    @discardableResult
    func openTab(_ url: URL?, activate: Bool) -> Tab {
        if let url, let a = active, a.url == nil, !a.isLoaded {
            a.navigate(url)
            if activate {
                self.activate(a)
                if !navBar.typed { focusContent() }
            }
            return a
        }
        let node = TabNode.tab(url)
        tree.insert(node)
        let t = tab(node)
        if activate { self.activate(t) } else if url != nil { t.openedByClick = true; t.load() }
        sidebar.reloadIfStale()
        browser.markSessionDirty()
        return t
    }

    /// Cmd-T: start a new-tab palette without creating an uncommitted blank tab.
    func newTab() {
        if paletteMode { openAddressPalette(prefill: nil, newTab: true); return }
        if let a = active, a.url == nil, !a.isLoaded { focusURLField(); return }
        _ = openTab(nil, activate: true)
        focusURLField()
    }

    /// A tab opened from `parent` becomes its last child (window.open, Cmd-click, context menu).
    @discardableResult
    func openChild(of parent: Tab, url: URL?, configuration: WKWebViewConfiguration?, activate: Bool,
                   containerID: UUID? = nil) -> Tab {
        // A peek has no row to put children under: opening one in front keeps it as a tab first.
        if activate, peek?.tab === parent { keepPeek() }
        let node = TabNode.tab(url, containerID: containerID ?? parent.node.containerID)
        let parent = peek.map { $0.tab === parent ? tab($0.under) : parent } ?? parent
        let ws = workspaceID(of: parent.node) ?? workspaceID
        let t = treeFor(ws)
        if t.isPinned(parent.node) { t.insert(node) } else { t.insert(node, under: parent.node) }
        parent.node.collapsed = false
        let child = tab(node)
        if activate { child.opener = parent.node.id }
        if let configuration {
            child.makeWebView(configuration: configuration)
        } else if let url, !activate {
            child.openedByClick = true
            child.navigate(url)
        }
        if activate { self.activate(child) }
        sidebar.reloadIfStale()
        browser.markSessionDirty()
        return child
    }

    @discardableResult
    func openChild(of parent: Tab, url: URL, containerID: UUID) -> Tab {
        // Kept even when it is the Space's own: a chosen container also stops URL rules from moving the tab.
        openChild(of: parent, url: url, configuration: nil, activate: false, containerID: containerID)
    }

    func activate(_ t: Tab) {
        if let ws = workspaceID(of: t.node), ws != workspaceID { switchWorkspace(id: ws, activating: t); return }
        if let peek { if peek.tab === t { return } else { closePeek(attach: false) } }
        let previous = active
        if let previous, previous !== t { Passwords.shared.pageHidden(in: previous) }
        previous?.node.lastActive = Date()
        // Looking at another tab ends "back to where this came from", except for a page it opened itself.
        if let previous, previous !== t, t.opener != previous.node.id { previous.opener = nil }
        stampSplitPanes(in: workspaceID)
        if browser.settings.tabs.splitView, var split = splits[workspaceID], t.node.id != split.first, t.node.id != split.second {
            if split.focused == split.first { split.first = t.node.id } else { split.second = t.node.id }
            splits[workspaceID] = split
        }
        active = t
        activeByWorkspace[workspaceID] = t.node.id
        shownOrder.removeAll { $0 == t.node.id }
        shownOrder.append(t.node.id)
        if var split = splits[workspaceID], t.node.id == split.first || t.node.id == split.second {
            split.focused = t.node.id
            splits[workspaceID] = split
            storedSplits[workspaceID] = split.saved
        }
        t.node.lastActive = Date()
        var expanded = false
        var a = t.node.parent
        while let n = a { if n.collapsed { n.collapsed = false; expanded = true }; a = n.parent }
        if t.url != nil { t.load() }
        if let s = splits[workspaceID], let other = tree.node(s.focused == s.first ? s.second : s.first) {
            let otherTab = tab(other)
            if otherTab.url != nil { otherTab.load() }
        }
        // Before the page is shown, so that it is laid out once.
        if findVisible {
            if let wv = previous?.webView { findBar.clearHighlights(in: wv) }
            findBar.isHidden = true
            root.layoutPanes(animated: false)
        }
        attachActive()
        if previous !== t { switchPictureInPicture(from: previous, to: t) }
        if previous !== t, navBar.editing, !navBar.typed, let wv = t.webView { window?.makeFirstResponder(wv) }
        if expanded || splits[workspaceID] != nil { sidebar.reload() } else { sidebar.activeChanged(from: previous?.node) }
        sitePanel?.close()
        browser.markSessionDirty()
    }

    func split(with node: TabNode) {
        keepPeek()
        guard browser.settings.tabs.splitView, node.id != active?.node.id,
              workspaceID(of: node) == workspaceID, let active else { return }
        stampSplitPanes(in: workspaceID)
        let split = SplitState(first: active.node.id, second: node.id, focused: active.node.id, ratio: 0.5)
        splits[workspaceID] = split
        storedSplits[workspaceID] = split.saved
        tab(node).load()
        attachActive()
        sidebar.reload()
        browser.markSessionDirty()
    }

    func toggleSplitChooser() {
        guard browser.settings.tabs.splitView else { return }
        if splits[workspaceID] != nil { exitSplit() } else { palette.showTabChooser() }
    }

    func exitSplit() {
        guard browser.settings.tabs.splitView, splits[workspaceID] != nil else { return }
        stampSplitPanes(in: workspaceID)
        splits[workspaceID] = nil
        storedSplits[workspaceID] = nil
        attachActive()
        root.needsLayout = true
        sidebar.reload()
        browser.markSessionDirty()
    }

    func focusSplitPane(left: Bool) {
        guard browser.settings.tabs.splitView, let split = splits[workspaceID] else { return }
        let id = left ? split.first : split.second
        guard let node = tree.node(id) else { return }
        activate(tab(node))
    }

    /// Split panes are visible without being active; the memory saver's idle clock starts when they leave view.
    private func stampSplitPanes(in ws: UUID) {
        guard let s = splits[ws], let tr = trees[ws] else { return }
        let now = Date()
        for id in [s.first, s.second] { tr.node(id)?.lastActive = now }
    }

    var isSplit: Bool { browser.settings.tabs.splitView && splits[workspaceID] != nil }

    func webViewCreated(for t: Tab) {
        if t === active || isSplitMember(t.node) { attachActive() }
    }

    func isSplitMember(_ node: TabNode) -> Bool {
        guard browser.settings.tabs.splitView, !splits.isEmpty,
              let ws = workspaceID(of: node), let split = splits[ws] else { return false }
        return node.id == split.first || node.id == split.second
    }

    private func splitMembers(in ws: UUID) -> Set<UUID> {
        guard let split = splits[ws] else { return [] }
        return [split.first, split.second]
    }

    func resizeSplit(by delta: CGFloat) {
        guard var s = splits[workspaceID] else { return }
        s.ratio = min(0.8, max(0.2, s.ratio + delta / max(1, content.bounds.width)))
        splits[workspaceID] = s
        storedSplits[workspaceID] = s.saved
        root.needsLayout = true
        browser.markSessionDirty()
    }


    private func attachActive() {
        // The page in instant full screen is leaving the window (tab or Space switch).
        if let fs = pageFullscreen?.tab, fs !== active { endPageFullscreen(of: fs, tellPage: true) }
        let split = browser.settings.tabs.splitView ? splits[workspaceID] : nil
        let members = split.map { [$0.first, $0.second] } ?? shownNode.map { [$0.id] } ?? []
        peek?.attach()
        for (id, t) in tabs where t !== peek?.tab {
            guard members.contains(id), let wv = t.webView else { conceal(t.webView); continue }
            wv.autoresizingMask = []
            wv.onPaneFocus = { [weak self, weak t] in
                guard let self, let t, t !== self.active else { return }
                self.activate(t)
            }
        }
        blank.isHidden = active?.webView != nil
        splitDivider.isHidden = split == nil
        layoutContentPanes()
        // Hand the keyboard over unless something else (sidebar, find bar) holds it; a hidden docked field doesn't count.
        // Nor does the split's other pane: the keyboard follows the focused one.
        let holder = window?.firstResponder as? NSView
        let otherPane = holder.map { v in content.subviews.contains { $0 is AnglWebView && $0 !== active?.webView && v.isDescendant(of: $0) } } ?? false
        let free = window?.firstResponder === window || window?.firstResponder == nil || (blank.isHidden && blank.holdsKeyboard) || otherPane
        if free { if let wv = active?.webView { window?.makeFirstResponder(wv) } else { blank.takeKeyboard() } }
        sidebar.player.update()
        for t in tabs.values where t.isWaiting && isShown(t) { t.answerWaiting(true) }
        if let t = peek?.tab, t.isWaiting { t.answerWaiting(true) }
        // An already loaded tab won't emit a new navigation event on activation.
        if !paletteMode { navBar.update() }
        if little { littleBar.update() }
        updateWindowTitle()
    }

    /// A page behind others stays in the window, hidden: to the page it is as if it were gone, but WebKit holds up the
    /// whole app for as long as a busy page needs to come back into a window (up to 250 ms), and not for a hidden one.
    private func conceal(_ page: AnglWebView?) {
        guard let page else { return }
        guard page.superview === content else { page.removeFromSuperview(); return }
        guard !page.isHidden else { return }
        // Else AppKit hands the keyboard to whichever view comes next.
        if let holder = window?.firstResponder as? NSView, holder.isDescendant(of: page) { window?.makeFirstResponder(nil) }
        page.isHidden = true
    }

    /// Hidden on screen; VoiceOver, Mission Control and the Dock name the window after its page.
    private func updateWindowTitle() {
        let title = active.map { titleForTab($0.node, live: $0) } ?? "angl"
        guard window?.title != title else { return }
        window?.title = title
        // AppKit puts the window buttons back in its own place when it lays the title out.
        DispatchQueue.main.async { [weak self] in self?.placeWindowButtons() }
    }

    private func collapseSplit(containing ids: Set<UUID>, workspace ws: UUID) {
        guard let split = splits[ws], ids.contains(split.first) || ids.contains(split.second) else { return }
        if ws == workspaceID { closePeek(attach: false) }
        let survivorID = ids.contains(split.first) ? split.second : split.first
        stampSplitPanes(in: ws)
        splits[ws] = nil
        storedSplits[ws] = nil
        if ws == workspaceID, let survivor = tree.node(survivorID) {
            if let previous = active, previous !== tab(survivor) { Passwords.shared.pageHidden(in: previous) }
            active = tab(survivor)
            activeByWorkspace[ws] = survivorID
        }
        attachActive()
    }


    func focusContent() {
        if let wv = active?.webView { window?.makeFirstResponder(wv) }
        else if !paletteMode { focusURLField() }
        else { blank.takeKeyboard() }
    }

    /// `remember` false: it never showed a page (it became a download, or another app or Space took it), so
    /// there is nothing to reopen.
    func close(_ t: Tab, subtree: Bool, remember: Bool = true) {
        if peek?.tab === t { closePeek(remember: remember); return }
        close([t.node], subtree: subtree, remember: remember)
    }

    /// Closes tabs and folders of one Space together, so that what is shown next is outside all of them and
    /// nothing is loaded on the way. Without `subtree`, children stay and a folder only dissolves.
    /// `ask`: pages with unsaved work ask first and close themselves if the answer is to leave.
    func close(_ nodes: [TabNode], subtree: Bool, ask: Bool = false, remember: Bool = true, showing preferred: TabNode? = nil) {
        guard let ws = nodes.lazy.compactMap({ self.workspaceID(of: $0) }).first else { return }
        let tr = treeFor(ws)
        var tops = nodes.filter { n in workspaceID(of: n) == ws && !(subtree && nodes.contains { $0.isAncestor(of: n) }) }
        var gone = subtree ? tops.flatMap(\.subtree) : tops
        if ask {
            let asking = gone.compactMap { n in tabs[n.id].flatMap { $0.mayCloseNow() ? nil : $0 } }
            if let first = asking.first {
                // A page out of view may be suspended: it has to be shown to answer.
                // What it was already waiting to say goes unsaid: it is being closed.
                if !isShown(first) { first.answerWaiting(false); activate(first) }
                func asks(_ n: TabNode) -> Bool { n.subtree.contains { x in asking.contains { $0.node === x } } }
                if subtree {
                    // The rest closes around them: whole branches together, and the folders they are in stay.
                    let whole = gone.filter { n in !asks(n) && !gone.contains { $0 === n.parent && !asks($0) } }
                    let single = gone.filter { n in asks(n) && !n.isFolder && !asking.contains { $0.node === n } }
                    close(whole, subtree: true, remember: remember)
                    close(single, subtree: false, remember: remember)
                    return
                }
                gone.removeAll { n in asking.contains { $0.node === n } }
                tops = gone
            }
        }
        guard !gone.isEmpty else { return }
        let closing = Set(gone.map(\.id))
        endPeek(over: closing)
        let current = active.flatMap { closing.contains($0.node.id) ? $0 : nil }
        // Closing one split pane leaves the other pane as the active tab.
        let partner = splits[ws].flatMap { s in [s.first, s.second].first { !closing.contains($0) && closing.contains(s.first == $0 ? s.second : s.first) } }
        let next = current.flatMap { t in
            partner.flatMap(tr.node) ?? preferred
                ?? t.opener.flatMap(tr.node).flatMap { closing.contains($0.id) ? nil : $0 }
                ?? tr.successor(of: t.node, closing: closing)
        }
        collapseSplit(containing: closing, workspace: ws)
        for n in gone { tabs[n.id]?.captureState() }
        for n in tops {
            let parent = n.parent, pin = tr.pinned.firstIndex { $0 === n }
            if remember, n.isFolder ? subtree && n.subtree.contains(where: { $0.url != nil }) : (subtree ? n.subtree : [n]).contains(where: { $0.url != nil }) {
                var saved = SavedNode(n)
                if !subtree { saved.children = nil }
                browser.history?.addClosed(RecoveryRecord(
                    saved: saved, workspaceID: ws, parentID: parent === tr.root ? nil : parent?.id,
                    index: pin ?? parent?.children.firstIndex { $0 === n } ?? 0, reason: .closed, pinned: pin == nil ? nil : true))
            }
            for x in subtree ? tr.removeSubtree(n) : tr.remove(n) { tabs.removeValue(forKey: x.id)?.unload() }
        }
        // A small window is only there for its page (which may have turned into a download).
        if little, !hasPages { active = nil; window?.close(); return }
        if current != nil {
            if let next { activate(tab(next)) }
            else if paletteMode { active = nil; attachActive(); openAddressPalette(prefill: nil, newTab: true) }
            else { openTab(nil, activate: true); focusURLField() }
        }
        sidebar.reloadIfStale()
        browser.markSessionDirty()
    }

    /// ⌘W: the tabs picked in the sidebar, else the one in front.
    func closeActive(subtree: Bool) {
        let picked = peek == nil ? sidebar.pickedNodes : []
        if !picked.isEmpty {
            close(picked, subtree: subtree, ask: true)
        } else if let a = active {
            // A page with unsaved work asks first; its answer comes back as webViewDidClose.
            if peek != nil || !subtree {
                if !a.mayCloseNow() { closingWithWindow = a; return }
                close(a, subtree: false)
            } else { close([a.node], subtree: true, ask: true) }
        }
        closeWindowIfDone()
    }

    /// The tab ⌘W is waiting on (its page has a beforeunload handler to run).
    private weak var closingWithWindow: Tab?

    /// The page closed itself, on its own or as its answer to ⌘W.
    func pageClosed(_ t: Tab) {
        let asked = closingWithWindow === t
        closingWithWindow = nil
        close(t, subtree: false)
        if asked { closeWindowIfDone() }
    }

    private var hasPages: Bool { trees.values.contains { $0.allTabs.contains { $0.url != nil } } }

    private func closeWindowIfDone() {
        guard window?.isVisible == true else { return }
        // ⌘W with no page left in any Space (uncommitted blank tabs don't count): close the window.
        if browser.settings.tabs.closeWindowWithLastTab, !hasPages {
            window?.performClose(nil)
        }
    }

    @discardableResult
    func restore(_ record: RecoveryRecord) -> Bool {
        let ws = browser.workspaces.workspace(record.workspaceID)?.id ?? workspaceID
        let tr = treeFor(ws)
        // A snapshot in another window may have closed a copy of a tab we still have
        // in any Space. The live tab cache is shared across all trees in this window.
        var used = usedIDs
        var saved = record.saved
        saved.resolveIDCollisions(used: &used)
        let parent = record.parentID.flatMap { tr.node($0) }.flatMap { tr.isPinned($0) ? nil : $0 }
        let restored = saved.makeNode(into: tr, under: parent, at: record.pinned == true ? nil : record.index)
        if record.pinned == true { tr.pin(restored, at: record.index) }
        if let first = restored.subtree.first(where: { !$0.isFolder }) { activate(tab(first)) }
        sidebar.reloadIfStale()
        browser.markSessionDirty()
        return true
    }


    /// Recovers with ⇧⌘T like any closed tab.
    func closeDuplicates() {
        let gone = tree.duplicates(keeping: splitMembers(in: workspaceID).union([shownNode?.id].compactMap { $0 }))
        close(gone, subtree: false)
        let undo = Commands.chord("tab.reopen").map { " (\($0.label) reopens)" } ?? ""
        toast(gone.isEmpty ? "no duplicate tabs in this Space" : "closed \(gone.count) duplicate tab\(gone.count == 1 ? "" : "s")\(undo)",
              color: { $0.secondary })
    }

    func closeOthers(_ keep: TabNode) {
        close(tree.allTabs.filter { $0 !== keep && !tree.isPinned($0) }, subtree: false, ask: true, showing: keep)
    }

    /// Visible tabs in sidebar order (pinned, then tree).
    private var orderedTabs: [TabNode] {
        tree.allTabs
    }

    /// This Space's tabs, last shown first. One opened behind the page comes after every tab seen since launch.
    var recentTabs: [TabNode] { byRecency(tree.allTabs) }

    func byRecency(_ nodes: [TabNode]) -> [TabNode] {
        let order = Dictionary(uniqueKeysWithValues: shownOrder.enumerated().map { ($1, $0) })
        return nodes.sorted { a, b in
            let i = order[a.id] ?? -1, j = order[b.id] ?? -1
            return i != j ? i > j : a.lastActive > b.lastActive
        }
    }

    /// ⌃⇥ and ⇧⌃⇥ (tabs.controlTab).
    func controlTab(_ delta: Int) {
        if browser.settings.tabs.controlTab == .recent, switcher.step(delta) { return }
        selectTab(offset: delta)
    }

    func selectTab(offset: Int) {
        let all = orderedTabs
        guard !all.isEmpty else { return }
        let i = shownNode.flatMap { a in all.firstIndex { $0 === a } } ?? 0
        activate(tab(all[(i + offset + all.count) % all.count]))
    }

    func selectTab(index: Int) {
        let all = orderedTabs
        guard !all.isEmpty else { return }
        let i = index < 0 ? all.count - 1 : index
        if i < all.count { activate(tab(all[i])) }
    }

    func selectParent() {
        var p = shownNode?.parent
        while let n = p, n.isFolder { p = n.parent }
        if let p, p !== tree.root { activate(tab(p)) }
    }

    func selectFirstChild() {
        if let c = shownNode?.children.lazy.compactMap({ $0.subtree.first { !$0.isFolder } }).first { activate(tab(c)) }
    }

    func toggleAudio(_ tab: Tab, others: Bool) {
        if !others { tab.toggleMute(); return }
        for other in tabs.values where other !== tab && other.isPlaying && !other.muted {
            other.toggleMute()
        }
    }

    func togglePin(_ t: Tab) {
        if peek?.tab === t { keepPeek() }
        let tr = treeFor(workspaceID(of: t.node) ?? workspaceID)
        tr.isPinned(t.node) ? tr.unpin(t.node) : tr.pin(t.node)
        sidebar.reload()
        browser.markSessionDirty()
    }

    func duplicate(_ t: Tab) {
        if peek?.tab === t { keepPeek() }
        t.captureState()
        let node = TabNode(kind: .tab, title: t.node.title, url: t.url, containerID: t.node.containerID,
                           interactionState: t.node.interactionState)
        let tr = treeFor(workspaceID(of: t.node) ?? workspaceID)
        if tr.isPinned(t.node) { tr.insert(node) } else { tr.insert(node, after: t.node) }
        activate(tab(node))
    }

    func unloadOthers() {
        let visible = (isSplit ? splitMembers(in: workspaceID) : []).union([shownNode?.id].compactMap { $0 })
        for (id, t) in tabs where t !== active && t.isLoaded && !visible.contains(id) { t.unload() }
        sidebar.reload()
    }

    func unloadIdleTabs(before cutoff: Date) {
        var changed = false
        for (ws, tr) in trees {
            // Only the current Space's panes are on screen; a background Space's split ages normally.
            let visible = (browser.settings.tabs.splitView && ws == workspaceID ? splitMembers(in: ws) : [])
                .union([shownNode?.id].compactMap { $0 })
            for n in tr.allTabs where !tr.isPinned(n) && n.lastActive < cutoff {
                guard !visible.contains(n.id), let t = tabs[n.id], t.isLoaded,
                      t !== active, !t.protectsFromAutomaticRemoval else { continue }
                t.unload()
                changed = true
            }
        }
        if changed { sidebar.reload() }
    }
    func archiveIdleTabs(before cutoff: Date) {
        guard browser.downloads.active.isEmpty, let history = browser.history else { return }
        var archived = 0
        let candidates = trees.values.flatMap(\.allTabs).filter { $0.lastActive < cutoff }
        for node in candidates {
            guard let ws = workspaceID(of: node), let tr = trees[ws], !tr.isPinned(node),
                  !isSplitMember(node),
                  shownNode !== node, let url = node.url,
                  url.scheme != InternalPages.scheme, url.absoluteString != "about:blank",
                  tabs[node.id]?.protectsFromAutomaticRemoval != true else { continue }
            tabs[node.id]?.captureState()
            var saved = SavedNode(node)
            saved.children = nil
            let parent = node.parent
            let index = parent?.children.firstIndex { $0 === node } ?? 0
            let record = RecoveryRecord(saved: saved, workspaceID: ws,
                                        parentID: parent === tr.root ? nil : parent?.id,
                                        index: index, reason: .archived)
            do { try history.addRecovery(record) } catch { continue }
            _ = tr.remove(node)
            tabs.removeValue(forKey: node.id)?.unload()
            archived += 1
        }
        if archived > 0 {
            toast("archived \(archived) idle tab\(archived == 1 ? "" : "s") · type “a ” in the address field to find \(archived == 1 ? "it" : "them")",
                  color: { $0.secondary })
            sidebar.reload()
            browser.markSessionDirty()
        }
    }

    func unload(_ node: TabNode) {
        let ids = Set(node.subtree.filter { !$0.isFolder }.map(\.id))
        collapseSplit(containing: ids, workspace: workspaceID(of: node) ?? workspaceID)
        for n in node.subtree where !n.isFolder {
            if let t = tabs[n.id], t !== active { t.unload() }
        }
        sidebar.reload()
    }

    func load(_ node: TabNode) {
        for n in node.subtree where !n.isFolder && n.url != nil { tab(n).load() }
        sidebar.reload()
    }

    func group(_ nodes: [TabNode]) {
        guard let folder = tree.group(nodes, name: "Folder") else { return }
        sidebar.reload()
        sidebar.beginRename(folder)
        browser.markSessionDirty()
    }

    func ungroup(_ folder: TabNode) {
        tree.ungroup(folder)
        sidebar.reload()
        browser.markSessionDirty()
    }

    /// Imported tabs: one folder in the current workspace, unloaded.
    func openFolder(named name: String, tabs list: [(URL, String)]) {
        let folder = TabNode(kind: .folder, title: name, collapsed: true)
        tree.insert(folder)
        for (u, title) in list { tree.insert(TabNode.tab(u, title: title), under: folder) }
        sidebar.reload()
        browser.markSessionDirty()
    }

    /// Imported tabs for a Space, unloaded.
    func add(_ imported: TabTree, to ws: UUID) {
        let tr = treeFor(ws)
        for n in imported.pinned { tr.pin(n) }
        for n in imported.root.children { tr.insert(n) }
        sidebar.reload()
        browser.markSessionDirty()
    }

    /// Changing a container means a new web view: data stores are fixed at creation.
    func move(_ t: Tab, toContainer id: UUID?) {
        if peek?.tab === t { keepPeek() }
        let ws = workspaceID(of: t.node).flatMap { browser.workspaces.workspace($0) } ?? workspace
        let targetID = id ?? ws.containerID
        let newID: UUID? = id
        guard t.node.containerID != newID else { return }
        collapseSplit(containing: [t.node.id], workspace: ws.id)
        let url = t.url
        t.unload()
        t.node.containerID = newID
        t.node.interactionState = nil
        if let url { t.navigate(url) }
        if t === active { attachActive() }
        let name = browser.workspaces.container(targetID)?.name ?? "container"
        toast(id == nil ? "using Space default container (reloaded)" : "moved to \(name) (reloaded)", color: { $0.secondary })
        sidebar.reload()
        navBar.update()
        browser.markSessionDirty()
    }


    /// Move a subtree into another workspace (and so its container).
    func move(_ node: TabNode, toWorkspace ws: UUID) {
        guard let from = workspaceID(of: node), from != ws else { return }
        endPeek(over: Set(node.subtree.map(\.id)))
        let oldTree = treeFor(from)
        let wasActive = active.map { node === $0.node || node.isAncestor(of: $0.node) } ?? false
        let next = wasActive ? oldTree.successor(of: node, closingSubtree: true) : nil
        let moved = node.subtree.filter { !$0.isFolder }
        collapseSplit(containing: Set(moved.map(\.id)), workspace: from)
        let oldContainers = moved.map { container(for: $0).id }
        if oldTree.isPinned(node) { oldTree.unpin(node) }
        oldTree.removeSubtree(node)
        treeFor(ws).insert(node)
        for (n, old) in zip(moved, oldContainers) where container(for: n).id != old {
            if let t = tabs[n.id], t.isLoaded { let u = t.url; t.unload(); n.interactionState = nil; if let u { t.navigate(u) } }
        }
        if wasActive {
            active = nil
            if let next { activate(tab(next)) } else { openTab(nil, activate: true) }
        }
        sidebar.reload()
        browser.markSessionDirty()
    }

    // MARK: Peek

    /// Opens a link over the page it is on. Read it and close it, or keep it as a tab.
    func peek(_ url: URL, from t: Tab) {
        if peek?.tab === t { keepPeek() }
        guard peek == nil, t === active || isSplitMember(t.node), workspaceID(of: t.node) == workspaceID else { return }
        if t !== active { activate(t) }
        endPageFullscreen(of: nil, tellPage: true)
        if findVisible { hideFind() }
        sitePanel?.close()
        Passwords.shared.pageHidden(in: t)
        let node = TabNode.tab(url, containerID: t.node.containerID)
        let linked = tab(node)
        linked.opener = t.node.id
        let view = PeekView(tab: linked, under: t.node, onExpand: { [weak self] in self?.keepPeek() },
                            onClose: { [weak self] in if self?.peek?.tab.mayCloseNow() == true { self?.closePeek() } })
        view.applyStyle(style)
        peek = view
        active = linked
        content.addSubview(view, positioned: .above, relativeTo: nil)
        for v: NSView in [progressLine, status] { content.addSubview(v, positioned: .above, relativeTo: nil) }
        layoutContentPanes()
        linked.navigate(url)
        attachActive()
        view.appear()
        sidebar.updatePaletteHeader()
    }

    /// The peek becomes an ordinary tab: a child of the page it came from, in front.
    func keepPeek() {
        guard let view = peek else { return }
        let node = view.tab.node, under = view.under
        dropPeekView()
        active = tab(under)
        tree.isPinned(under) ? tree.insert(node) : tree.insert(node, under: under)
        under.collapsed = false
        tabs[node.id] = view.tab
        activate(view.tab)
        sidebar.reloadIfStale()
        browser.markSessionDirty()
    }

    /// Back to the page underneath; ⇧⌘T brings the link back as a tab. `attach` false: another tab is about to show.
    func closePeek(attach: Bool = true, remember: Bool = true) {
        guard let view = peek else { return }
        let t = view.tab
        t.captureState()
        if remember, t.url != nil {
            browser.history?.addClosed(RecoveryRecord(
                saved: SavedNode(t.node), workspaceID: workspaceID, parentID: tree.isPinned(view.under) ? nil : view.under.id,
                index: view.under.children.count, reason: .closed))
        }
        // Its page may still be deciding whether to close: nothing of it may come back through `active`.
        tabs[t.node.id] = nil
        t.unload()
        dropPeekView()
        active = tab(view.under)
        guard attach else { return }
        // Its page may have been unloaded, or have crashed, underneath.
        if view.under.url != nil { active?.load() }
        attachActive()
        sidebar.updatePaletteHeader()
        if little { littleBar.update() }
    }

    private func endPeek(over ids: Set<UUID>) {
        if let peek, ids.contains(peek.under.id) { closePeek(attach: false) }
    }

    private func dropPeekView() {
        peek?.removeFromSuperview()
        peek = nil
        if findVisible { findBar.isHidden = true; root.needsLayout = true }
    }

    // MARK: Between windows

    /// Hands a tab or folder to another window with its pages still running.
    /// `space`: into this one rather than the Space it is in. Returns the node as it is there, nil when it couldn't move.
    @discardableResult
    func move(_ node: TabNode, to other: BrowserWindowController, space: UUID? = nil) -> TabNode? {
        // A sheet (a page's question, printing) belongs to this window and its page.
        guard other !== self, window?.attachedSheet == nil, let ws = workspaceID(of: node) else { return nil }
        if peek != nil { closePeek() }
        let moved = node.subtree.filter { !$0.isFolder }
        let ids = Set(moved.map(\.id))
        if let fs = pageFullscreen?.tab, ids.contains(fs.node.id) { endPageFullscreen(of: fs, tellPage: true) }
        let tr = treeFor(ws)
        let front = moved.first { $0 === active?.node } ?? moved.first
        let wasActive = active.map { ids.contains($0.node.id) } ?? false
        let next = wasActive ? tr.successor(of: node, closingSubtree: true) : nil
        collapseSplit(containing: ids, workspace: ws)
        let jars = moved.map { container(for: $0).id }
        if tr.isPinned(node) { tr.unpin(node) }
        tr.removeSubtree(node)
        let home = other.treeFor(space ?? ws)
        let blank = other.active.flatMap { $0.url == nil && !$0.isLoaded ? $0 : nil }
        // A snapshot opened beside its original shares IDs: those copies start fresh in the other window.
        let clash = node.subtree.contains { other.holds($0.id) }
        var placed = node
        if clash {
            for n in moved { tabs.removeValue(forKey: n.id)?.unload() }
            var saved = SavedNode(node), used = other.usedIDs
            saved.resolveIDCollisions(used: &used)
            placed = saved.makeNode(into: home, under: nil)
        } else {
            home.insert(node)
            for n in moved {
                guard let t = tabs.removeValue(forKey: n.id) else { continue }
                dropQuestions(from: t)
                t.webView?.removeFromSuperview()
                t.opener = nil
                t.owner = other
                other.tabs[n.id] = t
            }
            // Another Space can mean another container, which a running page can't change to.
            for (n, jar) in zip(moved, jars) where other.container(for: n).id != jar {
                n.interactionState = nil
                guard let t = other.tabs[n.id], t.isLoaded else { continue }
                let url = t.url
                t.unload()
                n.interactionState = nil
                if let url { t.navigate(url) }
            }
        }
        // A tab that left can't stay in this window's player, and takes its sharing bar along.
        sidebar.player.update()
        if let shared = AgentShare.shared.tab { AgentShare.shared.changed(shared) }
        if wasActive {
            active = nil
            if let next { activate(tab(next)) }
        }
        if other.palette.isVisible { other.palette.closePalette() }
        if let show = clash ? placed.subtree.first(where: { !$0.isFolder }) : front { other.activate(other.tab(show)) }
        if let blank, blank !== other.active, let home = other.workspaceID(of: blank.node) {
            other.treeFor(home).remove(blank.node)
            other.tabs[blank.node.id] = nil
        }
        other.sidebar.reload()
        browser.markSessionDirty()
        if !hasPages { window?.close() }
        else if wasActive, active == nil { showWorkspace(workspaceID) }
        else { sidebar.reload() }
        // Last: an empty Space here may have opened its address field.
        other.window?.makeKeyAndOrderFront(nil)
        return placed
    }

    func moveToNewWindow(_ nodes: [TabNode]) {
        // Children go with their parent, so only the topmost of a selection move.
        let tops = nodes.filter { n in !nodes.contains { $0 !== n && $0.isAncestor(of: n) } }
        guard tops.contains(where: { $0.subtree.contains { $0.url != nil } }) else { return }
        let target = browser.emptyWindow(in: workspaceID)
        for n in tops { move(n, to: target) }
    }

    private var usedIDs: Set<UUID> {
        trees.values.reduce(into: Set(tabs.keys)) { ids, tree in
            ids.formUnion(tree.pinned.lazy.map(\.id))
            ids.formUnion(tree.root.subtree.lazy.map(\.id))
        }
    }
    private func holds(_ id: UUID) -> Bool { tabs[id] != nil || trees.values.contains { $0.node(id) != nil } }

    /// ⌘O in a small window: its pages go to the window links normally open in.
    func moveToMainWindow() {
        guard little else { return }
        if peek != nil { closePeek() }
        let current = active?.node
        let target = browser.mainWindow ?? browser.emptyWindow(in: workspaceID)
        for tr in trees.values {
            for n in tr.pinned + tr.root.children where n.subtree.contains(where: { $0.url != nil }) { move(n, to: target) }
        }
        if let current, let t = target.liveTab(current) { target.activate(t) }
        target.window?.makeKeyAndOrderFront(nil)
    }

    // MARK: Names

    /// In the row when it is on screen, else in a sheet. An empty name goes back to the page's title.
    func rename(_ node: TabNode) {
        if !node.isFolder, peek != nil { keepPeek() }
        if !sidebar.isHidden, sidebar.beginRename(node) { return }
        guard let window else { return }
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 300, height: 22))
        let shown = titleForTab(node, live: liveTab(node))
        field.stringValue = shown
        field.placeholderString = node.title
        let alert = NSAlert()
        alert.messageText = "Rename Tab"
        alert.accessoryView = field
        alert.addButton(withTitle: "Rename")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        alert.beginSheetModal(for: window) { [weak self] response in
            MainActor.assumeIsolated { if response == .alertFirstButtonReturn, field.stringValue != shown { self?.setName(field.stringValue, of: node) } }
        }
    }

    func setName(_ text: String, of node: TabNode) {
        let name = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if node.isFolder {
            if !name.isEmpty { node.title = name }
        } else {
            node.customTitle = name.isEmpty || name == browser.settings.tabs.tabTitle(node.title) ? nil : name
        }
        sidebar.reload()
        updateWindowTitle()
        browser.markSessionDirty()
    }

    // MARK: Workspaces

    func switchWorkspace(index: Int) {
        let all = browser.workspaces.workspaces
        if all.indices.contains(index) { switchWorkspace(id: all[index].id) }
    }

    func cycleWorkspace(by delta: Int) {
        let all = browser.workspaces.workspaces
        guard let i = all.firstIndex(where: { $0.id == workspaceID }) else { return }
        switchWorkspace(id: all[(i + delta + all.count) % all.count].id)
    }

    func switchWorkspace(id: UUID, activating t: Tab? = nil) {
        if id == workspaceID, t == nil { return }
        closePeek(attach: false)
        let previous = active
        if let previous {
            previous.node.lastActive = Date()
            Passwords.shared.pageHidden(in: previous)
        }
        stampSplitPanes(in: workspaceID)
        active = nil
        workspaceID = id
        showWorkspace(id, activating: t)
        // `active` was empty in between, so `activate` didn't see which tab went out of view.
        leavePictureInPicture(behind: previous)
    }

    private func showWorkspace(_ id: UUID, activating t: Tab? = nil) {
        let tr = treeFor(id)
        if let t {
            activate(t)
        } else if let aid = activeByWorkspace[id], let n = tr.node(aid), !n.isFolder {
            activate(tab(n))
        } else if let n = tr.allTabs.first {
            activate(tab(n))
        } else if paletteMode {
            active = nil
            attachActive()
            openAddressPalette(prefill: nil, newTab: true)
            sidebar.reload()
        } else {
            openTab(nil, activate: true)
        }
        browser.markSessionDirty()
    }

    func newWorkspace() {
        var cfg = browser.workspaces
        let palette = browser.theme.color.workspaces
        let color = palette.first { c in !cfg.workspaces.contains { $0.color == c } } ?? palette[cfg.workspaces.count % palette.count]
        let n = cfg.workspaces.count + 1
        let w = Workspace(name: "Space \(n)", color: color, containerID: workspace.containerID)
        cfg.workspaces.append(w)
        browser.setWorkspaces(cfg)
        switchWorkspace(id: w.id)
    }

    /// Its tabs move to the first Space that is left, in every window.
    func confirmDeleteWorkspace(_ id: UUID) {
        guard let window, let ws = browser.workspaces.workspace(id), browser.workspaces.workspaces.count > 1,
              let home = browser.workspaces.workspaces.first(where: { $0.id != id }) else { return }
        let count = browser.windows.reduce(0) { $0 + $1.treeFor(id).allTabs.count }
        guard count > 0 else { deleteWorkspace(id); return }
        let alert = NSAlert()
        alert.messageText = "Delete the Space “\(ws.name)”?"
        alert.informativeText = "Its \(count == 1 ? "tab moves" : "\(count) tabs move") to \(home.name)."
        alert.addButton(withTitle: "Delete")
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window) { [weak self] response in
            MainActor.assumeIsolated { if response == .alertFirstButtonReturn { self?.deleteWorkspace(id) } }
        }
    }

    func renameWorkspace(_ id: UUID) {
        guard let window, let ws = browser.workspaces.workspace(id) else { return }
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 22))
        field.stringValue = ws.name
        let alert = NSAlert()
        alert.messageText = "Rename Space"
        alert.accessoryView = field
        alert.addButton(withTitle: "Rename")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        alert.beginSheetModal(for: window) { [weak self] response in
            MainActor.assumeIsolated {
                let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
                guard response == .alertFirstButtonReturn, !name.isEmpty, let browser = self?.browser else { return }
                var cfg = browser.workspaces
                guard let i = cfg.workspaces.firstIndex(where: { $0.id == id }) else { return }
                cfg.workspaces[i].name = name
                browser.setWorkspaces(cfg)
            }
        }
    }

    func deleteWorkspace(_ id: UUID) {
        var cfg = browser.workspaces
        guard cfg.workspaces.count > 1 else { return }
        cfg.workspaces.removeAll { $0.id == id }
        browser.setWorkspaces(cfg)
    }

    private func workspacesChanged() {
        closePeek(attach: false)
        let cfg = browser.workspaces
        // Tabs of deleted workspaces move to the first workspace rather than vanish.
        for (id, tr) in trees where cfg.workspace(id) == nil {
            let target = treeFor(cfg.workspaces[0].id)
            for n in tr.pinned { target.pin(n) }
            for n in tr.root.children { target.insert(n) }
            trees[id] = nil
        }
        if cfg.workspace(workspaceID) == nil {
            active = nil
            workspaceID = cfg.workspaces[0].id
            showWorkspace(workspaceID)
        }
        // Tabs explicitly in a deleted container fall back to their Space's; container edits
        // (proxy, deletion) change which store a tab must use.
        let containerIDs = Set(cfg.containers.map(\.id))
        for tr in trees.values {
            for n in tr.allTabs where n.containerID.map({ !containerIDs.contains($0) }) ?? false { n.containerID = nil }
        }
        for (_, t) in tabs where t.isLoaded {
            if t.webView?.configuration.websiteDataStore !== browser.web.dataStore(for: t.container) {
                let u = t.url
                t.unload()
                if let u, t === active { t.navigate(u) }
            }
        }
        attachActive()
        sidebar.reload()
        navBar.update()
    }

    func workspaceClaiming(_ url: URL, from t: Tab) -> Workspace? {
        let current = workspaceID(of: t.node) ?? workspaceID
        guard browser.settings.tabs.routeByURL, t.node.containerID == nil else { return nil } // explicit container choice wins
        return browser.workspaces.workspace(claiming: url, current: current)
    }

    private var preconnected: (origin: URL, at: Date)?

    /// Opens the connection (DNS, TCP, TLS) to the origin the URL field would load, so Enter skips
    /// those round trips (~100–250 ms sooner to first paint on a cold origin). Only the origin is
    /// contacted, through a loaded tab on the destination's container (its proxy and cookies); URLs
    /// that another app or Space would take are left alone. SPI; skipped if absent.
    func preconnect(_ url: URL?, newTab: Bool) {
        guard let url, url.scheme == "http" || url.scheme == "https", url.host()?.isEmpty == false,
              var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return }
        parts.user = nil; parts.password = nil; parts.path = "/"; parts.query = nil; parts.fragment = nil
        guard let origin = parts.url else { return }
        if let p = preconnected, p.origin == origin, Date().timeIntervalSince(p.at) < 10 { return }
        if Engine.rule(for: url, in: browser.settings.engines.rules) != nil { return }
        let target: Container
        if !newTab, let a = active {
            if workspaceClaiming(url, from: a) != nil { return }
            target = a.container
        } else {
            if browser.settings.tabs.routeByURL, browser.workspaces.workspace(claiming: url, current: workspaceID) != nil { return }
            target = browser.workspaces.container(workspace.containerID) ?? browser.workspaces.containers[0]
        }
        let preconnect = NSSelectorFromString("_preconnectToServer:")
        let candidates = (active.map { [$0] } ?? []) + tabs.values
        guard let wv = candidates.first(where: { $0.webView != nil && $0.container.id == target.id })?.webView,
              wv.responds(to: preconnect) else { return }
        wv.perform(preconnect, with: origin)
        preconnected = (origin, Date())
    }

    /// A URL rule claimed a navigation: reopen it in that workspace (fresh, GET only).
    func reopen(_ url: URL, in ws: Workspace, from t: Tab) {
        let fresh = t.webView?.backForwardList.currentItem == nil
        let node = TabNode.tab(url)
        treeFor(ws.id).insert(node)
        let nt = tab(node)
        if fresh { close(t, subtree: false, remember: false) }
        switchWorkspace(id: ws.id, activating: nt)
        toast("opened in \(ws.name)", color: { $0.workspaceColor(ws.color) })
    }

    // MARK: Callbacks from tabs

    func tabChanged(_ t: Tab) {
        sidebar.reload(node: t.node)
        if t === peek?.tab { peek?.update() }
        if t === active { navBar.update(); updateWindowTitle(); if little { littleBar.update() } }
        AgentShare.shared.changed(t)
        if t === sidebar.player.tab { sidebar.player.update() }
    }

    /// Tabs with sound, the one looked at last first.
    var playingTabs: [Tab] { tabs.values.filter { $0.isPlaying && !$0.muted }.sorted { $0.node.lastActive > $1.node.lastActive } }

    /// A sound that starts out of view gets a player once it has lasted a moment; a chime doesn't.
    func playbackChanged(_ t: Tab) {
        if t === sidebar.player.tab || !t.isPlaying { sidebar.player.update(); return }
        guard !isShown(t) else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self, weak t] in
            if let self, let t, t.isPlaying { sidebar.player.update() }
        }
    }

    func progressChanged(_ t: Tab) {
        if t === active { navBar.updateProgress(); updateProgressLine() }
    }

    func navigationCommitted(in t: Tab) {
        guard t === active else { return }
        if !UserDefaults.standard.bool(forKey: "angl.hintSeen") { UserDefaults.standard.set(true, forKey: "angl.hintSeen") }
        attachActive()
        status.show(nil, from: t)
        if let p = t.policy, !p.javascript, t.url?.scheme != InternalPages.scheme {
            status.flash("JavaScript off", color: { $0.muted })
        }
    }

    func showHover(_ url: URL?, from t: Tab) {
        guard t === active else { return }
        status.show(url.map { Omnibox.display($0) }, from: t)
    }

    func askPermission(for t: Tab, text: String) async -> (allow: Bool, remember: Bool) {
        guard await t.shown() else { return (false, false) }
        let i = await permissionBar.ask(text, buttons: ["Allow once", "Allow", "Block"], from: t, owner: self)
        return (i == 0 || i == 1, i > 0)
    }
    func dropQuestions(from t: Tab) { permissionBar.drop(from: t) }

    func layoutStrips() { root.needsLayout = true }

    // MARK: Commands

    func focusURLField() {
        endPageFullscreen(of: nil, tellPage: true)
        if paletteMode { openAddressPalette(prefill: active?.url?.absoluteString, newTab: active == nil); return }
        if focusMode { navForcedVisible = true; root.needsLayout = true; root.layoutSubtreeIfNeeded() }
        navBar.focusField(prefill: nil)
    }

    func openPalette() {
        endPageFullscreen(of: nil, tellPage: true)
        if paletteMode { openAddressPalette(prefill: ">", newTab: false) }
        else {
            if focusMode { navForcedVisible = true; root.needsLayout = true; root.layoutSubtreeIfNeeded() }
            navBar.focusField(prefill: ">")
        }
    }

    func openAddressPalette(prefill: String?, newTab: Bool) {
        endPageFullscreen(of: nil, tellPage: true)
        // An empty tab has its own field: the keyboard goes there rather than to a panel over it.
        if dockedField, active?.webView == nil { blank.focusField(prefill: prefill); return }
        palette.show(prefill: prefill, newTab: newTab)
    }
    var dockedField: Bool { paletteMode && browser.theme.window.newTab == .field }
    func urlFieldEnded() {
        if navForcedVisible { navForcedVisible = false; root.needsLayout = true }
    }

    /// Navigate from the URL field / palette.
    func go(_ url: URL, disposition: NavBar.Disposition) {
        switch disposition {
        case .current:
            if let a = active { a.navigate(url); attachActive(); focusContent() } else { openTab(url, activate: true) }
        case .newTab:
            openTab(url, activate: true)
            focusContent()
        case .childTab:
            if let a = active, a.url != nil { openChild(of: a, url: url, configuration: nil, activate: true) } else { go(url, disposition: .current) }
        case .newWindow:
            browser.newWindow(open: url)
        }
    }

    func openInternal(_ url: URL) {
        if let n = tree.allTabs.first(where: { $0.url?.scheme == InternalPages.scheme && $0.url?.host() == url.host() }) {
            let t = tab(n)
            activate(t)
            if t.url != url { t.navigate(url) }
        } else if let a = active, a.url == nil, !a.isLoaded {
            a.navigate(url)
            activate(a)
        } else {
            openTab(url, activate: true)
        }
        window?.makeKeyAndOrderFront(nil)
    }

    func zoom(by delta: Double?) {
        guard let t = active, let wv = t.webView, let url = t.url else { return }
        let z = delta.map { min(3, max(0.3, (wv.pageZoom + $0) * 100).rounded() / 100) } ?? browser.settings.content.zoom
        wv.pageZoom = z
        if delta == nil { wv.magnification = 1 }
        browser.updateSite(url) { $0.zoom = abs(z - browser.settings.content.zoom) < 0.001 ? nil : z }
        toast("\(Int((z * 100).rounded()))%", color: { $0.secondary })
    }

    /// Change the current site's overrides and reload so the page picks them up.
    func changeSite(reload: Bool = true, _ change: (SitePolicy, inout SiteOverrides) -> Void) {
        guard let t = active, let url = t.url, url.scheme == "http" || url.scheme == "https" else {
            toast("no site settings for this page", color: { $0.muted })
            return
        }
        let p = browser.policy(for: url)
        browser.updateSite(url) { change(p, &$0) }
        let n = browser.policy(for: url)
        var bits: [String] = []
        if n.javascript != p.javascript { bits.append("JavaScript \(n.javascript ? "on" : "off")") }
        if n.square != p.square { bits.append("square \(n.square ? "on" : "off")") }
        if n.dark != p.dark { bits.append("dark \(n.dark.rawValue)") }
        if n.blocker != p.blocker { bits.append("blocker \(n.blocker ? "on" : "off")") }
        if n.blockRemoteFonts != p.blockRemoteFonts { bits.append("web fonts \(n.blockRemoteFonts ? "blocked" : "allowed")") }
        if !bits.isEmpty { toast(bits.joined(separator: " · "), color: { $0.secondary }) }
        if reload { t.reload(fromOrigin: false) } else { t.invalidatePolicy() }
        navBar.update()
    }

    func showSitePanel() {
        if let p = sitePanel, p.isVisible { p.close(); return }
        guard let t = active, ["http", "https"].contains(t.url?.scheme) else {
            toast("no site settings for this page", color: { $0.muted })
            return
        }
        let panel = SitePanel(owner: self, tab: t)
        panel.onClose = { [weak self, weak panel] in
            if self?.sitePanel === panel { self?.sitePanel = nil }
        }
        sitePanel = panel
        panel.show(below: siteButtonRectOnScreen)
    }

    func showFind() {
        guard let wv = active?.webView else { return }
        // Settings searches its own settings rather than the page's text.
        if let url = wv.url, url.scheme == InternalPages.scheme, url.host == "settings" {
            focusContent()
            wv.evaluateJavaScript("window.anglFocusSearch?.()")
            return
        }
        if focusMode { navForcedVisible = false }
        findBar.isHidden = false
        root.needsLayout = true
        findBar.focus()
    }

    /// ⌘E: the page's selection becomes the search, ready for ⌘G.
    func findSelection() {
        guard let wv = active?.webView else { return }
        wv.evaluateJavaScript("String(getSelection() ?? '')", in: nil, in: InjectedScripts.world) { [weak self] r in
            guard let self, let text = (try? r.get()) as? String,
                  !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            findBar.query = text
            toast("finding “\(text.prefix(40))” with \(Commands.chord("find.next")?.label ?? "Find Next")", color: { $0.secondary })
        }
    }

    func printActive() {
        guard let window, window.attachedSheet == nil, let page = active?.webView else { return }
        let operation = page.printOperation(with: .shared)
        operation.runModal(for: window, delegate: nil, didRun: nil, contextInfo: nil)
    }

    func hideFind() {
        if let wv = active?.webView { findBar.clearHighlights(in: wv) }
        findBar.isHidden = true
        root.needsLayout = true
        focusContent()
    }

    func findNext(backwards: Bool) {
        if findBar.query.isEmpty { showFind() } else { findBar.find(backwards: backwards) }
    }

    func bookmarkActive() {
        guard let t = active, let url = t.url else { return }
        var store = browser.bookmarks
        // ⌘D on a saved page edits its bookmark.
        if let saved = store.flattened().first(where: { $0.url == url.absoluteString }) {
            BookmarkMenu.edit(saved, self)
            return
        }
        store.add(Bookmark(title: t.displayTitle, url: url.absoluteString), toFolderNamed: "Bookmarks")
        browser.setBookmarks(store)
        toast("bookmarked", color: { $0.ok })
    }

    func toggleFavorite(_ node: TabNode) {
        guard browser.settings.tabs.favorites, let url = node.url?.absoluteString else { return }
        var store = browser.bookmarks
        let existing = store.flattened().first { $0.url == url }
        let favorite = !(existing?.favorite ?? false)
        if existing == nil {
            store.add(Bookmark(title: node.title, url: url, favorite: true), toFolderNamed: "Bookmarks")
        } else {
            store.setFavorite(favorite, url: url)
        }
        browser.setBookmarks(store)
    }

    func copyMarkdownLink() {
        guard let t = active, let url = t.url else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(Omnibox.markdownLink(title: t.displayTitle, url: CleanURL.clean(url)), forType: .string)
        toast("copied as a Markdown link", color: { $0.secondary })
    }

    /// Back or Forward's pages, nearest first, for a right-click or a held press on the button.
    func historyMenu(back: Bool) -> NSMenu? {
        guard let t = active, let list = t.webView?.backForwardList else { return nil }
        let pages = back ? list.backList.reversed() : list.forwardList
        guard !pages.isEmpty else { return nil }
        let menu = NSMenu()
        for page in pages.prefix(15) {
            let title = page.title.flatMap { $0.isEmpty ? nil : $0 } ?? Omnibox.display(page.url)
            let item = ClosureMenuItem(String(title.prefix(80))) { [weak self, weak t] in
                guard let self, let t else { return }
                if NSEvent.modifierFlags.contains(.command) { openChild(of: t, url: page.url, configuration: nil, activate: false) }
                else { t.webView?.go(to: page) }
            }
            item.image = style.siteIcon(for: page.url)
            item.toolTip = Omnibox.display(page.url)
            menu.addItem(item)
        }
        return menu
    }

    /// ⌘-click or middle-click on Back or Forward: that page behind this one.
    func openNeighbour(back: Bool) {
        guard let t = active, let list = t.webView?.backForwardList, let page = back ? list.backItem : list.forwardItem else { return }
        openChild(of: t, url: page.url, configuration: nil, activate: false)
    }

    /// Both address bar styles have the same three navigation buttons.
    static func wire(back: GlyphButton, forward: GlyphButton, to owner: @escaping () -> BrowserWindowController?) {
        for (button, isBack) in [(back, true), (forward, false)] {
            button.action = { _ = isBack ? owner()?.active?.webView?.goBack() : owner()?.active?.webView?.goForward() }
            button.heldMenu = { owner()?.historyMenu(back: isBack) }
            button.altAction = { owner()?.openNeighbour(back: isBack) }
        }
    }

    func copyCleanURL() {
        if let url = active?.url { copyLinks([url]) }
    }

    /// macOS's share menu, for the page without its tracking codes.
    func sharePage() {
        guard let url = active?.url, let view = window?.contentView else { return }
        let picker = NSSharingServicePicker(items: [CleanURL.clean(url)])
        let button = window.map { view.convert($0.convertFromScreen(siteButtonRectOnScreen), from: nil) } ?? .zero
        picker.show(relativeTo: button.isEmpty ? NSRect(x: view.bounds.midX, y: view.bounds.minY, width: 1, height: 1) : button, of: view, preferredEdge: .maxY)
    }

    /// Without tracking codes, one to a line.
    func copyLinks(_ urls: [URL]) {
        let clean = urls.map(CleanURL.clean)
        guard !clean.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(clean.map(\.absoluteString).joined(separator: "\n"), forType: .string)
        toast(clean.count == 1 ? "copied \(Omnibox.display(clean[0]))" : "copied \(clean.count) links", color: { $0.secondary })
    }

    func handoffActive(engine: Engine?) {
        guard let url = active?.url else { return }
        let last = UserDefaults.standard.string(forKey: "angl.lastEngine").flatMap(Engine.engine(id:))
        guard let e = engine ?? (last.flatMap { Handoff.appURL(for: $0) != nil ? $0 : nil }) ?? Handoff.installed.first else {
            toast("no other browser installed", color: { $0.muted })
            return
        }
        UserDefaults.standard.set(e.id, forKey: "angl.lastEngine")
        Task { @MainActor in
            if await Handoff.open(url, in: e) { toast("opened in \(e.name)", color: { $0.secondary }) }
        }
    }

    func focusSidebar() {
        if sidebarHidden { toggleSidebar() }
        sidebar.focusTree()
    }

    func toggleSidebar() {
        peekTimer?.invalidate()
        peekTimer = nil
        sidebarHidden.toggle()
        peeking = false
        sidebar.updatePaletteHeader()
        // Going away, it uncovers the page only once the page is laid out for that.
        leaving += 1
        if sidebarHidden, let page = shownPages.first, page.cover > 0 {
            let turn = leaving
            sidebarLeaves = true
            root.layoutPanes(animated: false)
            page.afterNextUpdate(limit: 0.15) { [weak self] in
                guard let self, leaving == turn else { return }
                sidebarLeaves = false
                root.layoutPanes(animated: false)
            }
        } else { sidebarLeaves = false }
        root.needsLayout = true
        browser.markSessionDirty()
    }

    func toggleFocusMode() {
        focusMode.toggle()
        navForcedVisible = false
        root.needsLayout = true
    }

    private func updateSiteIconMode() {
        guard iconMode != browser.settings.tabs.siteIcons else { return }
        iconMode = browser.settings.tabs.siteIcons
        if iconMode == .favicons { active?.loadFavicon() }
        if palette.isVisible { palette.applyStyle() }
    }

    func refreshContentPolicies() {
        for (_, t) in tabs where t.isLoaded {
            t.invalidatePolicy()
            t.webView?.isInspectable = browser.settings.developer.inspector
        }
        navBar.update()
    }

    func toast(_ text: String, color: @escaping StatusOverlay.Tint) {
        status.flash(text, color: color)
    }

    // MARK: Sidebar peek / resize

    private func schedulePeek(_ show: Bool) {
        guard sidebarHidden, !focusMode else { return }
        peekTimer?.invalidate()
        let delay = (show ? browser.theme.sidebar.peekDelayMs : browser.theme.sidebar.hideDelayMs) / 1000
        peekTimer = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.peeking != show else { return }
                // Still in use: a name being typed, a menu just closed, or a pointer that only slipped over the edge.
                if !show, self.sidebar.isInUse { self.schedulePeek(false); return }
                self.peeking = show
                // Reduce Motion: the sidebar appears and goes without sliding.
                guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { self.root.layoutPanes(animated: false); return }
                NSAnimationContext.runAnimationGroup { ctx in
                    ctx.duration = 0.12
                    ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                    self.root.layoutPanes(animated: true)
                } completionHandler: { [weak self] in
                    MainActor.assumeIsolated {
                        guard let self, self.sidebarHidden, !self.peeking else { return }
                        self.sidebar.isHidden = true
                    }
                }
            }
        }
    }

    private static func clampedSidebarWidth(_ width: CGFloat) -> CGFloat {
        min(360, max(140, width))
    }

    private func resizeSidebar(by dx: CGFloat) {
        sidebarWidth = Self.clampedSidebarWidth(sidebarWidth + dx)
        root.needsLayout = true
        browser.markSessionDirty()
    }


    // MARK: Layout

    /// The sidebar has been closed and stays in view until the page has taken its place.
    private var sidebarLeaves = false
    private var leaving = 0
    /// What the pinned sidebar covers of the page (`AnglWebView.cover`).
    private var pageCover: CGFloat = 0
    /// The pages on screen, left to right.
    private var shownPages: [AnglWebView] {
        let ids = browser.settings.tabs.splitView ? splits[workspaceID].map { [$0.first, $0.second] } : nil
        return (ids ?? shownNode.map { [$0.id] } ?? []).compactMap { tabs[$0]?.webView }
    }

    /// Puts a page in view. Beside the sidebar it reaches under it.
    private func place(_ page: AnglWebView?, _ r: NSRect, cover: CGFloat = 0) {
        // WebKit has it in a window of its own, and puts it back as it was.
        guard let page, !page.inNativeFullScreen else { return }
        page.fit(r, cover: cover)
        page.isHidden = false
        page.wasShown = true
        if page.superview !== content { content.addSubview(page, positioned: .below, relativeTo: status) }
    }

    private var refit: Timer?

    /// Once the window or sidebar has settled, the pages last looked at are laid out for it where they are, hidden.
    /// Else going back to one shows it at the old size first, and a page like YouTube takes 200 ms to catch up.
    private func refitHiddenPages() {
        guard !isSplit, pageFullscreen == nil else { return }
        func stale() -> [AnglWebView] {
            byRecency(tabs.values.map(\.node)).prefix(8).compactMap { tabs[$0.id]?.webView }
                .filter { $0.isHidden && $0.superview === content && !$0.fits(content.bounds, cover: pageCover) }
        }
        refit?.invalidate()
        refit = nil
        guard !stale().isEmpty else { return }
        refit = Timer.scheduledTimer(withTimeInterval: 0.4, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.isSplit, self.pageFullscreen == nil else { return }
                for page in stale() {
                    page.fit(self.content.bounds, cover: self.pageCover)
                    // youtube-resize.js
                    if InjectedScripts.isYouTube(page.url) { page.evaluateJavaScript("dispatchEvent(new Event('anglresize'))", in: nil, in: .page) { _ in } }
                }
            }
        }
    }

    /// The size a page gets when it is shown, so that one loading behind others needs no second layout.
    var pageSize: NSSize { content.bounds.size }

    private func layoutContentPanes() {
        if let peek {
            peek.frame = content.bounds
            peek.fullPage = pageFullscreen != nil
            peek.needsLayout = true
        }
        let shown = shownNode.flatMap { tabs[$0.id]?.webView }
        guard pageFullscreen == nil, browser.settings.tabs.splitView, let s = splits[workspaceID],
              let first = tree.node(s.first).flatMap({ tabs[$0.id]?.webView }),
              let second = tree.node(s.second).flatMap({ tabs[$0.id]?.webView }) else {
            place(shown, content.bounds, cover: pageCover)
            if pageFullscreen != nil { for wv in content.subviews where wv is AnglWebView && wv !== shown { wv.isHidden = true } }
            splitDivider.isHidden = true
            paneMarker.isHidden = true
            return
        }
        let dividerWidth: CGFloat = 5
        let leftWidth = ((content.bounds.width - dividerWidth) * s.ratio).rounded()
        let left = NSRect(x: 0, y: 0, width: leftWidth, height: content.bounds.height)
        let right = NSRect(x: leftWidth + dividerWidth, y: 0,
                           width: content.bounds.width - leftWidth - dividerWidth, height: content.bounds.height)
        place(first, left, cover: pageCover)
        place(second, right)
        splitDivider.frame = NSRect(x: leftWidth, y: 0, width: dividerWidth, height: content.bounds.height)
        splitDivider.fill = style.base; splitDivider.borderColor = style.border
        splitDivider.isHidden = false
        // A 1 pt accent outline around the focused pane.
        let focused = s.focused == s.first ? left : right
        paneMarker.fill = nil
        paneMarker.borderColor = style.accent
        paneMarker.edges = .all
        paneMarker.frame = focused
        paneMarker.isHidden = false
        if peek == nil, Array(content.subviews.suffix(2)) != [splitDivider, paneMarker] {
            for v: NSView in [splitDivider, paneMarker] { content.addSubview(v, positioned: .above, relativeTo: nil) }
        }
    }

    func layoutPanes(in bounds: NSRect, animated: Bool) {
        let fullScreen = window?.styleMask.contains(.fullScreen) ?? false
        // Instant page full screen: the page alone, below the notch when angl took the screen.
        let immersive = pageFullscreen != nil
        let topInset = pageFullscreen?.topInset ?? 0
        let navH: CGFloat = paletteMode || immersive ? 0 : ((focusMode && !navForcedVisible) ? 0 : style.navBar)
        let showSidebar = !focusMode && !immersive && (!sidebarHidden || peeking)
        let overlay = sidebarHidden && peeking
        func set(_ v: NSView, _ r: NSRect) { animated ? (v.animator().frame = r) : (v.frame = r) }

        navBar.isHidden = paletteMode || navH == 0
        navBar.leadingInset = fullScreen || navH == 0 ? 8 : 78
        set(navBar, NSRect(x: 0, y: 0, width: bounds.width, height: navH))

        // A small window's strip stands in for the sidebar header, or sits under the toolbar.
        let littleH: CGFloat = little && !immersive && !focusMode ? style.navBar : 0
        if little {
            littleBar.isHidden = littleH == 0
            littleBar.leadingInset = navH == 0 && !fullScreen ? 78 : 8
            littleBar.frame = NSRect(x: 0, y: navH, width: bounds.width, height: littleH)
        }

        let sideW = sidebarWidth
        let sideX: CGFloat = showSidebar || sidebarLeaves ? 0 : -sideW
        let sidebarY: CGFloat = paletteMode && !little ? 0 : navH + littleH
        // Keep the sidebar visible until the slide-out finishes.
        if showSidebar || !animated { sidebar.isHidden = !showSidebar && !sidebarLeaves }
        set(sidebar, NSRect(x: sideX, y: sidebarY, width: sideW, height: bounds.height - sidebarY))
        if !showSidebar { sidebar.preview?.cancel() }
        sidebar.paletteHeaderVisible = paletteMode
        resizeHandle.isHidden = !showSidebar || overlay
        resizeHandle.frame = NSRect(x: sideW - 3, y: sidebarY, width: 6, height: bounds.height - sidebarY)
        let catchW = CGFloat(browser.theme.sidebar.peekWidth)
        edge.isHidden = !(sidebarHidden && !focusMode && !immersive) || catchW <= 0
        edge.frame = NSRect(x: 0, y: sidebarY, width: catchW, height: bounds.height - sidebarY)

        let placement = browser.theme.window.outline
        let inset: CGFloat = placement == .content && !fullScreen && !focusMode && !immersive ? 6 : 0
        let contentX: CGFloat = (showSidebar && !overlay ? sideW : 0) + inset
        var y = navH + littleH + inset + topInset
        for bar in [agentBar, permissionBar, findBar!] as [NSView] where !bar.isHidden {
            bar.frame = NSRect(x: contentX, y: y, width: max(0, bounds.width - contentX - inset), height: 28)
            y += 28
        }
        // Not beside an outline, which clips the page to its frame.
        pageCover = showSidebar && !overlay && inset == 0 && placement != .content && AnglWebView.canCover ? sideW : 0
        set(content, NSRect(x: contentX, y: y, width: max(0, bounds.width - contentX - inset), height: max(0, bounds.height - y - inset)))
        blank.frame = content.bounds
        layoutContentPanes()
        refitHiddenPages()
        status.reposition(in: content.bounds)
        updateProgressLine()
        content.cornerRadius = inset > 0 ? style.radius : 0
        content.layer?.masksToBounds = inset > 0
        contentFrame.cornerRadius = style.radius
        contentFrame.frame = NSRect(x: contentX, y: navH + littleH + inset, width: max(0, bounds.width - contentX - inset),
                                    height: max(0, bounds.height - navH - littleH - 2 * inset))

        // Shown with whatever hosts them: the nav bar, or the sidebar header in palette mode.
        for b in windowButtons { b.isHidden = immersive || (!fullScreen && (paletteMode ? !showSidebar && littleH == 0 : navH == 0)) }
        placeWindowButtons()
        configureOutline(fullScreen: fullScreen)
    }

    private var windowButtons: [NSButton] {
        [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton].compactMap { window?.standardWindowButton($0) }
    }

    /// In the middle of the bar they are on.
    private func placeWindowButtons() {
        guard window?.styleMask.contains(.fullScreen) == false else { return }
        for b in windowButtons {
            guard let sv = b.superview else { continue }
            let y = max(0, sv.bounds.height - style.navBar / 2 - b.frame.height / 2)
            if b.frame.origin.y != y { b.setFrameOrigin(NSPoint(x: b.frame.origin.x, y: y)) }
        }
    }

    /// The palette-mode load indicator: 2 px along the top of the page.
    func updateProgressLine() {
        progressLine.isHidden = !paletteMode || active?.isLoading != true
        guard !progressLine.isHidden else { return }
        progressLine.frame = NSRect(x: 0, y: 0, width: content.bounds.width * max(0.05, active?.progress ?? 0), height: 2)
    }

    private func applyStyle(reloadSidebar: Bool = true) {
        let s = style
        window?.backgroundColor = s.base
        content.fill = s.base
        navBar.applyStyle()
        sidebar.applyStyle(reload: reloadSidebar)
        palette.applyStyle()
        findBar.applyStyle()
        permissionBar.applyStyle(s)
        agentBar.applyStyle(s)
        status.applyStyle(s)
        blank.applyStyle(s)
        peek?.applyStyle(s)
        if little { littleBar.applyStyle() }
        if let p = sitePanel {
            if p.isVisible { p.applyStyle() } else { sitePanel = nil }
        }
        // The address palette only belongs to palette mode; choosers work in either and restyles in place.
        if !paletteMode, palette.isVisible, !palette.showsChooser { palette.closePalette() }
        progressLine.fill = s.accent
        for (_, t) in tabs { t.webView?.underPageBackgroundColor = s.base }
        root.needsLayout = true
    }

    /// Open angl:// pages re-fetch angl://theme.css, so a theme or appearance change reaches them without a reload.
    private func refreshPageThemes() {
        for (_, t) in tabs where t.url?.scheme == InternalPages.scheme {
            t.webView?.evaluateJavaScript("window.anglEvent?.('theme')")
        }
    }

    private func refreshPageKeys() {
        for (_, t) in tabs where t.url?.scheme == InternalPages.scheme {
            t.webView?.evaluateJavaScript("window.anglEvent?.('keys')")
        }
    }

    private func configureOutline(fullScreen: Bool) {
        let theme = browser.theme.window
        let color: NSColor
        switch theme.outlineColor {
        case .accent: color = style.accent
        case .border: color = style.border
        case .container: color = active.map { style.workspaceColor(container(for: $0.node).color) } ?? style.workspaceColor(workspace.color)
        case .custom: color = Style.color(theme.outlineCustomColor)
        }
        let activeWindow = window?.isKeyWindow == true || palette.isKeyWindow
        let opacity = activeWindow ? theme.outlineOpacity : theme.outlineInactiveOpacity
        let scale = window?.backingScaleFactor ?? 1
        let width = max(1 / scale, CGFloat(theme.outlineWidth))
        contentFrame.isHidden = theme.outline != .content || fullScreen || focusMode || pageFullscreen != nil
        contentFrame.color = color.withAlphaComponent(CGFloat(opacity))
        contentFrame.lineWidth = width
        sidebar.updateOutline(color: color.withAlphaComponent(CGFloat(opacity)), width: width, visible: theme.outline == .seam && !fullScreen && !focusMode && pageFullscreen == nil)
    }
}

final class ContentFrameView: NSView {
    var color: NSColor = .clear { didSet { if color != oldValue { needsDisplay = true } } }
    var lineWidth: CGFloat = 1 { didSet { if lineWidth != oldValue { needsDisplay = true } } }
    var cornerRadius: CGFloat = 0 { didSet { if cornerRadius != oldValue { needsDisplay = true } } }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        wantsLayer = true
    }

    override var isFlipped: Bool { true }
    override var wantsUpdateLayer: Bool { true }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func updateLayer() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = nil
            layer?.cornerRadius = cornerRadius
            layer?.borderWidth = lineWidth
            layer?.borderColor = color.cgColor
        }
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}


extension BrowserWindowController {

    // MARK: Session

    func saved() -> SavedWindow {
        for (_, t) in tabs where t.isLoaded { t.captureState() }
        let order = browser.workspaces.workspaces.map(\.id)
        let saved = order.compactMap { id -> SavedTree? in
            guard let tr = trees[id], !tr.isEmpty else { return nil }
            return SavedTree(workspaceID: id, tree: tr, activeTab: activeByWorkspace[id], split: storedSplits[id])
        }
        return SavedWindow(frame: window.map { NSStringFromRect(pageFullscreen?.screen?.frame ?? $0.frame) }, activeWorkspace: workspaceID, trees: saved,
                           sidebarHidden: sidebarHidden, sidebarWidth: Double(sidebarWidth), little: little ? true : nil)
    }

    // MARK: NSWindowDelegate

    func windowDidResize(_ notification: Notification) { sidebar?.preview?.cancel(); browser.markSessionDirty() }
    func windowDidResignKey(_ notification: Notification) { sidebar?.preview?.cancel() }
    func windowDidMove(_ notification: Notification) { browser.markSessionDirty() }
    func windowDidEnterFullScreen(_ notification: Notification) { root.needsLayout = true }
    func windowDidExitFullScreen(_ notification: Notification) { root.needsLayout = true }

    func windowWillMiniaturize(_ notification: Notification) {
        if let active { Passwords.shared.pageHidden(in: active) }
    }

    func windowWillClose(_ notification: Notification) {
        sidebar?.preview?.cancel()
        endPageFullscreen(of: nil, tellPage: false)
        sitePanel?.close()
        navBar.closeSuggestions()
        closePeek(attach: false)
        browser.windowClosed(saved())
        for (_, t) in tabs { t.unload() }
        tabs.removeAll()
        notes.forEach(NotificationCenter.default.removeObserver)
        browser.unregister(self)
        // AppKit lays out a closing window, and its views run queued work, after this returns; they all
        // reach back here unowned. Outlive that, then take the views out so nothing calls again.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self.window?.contentView = nil }
    }
}

extension NSWindow {
    /// A press on angl's own title bar: drags, and a double-click does what System Settings says.
    func titleBarClicked(_ event: NSEvent) {
        guard event.clickCount == 2 else { performDrag(with: event); return }
        switch UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick") {
        case "Minimize": performMiniaturize(nil)
        case "None": break
        default: performZoom(nil)
        }
    }
}

/// The window: Esc falls through to angl after web content and fields had their chance.
final class AnglWindow: NSWindow {
    // Instant page full screen makes the window borderless, which otherwise can't take the keyboard.
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    /// The menu goes before the page. WebKit takes ⌃⇥ to move between a page's controls and never hands it back;
    /// tabs and windows open and close at once however busy the page is, as in Chrome. Settings records shortcuts itself.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let ours = event.keyCode == 48 && event.modifierFlags.contains(.control)
            || ((firstResponder as? AnglWebView).map { $0.url?.scheme != InternalPages.scheme } == true && Commands.isReserved(event))
        if ours, NSApp.mainMenu?.performKeyEquivalent(with: event) == true { return true }
        return super.performKeyEquivalent(with: event)
    }

    override func cancelOperation(_ sender: Any?) {
        guard let c = windowController as? BrowserWindowController else { return }
        if c.findVisible { c.hideFind() }
        else if let peek = c.peek { if peek.tab.mayCloseNow() { c.closePeek() } }
        else if c.active?.isLoading == true { c.active?.webView?.stopLoading() }
        else if c.focusMode { c.toggleFocusMode() }
    }

    /// ⌃⌘F while a page is in instant full screen leaves it rather than stacking a Space on top.
    override func toggleFullScreen(_ sender: Any?) {
        if let c = windowController as? BrowserWindowController, c.pageFullscreen != nil {
            c.endPageFullscreen(of: nil, tellPage: true)
            return
        }
        super.toggleFullScreen(sender)
    }
}

/// Root content view: flipped, lays the panes out by hand.
final class RootView: NSView {
    weak var controller: BrowserWindowController?
    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        controller?.layoutPanes(in: bounds, animated: false)
    }

    /// Reading order: chrome (nav bar, sidebar, bars) before page content, whatever the z-order.
    override func accessibilityChildren() -> [Any]? {
        guard let all = super.accessibilityChildren(), let page = controller?.content else { return super.accessibilityChildren() }
        let isPage = { (e: Any) in (e as? NSView)?.isDescendant(of: page) ?? false }
        return all.filter { !isPage($0) } + all.filter(isPage)
    }

    func layoutPanes(animated: Bool) {
        controller?.layoutPanes(in: bounds, animated: animated)
    }
}

/// Invisible strip at the window's left edge that peeks the hidden sidebar (`theme.sidebar.peekWidth`).
/// Hover-only: clicks fall through to the page underneath.
final class EdgeTrigger: NSView {
    var onEnter: (() -> Void)?
    var onExit: (() -> Void)?

    override func updateTrackingAreas() {
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func mouseEntered(with event: NSEvent) { onEnter?() }
    override func mouseExited(with event: NSEvent) { onExit?() }
}

/// Drag handle on the sidebar's right edge.
final class ResizeHandle: NSView {
    var onDrag: ((CGFloat) -> Void)?
    private var last: CGFloat = 0

    override func resetCursorRects() { addCursorRect(bounds, cursor: .resizeLeftRight) }
    override func mouseDown(with event: NSEvent) { last = event.locationInWindow.x }
    override func mouseDragged(with event: NSEvent) {
        let x = event.locationInWindow.x
        onDrag?(x - last)
        last = x
    }
}

/// Draggable divider between the two split panes: a centred hairline over the window background.
final class SplitDivider: FlatView {
    var onDrag: ((CGFloat) -> Void)?
    private var last: CGFloat = 0

    override var wantsUpdateLayer: Bool { false }

    override func draw(_ dirtyRect: NSRect) {
        if let fill { fill.setFill(); bounds.fill() }
        borderColor?.setFill()
        NSRect(x: (bounds.width / 2).rounded(.down), y: 0, width: 1, height: bounds.height).fill()
    }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .resizeLeftRight) }
    override func mouseDown(with event: NSEvent) { last = event.locationInWindow.x }
    override func mouseDragged(with event: NSEvent) {
        let x = event.locationInWindow.x
        onDrag?(x - last)
        last = x
    }
}

/// Outline drawn over the focused split pane; clicks pass through to the page.
final class PaneOutline: FlatView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
