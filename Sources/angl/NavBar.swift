import AnglCore
import AppKit
import CoreText

/// The 36 px bar: traffic-light gap, sidebar toggle, back/forward/reload, URL field (which is also
/// the command palette), new tab.
@MainActor
final class NavBar: FlatView, NSTextFieldDelegate {
    /// `newTab`: a new top-level tab (the palette opened by ⌘T).
    enum Disposition { case current, newTab, childTab, newWindow }

    unowned let owner: BrowserWindowController
    var leadingInset: CGFloat = 78 { didSet { if leadingInset != oldValue { needsLayout = true } } }

    private let sidebarButton = GlyphButton(size: 24)
    private let backButton = GlyphButton(size: 24)
    private let forwardButton = GlyphButton(size: 24)
    private let reloadButton = GlyphButton(size: 24)
    private let newTabButton = GlyphButton(size: 24)
    private let box = MaterialView()
    private let identity = AddressIcon()
    let field = URLTextField()
    private let siteButton = GlyphButton(size: 22)
    private let progressBar = FlatView()
    private let suggestions = SuggestionsPanel()
    private(set) var editing = false
    /// The user typed (or a prefill was given) since the field took focus.
    private(set) var typed = false

    init(owner: BrowserWindowController) {
        self.owner = owner
        super.init(frame: .zero)
        for b in [sidebarButton, backButton, forwardButton, reloadButton, newTabButton] {
            b.translatesAutoresizingMaskIntoConstraints = true
            addSubview(b)
        }
        siteButton.translatesAutoresizingMaskIntoConstraints = true
        addSubview(box)
        box.addSubview(identity)
        box.addSubview(field)
        box.addSubview(siteButton)
        box.addSubview(progressBar)
        sidebarButton.action = { [weak owner] in owner?.toggleSidebar() }
        BrowserWindowController.wire(back: backButton, forward: forwardButton) { [weak owner] in owner }
        reloadButton.action = { [weak owner] in
            guard let t = owner?.active else { return }
            if t.isLoading { t.webView?.stopLoading() } else { t.reload(fromOrigin: false) }
        }
        newTabButton.action = { [weak owner] in owner?.newTab() }
        siteButton.action = { [weak owner] in owner?.showSitePanel() }

        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.usesSingleLineMode = true
        field.cell?.isScrollable = true
        field.cell?.wraps = false
        field.lineBreakMode = .byTruncatingTail
        field.delegate = self
        field.placeholderString = "Search or enter address"
        field.onFocus = { [weak self] in if self?.editing == false { self?.beginEditing(prefill: nil) } }
        suggestions.anchor = { [weak self] in self?.boxRectOnScreen ?? .zero }
        suggestions.onPick = { [weak self] s, d in self?.run(s, d) }
        applyStyle()
    }

    required init?(coder: NSCoder) { fatalError() }

    func applyStyle() {
        let s = owner.style
        fill = s.base
        borderColor = s.border
        edges = .bottom
        for b in [sidebarButton, backButton, forwardButton, reloadButton, newTabButton, siteButton] {
            b.tint = s.secondary
            b.hoverFill = s.raised
            b.cornerRadius = s.smallRadius
        }
        backButton.toolTip = Commands.tip("Back", "nav.back")
        forwardButton.toolTip = Commands.tip("Forward", "nav.forward")
        newTabButton.toolTip = Commands.tip("New tab", "tab.new")
        siteButton.toolTip = Commands.tip("Site settings", "site.panel")
        let sidebarKey = Commands.sidebarShortcutLabel
        sidebarButton.toolTip = "Toggle sidebar" + (sidebarKey.isEmpty ? "" : " (\(sidebarKey))")
        siteButton.image = s.symbol("slider.horizontal.3", size: s.glyph - 3)
        sidebarButton.image = s.symbol("sidebar.left")
        backButton.image = s.symbol("chevron.left")
        forwardButton.image = s.symbol("chevron.right")
        newTabButton.image = s.symbol("plus")
        let glass = s.glass && !owner.paletteMode
        box.setMaterial(glass, tint: s.raised.withAlphaComponent(0.60), radius: s.radius)
        box.fill = glass ? nil : s.raised
        box.borderColor = glass ? nil : s.border
        box.edges = glass ? [] : .all
        box.cornerRadius = s.radius
        field.font = s.ui
        field.textColor = s.primary
        progressBar.fill = s.accent
        suggestions.style = s
        update()
    }

