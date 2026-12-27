import AnglCore
import AppKit
import WebKit

/// The live side of a tab node: a web view (only while loaded), its delegates and page policy.
/// Unloaded tabs keep their node (title, URL, interactionState) and cost no WebContent process.
@MainActor
final class Tab: NSObject, WKNavigationDelegate, WKUIDelegate {
    let node: TabNode
    /// Changes only when the tab moves to another window.
    unowned var owner: BrowserWindowController
    private(set) var webView: AnglWebView?
    private var observers: [NSKeyValueObservation] = []
    private(set) var policy: SitePolicy?
    /// What the tab's user content controller holds, so navigations replace only what changed.
    private struct Applied { var lists: String?; var scripts: [InjectedScripts.Script]?; var handlers: String? }
    private var applied = Applied()
    /// night-audio.js is in the tab's scripts (it runs from the next load on).
    private var nightAudioInstalled = false
    /// youtube-frames.js is in the tab's scripts; it must run wherever the YouTube rule list is.
    private var youtubeFramesInstalled = false
    var muted = false
    /// Frames (status.js ids) that have reported media, and whether it plays now. WebKit's audio flag
    /// covers WebAudio and detached media; the frames are its fallback and carry volume updates to iframes.
    private var mediaFrames: [String: (info: WKFrameInfo, playing: Bool)] = [:]
    private var mediaPlaying: Bool { mediaFrames.values.contains { $0.playing } }
    private var playingAudio = false
    /// Speaker glyph: WebKit's audio flag, or the media frames when that private API is missing.
    var isPlaying: Bool { Tab.observesAudio ? playingAudio : mediaPlaying }
    private var iconRequest: Task<Void, Never>?
    private var iconURL: URL?
    var pageIcon: NSImage? { iconURL.flatMap(Favicons.cached) }
    private(set) var isLoading = false
    private(set) var progress: Double = 0
    /// href of the link the page's context menu opened on (from status.js).
    fileprivate(set) var contextLink: URL?
    /// The page's selected text when its context menu opened.
    fileprivate(set) var contextSelection = ""
    /// The tab this one was opened in front of. Closing it goes back there, until another tab is shown.
    var opener: UUID?
    /// Opened in the background for a link that was clicked, rather than restored or loaded with others.
    var openedByClick = false
    /// The load showing angl's own error page, and whether that page is the one on screen: it stands at
    /// the failed address but is neither a visit nor that page's title.
    private var errorNavigation: WKNavigation?
    private var showsError = false
    /// The address last loaded with its tracking codes taken off, until a page opens.
    private var cleaned: URL?
    /// The page's visit is in History already.
    private var recorded = false

    init(node: TabNode, owner: BrowserWindowController) {
        self.node = node
        self.owner = owner
    }

    var browser: Browser { Browser.shared }
    var isLoaded: Bool { webView != nil }

    var protectsFromAutomaticRemoval: Bool {
        guard let webView else { return false }
        return mediaPlaying || playingAudio || edited
            || webView.cameraCaptureState == .active || webView.microphoneCaptureState == .active
    }
    /// Something was written into the page's longer text fields since it loaded.
    private var edited = false
    var url: URL? { webView?.url ?? node.url }
    var displayTitle: String {
        if !node.title.isEmpty { return node.title }
        if let u = url { return u.scheme == InternalPages.scheme ? InternalPages.title(for: u) : Omnibox.display(u) }
        return "New Tab"
    }
    var container: Container { owner.container(for: node) }

    // MARK: Lifecycle

    /// Create the web view (restoring back/forward state when we have it) and start loading.
    func load() {
        guard webView == nil else { return }
        if let u = node.url { prepareBlockerIfNeeded(for: u) }
        let wv = makeWebView(configuration: nil)
        // File pages load fresh: restored back/forward state carries no file read access, and WebKit
        // kills the WebContent process over it (a crash on every reload).
        if let state = node.interactionState, node.url?.isFileURL != true {
            wv.interactionState = state
        } else if let url = node.url {
            navigate(url)
        }
    }

    func navigate(_ url: URL) {
        // Persist now: KVO later sees the same URL, and a load that never finishes has no didFinish.
        if node.url != url { browser.markSessionDirty() }
        node.url = url
        prepareBlockerIfNeeded(for: url)
        if webView == nil { _ = makeWebView(configuration: nil) }
        if url.isFileURL {
            webView?.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
        } else {
            webView?.load(URLRequest(url: url))
        }
    }

    /// Drop the web view, keeping enough state to come back where we were.
    func unload() {
        AgentShare.shared.ended(self)
        Passwords.shared.pageHidden(in: self)
        PasskeyBridge.shared.documentGone(in: self)
        owner.endPageFullscreen(of: self, tellPage: false)
        owner.dropQuestions(from: self)
        answerWaiting(false)
        guard let wv = webView else { return }
        iconRequest?.cancel()
        captureState()
        edited = false
        observers.removeAll()
        if Tab.observesAudio { wv.removeObserver(self, forKeyPath: Tab.audioKey) }
        mediaFrames = [:]
        playingAudio = false
        wv.stopLoading()
        wv.navigationDelegate = nil
        wv.uiDelegate = nil
        wv.configuration.userContentController.removeAllScriptMessageHandlers()
        wv.removeFromSuperview()
        webView = nil
        isLoading = false
        progress = 0
        applied = Applied()
        owner.tabChanged(self)
    }

    func captureState() {
        guard let wv = webView else { return }
        if let data = wv.interactionState as? Data { node.interactionState = data }
        if let u = wv.url { node.url = u }
    }

    func reload(fromOrigin: Bool) {
        guard let wv = webView else { load(); return }
        if wv.url == nil, let u = node.url { navigate(u); return }
        _ = fromOrigin ? wv.reloadFromOrigin() : wv.reload()
    }

