import UIKit
import WebKit

enum BrowserCommand: String, CaseIterable {
    case newTab = "New Tab", child = "New Child Tab", close = "Close Tab", reopen = "Reopen Closed Tab"
    case tabs = "Tabs & Spaces", bookmarks = "Bookmarks", history = "History", closed = "Closed Tabs", archive = "Archive"
    case save = "Add Bookmark", remove = "Remove Bookmark", find = "Find on Page", share = "Share", copy = "Copy Link"
    case privateMode = "Private Browsing", leavePrivate = "Leave Private", settings = "Settings", commands = "Commands"

    var symbol: String {
        switch self {
        case .newTab: "plus"
        case .child: "arrow.turn.down.right"
        case .close: "xmark"
        case .reopen: "arrow.uturn.backward"
        case .tabs: "square.on.square"
        case .bookmarks: "book"
        case .history: "clock.arrow.circlepath"
        case .closed: "rectangle.stack.badge.minus"
        case .archive: "archivebox"
        case .save: "bookmark"
        case .remove: "bookmark.slash"
        case .find: "magnifyingglass"
        case .share: "square.and.arrow.up"
        case .copy: "doc.on.doc"
        case .privateMode, .leavePrivate: "theatermasks"
        case .settings: "gearshape"
        case .commands: "command"
        }
    }
}

/// The tab and address that the user saw when opening a menu or editor.
/// Space identity distinguishes consecutive Private sessions.
@MainActor
struct BrowserTarget {
    private let space: BrowserSpace
    private let tab: TabNode
    private let address: URL?

    init(_ browser: BrowserViewController) {
        space = browser.model.space
        tab = browser.model.current
        address = browser.actionAddress
    }

    func isCurrent(in browser: BrowserViewController) -> Bool {
        browser.model.space === space && browser.model.current === tab
    }

    func execute(_ command: BrowserCommand, in browser: BrowserViewController) {
        guard isCurrent(in: browser) else { return }
        switch command {
        case .share, .copy, .save, .remove, .find:
            guard browser.actionAddress == address else { return }
        default: break
        }
        browser.execute(command)
    }
}

extension BrowserViewController {
    func configureActions() {
        strip.address.onTap { [weak self] in self?.editAddress() }
        strip.newTab.onTap { [weak self] in self?.openTab(focus: true) }
        strip.tabs.onTap { [weak self] in self?.toggleTabs() }
        strip.back.onTap { [weak self] in self?.currentPage?.back() }
        strip.forward.onTap { [weak self] in self?.currentPage?.webView.goForward() }
        strip.reload.onTap { [weak self] in
            guard let page = self?.currentPage else { return }
            if page.webView.isLoading { page.stop() } else { page.retry() }
        }
        strip.more.menu = UIMenu(children: [UIDeferredMenuElement.uncached { [weak self] complete in
            complete(self?.browserMenu() ?? [])
        }])
        strip.site.menu = UIMenu(children: [UIDeferredMenuElement.uncached { [weak self] complete in
            complete(self?.siteMenu() ?? [])
        }])
        strip.tabs.menu = UIMenu(children: [UIDeferredMenuElement.uncached { [weak self] complete in
            complete(self?.actions([.newTab, .child, .reopen, .privateMode, .leavePrivate, .close]) ?? [])
        }])
        for button in [strip.back, strip.forward] {
            let backwards = button === strip.back
            button.menu = UIMenu(children: [UIDeferredMenuElement.uncached { [weak self] complete in
                guard let page = self?.currentPage else { complete([]); return }
                let web = page.webView
                let list = web.backForwardList
                let pages = backwards ? list.backList.reversed().map { $0 } : list.forwardList
                complete(pages.prefix(20).map { entry in
                    UIAction(title: entry.title ?? entry.url.displayHost) { [weak self, weak page] _ in
                        guard let self, let page, currentPage === page, model.space === page.space else { return }
                        page.webView.go(to: entry)
                    }
                })
            }])
        }
        start.address.onTap { [weak self] in self?.showPalette() }
        start.space.onTap { [weak self] in
            guard let self else { return }
            if model.isPrivate { leavePrivate() } else { openTabs() }
        }
        start.history.onTap { [weak self] in self?.execute(.history) }
        start.bookmarks.onTap { [weak self] in self?.execute(.bookmarks) }
        start.commands.onTap { [weak self] in self?.execute(.commands) }
    }

