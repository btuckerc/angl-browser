import AnglCore
import AppKit

/// The address field and its suggestion rows: floated over a page by `PalettePanel`, or docked in an
/// empty tab by `BlankView`. One delegate, one suggestion pipeline, one key handler for both.
@MainActor
final class PaletteView: MaterialView, NSTextFieldDelegate {
    unowned let owner: BrowserWindowController
    let docked: Bool
    let field = URLTextField()
    private let list = SuggestionList()
    private let inputIcon = NSImageView()
    private var inputSymbol = Suggestion.Kind.search.glyph {
        didSet { if inputSymbol != oldValue { needsLayout = true } }
    }
    private var shortcuts: [(scope: OmniboxInput.Scope, button: GlyphButton, width: CGFloat)] = []
    private let divider = PassiveFlatView()
    private let commands = GlyphButton()
    private var commandsWidth: CGFloat = 0
    private var promptWidth: CGFloat = 0
    private let noMatches = NSTextField(labelWithString: "")
    private var showsShortcuts: Bool { !choosing && (docked || newTab) && field.stringValue.isEmpty }
    private var footerHeight: CGFloat { showsShortcuts ? 42 : (noMatches.isHidden ? 0 : 32) }
    private var choices: [Suggestion]?
    var choosing: Bool { choices != nil }
    /// Commits open a new tab (⌘T, an empty Space) rather than navigating the current one.
    var newTab = false
    /// The floating panel closes on a commit or Esc; a docked field clears instead.
    var onClose: () -> Void = {}
    /// The rows changed; the host refits to `height`, keeping the field where it is.
    var onResize: () -> Void = {}
    private var lastLayout: (height: CGFloat, footer: CGFloat, offersCommands: Bool) = (-1, 0, false)
    private var caret: PromptCaret?

    /// Height of the input row; the text is centred in it whether or not suggestions follow.
    static let fieldBand: CGFloat = 44
    var height: CGFloat {
        Self.fieldBand + 2 + footerHeight
            + SuggestionList.height(for: list.items.count, embedded: true, rounded: owner.style.radius > 0)
    }
    var editing: Bool { field.currentEditor() != nil }

    init(owner: BrowserWindowController, docked: Bool) {
        self.owner = owner
        self.docked = docked
        super.init(frame: .zero)
        edges = .all
        if docked { field.cell = PromptCell(textCell: "") }
        field.isEditable = true; field.isSelectable = true
        field.isBordered = false; field.drawsBackground = false; field.focusRingType = .none
        field.usesSingleLineMode = true; field.cell?.isScrollable = true; field.cell?.wraps = false
        field.placeholderString = "Search or enter address"; field.delegate = self
        field.setAccessibilityLabel("Address, search or command")
        list.embedded = true
        inputIcon.imageScaling = .scaleProportionallyDown
        addSubview(inputIcon); addSubview(field); addSubview(list)
        list.onPick = { [weak self] i in self?.commitSuggestion(i) }
        noMatches.isHidden = true
        noMatches.lineBreakMode = .byTruncatingTail
        addSubview(noMatches)
        addSubview(divider)
        commands.text = "Commands"
        commands.setAccessibilityLabel("Search commands")
        commands.action = { [weak self] in
            guard let self else { return }
            self.field.stringValue = ">"
            self.focus()
            self.refresh()
        }
        addSubview(commands)
        let scopes: [(OmniboxInput.Scope, String)] = [
            (.tabs, "Tabs"), (.bookmarks, "Bookmarks"), (.history, "History"), (.closed, "Closed"), (.archive, "Archive"),
        ]
        for (scope, name) in scopes {
            let button = GlyphButton()
            button.text = name
            button.alignsInlineSymbol = true
            button.action = { [weak self] in
                guard let self else { return }
                self.field.stringValue = scope.prefix(in: self.owner.browser.settings.search) + " "
                self.window?.makeFirstResponder(self.field)
                self.field.currentEditor()?.selectedRange = NSRange(location: self.field.stringValue.utf16.count, length: 0)
                self.refresh()
            }
            shortcuts.append((scope, button, 0))
            addSubview(button)
        }
        if docked {
            let caret = PromptCaret(view: self)
            self.caret = caret
            field.onFocus = { [weak self] in self?.focusChanged() }
        }
        applyStyle()
    }

