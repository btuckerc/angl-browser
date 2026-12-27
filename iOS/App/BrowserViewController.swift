import UIKit
import WebKit

@MainActor
final class BrowserViewController: UIViewController {
    let model: BrowserModel
    let strip = AddressStrip()
    let start = StartView()
    private let content = UIView()
    private let divider = UIView()
    private let errorView = UIContentUnavailableView(configuration: .empty())
    private var sidebar: TabListController?
    private(set) var sidebarVisible = false
    var hideSidebar = false
    var canUseSidebar: Bool { view.safeAreaLayoutGuide.layoutFrame.width >= 810 }
    var canPresent: Bool {
        viewIfLoaded?.window != nil && presentedViewController == nil && !isBeingDismissed
    }

    private var pages: [UUID: BrowserPage] = [:]
    private(set) var currentPage: BrowserPage?
    private var suspended: [(id: UUID, state: Any, desktop: Bool)] = []
    private var livePageLimit = 4
    private var warnedBlocker = false
    private var warnedStorage = false
    lazy var downloads = Downloads(browser: self)

    init(model: BrowserModel) {
        self.model = model
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var keyCommands: [UIKeyCommand]? { shortcuts }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = Chrome.sidebar
        view.addSubview(content)
        content.clipsToBounds = true
        content.backgroundColor = Chrome.base
        content.addSubview(start)
        start.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        errorView.backgroundColor = Chrome.base
        errorView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        content.addSubview(errorView)
        view.addSubview(strip)
        divider.backgroundColor = Chrome.border
        view.addSubview(divider)
        model.onStorageError = { [weak self] in self?.showStorageError() }
        configureActions()
        applyAppearance()
        showCurrent()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        showStorageError()
        if model.preferences.blocker { Task { await ContentBlocker.shared.prepare() } }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let frame = view.safeAreaLayoutGuide.layoutFrame
        let sidebarWidth: CGFloat = canUseSidebar && !hideSidebar ? min(316, max(245, frame.width * 0.27)) : 0
        let show = sidebarWidth > 0
        if sidebarVisible != show {
            sidebarVisible = show
            if show {
                let panel = TabListController(browser: self, embedded: true)
                sidebar = panel
                addChild(panel)
                view.insertSubview(panel.view, belowSubview: divider)
                panel.didMove(toParent: self)
                start.space.menu = UIMenu(children: [UIDeferredMenuElement.uncached { [weak panel] complete in
                    complete(panel?.spaceMenu() ?? [])
                }])
                start.space.showsMenuAsPrimaryAction = true
            } else if let panel = sidebar {
                panel.willMove(toParent: nil)
                panel.view.removeFromSuperview()
                panel.removeFromParent()
                sidebar = nil
                start.space.menu = nil
                start.space.showsMenuAsPrimaryAction = false
            }
            updateStrip()
        }
        divider.isHidden = !show
        sidebar?.view.frame = CGRect(x: frame.minX, y: frame.minY, width: sidebarWidth, height: frame.height)
        divider.frame = CGRect(x: frame.minX + sidebarWidth - 0.5, y: frame.minY, width: 0.5, height: frame.height)
        let page = CGRect(x: frame.minX + sidebarWidth, y: frame.minY, width: frame.width - sidebarWidth,
                          height: frame.height)
        strip.wide = page.width >= 540
        strip.blank = currentPage == nil
        strip.frame = CGRect(x: page.minX, y: strip.wide ? page.minY : page.maxY - strip.stripHeight,
                             width: page.width, height: strip.stripHeight)
        strip.setNeedsLayout()
        content.frame = CGRect(x: page.minX, y: strip.wide ? strip.frame.maxY : page.minY, width: page.width,
                               height: max(0, page.height - strip.stripHeight))
    }

    func applyAppearance() {
        let mode: UIUserInterfaceStyle = switch model.preferences.appearance {
        case .system: .unspecified
        case .dark: .dark
        case .light: .light
        }
        overrideUserInterfaceStyle = mode
        view.window?.overrideUserInterfaceStyle = mode
        view.tintColor = model.isPrivate ? Chrome.privacy : Chrome.accent
    }

