import AnglCore
import AppKit

/// ⌃⇥ through the Space's tabs, last used first. A tap goes to the previous tab; while ⌃ stays down a
/// list shows where it will land, and letting go opens that tab.
@MainActor
final class TabSwitcher {
    private unowned let owner: BrowserWindowController
    private let list = SuggestionList()
    private var panel: NSPanel?
    private var nodes: [TabNode] = []
    private var held: NSEvent.ModifierFlags = []
    private var monitor: Any?
    private var resign: NSObjectProtocol?
    private var reveal: Timer?

    init(owner: BrowserWindowController) { self.owner = owner }

    var isRunning: Bool { monitor != nil }

    /// One press of the chord. False when it isn't a chord that can be held (a menu or palette pick).
    func step(_ delta: Int) -> Bool {
        guard let event = NSApp.currentEvent, event.type == .keyDown else { return false }
        let flags = event.modifierFlags.intersection([.command, .control, .option])
        guard !flags.isEmpty else { return false }
        if !isRunning {
            nodes = owner.recentTabs
            guard nodes.count > 1 else { return true }
            held = flags
            start()
        }
        list.move(delta)
        return true
    }

    private func start() {
        let current = owner.shownNode
        list.style = owner.style
        list.items = nodes.map { n in
            let address = n.url.map(Omnibox.display) ?? ""
            let title = owner.titleForTab(n, live: owner.liveTab(n))
            return Suggestion(kind: .tab, title: title, detail: title == address ? "" : address,
                              hint: n === current ? "current" : "", edit: n.url) { _ in }
        }
        list.onPick = { [weak self] i in
            self?.list.selected = i
            self?.finish(open: true)
        }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.flagsChanged, .keyDown]) { [weak self] event in
            let taken = MainActor.assumeIsolated { self?.handle(event) ?? false }
            return taken ? nil : event
        }
        resign = NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: owner.window, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.finish(open: false) }
        }
        // A quick tap never shows the list.
        reveal = Timer.scheduledTimer(withTimeInterval: 0.15, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.show() }
        }
    }

    private func handle(_ event: NSEvent) -> Bool {
        if event.type == .flagsChanged {
            if !event.modifierFlags.isSuperset(of: held) { finish(open: true) }
            return false
        }
        switch event.keyCode {
        case 53: finish(open: false)
        case 36, 76: finish(open: true)
        case 125: list.move(1)
        case 126: list.move(-1)
        default: return false
        }
        return true
    }

    private func show() {
        guard isRunning, let window = owner.window else { return }
        let area = window.convertToScreen(owner.content.convert(owner.content.bounds, to: nil))
        let h = SuggestionList.height(for: nodes.count, rounded: owner.style.radius > 0)
        let w = min(520, max(200, area.width - 48))
        let p = panel ?? NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel = p
        p.hasShadow = true
        p.level = .popUpMenu
        p.setFrame(NSRect(x: (area.midX - w / 2).rounded(), y: (area.midY - h / 2).rounded(), width: w, height: h), display: false)
        applyPanelSurface(p, body: list, style: owner.style)
        window.addChildWindow(p, ordered: .above)
        p.orderFront(nil)
        p.invalidateShadow()
    }

    func finish(open: Bool) {
        guard isRunning else { return }
        reveal?.invalidate()
        if let monitor { NSEvent.removeMonitor(monitor) }
        if let resign { NotificationCenter.default.removeObserver(resign) }
        monitor = nil
        resign = nil
        if let panel { panel.parent?.removeChildWindow(panel); panel.orderOut(nil) }
        let node = nodes.indices.contains(list.selected) ? nodes[list.selected] : nil
        nodes = []
        guard open, let node, owner.tree.node(node.id) === node, node !== owner.shownNode else { return }
        owner.activate(owner.tab(node))
    }
}
