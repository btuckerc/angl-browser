import AnglCore
import AppKit
import WebKit

extension Notification.Name {
    static let anglTheme = Notification.Name("angl.theme")
    static let anglSettings = Notification.Name("angl.settings")
    static let anglTabAppearance = Notification.Name("angl.tabAppearance")
    static let anglWorkspaces = Notification.Name("angl.workspaces")
    static let anglSites = Notification.Name("angl.sites")
    static let anglDownloads = Notification.Name("angl.downloads")
    static let anglUserCSS = Notification.Name("angl.usercss")
    static let anglBookmarks = Notification.Name("angl.bookmarks")
    static let anglPower = Notification.Name("angl.power")
    static let anglKeys = Notification.Name("angl.keys")
}

/// Process-wide state for one profile: config, stores, WebKit environment, windows.
@MainActor
final class Browser {
    static var shared: Browser!

    let paths: Paths
    private(set) var settings: Settings
    private(set) var theme: Theme
    /// A new style's colors make new tint keys: the old style's tinted glyphs go with it.
    private(set) var style: Style { didSet { Style.dropTintedSymbols() } }
    private(set) var workspaces: WorkspaceConfig
    private(set) var sites: SiteStore
    private(set) var bookmarks: BookmarkStore { didSet { cachedFavorites = nil } }
    private var cachedFavorites: [Bookmark]?
    var favoriteBookmarks: [Bookmark] {
        if let cachedFavorites { return cachedFavorites }
        let result = bookmarks.favorites()
        cachedFavorites = result
        return result
    }
    let history: HistoryStore?
    let snapshots: SnapshotStore
    let web: WebEnvironment
    let downloads: Downloads
    private(set) var problems: [String] = []
    private(set) var windows: [BrowserWindowController] = []
    private var watcher: ConfigWatcher?
    private var appearanceObservation: NSKeyValueObservation?
    private var applyingAppearance = false
    private var housekeeping: Timer?
    private var pendingSave: Timer?
    private var lastSnapshotSession: SessionState?
    /// What was open at the last quit, until it is restored.
    private var lastSession: SessionState?

    init(profile: String) {
        let paths = Paths(profile: profile)
        self.paths = paths
        try? paths.ensureDirectories()
        var problems: [String] = []
        func load<T>(_ name: String, _ fallback: T, _ body: () throws -> T) -> T {
            do { return try body() } catch {
                problems.append("\(name): \(error.localizedDescription)")
                return fallback
            }
        }
        /// State angl writes itself: one that can't be read is kept under another name before anything is saved over it.
        func state<T>(_ file: URL, _ fallback: @autoclosure () -> T, _ body: () throws -> T) -> T {
            do { return try body() } catch {
                let kept = JSONFile.setAside(file).map { "kept as \($0)" } ?? "couldn't be moved aside"
                problems.append("\(file.lastPathComponent) can't be read (\(kept)): \(error.localizedDescription)")
                return fallback()
            }
        }
        let snapshots = SnapshotStore(dir: paths.snapshotsDir)
        self.snapshots = snapshots
        func newest() -> Snapshot? { snapshots.list().first.flatMap { try? snapshots.load(id: $0.id) } }
        settings = load("settings.json", Settings()) { try Settings.load(from: paths.settingsFile) }
        theme = load("theme.json", Theme()) { try Theme.load(from: paths.themeFile) }
        Commands.noteRadius(theme.radius)
        style = Browser.style(for: theme)
        let loadedWS = state(paths.workspacesFile, newest()?.workspaces) {
            try JSONFile.read(WorkspaceConfig.self, from: paths.workspacesFile)
        }
        var ws = loadedWS ?? WorkspaceConfig.initial()
        let beforeRepair = ws
        ws.repair(theme: theme)
        workspaces = ws
        sites = state(paths.sitesFile, SiteStore()) { try SiteStore.load(from: paths.sitesFile) }
        bookmarks = state(paths.bookmarksFile, BookmarkStore(root: [])) { try BookmarkStore.load(from: paths.bookmarksFile) }
        history = load("history", nil) { try HistoryStore(url: paths.historyDB) }
        let session = state(paths.sessionFile, newest()?.session) { try JSONFile.read(SessionState.self, from: paths.sessionFile) }
        lastSession = session
        web = WebEnvironment(paths: paths)
        downloads = Downloads(paths: paths)
        self.problems = problems
        if loadedWS == nil || ws != beforeRepair {
            try? JSONFile.write(workspaces, to: paths.workspacesFile)
        }
    }