    override func layout() {
        super.layout()
        let h = bounds.height
        var x = leadingInset
        for b in [sidebarButton, backButton, forwardButton, reloadButton] {
            b.frame = NSRect(x: x, y: (h - 24) / 2, width: 24, height: 24)
            x += 26
        }
        x += 6
        newTabButton.frame = NSRect(x: bounds.width - 8 - 24, y: (h - 24) / 2, width: 24, height: 24)
        box.frame = NSRect(x: x, y: (h - 24) / 2, width: max(80, newTabButton.frame.minX - 8 - x), height: 24)
        identity.frame = NSRect(x: 7, y: 5, width: 14, height: 14)
        siteButton.frame = NSRect(x: box.bounds.width - 23, y: 1, width: 22, height: 22)
        let fh = ceil(field.intrinsicContentSize.height)
        field.frame = NSRect(x: 24, y: (24 - fh) / 2, width: siteButton.frame.minX - 28, height: fh)
        updateProgress()
    }

    override func mouseDown(with event: NSEvent) {
        window?.titleBarClicked(event)
    }

    var siteButtonRectOnScreen: NSRect {
        guard let w = window else { return .zero }
        return w.convertToScreen(siteButton.convert(siteButton.bounds, to: nil))
    }

    private var boxRectOnScreen: NSRect {
        guard let w = window else { return .zero }
        return w.convertToScreen(box.convert(box.bounds, to: nil))
    }

    // MARK: State

    func update() {
        if owner.paletteMode { owner.sidebar?.updatePaletteHeader(); return }
        let s = owner.style
        let t = owner.active
        backButton.isEnabled = t?.webView?.canGoBack ?? false
        forwardButton.isEnabled = t?.webView?.canGoForward ?? false
        reloadButton.image = s.symbol(t?.isLoading == true ? "xmark" : "arrow.clockwise")
        reloadButton.toolTip = t?.isLoading == true ? Commands.tip("Stop", "nav.stop") : Commands.tip("Reload", "nav.reload")
        reloadButton.isEnabled = t != nil
        identity.update(t, style: s)
        let web = t?.url?.scheme == "http" || t?.url?.scheme == "https"
        siteButton.isEnabled = web
        siteButton.tint = web && !owner.browser.policy(for: t?.url).javascript ? s.warn : s.secondary
        if !editing {
            showDisplayURL()
        } else if !typed, let url = t?.url {
            // Focused but untouched: follow navigation (e.g. a URL opened from another app).
            field.stringValue = url.absoluteString
            field.textColor = s.primary
            field.currentEditor()?.selectAll(nil)
        }
        updateProgress()
    }

    func updateProgress() {
        guard !owner.paletteMode else { return }
        guard let t = owner.active, t.isLoading else { progressBar.isHidden = true; return }
        progressBar.isHidden = false
        progressBar.frame = NSRect(x: 0, y: box.bounds.height - 2, width: box.bounds.width * max(0.05, t.progress), height: 2)
    }

    private func showDisplayURL() {
        let s = owner.style
        guard let url = owner.active?.url else { field.stringValue = ""; return }
        let text = url.scheme == InternalPages.scheme ? url.absoluteString : Omnibox.display(url)
        let a = NSMutableAttributedString(string: text, attributes: [.font: s.ui, .foregroundColor: s.secondary])
        if let host = url.host(), let r = text.range(of: host) {
            a.addAttribute(.foregroundColor, value: s.primary, range: NSRange(r, in: text))
        }
        if field.attributedStringValue != a { field.attributedStringValue = a }
    }

    // MARK: Editing

    func focusField(prefill: String?) {
        window?.makeFirstResponder(field)
        beginEditing(prefill: prefill)
    }

    private func beginEditing(prefill: String?) {
        editing = true
        typed = prefill != nil
        if let prefill {
            field.stringValue = prefill
            field.currentEditor()?.selectedRange = NSRange(location: prefill.count, length: 0)
            refreshSuggestions()
        } else {
            field.stringValue = owner.active?.url?.absoluteString ?? ""
            field.textColor = owner.style.primary
            field.currentEditor()?.selectAll(nil)
        }
    }

    func controlTextDidChange(_ obj: Notification) {
        editing = true
        typed = true
        refreshSuggestions()
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        editing = false
        typed = false
        closeSuggestions()
        showDisplayURL()
        owner.urlFieldEnded()
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.moveDown(_:)), #selector(NSResponder.moveUp(_:)):
            suggestions.move(selector == #selector(NSResponder.moveDown(_:)) ? 1 : -1)
            owner.preconnect(suggestions.selected?.preconnect, newTab: false)
            return true
        case #selector(NSResponder.moveRight(_:)):
            guard OmniboxEditing.takeIntoField(suggestions.keyed, field: field) else { return false }
            typed = true
            refreshSuggestions()
            return true
        case #selector(NSResponder.insertNewline(_:)), #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)):
            let flags = NSApp.currentEvent?.modifierFlags ?? []
            let d: Disposition = flags.contains(.shift) ? .newWindow : flags.contains(.command) ? .childTab : .current
            if let s = suggestions.selected { run(s, d) } else { commit(field.stringValue, d) }
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            if suggestions.isVisible { closeSuggestions() } else { endEditing() }
            return true
        default:
            return false
        }
    }

    private func endEditing() {
        window?.makeFirstResponder(nil)
        owner.focusContent()
    }

    private func commit(_ text: String, _ d: Disposition) {
        OmniboxEditing.commit(text, window: owner, disposition: d, close: endEditing)
    }

    private func run(_ s: Suggestion, _ d: Disposition) {
        OmniboxEditing.run(s, disposition: d, close: endEditing)
    }

    func closeSuggestions() { suggestions.hide() }

    /// Bookmark edits from a row's context menu show up in the open drop-down.
    func bookmarksChanged() { if suggestions.isVisible { refreshSuggestions() } }

    private func refreshSuggestions() {
        let items = Suggestions.compute(field.stringValue, window: owner)
        if items.isEmpty { suggestions.hide(); return }
        suggestions.show(items, below: boxRectOnScreen, parent: window)
        owner.preconnect(suggestions.selected?.preconnect, newTab: false)
    }
}