    required init?(coder: NSCoder) { fatalError() }

    func load(prefill: String?, newTab: Bool) {
        choices = nil
        field.placeholderString = "Search or enter address"
        self.newTab = newTab; field.stringValue = prefill ?? ""; refresh()
    }

    func loadChooser(_ items: [Suggestion], prompt: String) {
        choices = items
        inputSymbol = items.first?.kind == .heading ? "text.alignleft" : "rectangle.split.2x1"
        newTab = false
        field.stringValue = ""
        field.placeholderString = prompt
        refresh()
    }

    func discardChoices() {
        choices = nil
        list.items = []
    }

    /// Keyboard into the field. A prefilled address is selected, so typing replaces it; a `>` prefill
    /// (⌘K) keeps the caret after it, so typing stays in command mode.
    func focus() {
        window?.makeFirstResponder(field)
        selectPrefill()
    }

    func selectPrefill() {
        guard let editor = field.currentEditor() else { return }
        if field.stringValue == ">" { editor.selectedRange = NSRange(location: 1, length: 0) } else { editor.selectAll(nil) }
    }

    func loadTabChooser() {
        let nodes = owner.tree.allTabs.compactMap { node -> Suggestion? in
            guard node.id != owner.active?.node.id else { return nil }
            let title = owner.titleForTab(node, live: owner.liveTab(node))
            let url = node.url.map(Omnibox.display) ?? ""
            return Suggestion(kind: .tab, title: title, detail: url, hint: "", edit: node.url) { [weak owner] _ in
                guard let owner, owner.tree.node(node.id) === node else { return }
                owner.split(with: node)
            }
        }
        loadChooser(nodes, prompt: "split with a tab in this Space")
    }

    /// After a commit: the panel goes away; the docked field empties and stays where it is.
    private func close() {
        if docked { field.stringValue = ""; refresh() } else { onClose() }
    }

    /// Flipped: a 1 pt border, the input band, then the suggestion rows, then the border.
    override func layout() {
        super.layout()
        let font = field.font ?? owner.style.monoLarge
        let fh = ceil(font.ascender - font.descender + font.leading) + 2
        let room = bounds.width - 46 - promptWidth - 10
        let showCommand = !choosing && field.stringValue.isEmpty && room >= 24
        commands.isHidden = !showCommand
        let buttonWidth = room >= commandsWidth ? commandsWidth : 24
        if showCommand {
            commands.centeredLabel = buttonWidth > 24
            commands.frame = NSRect(x: bounds.width - 10 - buttonWidth, y: 11, width: buttonWidth, height: 24)
        }
        let fieldWidth = bounds.width - 46 - (showCommand ? buttonWidth + 8 : 0)
        field.frame = NSRect(x: 34, y: 1 + ((Self.fieldBand - fh) / 2).rounded(), width: max(0, fieldWidth), height: fh)
        // Use the field's cap line and the suggestion rows' 16 pt icon column.
        let lift = inputSymbol == Suggestion.Kind.search.glyph ? Suggestion.searchIconLift : 0
        let centerY = field.frame.minY + field.firstBaselineOffsetFromTop - font.capHeight / 2 - lift
        inputIcon.frame = backingAlignedRect(NSRect(x: 12, y: centerY - 8, width: 16, height: 16), options: .alignAllEdgesNearest)
        list.frame = NSRect(x: 1, y: 1 + Self.fieldBand, width: bounds.width - 2,
                            height: max(0, bounds.height - Self.fieldBand - 2 - footerHeight))
        list.isHidden = list.items.isEmpty
        if !noMatches.isHidden {
            noMatches.frame = NSRect(x: 16, y: list.frame.maxY + 6, width: max(0, bounds.width - 32),
                                     height: ceil(noMatches.intrinsicContentSize.height))
        }
        // Keep every scope reachable when the window gets narrow.
        let show = showsShortcuts
        divider.isHidden = !show
        if show { divider.frame = NSRect(x: 10, y: list.frame.maxY, width: max(0, bounds.width - 20), height: 1) }
        let gap: CGFloat = 5
        let count = CGFloat(shortcuts.count)
        let available = max(0, bounds.width - 20 - (count - 1) * gap)
        let textWidth = shortcuts.reduce(0) { $0 + $1.width }
        let compact = available < textWidth
        let withIcons = available >= textWidth + GlyphButton.labelImageWidth * count
        var x: CGFloat = 10
        for (index, shortcut) in shortcuts.enumerated() {
            let (scope, button, width) = shortcut
            button.isHidden = !show
            guard show else { continue }
            let w = compact
                ? (available * CGFloat(index + 1) / count).rounded() - (available * CGFloat(index) / count).rounded()
                : width + (withIcons ? GlyphButton.labelImageWidth : 0)
            button.centeredLabel = !compact
            button.image = compact || withIcons ? owner.style.symbol(scope.symbol, size: 11) : nil
            button.frame = NSRect(x: x, y: list.frame.maxY + 8, width: w, height: 26)
            x += w + gap
        }
        caret?.update()
    }