    // Use the same address for the address field, menu and shortcuts. A
    // failed destination can differ from the last committed tab underneath.
    var actionAddress: URL? {
        guard let url = currentPage?.address, url.isWebPage else { return nil }
        return url
    }

    func available(_ command: BrowserCommand) -> Bool {
        switch command {
        case .bookmarks, .privateMode: return !model.isPrivate
        case .closed, .history, .archive, .reopen: return !model.isPrivate && model.history != nil
        case .leavePrivate: return model.isPrivate
        case .save, .remove:
            guard !model.isPrivate, let url = actionAddress else { return false }
            return (model.bookmark(for: url) != nil) == (command == .remove)
        case .share, .copy: return actionAddress != nil
        case .find: return currentPage?.webView.url != nil && currentPage?.failure == nil
        case .child: return !model.tree.isPinned(model.current)
        default: return true
        }
    }

    private func actions(_ commands: [BrowserCommand]) -> [UIAction] {
        let target = BrowserTarget(self)
        return commands.filter { available($0) }.map { command in
            UIAction(command.rawValue, command.symbol, destructive: command == .close) { [weak self] in
                guard let self else { return }
                target.execute(command, in: self)
            }
        }
    }

    private func browserMenu() -> [UIMenuElement] {
        let page = actions([.share, .save, .remove, .find, .copy])
        var list: [UIMenuElement] = []
        if let transfer = downloads.menu { list.append(transfer) }
        if !page.isEmpty { list.append(UIMenu(options: .displayInline, children: page)) }
        list.append(UIMenu(options: .displayInline, children: actions([.bookmarks, .history, .privateMode, .leavePrivate])))
        list.append(UIMenu(options: .displayInline, children: actions([.commands, .settings, .close])))
        return list
    }

    private func siteMenu() -> [UIMenuElement] {
        guard let page = currentPage, let url = page.address else { return [] }
        let policy = model.policy(for: url, in: model.space)
        let zooms = [0.5, 0.75, 0.9, 1.0, 1.1, 1.25, 1.5, 1.75, 2.0].map { value in
            UIAction(title: "\(Int((value * 100).rounded()))%", state: policy.zoom == value ? .on : .off) { [weak self, weak page] _ in
                guard let self, let page, currentPage === page, model.space === page.space, page.address == url else { return }
                model.editPolicy(for: url) { $0.zoom = value }
                page.webView.pageZoom = value
            }
        }
        let zoom = UIMenu(title: "Page Zoom · \(Int((policy.zoom * 100).rounded()))%", image: UIImage(systemName: "textformat.size"),
                          children: zooms)
        let js = UIAction("JavaScript", "chevron.left.forwardslash.chevron.right", checked: policy.javascript) { [weak self, weak page] in
            guard let self, let page, currentPage === page, model.space === page.space, page.address == url else { return }
            model.editPolicy(for: url) { $0.javascript = !policy.javascript }
            page.retry()
        }
        let blocker = UIAction("Block Ads & Trackers", "shield", checked: policy.blocker) { [weak self, weak page] in
            guard let self, let page, currentPage === page, model.space === page.space, page.address == url else { return }
            model.editPolicy(for: url) { $0.blocker = !policy.blocker }
            page.retry()
        }
        let desktop = UIAction(page.desktop ? "Use Default Site" : "Request Desktop Site", "desktopcomputer") { [weak self, weak page] in
            guard let self, let page, currentPage === page, model.space === page.space, page.address == url else { return }
            page.desktop.toggle()
            page.retry()
        }
        let reset = UIAction("Reset Site Settings", "arrow.counterclockwise") { [weak self, weak page] in
            guard let self, let page, currentPage === page, model.space === page.space, page.address == url else { return }
            model.editPolicy(for: url) { $0 = SiteOverrides() }
            page.desktop = false
            page.retry()
        }
        return [UIMenu(title: url.displayHost, options: .displayInline, children: [zoom, js, blocker, desktop, reset])]
    }