/// Shared by the address bar and the sidebar pill. Keep the container cue for isolated sessions.
final class AddressIcon: NSImageView {
    func update(_ tab: Tab?, style: Style) {
        let container = tab?.container
        let insecure = tab?.url.map(Omnibox.isInsecure) ?? false
        let name = container.map { $0.name + ($0.proxy.map { " · " + $0.label } ?? "") }
        let label = insecure ? "Not secure: others on the network can read or change this page" + (name.map { " · " + $0 } ?? "") : name
        if toolTip != label {
            toolTip = label
            setAccessibilityLabel(insecure ? label : label.map { "Container, " + $0 })
        }
        let next: NSImage?
        if insecure {
            next = style.symbol("lock.slash", tint: style.warn)
        } else if let container, container.id != Container.defaultID || container.proxy != nil || container.clearOnQuit {
            next = style.symbol("person.crop.circle", tint: style.workspaceColor(container.color))
        } else if let url = tab?.url {
            next = style.siteIcon(for: url, tab: tab)
        } else {
            next = style.symbol("magnifyingglass", tint: style.secondary)
        }
        if image !== next { image = next }
    }
}

/// Text field that reports when it gains focus (click or Cmd-L).
final class URLTextField: NSTextField {
    var onFocus: (() -> Void)?

    override func becomeFirstResponder() -> Bool {
        let ok = super.becomeFirstResponder()
        // Deferred so the field editor exists; skipped if focus already moved on (e.g. Return → page).
        if ok { DispatchQueue.main.async { [weak self] in if self?.currentEditor() != nil { self?.onFocus?() } } }
        return ok
    }
}

// MARK: - Suggestions

struct Suggestion {
    /// Let the diagonal handle overshoot the text baseline by just one Retina pixel.
    static let searchIconLift: CGFloat = 0.5

    enum Kind {
        case go, search, tab, history, bookmark, closed, archive, heading, command

        var glyph: String {
            switch self {
            case .go: "arrow.right"
            case .search: "magnifyingglass"
            case .tab: "square.on.square"
            case .history: "clock"
            case .bookmark: "bookmark"
            case .closed: "arrow.uturn.backward"
            case .archive: "archivebox"
            case .heading: "text.alignleft"
            case .command: "command"
            }
        }
    }
    var kind: Kind
    var title: String
    var detail: String
    var hint: String
    /// Right-click menu for the row (bookmarks).
    var menu: (@MainActor () -> NSMenu)? = nil
    /// Where the row navigates, when that is worth warming a connection to before it's picked:
    /// searches, visited pages and bookmarks, not arbitrary text that merely looks like a host.
    var preconnect: URL? = nil
    /// What → puts in the field to edit once ↑ ↓ picked the row: its address. Nil keeps → a caret move.
    var edit: URL? = nil
    var act: @MainActor (NavBar.Disposition) -> Void

    /// What VoiceOver reads for the row: title, address, kind, and a command's shortcut.
    var accessibilityLabel: String {
        let kindName = switch kind {
        case .go: "go to address"
        case .search: "search"
        case .tab: "open tab"
        case .history: "history"
        case .bookmark: "bookmark"
        case .closed: "closed tab"
        case .archive: "archived tab"
        case .heading: "heading " + hint
        case .command: "command"
        }
        let extra = switch kind {
        case .tab where !hint.isEmpty: "Space " + hint
        case .command, .archive, .closed: hint
        default: ""
        }
        return [title, detail, kindName, extra].filter { !$0.isEmpty }.joined(separator: ", ")
    }
}

@MainActor
enum Suggestions {
    /// The mixed list under a typed address or search.
    static let limit = 8
    /// A filter (`h `, `b `, `a `) lists this many; the list scrolls past `SuggestionList.visible`.
    static let filterLimit = 50

