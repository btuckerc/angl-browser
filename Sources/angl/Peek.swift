import AnglCore
import AppKit

/// A link opened over its page (⇧-click): the page behind dims, and the linked one sits on a card with
/// its site, a way to keep it as a tab and a way to close it.
@MainActor
final class PeekView: NSView {
    let tab: Tab
    /// The tab the link is on. It keeps its place in the tree and in split view; the peek has none.
    let under: TabNode
    private let scrim = PeekScrim()
    private let card = FlatView()
    private let title = NSTextField(labelWithString: "")
    private let expand = GlyphButton(size: 24), dismiss = GlyphButton(size: 24)
    private static let headerHeight: CGFloat = 32
    /// The page took the whole screen or window: no card around it.
    var fullPage = false

    init(tab: Tab, under: TabNode, onExpand: @escaping () -> Void, onClose: @escaping () -> Void) {
        self.tab = tab
        self.under = under
        super.init(frame: .zero)
        wantsLayer = true
        scrim.onPress = onClose
        dismiss.action = onClose
        expand.action = onExpand
        dismiss.toolTip = "Close (⎋)"
        expand.toolTip = "Open as Tab" + (Commands.chord("file.open").map { " (\($0.label))" } ?? "")
        title.lineBreakMode = .byTruncatingTail
        title.alignment = .center
        addSubview(scrim)
        addSubview(card)
        for v in [title, expand, dismiss] { card.addSubview(v) }
        card.clipsToBounds = true
        card.setAccessibilityElement(true)
        card.setAccessibilityRole(.group)
        card.setAccessibilityLabel("Link preview")
    }

    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }

    func applyStyle(_ s: Style) {
        scrim.fill = NSColor.black.withAlphaComponent(0.45)
        card.fill = s.raised
        card.borderColor = s.border
        card.edges = .all
        card.cornerRadius = s.radius
        title.font = s.ui
        title.textColor = s.secondary
        for b in [expand, dismiss] {
            b.tint = s.secondary
            b.hoverFill = s.rowHover
            b.cornerRadius = s.smallRadius
        }
        dismiss.image = s.symbol("xmark")
        expand.image = s.symbol("arrow.up.left.and.arrow.down.right")
        update()
    }

    func update() {
        let host = tab.url.map(shownHost) ?? ""
        let name = tab.node.title
        let text = name.isEmpty || name == host ? host : "\(host) — \(name)"
        if title.stringValue != text { title.stringValue = text }
    }

    /// The page goes on the card; back in the window's content it is laid out as any tab's.
    func attach() {
        guard let page = tab.webView, page.superview !== card else { return }
        page.autoresizingMask = []
        page.isHidden = false
        card.addSubview(page)
        needsLayout = true
    }

    override func layout() {
        super.layout()
        scrim.frame = bounds
        let dx = max(20, (bounds.width - 1100) / 2, bounds.width * 0.06).rounded(), dy = max(16, bounds.height * 0.035).rounded()
        card.frame = fullPage ? bounds : bounds.insetBy(dx: min(dx, bounds.width / 4), dy: min(dy, bounds.height / 4))
        let header = fullPage ? 0 : Self.headerHeight, edge: CGFloat = fullPage ? 0 : 1
        for v in [title, expand, dismiss] { v.isHidden = fullPage }
        let w = card.bounds.width
        dismiss.frame = NSRect(x: 5, y: 4, width: 24, height: 24)
        expand.frame = NSRect(x: w - 29, y: 4, width: 24, height: 24)
        let h = ceil(title.intrinsicContentSize.height)
        title.frame = NSRect(x: 36, y: (header - h) / 2, width: max(0, w - 72), height: h)
        tab.webView?.frame = NSRect(x: edge, y: header, width: max(0, w - 2 * edge), height: max(0, card.bounds.height - header - edge))
    }

    func appear() {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        alphaValue = 0
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.12
            animator().alphaValue = 1
        }
    }
}

/// The end of a host is what says whose site it is, so a long one loses its start.
private func shownHost(_ url: URL) -> String {
    let host = url.host() ?? Omnibox.display(url)
    return host.count > 40 ? "…" + host.suffix(40) : host
}

/// The dimmed page: a click there closes the peek, and nothing reaches the page itself.
private final class PeekScrim: FlatView {
    var onPress: (() -> Void)?
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) { if bounds.contains(convert(event.locationInWindow, from: nil)) { onPress?() } }
    override func rightMouseDown(with event: NSEvent) {}
    override func scrollWheel(with event: NSEvent) {}
    override func resetCursorRects() { addCursorRect(bounds, cursor: .arrow) }
}

/// The strip across a small window (tabs.externalLinks): the page's site, and the way into the main window.
@MainActor
final class LittleBar: FlatView {
    unowned let owner: BrowserWindowController
    private let title = NSTextField(labelWithString: "")
    private let open = GlyphButton()
    var leadingInset: CGFloat = 78 { didSet { if leadingInset != oldValue { needsLayout = true } } }

    init(owner: BrowserWindowController) {
        self.owner = owner
        super.init(frame: .zero)
        edges = .bottom
        title.lineBreakMode = .byTruncatingTail
        title.alignment = .center
        open.text = "Open in Main Window"
        open.centeredLabel = true
        open.action = { [weak owner] in owner?.moveToMainWindow() }
        addSubview(title)
        addSubview(open)
    }

    required init?(coder: NSCoder) { fatalError() }

    func applyStyle() {
        let s = owner.style
        fill = s.base
        borderColor = s.border
        title.font = s.ui
        title.textColor = s.secondary
        open.font = s.uiSmall
        open.tint = s.primary
        open.restingFill = s.rowHover
        open.hoverFill = s.primary.withAlphaComponent(0.125)
        open.cornerRadius = s.smallRadius
        open.toolTip = "Open in Main Window" + (Commands.chord("file.open").map { " (\($0.label))" } ?? "")
        update()
        needsLayout = true
    }

    func update() {
        let text = owner.active?.url.map(shownHost) ?? ""
        if title.stringValue != text { title.stringValue = text }
    }

    override func layout() {
        super.layout()
        let w = ceil(((open.text ?? "") as NSString).size(withAttributes: [.font: open.font]).width) + 20
        open.frame = NSRect(x: bounds.width - w - 6, y: (bounds.height - 24) / 2, width: w, height: 24)
        let h = ceil(title.intrinsicContentSize.height)
        // Centred in the window when there is room beside the window's buttons and the action.
        let side = max(leadingInset, w + 14)
        title.frame = NSRect(x: side, y: (bounds.height - h) / 2, width: max(0, bounds.width - 2 * side), height: h)
    }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 { window?.performZoom(nil) } else { window?.performDrag(with: event) }
    }
}