    /// Bookmark edits from a row's context menu show up in the open list.
    func bookmarksChanged() { if !choosing { refresh() } }
    func controlTextDidChange(_ obj: Notification) { refresh() }
    func controlTextDidEndEditing(_ obj: Notification) { if docked { focusChanged() } }

    private func refresh() {
        list.style = owner.style
        // The floating palette also offers recent tabs before typing.
        noMatches.isHidden = true
        if let choices {
            let terms = field.stringValue.lowercased().split(whereSeparator: \.isWhitespace)
            list.items = terms.isEmpty ? choices : choices.filter { item in
                let text = (item.title + " " + (item.edit?.absoluteString ?? item.detail)).lowercased()
                return terms.allSatisfy { text.contains($0) }
            }
            if list.items.isEmpty {
                noMatches.stringValue = "No matches"
                noMatches.isHidden = false
            }
        } else {
            let input = Omnibox.parse(field.stringValue, settings: owner.browser.settings.search)
            list.items = docked && field.stringValue.isEmpty ? []
                : Suggestions.compute(field.stringValue, window: owner, recents: !docked, parsed: input)
            switch input {
            case .filter(let scope, _):
                inputSymbol = scope.symbol
                if list.items.isEmpty {
                    noMatches.stringValue = switch scope {
                    case .tabs: "No matching tabs"
                    case .bookmarks: "No matching bookmarks"
                    case .history: "No matching history"
                    case .closed: "No matching closed tabs"
                    case .archive: "No matching archived tabs"
                    }
                    noMatches.isHidden = false
                }
            case .command: inputSymbol = "command"
            default: inputSymbol = Suggestion.Kind.search.glyph
            }
        }
        updateFocusStyle()
        if showsShortcuts {
            for (scope, button, _) in shortcuts {
                button.toolTip = "Search \(button.text ?? "") (\(scope.prefix(in: owner.browser.settings.search)) then Space)"
            }
        }
        if !choosing { owner.preconnect(list.current?.preconnect, newTab: newTab) }
        // Suggestion rows redraw independently. Refit only if the surrounding controls change.
        let layout = (height, footerHeight, !choosing && field.stringValue.isEmpty)
        if lastLayout != layout {
            let resize = lastLayout.height != layout.0
            lastLayout = layout
            if resize { onResize() }
            needsLayout = true
        }
    }