    /// `recents`: an empty field lists this window's recent tabs (the floating palette); else nothing.
    static func compute(_ text: String, window w: BrowserWindowController, recents: Bool = false,
                        parsed: OmniboxInput? = nil) -> [Suggestion] {
        let b = w.browser
        switch parsed ?? Omnibox.parse(text, settings: b.settings.search) {
        case .empty:
            return recents ? recentTabs(w) : []
        case .command(let q):
            return Commands.palette(q, window: w).map { e in
                Suggestion(kind: .command, title: e.title, detail: e.detail, hint: e.hint) { [weak w] _ in if let w { e.run(w) } }
            }
        case .filter(let scope, let q):
            let rows: [Suggestion] = switch scope {
            case .tabs: tabMatches(q, w).map { tab($0, $1, w) }
            case .history: (b.history?.query(q, limit: filterLimit, offset: 0) ?? []).map { history($0, w, warm: !q.isEmpty) }
            case .bookmarks: b.bookmarks.search(q, limit: filterLimit).compactMap { bookmark($0, w, warm: !q.isEmpty) }
            case .closed: (b.history?.recovery(reason: .closed, text: q, limit: filterLimit) ?? []).map { recovery($0, .closed, w) }
            case .archive: (b.history?.recovery(reason: .archived, text: q, limit: filterLimit) ?? []).map { recovery($0, .archived, w) }
            }
            // “t shirt” may be a search after all.
            let typed = text.trimmingCharacters(in: .whitespaces)
            guard !q.isEmpty, let url = Settings.searchURL(template: b.settings.search.engine, query: typed) else { return rows }
            return rows + [Suggestion(kind: .search, title: typed, detail: url.host() ?? "", hint: "", preconnect: url) { [weak w] d in w?.go(url, disposition: d) }]
        case .navigate(let url):
            let typed = text.trimmingCharacters(in: .whitespaces)
            let isAddress = Omnibox.urlIfAddress(typed) != nil
            var out = [Suggestion(kind: isAddress ? .go : .search, title: typed,
                                  detail: isAddress ? "" : url.host() ?? "", hint: "",
                                  preconnect: isAddress ? nil : url) { [weak w] d in w?.go(url, disposition: d) }]
            var seen: Set<String> = [url.absoluteString]
            // An open tab stands for its page: the same URL doesn't come back as a bookmark or history row.
            for (n, ws) in tabMatches(typed, w, limit: 3) {
                out.append(tab(n, ws, w))
                if let u = n.url { seen.insert(u.absoluteString) }
            }
            for bm in b.bookmarks.search(typed, limit: 3) where seen.insert(bm.url ?? "").inserted {
                if let s = bookmark(bm, w) { out.append(s) }
            }
            for h in b.history?.suggest(typed, limit: limit) ?? [] where seen.insert(h.url).inserted {
                out.append(history(h, w))
                if out.count >= limit { break }
            }
            // A typed address is warmed once history or bookmarks show its host is real.
            let site = { (u: URL?) in u?.host().map { $0.hasPrefix("www.") ? String($0.dropFirst(4)) : $0 } }
            if isAddress, let host = site(url), out.contains(where: { site($0.preconnect) == host }) { out[0].preconnect = url }
            return Array(out.prefix(limit))
        }
    }

    private static func tabMatches(_ q: String, _ w: BrowserWindowController, limit: Int = .max) -> [(TabNode, Workspace)] {
        let terms = q.lowercased().split(separator: " ").map(String.init)
        var out: [(TabNode, Workspace)] = []
        for ws in Browser.shared.workspaces.workspaces {
            guard let tr = w.trees[ws.id] else { continue }
            for n in tr.allTabs {
                guard n !== w.active?.node else { continue }
                if !terms.isEmpty {
                    let hay = ((n.customTitle ?? "") + " " + n.title + " " + (n.url?.absoluteString ?? "")).lowercased()
                    guard terms.allSatisfy({ hay.contains($0) }) else { continue }
                }
                out.append((n, ws))
                if out.count == limit { return out }
            }
        }
        return out
    }

    /// Empty field: this window's other tabs, most recently used first.
    private static func recentTabs(_ w: BrowserWindowController) -> [Suggestion] {
        let all = tabMatches("", w)
        let space = Dictionary(all.map { ($0.0.id, $0.1) }) { a, _ in a }
        return w.byRecency(all.map(\.0)).prefix(limit).compactMap { n in space[n.id].map { tab(n, $0, w) } }
    }

    private static func tab(_ n: TabNode, _ ws: Workspace, _ w: BrowserWindowController) -> Suggestion {
        let address = n.url.map(Omnibox.display) ?? ""
        let title = n.customTitle ?? (n.title.isEmpty ? (address.isEmpty ? "New Tab" : address) : w.browser.settings.tabs.tabTitle(n.title))
        return Suggestion(kind: .tab, title: title, detail: title == address ? "" : address,
                          hint: ws.id == w.workspaceID ? "" : ws.name, edit: n.url) { [weak w] _ in
            if let w { w.activate(w.tab(n)) }
        }
    }

