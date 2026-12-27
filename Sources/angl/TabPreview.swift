import AnglCore
import AppKit
import WebKit

/// One transient preview per sidebar. The only thumbnail lives in the visible panel.
@MainActor
final class TabPreview {
    private weak var owner: BrowserWindowController?
    private weak var target: TabNode?
    private weak var anchor: NSView?
    private var url: URL?
    private var dwell: Task<Void, Never>?
    private var panel: NSPanel?
    private var capturing = false
    private var generation = 0

    init(owner: BrowserWindowController) { self.owner = owner }

    func hover(_ node: TabNode, in view: NSView, rect: NSRect) {
        guard target !== node || anchor !== view else { return }
        cancel()
        guard let owner, owner.browser.settings.tabs.hoverPreviews, !node.isFolder,
              owner.active?.node !== node, !owner.isSplitMember(node), node.url != nil else { return }
        anchor = view
        target = node
        url = node.url
        dwell = Task { [weak self, weak node, weak view] in
            do { try await Task.sleep(for: .milliseconds(420)) } catch { return }
            guard let self, !Task.isCancelled else { return }
            self.dwell = nil
            guard let node, let view, self.isHovering(view, rect) else { self.cancel(); return }
            self.request(node, in: view, rect: rect)
        }
    }

    func changed(_ node: TabNode) {
        guard target === node else { return }
        let tab = owner?.liveTab(node)
        if node.url != url || tab?.isLoading == true || tab?.isLoaded == false { cancel() }
    }

    // Adjacent tracking areas can deliver the old row's exit after the new row's enter.
    func cancel(from view: NSView? = nil) {
        if let view, anchor !== view { return }
        guard target != nil || dwell != nil || panel != nil || capturing else { return }
        generation &+= 1
        dwell?.cancel()
        dwell = nil
        anchor = nil
        target = nil
        url = nil
        if let panel {
            panel.parent?.removeChildWindow(panel)
            panel.orderOut(nil)
        }
        panel = nil
    }

    private func isHovering(_ view: NSView, _ rect: NSRect) -> Bool {
        guard let owner, owner.browser.settings.tabs.hoverPreviews, let window = owner.window,
              window.isKeyWindow, view.window === window, !view.isHiddenOrHasHiddenAncestor,
              NSEvent.pressedMouseButtons == 0 else { return false }
        let point = view.convert(window.mouseLocationOutsideOfEventStream, from: nil)
        return view.visibleRect.intersection(rect).contains(point)
    }

    private func request(_ node: TabNode, in view: NSView, rect: NSRect) {
        // A detached page retains its last viewport. A never-shown or sleeping tab only gets text.
        guard !capturing, let page = owner?.liveTab(node)?.webView, page.wasShown, !page.isShown,
              page.url == url, url?.scheme == "https" || url?.scheme == "http",
              let config = Self.configuration(for: page) else {
            show(node, in: view, rect: rect, image: nil)
            return
        }
        // WebKit has no cancel handle. Allow only one outstanding request, ignoring late replies.
        capturing = true
        let ticket = generation
        page.takeSnapshot(with: config) { [weak self, weak page, weak node, weak view] image, _ in
            guard let self else { return }
            self.capturing = false
            guard ticket == self.generation else { return }
            guard let page, let node, let view, page.url == self.url,
                  self.owner?.liveTab(node)?.webView === page, self.isHovering(view, rect) else { self.cancel(); return }
            self.show(node, in: view, rect: rect, image: image)
        }
    }

    private static let width: CGFloat = 240

    static func configuration(for page: AnglWebView) -> WKSnapshotConfiguration? {
        guard !page.isLoading, page.pageRect.width >= width, page.bounds.height > 0 else { return nil }
        let config = WKSnapshotConfiguration()
        config.afterScreenUpdates = false
        config.snapshotWidth = NSNumber(value: Double(width))
        var rect = page.snapshotRect
        rect.size.height = min(rect.height, rect.width * 0.6)
        config.rect = rect
        return config
    }

    private func show(_ node: TabNode, in view: NSView, rect: NSRect, image: NSImage?) {
        guard let owner, let window = owner.window, node !== owner.active?.node,
              !owner.isSplitMember(node), node.url == url else { cancel(); return }
        let card = Self.card(node: node, style: owner.style, image: image, tab: owner.liveTab(node))
        let row = window.convertToScreen(view.convert(rect, to: nil))
        let edge = window.convertToScreen(owner.sidebar.convert(owner.sidebar.bounds, to: nil)).maxX
        let available = (window.screen?.visibleFrame ?? window.frame).insetBy(dx: 8, dy: 8)
        let x = min(edge + 8, available.maxX - card.bounds.width)
        let y = min(max(row.midY + 24 - card.bounds.height, available.minY), available.maxY - card.bounds.height)
        let frame = NSRect(origin: NSPoint(x: x.rounded(), y: y.rounded()), size: card.bounds.size)
        let popup = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: true)
        popup.ignoresMouseEvents = true
        popup.hasShadow = true
        popup.animationBehavior = .none
        applyPanelSurface(popup, body: card, style: owner.style)
        panel = popup
        window.addChildWindow(popup, ordered: .above)
        popup.orderFront(nil)
    }

    static func card(node: TabNode, style: Style, image: NSImage?, tab: Tab? = nil) -> FlatView {
        let site = node.url.flatMap { url -> String? in
            if url.isFileURL { return url.lastPathComponent }
            if url.scheme == InternalPages.scheme { return InternalPages.title(for: url) }
            return url.host() ?? url.scheme
        } ?? "New Tab"
        let title = node.customTitle ?? (node.title.isEmpty ? site : Browser.shared.settings.tabs.tabTitle(node.title))
        let detail = title == site ? "" : site
        let body = FlatView()
        body.fill = style.glass ? nil : style.raised
        body.cornerRadius = style.radius
        body.edges = .all
        body.borderColor = style.glass ? nil : style.border
        let icon = NSImageView(frame: NSRect(x: 12, y: 0, width: 16, height: 16))
        icon.image = style.siteIcon(for: node.url, tab: tab)
        icon.imageScaling = .scaleProportionallyUpOrDown
        body.addSubview(icon)
        var y: CGFloat = 10
        for (text, font, color) in [(title, style.ui, style.primary), (detail, style.uiSmall, style.secondary)] where !text.isEmpty {
            let label = NSTextField(labelWithString: String(text.prefix(240)))
            label.font = font
            label.textColor = color
            label.lineBreakMode = .byTruncatingTail
            label.maximumNumberOfLines = 1
            label.frame = NSRect(x: 36, y: y, width: width - 32, height: ceil(label.intrinsicContentSize.height))
            body.addSubview(label)
            y = label.frame.maxY + 2
        }
        y += 8
        icon.frame.origin.y = ((y - 16) / 2).rounded()
        if let image {
            let picture = NSImageView(frame: NSRect(x: 8, y: y, width: width, height: ceil(image.size.height)))
            picture.image = image
            picture.wantsLayer = true
            picture.layer?.cornerRadius = style.smallRadius
            picture.layer?.masksToBounds = true
            body.addSubview(picture)
            y = picture.frame.maxY + 8
        }
        body.setFrameSize(NSSize(width: width + 16, height: y))
        return body
    }
}