    /// Defer until AppKit has removed the field editor on end-of-editing.
    private func focusChanged() {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.updateFocusStyle()
        }
        caret?.update()
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.moveDown(_:)), #selector(NSResponder.moveUp(_:)):
            list.move(selector == #selector(NSResponder.moveDown(_:)) ? 1 : -1)
            if !choosing, let s = list.current { owner.preconnect(s.preconnect, newTab: newTab) }
            return true
        case #selector(NSResponder.moveRight(_:)):
            guard !choosing, OmniboxEditing.takeIntoField(list.keyed ? list.current : nil, field: field) else { return false }
            refresh()
            return true
        case #selector(NSResponder.insertNewline(_:)), #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)):
            if let s = list.current {
                run(s, disposition())
            } else if !choosing {
                OmniboxEditing.commit(field.stringValue, window: owner, disposition: disposition(), close: close)
            }
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            // Docked there is nothing to dismiss: Esc clears, then lets go of the keyboard.
            if !docked { onClose() } else if field.stringValue.isEmpty { window?.makeFirstResponder(nil) } else { close() }
            return true
        default: return false
        }
    }

    /// ⇧ new window, ⌘ child tab, else this field's own target (new tab for ⌘T, current tab for ⌘L).
    private func disposition() -> NavBar.Disposition {
        let f = NSApp.currentEvent?.modifierFlags ?? []
        return f.contains(.shift) ? .newWindow : f.contains(.command) ? .childTab : newTab ? .newTab : .current
    }

    private func commitSuggestion(_ i: Int) {
        if list.items.indices.contains(i) {
            run(list.items[i], disposition())
        }
    }

    private func run(_ s: Suggestion, _ d: NavBar.Disposition) {
        OmniboxEditing.run(s, disposition: d, close: close)
    }

    private func updateFocusStyle() {
        let s = owner.style
        borderColor = s.glass ? nil : (docked && editing ? s.accent : s.border)
        let icon = s.symbol(inputSymbol, tint: !docked || editing ? s.accent : s.secondary)
        if inputIcon.image !== icon { inputIcon.image = icon }
    }

    func applyStyle() {
        let s = owner.style
        cornerRadius = s.radius
        // Floating palettes already have a material supplied by their panel.
        setMaterial(docked && owner.dockedField && s.glass, tint: s.raised.withAlphaComponent(0.60), radius: s.radius)
        fill = s.glass ? nil : s.raised
        edges = s.glass ? [] : .all
        field.font = docked && s.theme.window.caret == .block ? s.monoLarge : s.uiLarge
        field.textColor = s.primary
        let prompt = "Search or enter address" as NSString
        promptWidth = ceil(prompt.size(withAttributes: [.font: field.font ?? s.uiLarge]).width) + 6
        commandsWidth = ceil(("Commands" as NSString).size(withAttributes: [.font: s.uiSmall]).width) + 16 + GlyphButton.labelImageWidth
        commands.image = s.symbol("greaterthan", size: 10, weight: .semibold)
        commands.toolTip = Commands.chord("palette").map { "Search commands (\($0.label))" } ?? "Search commands"
        divider.fill = s.paletteDivider
        noMatches.font = s.uiSmall
        noMatches.textColor = s.secondary
        updateFocusStyle()
        let hover = s.primary.withAlphaComponent(0.125)
        for button in [commands] + shortcuts.map(\.button) {
            button.font = s.uiSmall
            button.tint = button === commands ? s.secondary : s.primary
            button.restingFill = s.rowHover
            button.hoverFill = hover
            button.cornerRadius = s.smallRadius
        }
        for index in shortcuts.indices {
            let button = shortcuts[index].button
            shortcuts[index].width = ceil(((button.text ?? "") as NSString).size(withAttributes: [.font: s.uiSmall]).width) + 16
        }
        (field.cell as? PromptCell)?.prompt = docked && owner.browser.theme.window.caret == .block ? s : nil
        caret?.color = s.accent
        focusChanged()
        // Restyle the rows in place: rebuilding them would put the selection Return acts on back at row 0.
        list.style = s; list.needsDisplay = true
        onResize(); needsLayout = true
    }
}

private extension OmniboxInput.Scope {
    var symbol: String {
        switch self {
        case .tabs: Suggestion.Kind.tab.glyph
        case .bookmarks: Suggestion.Kind.bookmark.glyph
        case .history: Suggestion.Kind.history.glyph
        case .closed: Suggestion.Kind.closed.glyph
        case .archive: Suggestion.Kind.archive.glyph
        }
    }
}

@MainActor
final class PalettePanel: NSPanel {
    unowned let owner: BrowserWindowController
    private let view: PaletteView