    /// Build the web view. `configuration` is WebKit's for window.open children; it must be used as is
    /// (apart from a fresh user content controller so per-tab policy stays per tab).
    @discardableResult
    func makeWebView(configuration: WKWebViewConfiguration?) -> AnglWebView {
        let cfg = configuration ?? browser.web.configuration(container: container, settings: browser.settings)
        if configuration != nil { cfg.userContentController = WKUserContentController() }
        let wv = AnglWebView(frame: NSRect(origin: .zero, size: owner.pageSize), configuration: cfg)
        wv.tab = self
        wv.navigationDelegate = self
        wv.uiDelegate = self
        wv.allowsBackForwardNavigationGestures = true
        wv.allowsMagnification = true
        wv.isInspectable = browser.settings.developer.inspector
        wv.underPageBackgroundColor = browser.style.base
        // Theme colour until a document commits (see didCommit). A window.open child may never commit:
        // its opener can write straight into the initial document.
        wv.setValue(configuration != nil, forKey: "drawsBackground")
        webView = wv
        applied.handlers = handlers(isInternal: false, isTwitch: false)
        installHandlers(isInternal: false, isTwitch: false)
        observers = [
            wv.observe(\.title, options: [.new]) { [weak self] wv, _ in
                MainActor.assumeIsolated {
                    guard let self, let t = wv.title, !t.isEmpty else { return }
                    if let u = wv.url, !self.showsError { self.browser.history?.updateTitle(url: u, title: t) }
                    guard t != self.node.title else { return }
                    self.node.title = t
                    self.owner.tabChanged(self)
                }
            },
            wv.observe(\.url, options: [.new]) { [weak self] wv, _ in
                MainActor.assumeIsolated {
                    guard let self, let u = wv.url else { return }
                    // Same-document navigation (pushState) has no didFinish; persist the route. Titles
                    // aren't persisted here: some pages tick them every second, and a load refreshes them.
                    if u != self.node.url { self.browser.markSessionDirty() }
                    self.node.url = u
                    self.owner.tabChanged(self)
                }
            },
            wv.observe(\.estimatedProgress, options: [.new]) { [weak self] wv, _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.progress = wv.estimatedProgress
                    self.owner.progressChanged(self)
                }
            },
            wv.observe(\.isLoading, options: [.new]) { [weak self] wv, _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.isLoading = wv.isLoading
                    self.owner.tabChanged(self)
                    self.owner.progressChanged(self)
                }
            },
            // The window may have changed meanwhile, which a page in WebKit's full screen is left out of.
            wv.observe(\.fullscreenState, options: [.new]) { [weak self] wv, _ in
                MainActor.assumeIsolated { if wv.fullscreenState == .notInFullscreen { self?.owner.root.needsLayout = true } }
            },
            wv.observe(\.canGoBack, options: [.new]) { [weak self] _, _ in
                MainActor.assumeIsolated { if let self, self.owner.active === self { self.owner.navBar.update() } }
            },
            wv.observe(\.canGoForward, options: [.new]) { [weak self] _, _ in
                MainActor.assumeIsolated { if let self, self.owner.active === self { self.owner.navBar.update() } }
            },
        ]
        if Tab.observesAudio { wv.addObserver(self, forKeyPath: Tab.audioKey, options: [.new], context: nil) }
        applyNativeMute()
        owner.webViewCreated(for: self)
        return wv
    }

    // MARK: Audio (private WebKit API, the same Safari's tab audio indicator uses; guarded so
    // a WebKit without it falls back to status.js media events and element muting)

    private static let audioKey = "_isPlayingAudio"
    private static let observesAudio = WKWebView.instancesRespond(to: NSSelectorFromString(audioKey))
    private static let setPageMuted = NSSelectorFromString("_setPageMuted:")
    /// Page-level mute covers WebAudio as well as media elements.
    static let nativeMute = WKWebView.instancesRespond(to: setPageMuted)
        && WKWebView.instancesRespond(to: NSSelectorFromString("_mediaMutedState"))

    nonisolated override func observeValue(forKeyPath keyPath: String?, of object: Any?,
                                           change: [NSKeyValueChangeKey: Any]?, context: UnsafeMutableRawPointer?) {
        let playing = (change?[.newKey] as? NSNumber)?.boolValue ?? false
        let source = (object as AnyObject?).map(ObjectIdentifier.init)
        MainActor.assumeIsolated {
            guard source != nil, source == webView.map(ObjectIdentifier.init), playing != playingAudio else { return }
            playingAudio = playing
            owner.tabChanged(self)
            owner.playbackChanged(self)
        }
    }

    /// Sets only the audio bit of WebKit's _WKMediaMutedState mask (audio = 1), leaving capture bits alone.
    private func applyNativeMute() {
        guard Tab.nativeMute, let wv = webView else { return }
        let current = (wv.value(forKey: "_mediaMutedState") as? NSNumber)?.uintValue ?? 0
        let next = muted ? current | 1 : current & ~1
        guard next != current else { return }
        typealias SetMuted = @convention(c) (AnyObject, Selector, UInt) -> Void
        unsafeBitCast(wv.method(for: Tab.setPageMuted), to: SetMuted.self)(wv, Tab.setPageMuted, next)
    }

    /// Element muting in volume.js, only when WebKit can't mute the page.
    private var scriptMuted: Bool { muted && !Tab.nativeMute }

    private func installHandlers(isInternal: Bool, isTwitch: Bool) {
        guard let c = webView?.configuration.userContentController else { return }
        c.removeAllScriptMessageHandlers()
        let proxy = WeakScriptHandler(self)
        c.add(proxy, contentWorld: InjectedScripts.world, name: "anglStatus")
        if Passwords.shared.enabled {
            c.add(Passwords.shared, contentWorld: Passwords.world, name: Passwords.handlerName)
        }
        c.addScriptMessageHandler(PasskeyBridge.shared, contentWorld: .page, name: PasskeyBridge.name)
        if isTwitch && browser.settings.twitch.emotes {
            c.addScriptMessageHandler(TwitchEmoteBridge.shared, contentWorld: InjectedScripts.twitchWorld, name: "anglTwitchEmotes")
        }
        if isInternal { c.addScriptMessageHandler(PageBridge.shared, contentWorld: .page, name: PageBridge.name) }
        if browser.settings.content.fullscreen != .native {
            c.addScriptMessageHandler(FullscreenBridge(self), contentWorld: InjectedScripts.world, name: FullscreenBridge.name)
        }
    }

    /// What `installHandlers` goes by.
    private func handlers(isInternal: Bool, isTwitch: Bool) -> String {
        "\(isInternal)|\(isTwitch)|\(Passwords.shared.enabled)|\(browser.settings.twitch.emotes)|\(browser.settings.content.fullscreen != .native)"
    }

    private func prepareBlockerIfNeeded(for url: URL) {
        guard ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return }
        let p = browser.policy(for: url)
        if p.blocker && browser.settings.blocking.lists.contains(where: \.enabled) {
            browser.web.blocker.prepare()
        }
    }

    /// Install block lists, scripts and handlers for the page about to load. Each part is replaced
    /// only when the page needs something different, so ordinary navigations don't make WebKit
    /// re-ship rule lists and scripts to the web process.
    private func applyPolicy(for url: URL) -> SitePolicy {
        let p = browser.policy(for: url)
        policy = p
        guard let c = webView?.configuration.userContentController else { return p }
        let isInternal = url.scheme == InternalPages.scheme
        let isTwitch = InjectedScripts.isTwitch(url)
        let twitch = browser.settings.twitch
        let advancedEnabled = browser.settings.blocking.advanced && p.blocker
        let content = browser.settings.content
        let nightAudio = content.nightAudio
        let youtubeFrames = content.youtubeFrames && InjectedScripts.isYouTube(url)
        let blocker = browser.web.blocker
        let lists = "\(p.blocker)|\(p.blockRemoteFonts)|\(blocker.lists.count)|\(blocker.stateGeneration)|\(blocker.fontList != nil)|\(youtubeFrames && blocker.youtubeList != nil)"
        if lists != applied.lists {
            applied.lists = lists
            blocker.apply(p, youtubeFrames: youtubeFrames, to: c)
        }
        let scripts = browser.web.scripts.scripts(p, url: url, muted: scriptMuted, content: content, twitchEmotes: twitch.emotes,
                                                  advancedEntries: blocker.advancedEntries(for: url, enabled: advancedEnabled))
        if scripts != applied.scripts {
            applied.scripts = scripts
            browser.web.scripts.install(scripts, on: c)
        }
        nightAudioInstalled = nightAudio && p.javascript
        youtubeFramesInstalled = youtubeFrames
        let handlers = handlers(isInternal: isInternal, isTwitch: isTwitch)
        if handlers != applied.handlers {
            applied.handlers = handlers
            // Without the bridge the open page could no longer say it left: end it first.
            if content.fullscreen == .native { owner.endPageFullscreen(of: self, tellPage: true) }
            installHandlers(isInternal: isInternal, isTwitch: isTwitch)
        }
        return p
    }

    /// Policy inputs changed (settings, block lists): next navigation re-applies.
    func invalidatePolicy() {
        let hadNightAudio = nightAudioInstalled
        let hadYouTubeFrames = youtubeFramesInstalled
        let wasHidden = policy?.hidden ?? []
        if let u = webView?.url {
            if ["http", "https"].contains(u.scheme?.lowercased() ?? "") {
                let p = browser.policy(for: u)
                let blocker = browser.web.blocker
                let needMain = p.blocker && browser.settings.blocking.lists.contains(where: \.enabled) && blocker.lists.isEmpty
                let needFonts = p.blockRemoteFonts && blocker.fontList == nil
                let needYouTube = browser.settings.content.youtubeFrames && InjectedScripts.isYouTube(u) && blocker.youtubeList == nil
                if needMain || needFonts || needYouTube {
                    Task { @MainActor [weak self] in
                        await blocker.waitUntilReady(mainLists: needMain, fonts: needFonts, youtube: needYouTube)
                        guard let self, let cur = self.webView?.url else { return }
                        self.applied.lists = nil
                        _ = self.applyPolicy(for: cur)
                    }
                }
            }
            _ = applyPolicy(for: u)
        }
        if let p = policy, p.hidden != wasHidden {
            webView?.evaluateJavaScript(InjectedScripts.hiddenScript(p.hidden), in: nil, in: InjectedScripts.world) { _ in }
        }
        // Night audio follows the switch in the open page too. Off hands back native audio at once;
        // on resumes a script that is already there, or installs it for the page's next video (the
        // current one's audio was appended unseen).
        if hadNightAudio != nightAudioInstalled {
            let js = nightAudioInstalled
                ? "dispatchEvent(new Event('anglnightaudioon'));\n" + browser.web.scripts.source("night-audio.js")
                : "dispatchEvent(new Event('anglnightaudiooff'))"
            for frame in [nil] + mediaFrames.values.map(\.info).filter({ !$0.isMainFrame }) {
                webView?.evaluateJavaScript(js, in: frame, in: .page) { _ in }
            }
        }
        // The YouTube rule list blocks the open page's new thumbnails at once, so the script has to
        // run there now, not from the next load; switched off, it puts the originals back.
        if !hadYouTubeFrames, youtubeFramesInstalled {
            webView?.evaluateJavaScript(browser.web.scripts.source("youtube-frames.js"), in: nil, in: InjectedScripts.world) { _ in }
        } else if hadYouTubeFrames, !youtubeFramesInstalled {
            webView?.evaluateJavaScript("window.anglYouTubeFrames?.stop()", in: nil, in: InjectedScripts.world) { _ in }
        }
    }

    func toggleMute() {
        muted.toggle()
        applyVolume()
        owner.tabChanged(self)
    }

    // MARK: Picture in Picture

    /// `already`: `enter` found a video in Picture in Picture already, so coming back to the tab leaves it there.
    enum PictureInPicture: String { case toggle, enter, exit, on, off, already, noVideo = "none" }

    /// Set when switching away moved this tab's video to Picture in Picture; coming back ends it.
    var autoPictureInPicture = false

    /// angl's world, so the page's own overrides don't get in the way. `enter` takes only a playing video.
    private static let pictureInPictureScript = """
    if (document.pictureInPictureElement) {
      if (mode === 'enter') return 'already';
      await document.exitPictureInPicture();
      return 'off';
    }
    if (mode === 'exit') return 'none';
    const area = (v) => { const r = v.getBoundingClientRect(); return r.width * r.height; };
    const all = [...document.querySelectorAll('video')].filter((v) => v.readyState > 0 && !v.disablePictureInPicture);
    const v = all.find((v) => !v.paused && !v.muted) ?? all.find((v) => !v.paused) ?? all.sort((a, b) => area(b) - area(a))[0];
    if (!v || (mode === 'enter' && v.paused)) return 'none';
    await v.requestPictureInPicture();
    return 'on';
    """

    /// The main frame first, then iframes that reported media (an embedded player).
    @discardableResult
    func pictureInPicture(_ mode: PictureInPicture) async -> PictureInPicture {
        guard let wv = webView else { return .noVideo }
        let frames: [WKFrameInfo?] = [nil] + mediaFrames.values.map(\.info).filter { !$0.isMainFrame }
        for frame in frames {
            let result = try? await wv.callAsyncJavaScript(Tab.pictureInPictureScript, arguments: ["mode": mode.rawValue],
                                                            in: frame, contentWorld: InjectedScripts.world)
            if let r = (result as? String).flatMap(PictureInPicture.init(rawValue:)), r != .noVideo { return r }
        }
        return .noVideo
    }

    func togglePictureInPicture() {
        autoPictureInPicture = false
        let owner = owner
        Task {
            if await pictureInPicture(.toggle) == .noVideo { owner.toast("no video on this page", color: { $0.muted }) }
        }
    }

    /// For the sidebar's player: the first frame with something worth showing. Sound a page makes without
    /// an element in it (Web Audio, a detached player) can't be paused from here, so it isn't shown.
    func nowPlaying(_ action: String = "") async -> MiniPlayer.Playing? {
        guard let wv = webView else { return nil }
        let script = browser.web.scripts.source("now-playing.js")
        let frames: [WKFrameInfo?] = [nil] + mediaFrames.values.map(\.info).filter { !$0.isMainFrame }
        for frame in frames {
            guard let r = try? await wv.callAsyncJavaScript(script, arguments: ["action": action], in: frame,
                                                            contentWorld: InjectedScripts.world) as? [String: Any] else { continue }
            return .init(title: r["title"] as? String ?? "", artist: r["artist"] as? String ?? "",
                         paused: r["paused"] as? Bool ?? false, video: r["video"] as? Bool ?? false)
        }
        return nil
    }

    func applyVolume() {
        guard webView != nil else { return }
        applyNativeMute()
        sendVolume(to: nil)
        for frame in mediaFrames.values where !frame.info.isMainFrame { sendVolume(to: frame.info) }
    }

    /// Updates volume.js in one frame (nil = main); iframes are reached through their media reports.
    private func sendVolume(to frame: WKFrameInfo?) {
        let f = InjectedScripts.volumeFactor(policy?.volumeDB ?? 0)
        webView?.evaluateJavaScript("window.__anglVolume && window.__anglVolume.set(\(f), \(scriptMuted))", in: frame,
                                    in: InjectedScripts.world) { _ in }
    }

    func showInspector() {
        guard let wv = webView else { return }
        wv.isInspectable = true
        // No public API opens the inspector; _inspector.show is what Safari's menu item calls.
        if wv.responds(to: NSSelectorFromString("_inspector")),
           let inspector = wv.value(forKey: "_inspector") as? NSObject,
           inspector.responds(to: NSSelectorFromString("show")) {
            inspector.perform(NSSelectorFromString("show"))
        }
    }

    // MARK: Messages from injected scripts

    fileprivate func handle(_ message: WKScriptMessage) {
        let body = message.body as? [String: Any] ?? [:]
        switch message.name {
        case "anglStatus":
            let href = (body["href"] as? String).flatMap(URL.init(string:))
            switch body["type"] as? String {
            case "edited": edited = true
            case "context":
                contextLink = href
                contextSelection = body["selection"] as? String ?? ""
            case "media":
                guard let frame = body["frame"] as? String else { break }
                let playing = body["playing"] as? Bool == true
                let wasPlaying = isPlaying
                if body["gone"] as? Bool == true {
                    mediaFrames[frame] = nil
                } else {
                    mediaFrames[frame] = (message.frameInfo, playing)
                    // An iframe may have missed volume or fallback-mute changes made before it played.
                    if playing, !message.frameInfo.isMainFrame { sendVolume(to: message.frameInfo) }
                }
                if isPlaying != wasPlaying { owner.tabChanged(self) }
                owner.playbackChanged(self)
            default: owner.showHover(href, from: self)
            }
        default:
            break
        }
    }

    // MARK: WKNavigationDelegate

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 preferences: WKWebpagePreferences) async -> (WKNavigationActionPolicy, WKWebpagePreferences) {
        guard let url = action.request.url else { return (.cancel, preferences) }
        let mainFrame = action.targetFrame?.isMainFrame ?? true
        let web = url.scheme == "http" || url.scheme == "https"
        let steered = AgentShare.shared.isSteering(self)
        if action.targetFrame == nil || action.shouldPerformDownload ? AgentShare.shared.holds(self) : mainFrame && AgentShare.shared.holds(self, from: url) {
            return (.cancel, preferences)
        }

        let page = web || url.scheme.map { [InternalPages.scheme, "about", "file", "data", "blob"].contains($0) } ?? false

        if action.shouldPerformDownload { return (.download, preferences) }
        if action.navigationType == .linkActivated {
            let middle = action.buttonNumber == 2 || action.buttonNumber == 4
            let flags = action.modifierFlags
            if flags.contains(.option) && !flags.contains(.command) { return (.download, preferences) }
            if page, flags.contains(.command) || middle {
                owner.openChild(of: self, url: url, configuration: nil, activate: flags.contains(.shift))
                return (.cancel, preferences)
            }
            // ⇧-click reads the link over this page.
            if flags.contains(.shift), web, Tab.byUser(action), owner.active === self || owner.isSplitMember(node) {
                owner.peek(url, from: self)
                return (.cancel, preferences)
            }
            // tabs.peekFromPins: a pinned tab stays on its site.
            if web, mainFrame, browser.settings.tabs.peekFromPins, flags.isDisjoint(with: [.shift, .command, .option, .control]),
               Tab.byUser(action), owner.active === self, owner.tree.isPinned(node),
               let here = self.url.flatMap(SiteStore.key(for:)), let there = SiteStore.key(for: url),
               here != there, !here.hasSuffix("." + there), !there.hasSuffix("." + here) {
                owner.peek(url, from: self)
                return (.cancel, preferences)
            }
        }
        guard mainFrame else { return (.allow, preferences) }

        if !page {
            if action.navigationType == .linkActivated || action.navigationType == .other {
                // Declared nonnull, but absent for some loads.
                await openApp(url, from: (action.value(forKey: "sourceFrame") as? WKFrameInfo)?.securityOrigin)
            }
            closeIfEmpty(webView)
            return (.cancel, preferences)
        }
        // A link or form that opens a new tab: that tab decides for itself (its Space, clean URL and
        // site settings). Anything done here would happen to the page the link is on.
        if action.targetFrame == nil { return (.allow, preferences) }
        let get = (action.request.httpMethod ?? "GET") == "GET"
        if web, get {
            if !steered, let rule = Engine.rule(for: url, in: browser.settings.engines.rules), let engine = Engine.engine(id: rule.engine),
               Handoff.appURL(for: engine) != nil, mayLeave(webView) {
                _ = await Handoff.open(url, in: engine)
                // The other browser may take seconds to start; the tab or its window can be gone by then.
                guard self.webView === webView else { return (.cancel, preferences) }
                owner.toast("opened in \(engine.name)", color: { $0.secondary })
                if webView.backForwardList.currentItem == nil { owner.close(self, subtree: false, remember: false) }
                return (.cancel, preferences)
            }
            if !steered, let ws = owner.workspaceClaiming(url, from: self) {
                owner.reopen(url, in: ws, from: self)
                return (.cancel, preferences)
            }
            // Back, Forward and Reload go where the page already was. A site that answers the clean address
            // by adding its codes again gets its way rather than a loop.
            if browser.settings.privacy.cleanURLs, action.navigationType != .backForward, action.navigationType != .reload {
                let clean = CleanURL.clean(url)
                if clean != url, clean != cleaned {
                    cleaned = clean
                    webView.load(URLRequest(url: clean))
                    return (.cancel, preferences)
                }
            }
        }
        if web {
            let p = browser.policy(for: url)
            let needsMain = p.blocker && browser.settings.blocking.lists.contains(where: \.enabled)
            let needsFonts = p.blockRemoteFonts
            let needsYouTube = browser.settings.content.youtubeFrames && InjectedScripts.isYouTube(url)
            if needsMain || needsFonts || needsYouTube {
                await browser.web.blocker.waitUntilReady(mainLists: needsMain, fonts: needsFonts, youtube: needsYouTube)
                guard self.webView === webView else { return (.cancel, preferences) }
            }
        }
        let p = applyPolicy(for: url)
        preferences.allowsContentJavaScript = p.javascript
        if #available(macOS 26.4, *) {
            preferences.securityRestrictionMode = switch p.hardening {
            case .off: .none
            case .noJIT: .maximizeCompatibility
            case .lockdown: .lockdown
            }
        } else {
            preferences.isLockdownModeEnabled = p.hardening == .lockdown
        }
        return (.allow, preferences)
    }

    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse) async -> WKNavigationResponsePolicy {
        if let http = response.response as? HTTPURLResponse,
           let cd = http.value(forHTTPHeaderField: "Content-Disposition"), cd.lowercased().hasPrefix("attachment") {
            return AgentShare.shared.holds(self) ? .cancel : .download
        }
        return response.canShowMIMEType ? .allow : AgentShare.shared.holds(self) ? .cancel : .download
    }

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
        browser.downloads.adopt(download)
        closeIfEmpty(webView)
    }

    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
        browser.downloads.adopt(download)
        closeIfEmpty(webView)
    }

    /// mailto:, zoommtg:, … go to their apps. A site asks once per kind of link; mail, phone and
    /// message links only start a draft, so they open as they always have.
    private func openApp(_ url: URL, from origin: WKSecurityOrigin?) async {
        guard let scheme = url.scheme?.lowercased(), let page = webView, mayLeave(page) else { return }
        guard let app = NSWorkspace.shared.urlForApplication(toOpen: url) else {
            owner.toast("no app opens \(scheme): links", color: { $0.muted })
            return
        }
        if !["mailto", "tel", "sms", "facetime", "facetime-audio"].contains(scheme), origin?.protocol != InternalPages.scheme {
            // The site whose frame asked, which the page's own address needn't show (a popup, a blob:, an
            // iframe). One without a site (a local file) is asked about every time.
            let site = origin.flatMap { ["http", "https"].contains($0.protocol) ? URL(string: "\($0.protocol)://\($0.host)") : nil }
            let host = site.flatMap(SiteStore.key(for:))
            switch host.flatMap({ browser.sites.sites[$0]?.apps?[scheme] }) {
            case true?: break
            case false?: return
            case nil:
                // A page in the background can't start an app or take over the window to ask, and a page
                // that keeps trying gets one question at a time.
                guard owner.active === self, !askingForApp else { return }
                askingForApp = true
                defer { askingForApp = false }
                let name = FileManager.default.displayName(atPath: app.path)
                let answer = await owner.askPermission(for: self, text: "\(host ?? "This page") wants to open \(name)")
                if answer.remember, let site {
                    browser.updateSite(site) { $0.apps = ($0.apps ?? [:]).merging([scheme: answer.allow]) { $1 } }
                }
                // The answer can come after another tab was opened.
                guard answer.allow, webView != nil, inFront else { return }
            }
        }
        NSWorkspace.shared.open(url)
    }
    private var askingForApp = false

    /// Starting another app takes the screen over, so a page can do it only from the tab being looked at.
    /// A background tab just opened for a clicked link may too, on that link.
    private func mayLeave(_ page: WKWebView) -> Bool {
        inFront || (openedByClick && page.backForwardList.currentItem == nil)
    }
    private var inFront: Bool { owner.active === self && NSApp.isActive && browser.frontWindow === owner }

    /// A real click or key press, not one the page's script made up.
    private static func byUser(_ action: WKNavigationAction) -> Bool {
        let key = "_userInitiatedAction"
        return !action.responds(to: NSSelectorFromString(key)) || action.value(forKey: key) != nil
    }

    /// A tab whose very first navigation became a download or went to an app has nothing to show: close it.
    private func closeIfEmpty(_ wv: WKWebView) {
        guard wv.backForwardList.currentItem == nil else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.webView === wv else { return }
            self.owner.close(self, subtree: false, remember: false)
        }
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        // Pages that set no background expect the browser's canvas: white, or dark if they opt into
        // color-scheme dark. Without it their dark text lands on the theme.
        webView.setValue(true, forKey: "drawsBackground")
        // The old document's frames are gone; the new one's report again once their media plays.
        mediaFrames = [:]
        owner.dropQuestions(from: self)
        showsError = navigation != nil && navigation === errorNavigation
        errorNavigation = nil
        cleaned = nil
        edited = false
        dialogs = 0
        silenced = false
        answerWaiting(false)
        recordSoon(webView)
        owner.endPageFullscreen(of: self, tellPage: false)
        if let p = policy { webView.pageZoom = p.zoom }
        iconRequest?.cancel()
        iconURL = nil
        Passwords.shared.pageHidden(in: self)
        PasskeyBridge.shared.documentGone(in: self)
        owner.tabChanged(self)
        owner.navigationCommitted(in: self)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard webView.url != nil, !showsError else { return }
        recordVisit(webView)
        browser.markSessionDirty()
        loadFavicon()
    }

    /// Pages that go on loading for minutes are visits too: a page counts once it has been up for two seconds.
    private func recordSoon(_ webView: WKWebView) {
        recorded = false
        guard !showsError, let item = webView.backForwardList.currentItem else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self, weak webView] in
            guard let self, let webView, self.webView === webView, webView.backForwardList.currentItem === item else { return }
            recordVisit(webView)
        }
    }

    private func recordVisit(_ webView: WKWebView) {
        guard !recorded, !showsError, let u = webView.url else { return }
        recorded = true
        browser.history?.record(url: u, title: webView.title, typed: false)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {
        if Tab.isFailure(error) { showError(error, in: webView) }
    }

    /// The page is already on screen, if only in part: keep what there is to read.
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
        if Tab.isFailure(error), owner.active === self { owner.toast("page didn't finish loading (⌘R reloads)", color: { $0.warn }) }
    }

    private static func isFailure(_ error: any Error) -> Bool {
        let e = error as NSError
        if e.domain == NSURLErrorDomain && e.code == NSURLErrorCancelled { return false }
        return !(e.domain == "WebKitErrorDomain" && (e.code == 102 || e.code == 204)) // policy change / plug-in
    }

    /// Stands in for the page at its own address, so Back, Forward and Reload treat it like the page. Says what
    /// went wrong and what could help.
    private func showError(_ error: any Error, in webView: WKWebView) {
        let e = error as NSError
        let failing = (e.userInfo[NSURLErrorFailingURLErrorKey] as? URL) ?? webView.url ?? node.url
        let host = failing?.host() ?? "this page"
        var title = e.localizedDescription, hint = ""
        var links: [(String, URL)] = failing.map { [("Try again", $0)] } ?? []
        var offline = false
        switch e.domain == NSURLErrorDomain ? e.code : 0 {
        case NSURLErrorNotConnectedToInternet:
            title = "You’re offline"
            hint = "The page loads once there is a connection again."
            offline = true
        case NSURLErrorCannotFindHost, NSURLErrorDNSLookupFailed:
            title = "Can’t find \(host)"
            hint = "Check the address for typos."
            if let search = Settings.searchURL(template: browser.settings.search.engine, query: host) { links.append(("Search for \(host)", search)) }
        case NSURLErrorCannotConnectToHost:
            title = "\(host) isn’t answering"
            hint = "The server may be down, or nothing is running at this address."
            if failing?.scheme == "https", var c = failing.flatMap({ URLComponents(url: $0, resolvingAgainstBaseURL: false) }), c.port == nil {
                c.scheme = "http"
                if let u = c.url { links.append(("Open without encryption (http)", u)) }
            }
        case NSURLErrorTimedOut:
            title = "\(host) took too long to answer"
        case NSURLErrorNetworkConnectionLost:
            title = "The connection to \(host) was lost"
        case NSURLErrorHTTPTooManyRedirects:
            title = "\(host) keeps redirecting"
            hint = "Clearing this site’s data (Site Settings) often helps."
        case NSURLErrorSecureConnectionFailed:
            title = "Can’t make a secure connection to \(host)"
        case NSURLErrorServerCertificateHasBadDate, NSURLErrorServerCertificateNotYetValid:
            title = "\(host)’s certificate is out of date"
            hint = "Either the site forgot to renew it, or this Mac’s clock is wrong."
        case NSURLErrorServerCertificateUntrusted, NSURLErrorServerCertificateHasUnknownRoot:
            title = "Can’t verify that this is \(host)"
            hint = "Its certificate isn’t from an authority this Mac trusts, or is for another name. Someone could be in between."
        default: break
        }
        if let proxy = container.proxy, !offline { hint += (hint.isEmpty ? "" : " ") + "The \(container.name) container connects through \(proxy.label)." }
        let s = browser.style.theme.color
        let html = """
        <!doctype html><meta charset="utf-8"><title>\(escape(title))</title>
        <style>body{background:\(s.bg.base);color:\(s.fg.primary);font:13px ui-monospace,monospace;padding:12vh 10vw}
        h1{font-size:15px;font-weight:normal;color:\(s.danger)}p{color:\(s.fg.secondary);overflow-wrap:anywhere}
        small{color:\(s.fg.muted);font-size:11px}a{color:\(s.accent)}</style>
        <h1>\(escape(title))</h1><p>\(escape(failing.map(Omnibox.display) ?? ""))</p>
        \(hint.isEmpty ? "" : "<p>\(escape(hint))</p>")
        \(links.map { "<p><a href=\"\(escape($0.1.absoluteString))\">\(escape($0.0))</a></p>" }.joined())
        \(title == e.localizedDescription ? "" : "<small>\(escape(e.localizedDescription))</small>")
        \(offline ? "<script>addEventListener('online',()=>location.reload())</script>" : "")
        """
        errorNavigation = failing.map { webView.loadSimulatedRequest(URLRequest(url: $0), responseHTML: html) }
            ?? webView.loadHTMLString(html, baseURL: nil)
    }

    private func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }

    func webView(_ webView: WKWebView, respondTo challenge: URLAuthenticationChallenge) async
        -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        let method = challenge.protectionSpace.authenticationMethod
        guard method == NSURLAuthenticationMethodHTTPBasic || method == NSURLAuthenticationMethodHTTPDigest,
              challenge.previousFailureCount < 3 else { return (.performDefaultHandling, nil) }
        // Before it has a page there is nothing to look at yet, but the tab still says what it waits for.
        guard await shown(), let window = owner.window else { return (.cancelAuthenticationChallenge, nil) }
        let alert = NSAlert()
        alert.messageText = "Sign in to \(challenge.protectionSpace.host)"
        alert.informativeText = challenge.protectionSpace.realm ?? ""
        let user = NSTextField(frame: NSRect(x: 0, y: 30, width: 240, height: 22))
        user.placeholderString = "user"
        let pass = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 22))
        pass.placeholderString = "password"
        let box = NSView(frame: NSRect(x: 0, y: 0, width: 240, height: 52))
        box.addSubview(user)
        box.addSubview(pass)
        alert.accessoryView = box
        alert.addButton(withTitle: "Sign In")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = user
        guard await alert.beginSheetModal(for: window) == .alertFirstButtonReturn else {
            return (.cancelAuthenticationChallenge, nil)
        }
        return (.useCredential, URLCredential(user: user.stringValue, password: pass.stringValue, persistence: .forSession))
    }

    /// When this tab last reloaded itself after a WebContent crash.
    private var crashReloadedAt = Date.distantPast

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        mediaFrames = [:]
        playingAudio = false
        owner.endPageFullscreen(of: self, tellPage: false)
        owner.tabChanged(self)
        answerWaiting(false)
        guard owner.isShown(self) else { unload(); return }
        // Reload once; a page that dies again right away stays down until the user reloads it,
        // so a crash loop can't keep spawning WebContent processes.
        if Date().timeIntervalSince(crashReloadedAt) > 10 {
            crashReloadedAt = Date()
            webView.reload()
        } else {
            owner.toast("page crashed (⌘R reloads)", color: { $0.muted })
        }
    }

    // MARK: WKUIDelegate

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if AgentShare.shared.holds(self) { return nil }
        let child = owner.openChild(of: self, url: nil, configuration: configuration, activate: true)
        return child.webView
    }

    /// False when the page has a `beforeunload` handler to run first; WebKit then asks (see
    /// WebKitDelegateSPI) and calls `webViewDidClose` if the answer is to leave.
    func mayCloseNow() -> Bool {
        let tryClose = NSSelectorFromString("_tryClose")
        guard let wv = webView, wv.responds(to: tryClose) else { return true }
        // A page that hung can't answer: closing it again closes it.
        if let askedToClose, !answering, Date().timeIntervalSince(askedToClose) > 1.5 { return true }
        typealias TryClose = @convention(c) (AnyObject, Selector) -> Bool
        let now = unsafeBitCast(wv.method(for: tryClose), to: TryClose.self)(wv, tryClose)
        if !now, askedToClose == nil { askedToClose = Date() }
        return now
    }
    private var askedToClose: Date?
    private var answering = false

    /// The page's own "leave?" question.
    func mayLeavePage() async -> Bool {
        answering = true
        defer { answering = false; askedToClose = nil }
        return await panel("Changes you made may not be saved.", title: "Leave this page?", buttons: ["Leave", "Stay"]) == .alertFirstButtonReturn
    }

    // MARK: Waiting to be looked at

    private var waiters: [CheckedContinuation<Bool, Never>] = []
    var isWaiting: Bool { !waiters.isEmpty }

    /// A page out of view waits with its questions until its tab is opened, rather than taking the window over.
    /// False when the page is gone first.
    func shown() async -> Bool {
        if owner.isShown(self) { return true }
        if !isWaiting { owner.toast("“\(owner.titleForTab(node, live: self).prefix(40))” has a question", color: { $0.secondary }) }
        return await withCheckedContinuation {
            waiters.append($0)
            owner.tabChanged(self)
        }
    }

    func answerWaiting(_ shown: Bool) {
        guard isWaiting else { return }
        let all = waiters
        waiters = []
        for w in all { w.resume(returning: shown) }
        owner.tabChanged(self)
    }

    func webViewDidClose(_ webView: WKWebView) {
        owner.pageClosed(self)
    }

    /// WebKit SPI: the Picture in Picture window's return button. WebKit puts the video back only
    /// once its page is visible, so bring the tab, its window and angl forward.
    @objc(_webViewFullscreenMayReturnToInline:)
    func webViewFullscreenMayReturnToInline(_ webView: WKWebView) {
        autoPictureInPicture = false
        if !owner.isShown(self) { owner.activate(self) }
        guard let window = owner.window else { return }
        if NSApp.isHidden { NSApp.unhide(nil) }
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
        AppDelegate.bringForward()
    }

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo) async {
        _ = await panel(message, frame: frame, buttons: ["OK"])
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo) async -> Bool {
        await panel(message, frame: frame, buttons: ["OK", "Cancel"]) == .alertFirstButtonReturn
    }

    func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String, defaultText: String?,
                 initiatedByFrame frame: WKFrameInfo) async -> String? {
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 22))
        field.stringValue = defaultText ?? ""
        let r = await panel(prompt, frame: frame, buttons: ["OK", "Cancel"], accessory: field)
        return r == .alertFirstButtonReturn ? field.stringValue : nil
    }

    /// Dialogs since the page loaded, and whether it was told to stop.
    private var dialogs = 0
    private var silenced = false

    private func panel(_ text: String, frame: WKFrameInfo, buttons: [String], accessory: NSView? = nil) async
        -> NSApplication.ModalResponse {
        guard !silenced else { return .alertSecondButtonReturn }
        let host = frame.securityOrigin.host
        dialogs += 1
        return await panel(text, title: host.isEmpty ? "This page says" : host, buttons: buttons, accessory: accessory, again: dialogs > 1)
    }

    /// `again`: the page has asked before, so it can be told to stop.
    func panel(_ text: String, title: String, buttons: [String], accessory: NSView? = nil, again: Bool = false) async -> NSApplication.ModalResponse {
        guard await shown() else { return .alertSecondButtonReturn }
        let alert = NSAlert()
        alert.showsSuppressionButton = again
        alert.suppressionButton?.title = "Don’t let this page ask again"
        defer { if again, alert.suppressionButton?.state == .on { silenced = true } }
        alert.messageText = title
        alert.informativeText = text
        for b in buttons { alert.addButton(withTitle: b) }
        alert.accessoryView = accessory
        if let accessory { alert.window.initialFirstResponder = accessory }
        guard let window = owner.window else { return alert.runModal() }
        return await alert.beginSheetModal(for: window)
    }

    func webView(_ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters,
                 initiatedByFrame frame: WKFrameInfo) async -> [URL]? {
        guard await shown() else { return nil }
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = parameters.allowsMultipleSelection
        panel.canChooseDirectories = parameters.allowsDirectories
        panel.canChooseFiles = true
        guard let window = owner.window else { return panel.runModal() == .OK ? panel.urls : nil }
        return await panel.beginSheetModal(for: window) == .OK ? panel.urls : nil
    }

    func webView(_ webView: WKWebView, decideMediaCapturePermissionsFor origin: WKSecurityOrigin,
                 initiatedBy frame: WKFrameInfo, type: WKMediaCaptureType) async -> WKPermissionDecision {
        let host = origin.host
        guard let site = URL(string: "\(origin.protocol)://\(host)") else { return .deny }
        let p = browser.policy(for: site)
        let wantsCamera = type == .camera || type == .cameraAndMicrophone
        let wantsMic = type == .microphone || type == .cameraAndMicrophone
        let known: [Bool?] = [wantsCamera ? p.camera : nil, wantsMic ? p.microphone : nil].filter { $0 != nil }
        if !known.isEmpty, known.count == [wantsCamera, wantsMic].filter({ $0 }).count {
            return known.allSatisfy { $0 == true } ? .grant : .deny
        }
        let what = type == .camera ? "camera" : type == .microphone ? "microphone" : "camera and microphone"
        let answer = await owner.askPermission(for: self, text: "\(host) wants to use your \(what)")
        if answer.remember {
            browser.updateSite(site) { o in
                if wantsCamera { o.camera = answer.allow }
                if wantsMic { o.microphone = answer.allow }
            }
        }
        return answer.allow ? .grant : .deny
    }

    // MARK: Favicons

    static func storedFavicon(for url: URL?) -> NSImage? { Favicons.stored(for: url) }

    static func warmFavicon(for url: URL?, onLoad: @escaping @MainActor () -> Void) {
        Favicons.warm(for: url, onLoad: onLoad)
    }

    static func forgetFavicons() { Favicons.clear() }

    func loadFavicon() {
        guard browser.settings.tabs.siteIcons == .favicons, let wv = webView, let page = wv.url,
              let host = Favicons.host(page), container.proxy == nil else { return }
        iconRequest?.cancel()
        let generation = Favicons.generation
        iconRequest = Task { [weak self, weak wv] in
            guard let urls = try? await wv?.callAsyncJavaScript(Favicons.candidates, contentWorld: InjectedScripts.world) as? [String] else { return }
            for raw in urls {
                guard !Task.isCancelled, generation == Favicons.generation,
                      self?.webView === wv, wv?.url == page,
                      self?.browser.settings.tabs.siteIcons == .favicons else { return }
                guard let source = URL(string: raw), Favicons.host(source) != nil,
                      let image = await Favicons.fetch(source) else { continue }
                guard let self, !Task.isCancelled, generation == Favicons.generation,
                      webView === wv, wv?.url == page, browser.settings.tabs.siteIcons == .favicons else { return }
                iconURL = source
                Favicons.remember(image, for: host)
                owner.tabChanged(self)
                return
            }
        }
    }
}