    private static func history(_ h: HistoryItem, _ w: BrowserWindowController, warm: Bool = true) -> Suggestion {
        let url = URL(string: h.url)
        let address = url.map(Omnibox.display) ?? h.url
        let title = h.title.isEmpty || h.title == h.url ? address : h.title
        return Suggestion(kind: .history, title: title, detail: title == address ? "" : address, hint: "",
                          preconnect: warm ? url : nil, edit: url) { [weak w] d in
            if let url { w?.go(url, disposition: d) }
        }
    }

    private static func recovery(_ row: RecoverySummary, _ reason: RecoveryReason, _ w: BrowserWindowController) -> Suggestion {
        let url = row.url.isEmpty ? nil : URL(string: row.url)
        let address = url.map(Omnibox.display) ?? row.url
        return Suggestion(kind: reason == .closed ? .closed : .archive,
                          title: row.title.isEmpty ? (address.isEmpty ? "New Tab" : address) : row.title,
                          detail: row.title.isEmpty ? "" : address,
                          hint: row.createdAt.formatted(.relative(presentation: .numeric, unitsStyle: .narrow)),
                          edit: url) { [weak w] _ in
            guard let w, let record = w.browser.history?.recovery(id: row.id), w.restore(record) else {
                w?.toast("Couldn’t restore tab", color: { $0.warn })
                return
            }
            _ = w.browser.history?.deleteRecovery(id: row.id)
        }
    }

    private static func bookmark(_ bm: Bookmark, _ w: BrowserWindowController, warm: Bool = true) -> Suggestion? {
        guard let s = bm.url, let u = URL(string: s) else { return nil }
        return Suggestion(kind: .bookmark, title: bm.title, detail: Omnibox.display(u), hint: "",
                          menu: { [weak w] in w.map { BookmarkMenu.make(bm, $0) } ?? NSMenu() },
                          preconnect: warm ? u : nil, edit: u) { [weak w] d in w?.go(u, disposition: d) }
    }
}


@MainActor
enum OmniboxEditing {
    static func commit(_ text: String, window: BrowserWindowController, disposition: NavBar.Disposition,
                       close: () -> Void) {
        switch Omnibox.parse(text, settings: Browser.shared.settings.search) {
        case .navigate(let url):
            close()
            window.go(url, disposition: disposition)
        case .command(let query):
            if let entry = Commands.palette(query, window: window).first { close(); entry.run(window) }
        case .filter, .empty: break
        }
    }

    static func run(_ suggestion: Suggestion, disposition: NavBar.Disposition, close: () -> Void) {
        close()
        suggestion.act(disposition)
    }

    /// → on a row ↑ ↓ picked (Chrome's way): its address replaces the field's text with the caret at
    /// the end, to edit before ↩. The caller refreshes the rows for the new text. False: an ordinary →.
    static func takeIntoField(_ suggestion: Suggestion?, field: NSTextField) -> Bool {
        guard let text = suggestion?.edit?.absoluteString, text != field.stringValue, let editor = field.currentEditor() else { return false }
        field.stringValue = text
        editor.selectedRange = NSRange(location: (text as NSString).length, length: 0)
        editor.scrollRangeToVisible(editor.selectedRange)
        return true
    }
}

/// Borderless drop-down under the URL field. Never takes key focus; the field keeps typing.
@MainActor
final class SuggestionsPanel {
    var onPick: ((Suggestion, NavBar.Disposition) -> Void)?
    var anchor: (() -> NSRect)?
    var style: Style? {
        didSet {
            list.style = style
            list.needsDisplay = true
            if let p = panel, let s = style {
                applyPanelSurface(p, body: list, style: s)
                if isVisible, let rect = anchor?(), !rect.isEmpty {
                    let h = SuggestionList.height(for: items.count, embedded: false, rounded: s.radius > 0)
                    let gap: CGFloat = s.radius > 0 || s.glass ? 4 : -1
                    let nextFrame = NSRect(x: rect.minX, y: rect.minY - h - gap, width: rect.width, height: h)
                    if p.frame != nextFrame { p.setFrame(nextFrame, display: true); p.invalidateShadow() }
                }
            }
        }
    }
    private var panel: NSPanel?
    private let list = SuggestionList()

    var items: [Suggestion] { list.items }

    var isVisible: Bool { panel?.isVisible ?? false }
    var selected: Suggestion? { isVisible ? list.current : nil }
    /// The selected row, if ↑ ↓ chose it.
    var keyed: Suggestion? { isVisible && list.keyed ? list.current : nil }