    /// Shown once a window is there to show it.
    func reportProblems(adding problem: String?) {
        if let problem { problems.append(problem) }
        if !problems.isEmpty { frontWindow?.toast(problems.joined(separator: " · "), color: { $0.warn }) }
    }

    func start() {
        applyAppearance()
        _ = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { Browser.shared.restyle() }
        }
        appearanceObservation = NSApp.observe(\.effectiveAppearance) { _, _ in
            MainActor.assumeIsolated { Browser.shared.effectiveAppearanceChanged() }
        }
        Passwords.shared.start()
        web.start(settings: settings)
        watcher = ConfigWatcher(dirs: [paths.configDir, paths.cssDir]) { [weak self] in self?.reloadConfig() }
        // Minute-granular housekeeping; the tolerance lets macOS coalesce the wakeup with others.
        let tick = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { _ in
            MainActor.assumeIsolated { Browser.shared.minuteTick() }
        }
        tick.tolerance = 10
        housekeeping = tick
    }

    // MARK: Windows

    func register(_ w: BrowserWindowController) { windows.append(w); markSessionDirty() }
    func unregister(_ w: BrowserWindowController) {
        windows.removeAll { $0 === w }
        markSessionDirty()
    }

    var frontWindow: BrowserWindowController? {
        (NSApp.keyWindow?.windowController as? BrowserWindowController)
            ?? (NSApp.mainWindow?.windowController as? BrowserWindowController)
            // Neither is set while another app is in front: the one last used is topmost.
            ?? NSApp.orderedWindows.lazy.compactMap { $0.windowController as? BrowserWindowController }.first
            ?? windows.last
    }

    @discardableResult
    func newWindow(saved: SavedWindow? = nil, open url: URL? = nil) -> BrowserWindowController {
        let front = frontWindow?.window
        let w = BrowserWindowController(browser: self, saved: saved, space: frontWindow?.workspaceID)
        // A new window opens at the size of the one it came from, a step down and right.
        if saved == nil, let front, !front.styleMask.contains(.fullScreen), !front.isMiniaturized, let window = w.window {
            window.setFrame(front.frame, display: false)
            window.cascadeTopLeft(from: window.cascadeTopLeft(from: .zero))
        }
        register(w)
        w.showWindow(nil)
        if let url { w.openTab(url, activate: true) }
        else if saved == nil {
            if w.paletteMode { w.openAddressPalette(prefill: nil, newTab: true) }
            else { w.focusURLField() }
        }
        return w
    }

    /// Open URLs handed to us by the system (default browser, `open -a angl URL`).
    func open(urls: [URL], external: Bool = false) {
        if urls.contains(where: { u in
            guard ["http", "https"].contains(u.scheme?.lowercased() ?? "") else { return false }
            return policy(for: u).blocker && settings.blocking.lists.contains(where: \.enabled)
        }) { web.blocker.prepare() }
        if external, settings.tabs.externalLinks == .window, !urls.isEmpty {
            for u in urls { openLittleWindow(u) }
            return
        }
        let w = mainWindow ?? newWindow()
        for u in urls { w.openTab(u, activate: true) }
        w.window?.makeKeyAndOrderFront(nil)
    }

    /// The window links open in: the one last used that isn't a small window.
    var mainWindow: BrowserWindowController? {
        if let front = frontWindow, !front.little { return front }
        return NSApp.orderedWindows.lazy.compactMap { $0.windowController as? BrowserWindowController }.first { !$0.little }
            ?? windows.last { !$0.little }
    }

    /// A window about to be given its tabs.
    func emptyWindow(in space: UUID) -> BrowserWindowController {
        let front = frontWindow?.window
        let w = newWindow(saved: SavedWindow(frame: front.map { NSStringFromRect($0.frame.offsetBy(dx: 24, dy: -24)) }, activeWorkspace: space,
                                             trees: [], sidebarHidden: nil, sidebarWidth: nil))
        return w
    }

    /// tabs.externalLinks: a link from another app on its own, in the Space in front.
    private func openLittleWindow(_ url: URL) {
        if let w = windows.first(where: { $0.little && $0.active?.url == url }) { w.window?.makeKeyAndOrderFront(nil); return }
        let area = (frontWindow?.window?.screen ?? NSScreen.main)?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
        let size = NSSize(width: min(900, area.width - 80), height: min(720, area.height - 80))
        let step = CGFloat(windows.filter(\.little).count % 6) * 24
        let frame = NSRect(x: area.midX - size.width / 2 + step, y: area.midY - size.height / 2 - step, width: size.width, height: size.height)
        let w = newWindow(saved: SavedWindow(frame: NSStringFromRect(frame.integral), activeWorkspace: (mainWindow?.workspaceID ?? workspaces.workspaces[0].id),
                                             trees: [], sidebarHidden: true, sidebarWidth: nil, little: true))
        if w.palette.isVisible { w.palette.closePalette() }
        w.openTab(url, activate: true)
        w.focusContent()
    }

    // MARK: Closed windows

    /// Windows closed with pages in them, newest last; ⌘⇧T takes them back in order with closed tabs.
    private struct ClosedWindow: Codable {
        var date: Date
        var window: SavedWindow
        /// Each Space's container and the containers cleared on quit, as they were: both can change before the next save.
        var spaces: [UUID: UUID]?
        var cleared: Set<UUID>?
    }
    private lazy var closedWindows: [ClosedWindow] = (try? JSONFile.read([ClosedWindow].self, from: paths.closedWindowsFile)) ?? []

    func windowClosed(_ saved: SavedWindow) {
        guard saved.trees.contains(where: \.hasPages) else { return }
        var saved = saved
        let known = Set(workspaces.containers.map(\.id))
        saved.trees = saved.trees.map { $0.naming(onlyContainers: known) }
        closedWindows = closedWindows.suffix(49) + [ClosedWindow(
            date: Date(), window: saved,
            spaces: Dictionary(workspaces.workspaces.map { ($0.id, $0.containerID) }) { a, _ in a },
            cleared: Set(workspaces.containers.filter(\.clearOnQuit).map(\.id)))]
        saveClosedWindows()
    }

    /// Pages in a container that is cleared on quit are remembered until then, but not on disk.
    private func saveClosedWindows() {
        let cleared = Set(workspaces.containers.filter(\.clearOnQuit).map(\.id))
        let onDisk = closedWindows.compactMap { closed -> ClosedWindow? in
            var closed = closed
            let was = closed
            closed.window.trees = closed.window.trees.map { tree in
                tree.removing(containers: cleared.union(was.cleared ?? []),
                              spaceContainer: was.spaces?[tree.workspaceID] ?? workspaces.workspace(tree.workspaceID)?.containerID)
            }
            return closed.window.trees.contains(where: \.hasPages) ? closed : nil
        }
        try? JSONFile.write(onDisk, to: paths.closedWindowsFile)
    }

    /// nil: all of them.
    func forgetClosedWindows(since: Date? = nil) {
        // The file keeps whole seconds.
        closedWindows.removeAll { $0.date.addingTimeInterval(1) > since ?? .distantPast }
        saveClosedWindows()
    }

    /// The Dock icon with no window open: the one just closed, if that was in this run, else a new one.
    func reopenLastWindow() {
        guard let last = closedWindows.last, last.date > launched, last.window.little != true else { newWindow(); return }
        closedWindows.removeLast()
        saveClosedWindows()
        newWindow(saved: last.window)
    }
    private let launched = Date()

    var canReopen: Bool { !closedWindows.isEmpty || history?.recovery(reason: .closed, limit: 1).isEmpty == false }

    struct ClosedEntry { var title: String, url: URL?, date: Date, reopen: @MainActor () -> Void }

    func recentlyClosed(limit: Int) -> [ClosedEntry] {
        let tabs = (history?.recovery(reason: .closed, limit: limit) ?? []).map { row in
            let url = URL(string: row.url)
            return ClosedEntry(title: row.title.isEmpty ? url.map(Omnibox.display) ?? "Folder" : row.title, url: url, date: row.createdAt) { [weak self] in
                guard let self, let record = history?.recovery(id: row.id) else { return }
                let w = frontWindow ?? newWindow()
                if w.restore(record) { _ = history?.deleteRecovery(id: row.id) }
                if w.palette.isVisible { w.palette.closePalette() }
            }
        }
        let windows = closedWindows.map { closed in
            let n = closed.window.trees.map(\.tabCount).reduce(0, +)
            return ClosedEntry(title: "Window with \(n) tab\(n == 1 ? "" : "s")", url: nil, date: closed.date) { [weak self] in
                guard let self, let i = closedWindows.firstIndex(where: { $0.date == closed.date }) else { return }
                let window = closedWindows.remove(at: i).window
                saveClosedWindows()
                newWindow(saved: window)
            }
        }
        return Array((tabs + windows).sorted { $0.date > $1.date }.prefix(limit))
    }

    /// Whatever was closed last: a tab (into `window`, or a new one when none is open) or a window.
    func reopenClosed(in window: BrowserWindowController?) {
        let tab = history?.latestClosedRecovery()
        if let last = closedWindows.last, last.date > tab?.createdAt ?? .distantPast {
            closedWindows.removeLast()
            saveClosedWindows()
            newWindow(saved: last.window)
        } else if let tab {
            let w = window ?? newWindow(saved: SavedWindow(frame: nil, activeWorkspace: tab.workspaceID, trees: [],
                                                           sidebarHidden: nil, sidebarWidth: nil))
            if w.restore(tab) { _ = history?.deleteRecovery(id: tab.id) }
            // The new window opened with nothing to show, so its address palette came up.
            if window == nil, w.palette.isVisible { w.palette.closePalette() }
        }
    }

    // MARK: Session

    /// The first change schedules one save 5 s later; changes in between ride along, so sustained
    /// activity can't postpone it and a clean session never wakes the app.
    func markSessionDirty() {
        guard pendingSave == nil else { return }
        let t = Timer.scheduledTimer(withTimeInterval: 5, repeats: false) { _ in
            MainActor.assumeIsolated { _ = Browser.shared.saveSession() }
        }
        t.tolerance = 1
        pendingSave = t
    }

    var sessionState: SessionState { SessionState(windows: windows.map { $0.saved() }) }

    private let saving = DispatchQueue(label: "angl.session", qos: .utility)

    /// Encoding and writing happen behind the scenes, one after another. `wait`: angl is quitting.
    @discardableResult
    func saveSession(wait: Bool = false) -> SessionState {
        pendingSave?.invalidate()
        pendingSave = nil
        let state = sessionState
        let file = paths.sessionFile
        saving.async { try? JSONFile.write(state, to: file) }
        if wait { saving.sync {} }
        return state
    }

    func restoreSession() -> Bool {
        defer { lastSession = nil }
        guard settings.tabs.restoreOnLaunch, let s = lastSession, !s.windows.isEmpty else { return false }
        for w in s.windows { newWindow(saved: w) }
        return true
    }

    func takeSnapshot(auto: Bool, captured: SessionState? = nil) -> SnapshotInfo? {
        let session = captured ?? sessionState
        if auto, session == lastSnapshotSession { return nil }
        lastSnapshotSession = session
        let info = try? snapshots.save(Snapshot(date: Date(), auto: auto, workspaces: workspaces, session: session))
        snapshots.prune(keepAuto: settings.snapshots.keep)
        return info
    }

    /// Opening a snapshot adds its windows; it never replaces what's open. Missing workspaces/containers
    /// are added to the profile so the restored tabs keep their cookie jars.
    func openSnapshot(_ snap: Snapshot) {
        var cfg = workspaces
        for c in snap.workspaces.containers where cfg.container(c.id) == nil { cfg.containers.append(c) }
        for w in snap.workspaces.workspaces where cfg.workspace(w.id) == nil { cfg.workspaces.append(w) }
        if cfg != workspaces { setWorkspaces(cfg) }
        for w in snap.session.windows { newWindow(saved: w) }
    }

    private var lastAutoSnapshot = Date()

    private func minuteTick() {
        let now = Date()
        let unloadAfter = settings.tabs.unloadAfterMinutes
        if unloadAfter > 0 {
            let cutoff = now.addingTimeInterval(-unloadAfter * 60)
            for w in windows { w.unloadIdleTabs(before: cutoff) }
        }
        if settings.tabs.autoArchive {
            let cutoff = now.addingTimeInterval(-settings.tabs.archiveAfterHours * 3_600)
            for w in windows { w.archiveIdleTabs(before: cutoff) }
        }
        if settings.snapshots.autoEveryMinutes > 0,
           Date().timeIntervalSince(lastAutoSnapshot) >= settings.snapshots.autoEveryMinutes * 60 {
            lastAutoSnapshot = Date()
            _ = takeSnapshot(auto: true)
        }
        web.blocker.updateIfStale(settings: settings)
    }

    func willTerminate() {
        AgentShare.shared.stop(quietly: true)
        for w in windows { w.closePeek(attach: false) }
        let state = saveSession(wait: true)
        history?.flush()
        _ = takeSnapshot(auto: true, captured: state)
    }

    // MARK: Config

    private func reloadConfig() {
        var problems: [String] = []
        do {
            let t = try Theme.load(from: paths.themeFile)
            if t != theme { theme = t; restyle() }
        } catch { problems.append("theme.json: \(error.localizedDescription)") }
        do {
            applySettings(try Settings.load(from: paths.settingsFile))
        } catch { problems.append("settings.json: \(error.localizedDescription)") }
        if web.reloadUserCSS() { post(.anglUserCSS) }
        let keys = Commands.overrides
        if let problem = Commands.loadOverrides(paths) { problems.append(problem) }
        if keys != Commands.overrides { NSApp.mainMenu = Commands.buildMainMenu(); post(.anglKeys) }
        self.problems = problems
        if !problems.isEmpty { frontWindow?.toast(problems.joined(separator: " · "), color: { $0.warn }) }
    }

    /// The user's theme as drawn: in the effective appearance (`system` follows macOS), with stronger
    /// text and hairlines while macOS Increase Contrast is on.
    private static func style(for t: Theme) -> Style {
        let dark = switch t.appearance {
        case .dark: true
        case .light: false
        case .system: NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        }
        let drawn = t.resolved(dark: dark)
        let increaseContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        let glass = t.window.glass && glassRestriction == nil
        return Style(increaseContrast ? drawn.increasedContrast : drawn, glass: glass)
    }

    /// The appearance page explains why the saved preference may currently be inactive.
    static var glassRestriction: String? {
        guard #available(macOS 26.0, *) else { return "Liquid Glass requires macOS 26 or later." }
        let workspace = NSWorkspace.shared
        if workspace.accessibilityDisplayShouldIncreaseContrast { return "Increase Contrast is keeping surfaces solid." }
        if workspace.accessibilityDisplayShouldReduceTransparency { return "Reduce Transparency is keeping surfaces solid." }
        return nil
    }

    private func restyle() {
        Commands.noteRadius(theme.radius)
        applyAppearance() // first: `system` reads the app's effective appearance
        style = Browser.style(for: theme)
        post(.anglTheme)
    }

    /// macOS switched light/dark: only a `system` theme follows, and only when what it draws changes.
    /// Ignored while angl sets `NSApp.appearance` itself: that fires this observer synchronously, before
    /// `restyle` has stored the new style, and restyling from here would recurse.
    private func effectiveAppearanceChanged() {
        guard theme.appearance == .system, !applyingAppearance else { return }
        let next = Browser.style(for: theme)
        guard next.theme.appearance != style.theme.appearance else { return }
        style = next
        post(.anglTheme)
    }

    private func applyAppearance() {
        applyingAppearance = true
        defer { applyingAppearance = false }
        switch theme.appearance {
        case .dark: NSApp.appearance = NSAppearance(named: .darkAqua)
        case .light: NSApp.appearance = NSAppearance(named: .aqua)
        case .system: NSApp.appearance = nil
        }
    }

    func post(_ name: Notification.Name) {
        NotificationCenter.default.post(name: name, object: nil)
    }

    /// Write one settings value (dot path) into the user's partial settings.json.
    func setSetting(path: String, value: Any?) throws {
        let s = try writeLayered(file: paths.settingsFile, path: path, value: value) { try JSONFile.layered(Settings(), user: $0, atomic: Settings.atomicPaths) }
        applySettings(s)
    }

    /// Changing a sidebar preference needn't rebuild content policies for every loaded page.
    private func applySettings(_ next: Settings) {
        guard next != settings else { return }
        var visualOnly = settings
        visualOnly.tabs.siteIcons = next.tabs.siteIcons
        visualOnly.tabs.hoverPreviews = next.tabs.hoverPreviews
        visualOnly.tabs.hideNotificationCounts = next.tabs.hideNotificationCounts
        if settings.tabs.siteIcons == .favicons, next.tabs.siteIcons != .favicons {
            Favicons.cancelPending()
        }
        settings = next
        post(visualOnly == next ? .anglTabAppearance : .anglSettings)
    }

    /// Write one theme token (dot path) into the user's partial theme.json.
    func setTheme(path: String, value: Any?) throws {
        let t = try writeLayered(file: paths.themeFile, path: path, value: value, decode: Theme.layered(user:))
        if t != theme { theme = t; restyle() }
    }

    /// Set `path` in a partial user JSON file, validating the decoded result (`decode` layers the
    /// user object over the defaults) before writing so a bad value never lands on disk. A file that
    /// exists but can't be read as a JSON object is left alone: rewriting it would drop every other override.
    private func writeLayered<T>(file: URL, path: String, value: Any?, decode: (Any) throws -> T) throws -> T {
        var user: [String: Any] = [:]
        if FileManager.default.fileExists(atPath: file.path) {
            let existing = try Data(contentsOf: file)
            if !existing.isEmpty {
                guard let object = (try? JSONSerialization.jsonObject(with: existing)) as? [String: Any] else {
                    throw PageCommands.Failure(message: "\(file.lastPathComponent) isn't valid JSON; fix it, then try again")
                }
                user = object
            }
        }
        user = setPath(user, path.split(separator: ".").map(String.init), value)
        let data = try JSONSerialization.data(withJSONObject: user, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        let decoded = try decode(user)
        try FileManager.default.createDirectory(at: paths.configDir, withIntermediateDirectories: true)
        try data.write(to: file, options: .atomic)
        return decoded
    }

    private func setPath(_ obj: [String: Any], _ keys: [String], _ value: Any?) -> [String: Any] {
        guard let k = keys.first else { return obj }
        var o = obj
        if keys.count == 1 {
            o[k] = value
        } else {
            let child = setPath(o[k] as? [String: Any] ?? [:], Array(keys.dropFirst()), value)
            o[k] = child.isEmpty ? nil : child
        }
        return o
    }

    func setWorkspaces(_ cfg: WorkspaceConfig) {
        var c = cfg
        c.repair(theme: theme)
        let proxiesChanged = c.containers.map(\.proxy) != workspaces.containers.map(\.proxy)
        let deleted = workspaces.containers.filter { c.container($0.id) == nil }.map(\.id)
        workspaces = c
        // Erase deleted containers' data only once the deletion is on disk; otherwise a restart
        // would bring the containers back empty.
        let saved = (try? JSONFile.write(c, to: paths.workspacesFile)) != nil
        if proxiesChanged { web.applyProxies(c) }
        post(.anglWorkspaces)  // windows move their tabs off deleted containers first
        if saved { for id in deleted { Task { await web.removeStore(of: id) } } }
        markSessionDirty()
    }

    func updateSite(_ url: URL, _ change: (inout SiteOverrides) -> Void) {
        let was = sites
        sites.update(url, change)
        guard sites != was else { return }
        try? JSONFile.write(sites, to: paths.sitesFile)
        post(.anglSites)
    }

    /// Unhides everything on the page's site, wherever up its domain it was hidden.
    func showHidden(on url: URL) {
        guard let host = SiteStore.key(for: url) else { return }
        var s = sites
        for (key, o) in s.sites where o.hidden != nil && (host == key || host.hasSuffix("." + key)) {
            var o = o
            o.hidden = nil
            s.sites[key] = o.isEmpty ? nil : o
        }
        setSites(s)
    }

    func setSites(_ store: SiteStore) {
        sites = store
        try? JSONFile.write(sites, to: paths.sitesFile)
        post(.anglSites)
    }

    func policy(for url: URL?) -> SitePolicy {
        guard let url, url.scheme == "http" || url.scheme == "https" else {
            // Internal and local pages: JS on, no content tweaks.
            var p = SiteStore().policy(for: URL(string: "about:blank")!, defaults: settings.content)
            p.javascript = true; p.blocker = false; p.blockRemoteFonts = false; p.square = false; p.dark = .off
            return p
        }
        return sites.policy(for: url, defaults: settings.content)
    }

    func setBookmarks(_ b: BookmarkStore) {
        bookmarks = b
        try? b.save(to: paths.bookmarksFile)
        post(.anglBookmarks)
    }

    func container(for tab: TabNode, in workspace: Workspace) -> Container {
        tab.containerID.flatMap(workspaces.container) ?? workspaces.container(workspace.containerID) ?? workspaces.containers[0]
    }
}