/// Script message handlers are retained by the controller; this keeps that from retaining the tab.
@MainActor
private final class WeakScriptHandler: NSObject, WKScriptMessageHandler {
    weak var tab: Tab?
    init(_ tab: Tab) { self.tab = tab }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        tab?.handle(message)
    }
}

/// WKWebView with angl's context-menu changes: links open as child tabs, plus "Open in …".
@MainActor
final class AnglWebView: WKWebView {
    weak var tab: Tab?
    /// The reader is opening or closing.
    var isReading = false
    /// Split view: a click in a pane focuses it.
    var onPaneFocus: (() -> Void)?

    /// It has been on screen, so there is something to show of it.
    var wasShown = false
    /// In view in its window, not behind other tabs.
    var isShown: Bool { superview != nil && !isHidden }
    /// The page has the screen through WebKit, which has moved the view into a window of its own.
    var inNativeFullScreen: Bool { fullscreenState != .notInFullscreen }

    // MARK: Under the sidebar

    /// How much of the page's left edge the pinned sidebar covers. The page lies beneath it at a constant size and
    /// WebKit lays it out beside it, as in Safari: moving the page over and laying it out again reach the screen
    /// together. Resizing the view instead shows the old layout at the new place until the page has caught up.
    private(set) var cover: CGFloat = 0
    /// The part of the page that isn't covered.
    var pageRect: NSRect { NSRect(x: bounds.minX + cover, y: bounds.minY, width: max(0, bounds.width - cover), height: bounds.height) }