    init(owner: BrowserWindowController) {
        self.owner = owner
        view = PaletteView(owner: owner, docked: false)
        super.init(contentRect: .zero, styleMask: [.borderless], backing: .buffered, defer: true)
        hasShadow = true; level = .floating
        isReleasedWhenClosed = false
        applyPanelSurface(self, body: view, style: owner.style)
        view.onClose = { [weak self] in self?.closePalette() }
        view.onResize = { [weak self] in self?.fit() }
        NotificationCenter.default.addObserver(self, selector: #selector(windowResigned), name: NSWindow.didResignKeyNotification, object: self)
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    func show(prefill: String?, newTab: Bool) {
        view.load(prefill: prefill, newTab: newTab)
        present()
        view.selectPrefill()
    }

    func showTabChooser() {
        guard owner.browser.settings.tabs.splitView, owner.active != nil else { return }
        view.loadTabChooser()
        present()
    }

    func showHeadings(_ items: [Suggestion]) {
        view.loadChooser(items, prompt: "jump to a heading")
        present()
    }

    var showsChooser: Bool { isVisible && view.choosing }

    private func present() {
        guard let parent = owner.window else { return }
        let width = min(640, max(1, owner.content.bounds.width - 64))
        let height = view.height
        setContentSize(NSSize(width: width, height: height)); view.layoutSubtreeIfNeeded()
        let contentRect = owner.content.convert(owner.content.bounds, to: nil)
        let screenRect = parent.convertToScreen(contentRect)
        // Whole points: a fractional origin smears the 1 pt border on the top edge.
        setFrameOrigin(NSPoint(x: (screenRect.midX - width / 2).rounded(),
                               y: (screenRect.maxY - height - parent.frame.height * 0.18).rounded()))
        parent.addChildWindow(self, ordered: .above)
        makeKeyAndOrderFront(nil); makeFirstResponder(view.field)
        invalidateShadow()
    }

    /// Grow downward from a fixed top edge so the input row never moves while typing.
    private func fit() {
        guard isVisible else { return }
        let h = view.height
        guard abs(frame.height - h) > 0.5 else { return }
        setFrame(NSRect(x: frame.minX, y: frame.maxY - h, width: frame.width, height: h), display: true)
        invalidateShadow()
    }

    func closePalette() {
        parent?.removeChildWindow(self); orderOut(nil); view.discardChoices(); owner.focusContent()
    }
    @objc private func windowResigned() { if isVisible { closePalette() } }

    func bookmarksChanged() { if isVisible { view.bookmarksChanged() } }

    func applyStyle() {
        applyPanelSurface(self, body: view, style: owner.style)
        view.applyStyle()
    }
}

// MARK: - The docked field's caret

/// Hands the docked field its own field editor, so the system caret can be swapped for `PromptCaret`.
@MainActor
final class PromptCell: NSTextFieldCell {
    /// Set while the block caret is on; nil gives the window's shared editor and the system caret.
    var prompt: Style? { didSet { if prompt == nil { editor = nil } } }
    private var editor: PromptEditor?

    override func fieldEditor(for controlView: NSView) -> NSTextView? {
        guard prompt != nil else { return super.fieldEditor(for: controlView) }
        if let editor { return editor }
        let e = PromptEditor(usingTextLayoutManager: false) // TextKit 1: glyph positions and temporary attributes
        e.isFieldEditor = true
        editor = e
        return e
    }

    override func setUpFieldEditorAttributes(_ textObj: NSText) -> NSText {
        let t = super.setUpFieldEditorAttributes(textObj)
        if let e = t as? PromptEditor, let s = prompt {
            e.insertionPointColor = .clear
            // The system's accent selection block is the loudest thing on an empty page; a tint says it quietly.
            e.selectedTextAttributes = [.backgroundColor: s.primary.withAlphaComponent(0.12), .foregroundColor: s.primary]
        }
        return t
    }
}

/// A field editor that reports every caret move and hides the system insertion indicator.
final class PromptEditor: NSTextView {
    var onCaretMove: (() -> Void)?

    override var shouldDrawInsertionPoint: Bool { false }

    override func setSelectedRanges(_ ranges: [NSValue], affinity: NSSelectionAffinity, stillSelecting: Bool) {
        super.setSelectedRanges(ranges, affinity: affinity, stillSelecting: stillSelecting)
        onCaretMove?()
    }

    override func didChangeText() {
        super.didChangeText()
        onCaretMove?()
    }

    /// The insertion point's x and baseline in this view; nil while text is selected.
    var insertion: NSPoint? {
        let sel = selectedRange()
        guard sel.length == 0, let lm = layoutManager, let tc = textContainer else { return nil }
        lm.ensureLayout(for: tc)
        let o = textContainerOrigin
        let length = (string as NSString).length
        guard length > 0, lm.numberOfGlyphs > 0 else {
            let line = lm.extraLineFragmentRect
            let font = font ?? NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
            return NSPoint(x: o.x + line.minX + tc.lineFragmentPadding, y: o.y + line.minY + lm.defaultBaselineOffset(for: font))
        }
        let atEnd = sel.location >= length
        let g = lm.glyphIndexForCharacter(at: atEnd ? length - 1 : sel.location)
        let line = lm.lineFragmentRect(forGlyphAt: g, effectiveRange: nil)
        let at = lm.location(forGlyphAt: g)
        let x = atEnd ? lm.boundingRect(forGlyphRange: NSRange(location: g, length: 1), in: tc).maxX : line.minX + at.x
        return NSPoint(x: o.x + x, y: o.y + line.minY + at.y)
    }

    /// The character the block covers is drawn in `color` so it reads through the block; nil clears it.
    func invert(_ color: NSColor?) {
        guard let lm = layoutManager else { return }
        let length = (string as NSString).length
        lm.removeTemporaryAttribute(.foregroundColor, forCharacterRange: NSRange(location: 0, length: length))
        let i = selectedRange().location
        guard let color, selectedRange().length == 0, i < length else { return }
        lm.addTemporaryAttribute(.foregroundColor, value: color, forCharacterRange: NSRange(location: i, length: 1))
    }
}

/// The wordmark's ▮ as the docked field's caret: drawn behind the text at the insertion point,
/// blinking while the field has the keyboard, dim and still while it doesn't, gone over a selection.
@MainActor
final class PromptCaret: NSObject {
    private unowned let view: PaletteView
    private let block = FlatView()
    private var timer: Timer?
    private var lit = true
    /// Where an empty field's caret sat when it last had the keyboard, for the idle block.
    private var restingOrigin: NSPoint?
    var color: NSColor = .white { didSet { block.fill = color } }

    init(view: PaletteView) {
        self.view = view
        super.init()
        block.isHidden = true
        view.addSubview(block, positioned: .below, relativeTo: nil)
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(keyChanged), name: name, object: nil)
        }
    }