    func show(_ items: [Suggestion], below rect: NSRect, parent: NSWindow?) {
        let wasVisible = isVisible
        let p = panel ?? makePanel()
        let h = SuggestionList.height(for: items.count, embedded: false, rounded: (style?.radius ?? 0) > 0)
        let gap: CGFloat = (style?.radius ?? 0) > 0 || (style?.glass ?? false) ? 4 : -1
        let nextFrame = NSRect(x: rect.minX, y: rect.minY - h - gap, width: rect.width, height: h)
        let resized = p.frame != nextFrame
        if resized { p.setFrame(nextFrame, display: false) }
        list.style = style
        list.items = items
        list.onPick = { [weak self] i in
            guard let self, self.items.indices.contains(i) else { return }
            let flags = NSApp.currentEvent?.modifierFlags ?? []
            self.onPick?(self.items[i], flags.contains(.command) ? .childTab : flags.contains(.shift) ? .newWindow : .current)
        }
        if resized { list.frame = p.contentView!.bounds }
        if p.parent == nil { parent?.addChildWindow(p, ordered: .above) }
        p.orderFront(nil)
        if !wasVisible || resized { p.invalidateShadow() }
    }

    func move(_ delta: Int) {
        guard isVisible else { return }
        list.move(delta)
    }

    func hide() {
        guard let p = panel else { return }
        p.parent?.removeChildWindow(p)
        p.orderOut(nil)
    }

    private func makePanel() -> NSPanel {
        let p = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        p.hasShadow = true
        p.level = .popUpMenu
        p.hidesOnDeactivate = true
        list.autoresizingMask = [.width, .height]
        p.contentView = list
        if let s = style { applyPanelSurface(p, body: list, style: s) }
        panel = p
        return p
    }
}

/// Rows drawn by hand: glyph, title, detail, hint. At most `visible` rows show; the rest scroll
/// (wheel, or following the selection). The list owns the selection, so the row under the mouse, the
/// row ↑ ↓ reach and the row Return picks are the same one.
final class SuggestionList: NSView {
    static let rowHeight: CGFloat = 28
    static let visible = 8
    /// Top and bottom padding when rounded: 4 pt + 1 pt pill dy = 5 pt, matching `fillRowPill`'s 5 pt horizontal inset.
    static let verticalPadding: CGFloat = 4
    /// True when hosted inside `PaletteView`, which owns the outer surface and border.
    var embedded = false
    var style: Style?
    var items: [Suggestion] = [] {
        didSet {
            top = 0; wheel = 0; selected = 0; keyed = false; needsDisplay = true
            // Rebuilt when an AX client next asks, not on every keystroke.
            if axRows != nil { axRows = nil; NSAccessibility.post(element: self, notification: .layoutChanged) }
        }
    }
    var selected = 0 {
        didSet {
            guard selected != oldValue else { return }
            let previousTop = top
            reveal()
            if top == previousTop {
                setNeedsDisplay(rowRect(oldValue))
                setNeedsDisplay(rowRect(selected))
            } else {
                needsDisplay = true
            }
            guard let axRows else { return }
            for (i, e) in axRows.enumerated() { e.setAccessibilitySelected(i == selected) }
            NSAccessibility.post(element: self, notification: .selectedChildrenChanged)
        }
    }
    var onPick: ((Int) -> Void)?
    var current: Suggestion? { items.indices.contains(selected) ? items[selected] : nil }
    /// ↑ ↓ chose the selection, rather than the list's default first row or the pointer.
    private(set) var keyed = false {
        didSet {
            if keyed != oldValue, items.indices.contains(selected) { setNeedsDisplay(rowRect(selected)) }
        }
    }
    /// The first row on screen.
    private var top = 0
    /// Scroll-wheel travel not yet worth a whole row.
    private var wheel: CGFloat = 0
    /// VoiceOver sees one element per row; kept here because AX doesn't retain them. Nil until asked for.
    private var axRows: [PressableElement]?

    private var padY: CGFloat { (style?.radius ?? 0) > 0 ? Self.verticalPadding : 0 }
    private var rowsTop: CGFloat { 1 + padY }

    /// The list's height for `count` rows: 0 when empty, otherwise visible rows plus chrome (1 pt divider
    /// when embedded, 2 pt top/bottom border when standalone) and symmetric rounded padding.
    static func height(for count: Int, embedded: Bool = false, rounded: Bool = true) -> CGFloat {
        guard count > 0 else { return 0 }
        let chrome: CGFloat = embedded ? 1 : 2
        let pad: CGFloat = rounded ? verticalPadding * 2 : 0
        return CGFloat(min(count, visible)) * rowHeight + chrome + pad
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        setAccessibilityElement(true)
        setAccessibilityRole(.list)
        setAccessibilityLabel("Suggestions")
    }
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// ↑ ↓ from the field, wrapping at the ends. VoiceOver stays in the field, so the row is read out.
    func move(_ delta: Int) {
        guard !items.isEmpty else { return }
        selected = (selected + delta + items.count) % items.count
        keyed = true
        if NSWorkspace.shared.isVoiceOverEnabled, let item = current {
            NSAccessibility.post(element: self, notification: .announcementRequested,
                                 userInfo: [.announcement: item.accessibilityLabel,
                                            .priority: NSAccessibilityPriorityLevel.high.rawValue])
        }
    }