    /// The same for a snapshot, which counts from the page's own corner.
    var snapshotRect: NSRect { NSRect(origin: .zero, size: pageRect.size) }

    private static let setInsets = NSSelectorFromString("_setObscuredContentInsets:immediate:")
    private static let setAutomatic = NSSelectorFromString("_setAutomaticallyAdjustsContentInsets:")
    static let canCover = WKWebView.instancesRespond(to: setInsets) && WKWebView.instancesRespond(to: setAutomatic)

    func setCover(_ width: CGFloat) {
        guard width != cover, Self.canCover else { return }
        typealias Flag = @convention(c) (AnyObject, Selector, Bool) -> Void
        typealias Insets = @convention(c) (AnyObject, Selector, NSEdgeInsets, Bool) -> Void
        // Else WebKit may put its own insets back.
        if cover == 0 { unsafeBitCast(method(for: Self.setAutomatic), to: Flag.self)(self, Self.setAutomatic, false) }
        cover = width
        unsafeBitCast(method(for: Self.setInsets), to: Insets.self)(self, Self.setInsets, NSEdgeInsets(top: 0, left: width, bottom: 0, right: 0), true)
    }

    /// Fills `rect` of its superview, and reaches `cover` further left, under the sidebar.
    func fit(_ rect: NSRect, cover: CGFloat) {
        setCover(cover)
        let frame = Self.frame(rect, cover)
        if self.frame != frame { self.frame = frame }
    }