    @objc private func keyChanged(_ note: Notification) {
        if (note.object as? NSWindow) === view.window { update() }
    }

    private var enabled: Bool { (view.field.cell as? PromptCell)?.prompt != nil }
    private var editor: PromptEditor? { view.field.currentEditor() as? PromptEditor }

    /// Re-place and restart the blink: after a keystroke the caret is solid, as everywhere on the Mac.
    func update() {
        // The editor scrolls to the caret after the selection changes; place the block once it has.
        DispatchQueue.main.async { [weak self] in self?.place(restart: true) }
    }

    private func place(restart: Bool) {
        editor?.onCaretMove = { [weak self] in self?.update() }
        guard enabled, let font = view.field.font, let origin = origin() else {
            hide(); return
        }
        let glyph = Self.cell(font)
        let r = NSRect(x: origin.x + glyph.minX, y: origin.y + glyph.minY, width: glyph.width, height: glyph.height)
        block.frame = view.backingAlignedRect(r, options: .alignAllEdgesNearest)
        let live = editor != nil && view.window?.isKeyWindow == true
        block.alphaValue = live ? 1 : 0.5
        let blink = live && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if restart || !blink { lit = true }
        block.isHidden = !lit
        editor?.invert(live && lit ? view.owner.style.base : nil)
        timer?.invalidate(); timer = nil
        guard blink else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 0.53, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.lit.toggle()
                self.place(restart: false)
            }
        }
    }

    private func hide() {
        timer?.invalidate(); timer = nil
        block.isHidden = true
        editor?.invert(nil)
    }

    /// Insertion x and baseline in the palette view; the idle block sits only in an empty field.
    private func origin() -> NSPoint? {
        if let e = editor {
            guard let p = e.insertion else { return nil }
            let here = view.convert(p, from: e)
            if e.string.isEmpty { restingOrigin = here }
            // Scrolled out of the field's visible width: no block rather than one outside the frame.
            return view.field.frame.insetBy(dx: -2, dy: 0).contains(NSPoint(x: here.x, y: view.field.frame.midY)) ? here : nil
        }
        guard view.field.stringValue.isEmpty else { return nil }
        if let restingOrigin { return restingOrigin }
        let f = view.field, font = f.font ?? view.owner.style.monoLarge
        let text = f.cell?.drawingRect(forBounds: f.bounds) ?? f.bounds
        return view.convert(NSPoint(x: text.minX + 2, y: text.minY + ceil(font.ascender)), from: f)
    }

    /// One monospace cell around the baseline (flipped: up is negative), ascender to descender, like a
    /// terminal block: wide enough that the character under it reads through, inverted.
    private static func cell(_ font: NSFont) -> NSRect {
        let w = ("0" as NSString).size(withAttributes: [.font: font]).width
        return NSRect(x: 0, y: -ceil(font.ascender), width: ceil(w), height: ceil(font.ascender) + ceil(-font.descender))
    }
}

