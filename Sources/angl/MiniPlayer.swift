import AnglCore
import AppKit
import WebKit

/// What plays in a tab out of view, at the foot of the sidebar: play or pause it, float its video, or
/// click to go back to it.
@MainActor
final class MiniPlayer: FlatView {
    struct Playing: Equatable {
        var title = "", artist = "", paused = false, video = false
    }

    unowned let owner: BrowserWindowController
    private(set) weak var tab: Tab?
    private(set) var playing = Playing()
    /// Closed with ×: stays away until the tab has been quiet or looked at.
    private weak var dismissed: Tab?
    private let icon = NSImageView()
    private let title = NSTextField(labelWithString: ""), artist = NSTextField(labelWithString: "")
    private let play = GlyphButton(size: 24), float = GlyphButton(size: 24), close = GlyphButton(size: 24)
    private var asking = false, askAgain = false
    static let height: CGFloat = 44

    init(owner: BrowserWindowController) {
        self.owner = owner
        super.init(frame: .zero)
        edges = .top
        for l in [title, artist] { l.lineBreakMode = .byTruncatingTail }
        play.action = { [weak self] in self?.toggle() }
        float.action = { [weak self] in self?.tab?.togglePictureInPicture() }
        float.toolTip = "Picture in Picture"
        close.action = { [weak self] in self?.dismiss() }
        close.toolTip = "Hide Player"
        for v: NSView in [icon, title, artist, float, play, close] { addSubview(v) }
        isHidden = true
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
    }

    required init?(coder: NSCoder) { fatalError() }

    func applyStyle() {
        let s = owner.style
        fill = nil
        borderColor = s.border
        title.font = s.ui
        title.textColor = s.primary
        artist.font = s.uiSmall
        artist.textColor = s.secondary
        for b in [play, float, close] {
            b.tint = s.secondary
            b.hoverFill = s.rowHover
            b.cornerRadius = s.smallRadius
        }
        float.image = s.symbol("pip.enter")
        close.image = s.symbol("xmark", size: 9, weight: .semibold)
        if tab != nil { show() }
    }

    /// Which tab to show can have changed: one started or stopped playing, came into view or went.
    func update() {
        guard owner.browser.settings.tabs.miniPlayer, !owner.little else { tab = nil; hide(); return }
        if let d = dismissed, !d.isPlaying || owner.isShown(d) { dismissed = nil }
        if let t = tab, !t.isLoaded || t.owner !== owner || owner.isShown(t) || t.autoPictureInPicture { tab = nil }
        // Something playing takes the place of something paused.
        if tab?.isPlaying != true, let next = owner.playingTabs.first(where: { !owner.isShown($0) && $0 !== dismissed && !$0.autoPictureInPicture }) {
            if tab !== next { playing = Playing() }
            tab = next
        }
        guard tab != nil else { hide(); return }
        ask()
    }

    private func toggle() { ask("toggle") }

    private func dismiss() {
        dismissed = tab
        tab = nil
        update()
        if tab == nil { hide() }
    }

    private func ask(_ action: String = "") {
        guard let t = tab else { return }
        if asking, action.isEmpty { askAgain = true; return }
        asking = true
        Task { [weak self] in
            let now = await t.nowPlaying(action)
            guard let self else { return }
            asking = false
            if tab === t {
                if let now { playing = now; show() } else { tab = nil; hide() }
            }
            if askAgain { askAgain = false; update() }
        }
    }

    private func hide() {
        guard !isHidden else { return }
        isHidden = true
        superview?.needsLayout = true
    }

    private func show() {
        guard let t = tab else { return }
        let s = owner.style
        icon.image = s.siteIcon(for: t.url, tab: t)
        title.stringValue = playing.title.isEmpty ? owner.titleForTab(t.node, live: t) : playing.title
        artist.stringValue = playing.artist.isEmpty ? (t.url?.host() ?? "") : playing.artist
        play.image = s.symbol(playing.paused ? "play.fill" : "pause.fill")
        play.toolTip = playing.paused ? "Play" : "Pause"
        float.isHidden = !playing.video
        toolTip = "Go to \(title.stringValue)"
        setAccessibilityLabel("\(playing.paused ? "Paused" : "Playing"): \(title.stringValue)")
        if isHidden { isHidden = false; superview?.needsLayout = true }
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let left: CGFloat = owner.style.smallRadius > 0 ? 12 : 8
        var right = bounds.width - 6
        for b in [close, play, float] where !b.isHidden {
            right -= 24
            b.frame = NSRect(x: right, y: (bounds.height - 24) / 2, width: 24, height: 24)
        }
        icon.frame = NSRect(x: left, y: bounds.midY - 8, width: 16, height: 16)
        let th = ceil(title.intrinsicContentSize.height), ah = ceil(artist.intrinsicContentSize.height)
        let top = (bounds.height - th - ah) / 2, w = max(0, right - left - 28)
        title.frame = NSRect(x: left + 22, y: top, width: w, height: th)
        artist.frame = NSRect(x: left + 22, y: top + th, width: w, height: ah)
    }

    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)), let tab { owner.activate(tab) }
    }
    override func mouseDown(with event: NSEvent) {}

    override func accessibilityPerformPress() -> Bool {
        guard let tab else { return false }
        owner.activate(tab)
        return true
    }
}

extension BrowserWindowController {
    /// In front of the person now: the active tab, the split's other pane, or the page under a peek.
    func isShown(_ t: Tab) -> Bool { t === active || t.node === shownNode || (isSplitMember(t.node) && workspaceID(of: t.node) == workspaceID) }
}