    func fits(_ rect: NSRect, cover: CGFloat) -> Bool { self.cover == cover && frame == Self.frame(rect, cover) }

    private static func frame(_ r: NSRect, _ cover: CGFloat) -> NSRect {
        NSRect(x: r.minX - cover, y: r.minY, width: r.width + cover, height: r.height)
    }

    /// After what was asked of the page so far is on screen, or `limit` seconds.
    func afterNextUpdate(limit: TimeInterval, _ done: @escaping @MainActor () -> Void) {
        var finished = false
        let once = { @MainActor in if !finished { finished = true; done() } }
        let name = NSSelectorFromString("_doAfterNextPresentationUpdate:")
        guard responds(to: name) else { once(); return }
        let block: @convention(block) () -> Void = { MainActor.assumeIsolated { once() } }
        perform(name, with: block)
        DispatchQueue.main.asyncAfter(deadline: .now() + limit) { MainActor.assumeIsolated { once() } }
    }

    override func mouseDown(with event: NSEvent) {
        onPaneFocus?()
        super.mouseDown(with: event)
    }

    override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
        super.willOpenMenu(menu, with: event)
        for item in menu.items {
            switch item.identifier?.rawValue {
            case "WKMenuItemIdentifierOpenImageInNewWindow": item.title = "Open Image in New Tab"
            case "WKMenuItemIdentifierOpenMediaInNewWindow": item.title = "Open Video in New Tab"
            case "WKMenuItemIdentifierOpenFrameInNewWindow": item.isHidden = true
            default: break
            }
        }
        guard let tab else { return }
        // WebKit's own item goes to the system's search service rather than angl's engine.
        let query = tab.contextSelection
        if let i = menu.items.firstIndex(where: { $0.identifier?.rawValue == "WKMenuItemIdentifierSearchWeb" }), !query.isEmpty,
           let url = Settings.searchURL(template: tab.browser.settings.search.engine, query: query) {
            let engine = url.host().map { $0.hasPrefix("www.") ? String($0.dropFirst(4)) : $0 } ?? "the Web"
            menu.removeItem(at: i)
            menu.insertItem(ClosureMenuItem("Search \(engine)") { [weak tab] in
                guard let tab else { return }
                tab.owner.openChild(of: tab, url: url, configuration: nil, activate: true)
            }, at: i)
        }
        let newWindow = menu.items.firstIndex { $0.identifier?.rawValue == "WKMenuItemIdentifierOpenLinkInNewWindow" }
        guard let link = tab.contextLink, link.scheme == "http" || link.scheme == "https" else {
            if let newWindow { menu.items[newWindow].title = "Open Link in New Tab" }
            return
        }
        // WebKit's item asks for a window and shows it; links open behind the page being read.
        if let newWindow { menu.removeItem(at: newWindow) }
        let index = newWindow ?? 0
        var extra: [NSMenuItem] = [
            ClosureMenuItem("Open Link in New Tab") { [weak tab] in
                guard let tab else { return }
                tab.owner.openChild(of: tab, url: link, configuration: nil, activate: false)
            },
            ClosureMenuItem("Peek at Link") { [weak tab] in
                guard let tab else { return }
                tab.owner.peek(link, from: tab)
            },
            ClosureMenuItem("Open Link in New Window") { [weak tab] in tab?.browser.newWindow(open: link) },
            ClosureMenuItem("Copy Clean Link") { [weak tab] in tab?.owner.copyLinks([link]) },
        ]
        if tab.browser.settings.tabs.splitView, tab.owner.active === tab {
            extra.append(ClosureMenuItem("Open Link in Split View") { [weak tab] in
                guard let tab, tab.owner.active === tab, tab.browser.settings.tabs.splitView else { return }
                let child = tab.owner.openChild(of: tab, url: link, configuration: nil, activate: false)
                tab.owner.split(with: child.node)
            })
        }
        let containers = Browser.shared.workspaces.containers
        if containers.count > 1 {
            let sub = NSMenu()
            for c in containers {
                sub.addItem(ClosureMenuItem(c.name) { [weak tab] in tab?.owner.openChild(of: tab!, url: link, containerID: c.id) })
            }
            let item = NSMenuItem(title: "Open Link in Container", action: nil, keyEquivalent: "")
            item.submenu = sub
            extra.append(item)
        }
        for engine in Handoff.installed {
            extra.append(ClosureMenuItem("Open Link in \(engine.name)") { Task { _ = await Handoff.open(link, in: engine) } })
        }
        for (i, item) in extra.enumerated() { menu.insertItem(item, at: min(index + i, menu.items.count)) }
    }
}

/// NSMenuItem that runs a closure.
@MainActor
final class ClosureMenuItem: NSMenuItem {
    private let handler: @MainActor () -> Void

    init(_ title: String, key: String = "", state: NSControl.StateValue = .off, enabled: Bool = true,
         _ handler: @escaping @MainActor () -> Void) {
        self.handler = handler
        super.init(title: title, action: enabled ? #selector(fire) : nil, keyEquivalent: key)
        target = self
        self.state = state
        isEnabled = enabled
    }

    required init(coder: NSCoder) { fatalError() }

    @objc private func fire() { handler() }
}