@MainActor
final class SidebarPaletteHeader: FlatView, NSGestureRecognizerDelegate {
    weak var owner: BrowserWindowController?
    private let back = GlyphButton(size: 24), forward = GlyphButton(size: 24), reload = GlyphButton(size: 24)
    private let hide = GlyphButton(size: 24)
    private let pill = FlatView(), identity = AddressIcon(), url = AddressLabel(labelWithString: ""), site = GlyphButton(size: 22)

    override init(frame: NSRect) {
        super.init(frame: frame)
        clipsToBounds = true
        for v in [back, forward, reload, hide, pill] { addSubview(v) }
        pill.addSubview(identity); pill.addSubview(url); pill.addSubview(site)
        BrowserWindowController.wire(back: back, forward: forward) { [weak self] in self?.owner }
        reload.action = { [weak self] in guard let t = self?.owner?.active else { return }; if t.isLoading { t.webView?.stopLoading() } else { t.reload(fromOrigin: false) } }
        hide.action = { [weak self] in self?.owner?.toggleSidebar() }
        site.action = { [weak self] in self?.owner?.showSitePanel() }
        url.press = { [weak self] in self?.openPalette() }
        let click = NSClickGestureRecognizer(target: self, action: #selector(openPalette))
        click.delegate = self
        pill.addGestureRecognizer(click)
    }
    /// The pill opens the palette, except over the site button, which must get its own click.
    func gestureRecognizer(_ g: NSGestureRecognizer, shouldAttemptToRecognizeWith event: NSEvent) -> Bool {
        !site.bounds.contains(site.convert(event.locationInWindow, from: nil))
    }
    required init?(coder: NSCoder) { fatalError() }
    var siteButtonRectOnScreen: NSRect {
        guard let w = window else { return .zero }; return w.convertToScreen(site.convert(site.bounds, to: nil))
    }
    func applyStyle() {
        guard let o = owner else { return }
        for b in [back, forward, reload, hide, site] {
            b.tint = o.style.secondary; b.hoverFill = o.style.rowHover; b.cornerRadius = o.style.smallRadius
        }
        back.toolTip = Commands.tip("Back", "nav.back"); forward.toolTip = Commands.tip("Forward", "nav.forward")
        site.toolTip = Commands.tip("Site settings", "site.panel")
        let sidebarKey = Commands.sidebarShortcutLabel
        let keySuffix = sidebarKey.isEmpty ? "" : " (\(sidebarKey))"
        hide.image = o.style.symbol("sidebar.left")
        hide.toolTip = (o.sidebarHidden ? "Keep sidebar open" : "Hide sidebar") + keySuffix
        back.isEnabled = o.active?.webView?.canGoBack ?? false
        forward.isEnabled = o.active?.webView?.canGoForward ?? false
        back.image = o.style.symbol("chevron.left"); forward.image = o.style.symbol("chevron.right")
        reload.image = o.style.symbol(o.active?.isLoading == true ? "xmark" : "arrow.clockwise")
        reload.toolTip = o.active?.isLoading == true ? Commands.tip("Stop", "nav.stop") : Commands.tip("Reload", "nav.reload")
        reload.isEnabled = o.active != nil
        pill.fill = o.style.glass ? o.style.primary.withAlphaComponent(0.085) : o.style.raised
        pill.borderColor = o.style.glass ? nil : o.style.border
        pill.edges = o.style.glass ? [] : .all
        pill.cornerRadius = o.style.radius
        identity.update(o.active, style: o.style)
        site.hoverFill = o.style.primary.withAlphaComponent(0.12)
        site.image = o.style.symbol("slider.horizontal.3", size: o.style.glyph - 3)
        var text = o.active?.url.map(Omnibox.display) ?? ""
        // One line, cut with an ellipsis: without the paragraph style the label word-wraps at "/" and the
        // second line is clipped away ("angl://downloads" showed as "angl://").
        let para = NSMutableParagraphStyle(); para.lineBreakMode = .byTruncatingTail
        // A host too long for the pill shows its end, which is the part that says whose site it is.
        if let host = o.active?.url?.host(), text.hasPrefix(host), url.frame.width > 0,
           (host as NSString).size(withAttributes: [.font: o.style.ui]).width > url.frame.width - 4 {
            text = host
            para.lineBreakMode = .byTruncatingHead
        }
        let a = NSMutableAttributedString(string: text, attributes: [.font:o.style.ui,.foregroundColor:o.style.secondary,.paragraphStyle:para])
        if let host = o.active?.url?.host(), let range = text.range(of: host) { a.addAttribute(.foregroundColor, value:o.style.primary, range:NSRange(range,in:text)) }
        if url.attributedStringValue != a { url.attributedStringValue = a; needsLayout = true }
        let web = o.active?.url.map { $0.scheme == "http" || $0.scheme == "https" } ?? false
        site.isEnabled = web
        site.tint = (o.active?.url.map { !Browser.shared.policy(for: $0).javascript } ?? false) && web ? o.style.warn : o.style.secondary
    }
    // Keep the navigation buttons together at their full hit size. If they won't fit after
    // the window controls and sidebar toggle, give them their own row above the address.
    private var leadingInset: CGFloat { window?.styleMask.contains(.fullScreen) == true ? 8 : 72 }
    private let button: CGFloat = 24, trailing: CGFloat = 5, addressBand: CGFloat = 34
    func height(for width: CGFloat) -> CGFloat {
        let fits = width >= leadingInset + 4 * button + 2 + trailing
        return 36 + (fits ? 0 : 30) + addressBand
    }

    override func layout() {
        super.layout()
        let pillY = height(for: bounds.width) - addressBand
        let stacked = pillY > 36
        let right = bounds.width - trailing
        hide.frame = NSRect(x: stacked ? right - button : leadingInset, y: 6, width: button, height: button)
        let start = stacked ? floor((bounds.width - 3 * button) / 2) : right - 3 * button
        for (index, control) in [back, forward, reload].enumerated() {
            control.frame = NSRect(x: start + CGFloat(index) * button, y: pillY - 30, width: button, height: button)
        }
        // Match the tab rows' edges, favicon, title and trailing action column.
        let rounded = pill.cornerRadius > 0
        let inset: CGFloat = rounded ? 5 : 0
        pill.frame = NSRect(x: inset, y: pillY, width: max(40, bounds.width - 2 * inset), height: 28)
        identity.frame = NSRect(x: rounded ? 7 : 8, y: 6, width: 16, height: 16)
        site.frame = NSRect(x: pill.bounds.width - (rounded ? 25 : 26), y: 2, width: button, height: button)
        let fh = ceil(url.intrinsicContentSize.height)
        let textX = identity.frame.maxX + 6
        url.frame = NSRect(x: textX, y: (28 - fh) / 2, width: max(0, site.frame.minX - textX - 3), height: fh)
    }
    override func mouseDown(with event: NSEvent) { window?.titleBarClicked(event) }
    @objc private func openPalette() { owner?.openAddressPalette(prefill: owner?.active?.url?.absoluteString, newTab: false) }
}

/// The pill's address, which VoiceOver gets as the button the pill is: press edits the address (⌘L).
private final class AddressLabel: NSTextField {
    var press: () -> Void = {}
    override func accessibilityRole() -> NSAccessibility.Role? { .button }
    override func accessibilityLabel() -> String? { stringValue.isEmpty ? "Address" : "Address, \(stringValue)" }
    override func accessibilityHelp() -> String? { "Edit the address (⌘L)" }
    override func accessibilityPerformPress() -> Bool { press(); return true }
}