    func execute(_ command: BrowserCommand) {
        guard available(command), canPresent else { return }
        switch command {
        case .newTab: openTab(focus: true)
        case .child: openTab(parent: model.current, focus: true)
        case .close: close(model.current)
        case .reopen:
            if model.reopen() { showCurrent() }
            else if model.history?.latestClosedRecovery() == nil {
                notify("No closed tabs", "Tabs you close outside Private will appear here.")
            }
        case .tabs: openTabs()
        case .history: showPalette(with: "h ", focus: false)
        case .bookmarks: showPalette(with: "b ", focus: false)
        case .closed: showPalette(with: "c ", focus: false)
        case .archive: showPalette(with: "a ", focus: false)
        case .save, .remove:
            if let url = actionAddress { model.toggleBookmark(url) }
        case .find: currentPage?.webView.findInteraction?.presentFindNavigator(showingReplace: false)
        case .share:
            if let url = actionAddress { share(cleaned(url)) }
        case .copy:
            if let url = actionAddress { UIPasteboard.general.url = cleaned(url) }
        case .privateMode: enterPrivate()
        case .leavePrivate: leavePrivate()
        case .settings:
            let settings = UINavigationController(rootViewController: SettingsController(browser: self))
            settings.modalPresentationStyle = .formSheet
            present(settings, animated: true)
        case .commands: showPalette(with: ">")
        }
    }

    func showPalette(with value: String = "", selectAll: Bool = false, focus: Bool = true) {
        guard canPresent else { return }
        let palette = PaletteController(browser: self, text: value, selectAll: selectAll, focus: focus)
        present(palette, animated: true)
    }

    private func editAddress() {
        showPalette(with: currentPage?.address?.absoluteString ?? "", selectAll: true)
    }

    private func toggleTabs() {
        if canUseSidebar {
            hideSidebar.toggle()
            view.setNeedsLayout()
        } else { openTabs() }
    }

    private func openTabs() {
        guard canPresent else { return }
        if canUseSidebar {
            hideSidebar = false
            view.setNeedsLayout()
            view.layoutIfNeeded()
            UIAccessibility.post(notification: .layoutChanged, argument: nil)
        } else {
            present(TabListController(browser: self, embedded: false), animated: true)
        }
    }

    func share(_ url: URL) {
        guard canPresent else { return }
        let controller = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        controller.popoverPresentationController?.sourceView = strip.more
        controller.popoverPresentationController?.sourceRect = strip.more.bounds
        present(controller, animated: true)
    }

    func confirmExternalLink(_ url: URL) {
        guard canPresent, let page = currentPage else { return }
        let address = page.address
        let prompt = UIAlertController(title: "Open another app?", message: String(url.absoluteString.prefix(256)),
                                       preferredStyle: .alert)
        prompt.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        prompt.addAction(UIAlertAction(title: "Open", style: .default) { [weak self, weak page] _ in
            guard let self, let page, currentPage === page, model.space === page.space, page.address == address else { return }
            UIApplication.shared.open(url)
        })
        present(prompt, animated: true)
    }

    func notify(_ title: String, _ message: String) {
        guard canPresent else { return }
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        present(alert, animated: true)
    }

    var shortcuts: [UIKeyCommand] {
        let keys: [(String, UIKeyModifierFlags, String)] = [
            ("l", .command, "Edit Address"), ("t", .command, "New Tab"), ("w", .command, "Close Tab"),
            ("t", [.command, .shift], "Reopen Closed Tab"), ("k", .command, "Commands"),
            ("r", .command, "Reload"), ("f", .command, "Find on Page"), ("d", .command, "Toggle Bookmark"),
            ("y", .command, "History"), (",", .command, "Settings"), ("s", .command, "Tabs & Spaces"),
            ("[", .command, "Back"), ("]", .command, "Forward"),
            ("[", [.command, .shift], "Previous Tab"), ("]", [.command, .shift], "Next Tab")
        ]
        return keys.map { input, flags, title in
            let command = UIKeyCommand(input: input, modifierFlags: flags, action: #selector(keyPressed(_:)))
            command.discoverabilityTitle = title
            return command
        }
    }

    @objc private func keyPressed(_ key: UIKeyCommand) {
        guard canPresent else { return }
        let shift = key.modifierFlags.contains(.shift)
        switch key.input {
        case "l": editAddress()
        case "t": execute(shift ? .reopen : .newTab)
        case "w": execute(.close)
        case "k": execute(.commands)
        case "r": currentPage?.retry()
        case "f": execute(.find)
        case "d": execute(available(.save) ? .save : .remove)
        case "y": execute(.history)
        case ",": execute(.settings)
        case "s": toggleTabs()
        case "[":
            if shift { cycleTabs(offset: -1) } else { currentPage?.back() }
        case "]":
            if shift { cycleTabs(offset: 1) } else { currentPage?.webView.goForward() }
        default: break
        }
    }
}