    private func reveal() {
        if selected < top { top = selected } else if selected >= top + Self.visible { top = selected - Self.visible + 1 }
        layoutAccessibility()
    }

    private func rowRect(_ i: Int) -> NSRect {
        let insetX: CGFloat = embedded ? 0 : 1
        return NSRect(x: insetX, y: rowsTop + CGFloat(i - top) * Self.rowHeight,
                      width: bounds.width - insetX * 2, height: Self.rowHeight)
    }

    override func updateTrackingAreas() {
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseMoved, .activeAlways, .inVisibleRect], owner: self))
    }

    private func row(at p: NSPoint) -> Int {
        guard p.y >= rowsTop else { return -1 }
        return top + Int(floor((p.y - rowsTop) / Self.rowHeight))
    }

    override func mouseMoved(with event: NSEvent) {
        let r = row(at: convert(event.locationInWindow, from: nil))
        if items.indices.contains(r), r != selected { selected = r; keyed = false }
    }

    override func scrollWheel(with event: NSEvent) {
        guard items.count > Self.visible else { return }
        wheel += event.hasPreciseScrollingDeltas ? event.scrollingDeltaY : event.scrollingDeltaY * Self.rowHeight
        let steps = Int(wheel / Self.rowHeight)
        guard steps != 0 else { return }
        wheel -= CGFloat(steps) * Self.rowHeight
        top = min(max(0, top - steps), items.count - Self.visible)
        layoutAccessibility()
        needsDisplay = true
        mouseMoved(with: event)
    }

    override func mouseUp(with event: NSEvent) {
        let r = row(at: convert(event.locationInWindow, from: nil))
        if items.indices.contains(r) { onPick?(r) }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let r = row(at: convert(event.locationInWindow, from: nil))
        guard items.indices.contains(r), let make = items[r].menu else { return nil }
        selected = r
        return make()
    }

    override func accessibilityChildren() -> [Any]? {
        if let axRows { return axRows }
        let rows = items.enumerated().map { i, item in
            let e = PressableElement(.row, item.accessibilityLabel, in: self, selected: i == selected)
            e.press = { [weak self] in
                guard let self, self.items.indices.contains(i) else { return false }
                self.selected = i
                self.onPick?(i)
                return true
            }
            return e
        }
        axRows = rows
        layoutAccessibility()
        return rows
    }

    private func layoutAccessibility() {
        for (i, e) in (axRows ?? []).enumerated() { e.place(rowRect(i), in: self) }
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        layoutAccessibility()
    }

    /// Draws a single line truncated at `width` with its baseline pinned exactly to `baseline`
    /// so mixed fonts (UI title + mono URL + hint) sit at a uniform vertical height.
    private func drawBaselineLine(_ full: CTLine, attrs: [NSAttributedString.Key: Any],
                                  x: CGFloat, maxWidth: CGFloat, baseline: CGFloat, in cg: CGContext) {
        guard maxWidth > 0 else { return }
        let line: CTLine
        if CGFloat(CTLineGetTypographicBounds(full, nil, nil, nil)) > maxWidth {
            let token = CTLineCreateWithAttributedString(NSAttributedString(string: "…", attributes: attrs))
            guard let truncated = CTLineCreateTruncatedLine(full, Double(maxWidth), .end, token) else { return }
            line = truncated
        } else {
            line = full
        }
        cg.saveGState()
        cg.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        cg.textPosition = CGPoint(x: x, y: baseline)
        CTLineDraw(line, cg)
        cg.restoreGState()
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let s = style, let cg = NSGraphicsContext.current?.cgContext else { return }
        let scale = window?.backingScaleFactor ?? 2
        let rOuter = min(s.radius, min(bounds.width, bounds.height) / 2)
        if !embedded, !s.glass {
            s.raised.setFill()
            if rOuter > 0 { NSBezierPath(roundedRect: bounds, xRadius: rOuter, yRadius: rOuter).fill() } else { bounds.fill() }
        }
        if embedded {
            s.paletteDivider.setFill()
            NSRect(x: s.radius > 0 ? 8 : 0, y: 0, width: max(0, bounds.width - (s.radius > 0 ? 16 : 0)), height: 1).fill()
        }
        let mixed = items.first?.kind == .search || items.first?.kind == .go
        for i in items.indices.clamped(to: top..<(top + Self.visible)) {
            let r = rowRect(i), y = r.minY
            guard needsToDraw(r) else { continue }
            let item = items[i]
            if i == selected { s.drawSelectedRow(r, focused: keyed) }
            // A site keeps the same identity as in the sidebar. In a mixed list, its
            // trailing symbol still distinguishes a tab from a bookmark or a visit.
            let page = item.edit != nil || item.kind == .tab
            if page, let icon = s.siteIcon(for: item.edit) {
                if Browser.shared.settings.tabs.siteIcons == .favicons {
                    Tab.warmFavicon(for: item.edit) { [weak self] in self?.setNeedsDisplay(r) }
                }
                icon.draw(in: NSRect(x: r.minX + 11, y: r.midY - 8, width: 16, height: 16),
                          from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            } else if let icon = s.symbol(item.kind.glyph, tint: s.secondary) {
                let lift = item.kind == .search ? (Suggestion.searchIconLift * scale).rounded() / scale : 0
                icon.draw(in: NSRect(x: r.minX + 19 - icon.size.width / 2, y: r.midY - icon.size.height / 2 - lift,
                                     width: icon.size.width, height: icon.size.height))
            }
            // One shared baseline centred on the UI font's cap height keeps title, URL and hint level.
            let baseline = ((y + (r.height + s.ui.capHeight) / 2) * scale).rounded() / scale
            var right = r.maxX - 12
            if mixed && page, let mark = s.symbol(item.kind.glyph, size: s.glyph - 4, tint: s.secondary) {
                mark.draw(in: NSRect(x: right - 7 - mark.size.width / 2, y: r.midY - mark.size.height / 2,
                                     width: mark.size.width, height: mark.size.height))
                right -= 22
            } else if item.hint.isEmpty, r.width >= 240 {
                // Keep a stable text width as the Return target moves. Existing hints take priority.
                if i == selected, let key = s.symbol("return", size: 11, weight: .medium, tint: s.selectionCue) {
                    key.draw(in: NSRect(x: right - 7 - key.size.width / 2, y: r.midY - key.size.height / 2,
                                        width: key.size.width, height: key.size.height))
                }
                right -= 22
            }
            if !item.hint.isEmpty {
                let font = item.kind == .command ? s.monoSmall : s.uiSmall
                let hAttrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: s.secondary]
                let hLine = CTLineCreateWithAttributedString(NSAttributedString(string: item.hint, attributes: hAttrs))
                let hw = min(ceil(CGFloat(CTLineGetTypographicBounds(hLine, nil, nil, nil))), floor(r.width / 3))
                drawBaselineLine(hLine, attrs: hAttrs, x: right - hw, maxWidth: hw + 1, baseline: baseline, in: cg)
                right -= hw + 12
            }
            let textX = r.minX + 35
            let avail = right - textX
            let tAttrs: [NSAttributedString.Key: Any] = [.font: s.ui, .foregroundColor: s.primary]
            let tLine = CTLineCreateWithAttributedString(NSAttributedString(string: item.title, attributes: tAttrs))
            let naturalTitleW = ceil(CGFloat(CTLineGetTypographicBounds(tLine, nil, nil, nil)))
            let titleW = min(naturalTitleW, item.detail.isEmpty || avail < 120 ? avail : avail * 0.64)
            drawBaselineLine(tLine, attrs: tAttrs, x: textX, maxWidth: titleW, baseline: baseline, in: cg)
            if !item.detail.isEmpty, avail - titleW > 32 {
                let dAttrs: [NSAttributedString.Key: Any] = [.font: s.uiSmall, .foregroundColor: s.secondary]
                let dLine = CTLineCreateWithAttributedString(NSAttributedString(string: item.detail, attributes: dAttrs))
                let dx = textX + titleW + 10
                drawBaselineLine(dLine, attrs: dAttrs, x: dx, maxWidth: max(0, avail - titleW - 10), baseline: baseline, in: cg)
            }
        }
        // More rows than fit: a thumb on the right edge says where the view is.
        if items.count > Self.visible {
            let trackBottom = bounds.height - padY - (embedded ? 0 : 1)
            let track = max(0, trackBottom - rowsTop), n = CGFloat(items.count)
            s.border.setFill()
            NSRect(x: bounds.width - 4, y: rowsTop + track * CGFloat(top) / n, width: 2, height: track * CGFloat(Self.visible) / n).fill()
        }
        if !embedded, !s.glass {
            s.border.setStroke()
            let sr = max(0, rOuter - 0.5)
            let path = sr > 0
                ? NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: sr, yRadius: sr)
                : NSBezierPath(rect: bounds.insetBy(dx: 0.5, dy: 0.5))
            path.lineWidth = 1
            path.stroke()
        }
    }
}