    func showCurrent(startingNavigation: Bool = false) {
        loadViewIfNeeded()
        // A popup can close during a presentation or its dismissal animation.
        // Only retire our own stale editors, never a pending WebKit dialog.
        if let palette = presentedViewController as? PaletteController {
            palette.cancelIfStale()
        } else if let navigation = presentedViewController as? UINavigationController,
                  let settings = navigation.viewControllers.first as? SettingsController,
                  !settings.isCurrent, !navigation.isBeingPresented, !navigation.isBeingDismissed {
            dismiss(animated: false)
        }
        let node = model.current
        var page = pages[node.id]
        var needsURL: URL?
        if page == nil, let url = node.url, url.isWebPage {
            let fresh = BrowserPage(node: node, browser: self)
            pages[node.id] = fresh
            page = fresh
            if let index = suspended.firstIndex(where: { $0.id == node.id }) {
                let entry = suspended.remove(at: index)
                fresh.desktop = entry.desktop
                fresh.restore(entry.state)
            } else {
                needsURL = url
            }
        }
        if page !== currentPage {
            currentPage?.checkPlayback()
            currentPage?.webView.removeFromSuperview()
            currentPage = page
            if let page {
                page.becameVisible()
                page.webView.frame = content.bounds
                page.webView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
                content.insertSubview(page.webView, belowSubview: errorView)
            }
        }
        start.isHidden = page != nil
        if page == nil { start.update(for: model.space) }
        if strip.blank != (page == nil) || content.bounds.isEmpty {
            view.setNeedsLayout()
            view.layoutIfNeeded()
        }
        // A cold tab can have only its saved URL and title. Its first load
        // is a restoration even without a retained WebKit interaction state.
        if let needsURL { page?.load(needsURL, restoringTab: !startingNavigation) }
        updateStrip()
        refreshTabs()
        livePageLimit = 4
        trimInactivePages(recheckPlayback: true)
    }

    func cleaned(_ url: URL) -> URL {
        model.preferences.cleanURLs ? CleanURL.clean(url) : url
    }

    func navigate(_ url: URL) {
        guard url.isWebPage else { return }
        let url = cleaned(url)
        if let currentPage {
            currentPage.load(url)
        } else {
            model.current.url = url
            sidebar?.updateTitle(model.current)
            if !model.isPrivate { model.changed() }
            showCurrent(startingNavigation: true)
        }
    }

    func openTab(url: URL? = nil, parent: TabNode? = nil, focus: Bool = false) {
        model.newTab(url: url.map(cleaned), parent: parent)
        showCurrent(startingNavigation: url != nil)
        if focus { showPalette() }
    }

    func openPopup(configuration: WKWebViewConfiguration, parent: TabNode) -> WKWebView {
        let node = model.newTab(parent: parent)
        let page = BrowserPage(node: node, browser: self, configuration: configuration)
        page.openerOrigin = currentPage?.displayOrigin
        pages[node.id] = page
        showCurrent()
        return page.webView
    }

    func resetCurrent() {
        guard currentPage?.canResetToStart == true else { return }
        let node = model.current
        drop([node])
        node.url = nil
        node.title = ""
        sidebar?.updateTitle(node)
        if !model.isPrivate { model.changed() }
        showCurrent()
    }

    // An attachment opened in a new window leaves no page to display.
    // Retain the blank tab, but let its web view go even if focus has moved.
    func releaseEmptyPopup(_ page: BrowserPage) {
        guard pages[page.node.id] === page, page.node.url == nil else { return }
        let selected = currentPage === page
        drop([page.node])
        if selected { showCurrent() }
    }

    // A website may close its own window, but only the user can leave
    // Private. BrowserModel supplies a blank tab when there is no successor.
    func closePopup(_ page: BrowserPage) {
        guard page.space === model.space, pages[page.node.id] === page else { return }
        drop(model.close(page.node))
        showCurrent()
    }

    func close(_ node: TabNode, subtree: Bool = false, archive: Bool = false) {
        guard model.tree.node(node.id) === node else { return }
        let privateCount = model.isPrivate ? model.tree.allTabs.count : 0
        let removed = model.close(node, subtree: subtree, archive: archive)
        drop(removed)
        if privateCount > 0, removed.count == privateCount {
            leavePrivate()
        } else {
            showCurrent()
        }
    }

    func enterPrivate() {
        model.enterPrivate()
        applyAppearance()
        showCurrent()
    }

    func leavePrivate() {
        guard model.isPrivate else { return }
        downloads.discard(in: model.space)
        drop(model.tree.allTabs)
        model.leavePrivate()
        applyAppearance()
        showCurrent()
    }

    func deleteSpace(_ space: BrowserSpace) {
        guard model.space === space, !space.isPrivate, model.spaces.count > 1 else { return }
        downloads.discard(in: space)
        drop(model.tree.allTabs)
        if let id = model.removeSpace() {
            WKWebsiteDataStore.remove(forIdentifier: id) { [weak self] error in
                if let error { self?.notify("Couldn’t remove website data", error.localizedDescription) }
            }
        }
        showCurrent()
    }

    func clearWebsiteData(in space: BrowserSpace) {
        guard canPresent, model.space === space else { return }
        let progress = UIAlertController(title: "Clearing website data…", message: nil, preferredStyle: .alert)
        present(progress, animated: true) { [weak self] in
            guard let self, model.space === space else {
                progress.dismiss(animated: false)
                return
            }
            let store = model.store(for: space)
            // Clear suspended back/forward pages using this container too.
            let affected = space.isPrivate ? [space] : model.spaces.filter { $0.info.containerID == space.info.containerID }
            for affectedSpace in affected {
                downloads.discard(in: affectedSpace)
                drop(affectedSpace.tree.allTabs)
            }
            store.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast) { [weak self] in
                progress.dismiss(animated: true) {
                    guard let self, self.model.space === space else { return }
                    self.showCurrent()
                }
            }
        }
    }

    private func drop(_ nodes: [TabNode]) {
        let ids = Set(nodes.map(\.id))
        suspended.removeAll { ids.contains($0.id) }
        for id in ids { pages.removeValue(forKey: id)?.disconnect() }
        if let currentPage, ids.contains(currentPage.node.id) { self.currentPage = nil }
    }

    /// WebKit owns the renderer. Keep recent tabs warm, then save limited
    /// in-memory back/forward state for the coldest tabs. Never serialize that
    /// opaque state into the user's session or closed-tab history.
    private func trimInactivePages(recheckPlayback: Bool) {
        guard pages.count > livePageLimit else { return }
        let candidates = pages.values.sorted { $0.node.lastActive < $1.node.lastActive }
        for page in candidates {
            guard pages.count > livePageLimit else { return }
            let view = page.webView
            guard currentPage !== page, view.cameraCaptureState == .none, view.microphoneCaptureState == .none,
                  page.node.url != nil, !page.space.tree.isPinned(page.node) || livePageLimit == 1 else { continue }
            if page.activity == .media && recheckPlayback { page.checkPlayback() }
            guard page.activity == .idle, pages[page.node.id] === page else { continue }
            // An empty WebKit history can still serialize to a non-nil
            // state. Restoring it starts no request, so fall back to the URL.
            if livePageLimit > 1, !view.isLoading, view.backForwardList.currentItem != nil,
               let state = view.interactionState {
                suspended.append((page.node.id, state, page.desktop))
                if suspended.count > 12 { suspended.removeFirst() }
            }
            pages[page.node.id] = nil
            page.disconnect()
        }
    }

    func playbackBecameIdle(_ page: BrowserPage) {
        guard currentPage !== page, pages[page.node.id] === page else { return }
        trimInactivePages(recheckPlayback: false)
    }

    override func didReceiveMemoryWarning() {
        super.didReceiveMemoryWarning()
        suspended.removeAll()
        livePageLimit = 1
        trimInactivePages(recheckPlayback: true)
    }

    func cycleTabs(offset: Int) {
        let tabs = model.tree.allTabs
        guard let index = tabs.firstIndex(where: { $0 === model.current }) else { return }
        model.select(tabs[(index + offset + tabs.count) % tabs.count])
        showCurrent()
    }

    func refreshTabs(force: Bool = false) {
        sidebar?.refresh(force: force)
        (presentedViewController as? TabListController)?.refresh(force: force)
    }

    func titleChanged(_ page: BrowserPage) {
        guard page.space === model.space else { return }
        sidebar?.updateTitle(page.node)
        (presentedViewController as? TabListController)?.updateTitle(page.node)
    }

    func progressChanged(_ page: BrowserPage) {
        guard currentPage === page else { return }
        strip.progress.progress = Float(page.webView.estimatedProgress)
    }

    func chromeChanged(_ page: BrowserPage) {
        guard currentPage === page else { return }
        updateStrip()
    }

    private func updateStrip() {
        strip.update(model: model, page: currentPage, usingSidebar: sidebarVisible)
        currentPage?.webView.isHidden = currentPage?.failure != nil
        if let failure = currentPage?.failure {
            var config = UIContentUnavailableConfiguration.empty()
            config.image = UIImage(systemName: "exclamationmark.triangle")
            config.text = "Couldn’t load " + (failure.url?.displayHost ?? "page")
            config.secondaryText = failure.message
            config.button.title = "Try Again"
            config.buttonProperties.primaryAction = UIAction { [weak self, weak page = currentPage] _ in
                guard let self, let page, currentPage === page, page.failure?.url == failure.url else { return }
                page.retry()
            }
            errorView.configuration = config
            errorView.isHidden = false
        } else {
            errorView.isHidden = true
        }
    }

    func blockerUnavailable() {
        guard !warnedBlocker, canPresent else { return }
        warnedBlocker = true
        notify("Blocker unavailable", "WebKit couldn’t load the bundled rules. This page will open without filtering.")
    }

    private func showStorageError() {
        guard !warnedStorage, let message = model.storageError, canPresent else { return }
        warnedStorage = true
        notify("Storage unavailable", message)
    }
}
