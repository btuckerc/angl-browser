import UIKit
import WebKit

/// The live side of a tab. A TabNode can exist without a BrowserPage, so
/// restoring a hundred saved tabs creates just one view and one first request.
@MainActor
final class BrowserPage: NSObject, WKNavigationDelegate, WKUIDelegate {
    let node: TabNode
    let space: BrowserSpace
    let webView: WKWebView
    weak var browser: BrowserViewController?
    private var observations: [NSKeyValueObservation] = []
    private var pending: URL?
    private var hasDocument = false
    private var restoring = false
    private var documentGeneration: UInt = 0
    enum Activity { case visible, checking, media, idle }
    private(set) var activity: Activity = .visible
    private var activityGeneration: UInt = 0
    private var popup: Bool
    private var recordedVisit = false
    // A script-filled about:blank popup has no navigable address of its
    // own. Keep its creator's origin for attribution only, never its path.
    var openerOrigin: URL?
    var displayOrigin: URL? {
        guard hasDocument, let url = node.url else { return openerOrigin }
        guard url.isWebPage else { return nil }
        var components = URLComponents()
        components.scheme = url.scheme
        components.host = url.host(percentEncoded: false)
        components.port = url.port
        return components.url
    }
    var desktop = false
    private(set) var failure: (url: URL?, message: String)?
    var address: URL? {
        if let failure { return failure.url }
        // WKWebView.url can refer to a provisional request while another
        // document is still on screen. Only a commit can change its origin.
        return hasDocument || openerOrigin != nil ? node.url : pending ?? node.url
    }

    init(node: TabNode, browser: BrowserViewController, configuration: WKWebViewConfiguration? = nil) {
        self.node = node
        self.browser = browser
        self.space = browser.model.space
        popup = configuration != nil
        let config = configuration ?? WKWebViewConfiguration()
        if configuration == nil {
            config.websiteDataStore = browser.model.store(for: space)
            config.allowsInlineMediaPlayback = true
            config.allowsPictureInPictureMediaPlayback = true
            config.mediaTypesRequiringUserActionForPlayback = .audio
            config.preferences.javaScriptCanOpenWindowsAutomatically = false
        } else {
            // Preserve the opener's store and WebKit-provided configuration,
            // but changing rules on a child must not modify its parent's policy.
            config.userContentController = WKUserContentController()
        }
        webView = WKWebView(frame: .zero, configuration: config)
        super.init()
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.isFindInteractionEnabled = true
        webView.allowsBackForwardNavigationGestures = true
        webView.underPageBackgroundColor = Chrome.base
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        webView.accessibilityIdentifier = "webPage"

        observe(\.estimatedProgress) { page in page.browser?.progressChanged(page) }
        for key in [\WKWebView.canGoBack, \.canGoForward] {
            observe(key) { page in page.browser?.chromeChanged(page) }
        }
        observe(\.isLoading) { $0.locationChanged() }
        observe(\.url) { $0.locationChanged() }
        observe(\.title) { page in
            guard page.hasDocument, page.webView.url == page.node.url,
                  let title = page.webView.title, !title.isEmpty else { return }
            page.node.title = String(title.prefix(512))
            if page.recordedVisit, !page.space.isPrivate, let url = page.node.url {
                page.browser?.model.history?.updateTitle(url: url, title: page.node.title)
            }
            page.browser?.titleChanged(page)
        }
    }

    private func observe<Value>(_ key: KeyPath<WKWebView, Value>, _ change: @escaping @MainActor (BrowserPage) -> Void) {
        observations.append(webView.observe(key, options: [.new]) { [weak self] _, _ in
            MainActor.assumeIsolated {
                guard let self, self.browser != nil else { return }
                change(self)
            }
        })
    }

    func becameVisible() {
        activityGeneration &+= 1
        activity = .visible
    }

    // Ask before detaching the view. WebKit can suspend an offscreen
    // renderer before it replies. One slow reply must not hold other tabs.
    func checkPlayback() {
        guard browser != nil, activity != .checking else { return }
        activity = .checking
        let generation = activityGeneration
        webView.requestMediaPlaybackState { [weak self] state in
            guard let self, let browser, activityGeneration == generation else { return }
            // Paused and suspended media can resume outside the tab, for
            // example from Picture in Picture. Only .none is safe to cache.
            activity = state == .none ? .idle : .media
            if activity == .idle { browser.playbackBecameIdle(self) }
        }
    }

    func disconnect() {
        browser = nil
        observations.removeAll()
        webView.navigationDelegate = nil
        webView.uiDelegate = nil
        webView.stopLoading()
        webView.removeFromSuperview()
    }

    func restore(_ state: Any) {
        restoring = true
        webView.interactionState = state
    }

    func load(_ url: URL, restoringTab: Bool = false) {
        guard url.isWebPage else { return }
        if restoringTab { restoring = true }
        failure = nil
        pending = url
        // A popup's initial document can be populated by its creator even
        // when WebKit has never sent a commit. It remains visible until the
        // destination commits. Do not put that pending URL in the tab tree.
        if !hasDocument, openerOrigin == nil, node.url == nil {
            node.url = url
            if !space.isPrivate { browser?.model.changed() }
        }
        webView.load(URLRequest(url: url))
        browser?.chromeChanged(self)
    }

    func retry() {
        if let target = failure?.url ?? pending ?? node.url, failure != nil || webView.url == nil {
            load(target)
        } else {
            webView.reload()
        }
    }

    var canGoBack: Bool {
        webView.canGoBack || (failure != nil && (hasDocument || !restoring))
    }

    var canResetToStart: Bool {
        !restoring && !hasDocument && openerOrigin == nil && webView.backForwardList.currentItem == nil
    }

    func releaseDownloadPlaceholder() {
        guard popup, !hasDocument, node.url == nil, webView.backForwardList.currentItem == nil else { return }
        AnglCheckEmptyPopup(webView) { [weak self] empty in
            guard empty, let self, !hasDocument, !webView.isLoading,
                  node.url == nil, webView.backForwardList.currentItem == nil else { return }
            browser?.releaseEmptyPopup(self)
        }
    }

    func back() {
        if failure != nil {
            // An evicted tab can have a valid history stack even though
            // its replacement view hasn't managed to load a document yet.
            if restoring && !hasDocument {
                if webView.canGoBack { webView.goBack() }
                return
            }
            failure = nil
            pending = nil
            if hasDocument || openerOrigin != nil {
                browser?.chromeChanged(self)
            } else {
                browser?.resetCurrent()
            }
        } else {
            webView.goBack()
        }
    }

    func stop() {
        webView.stopLoading()
        pending = nil
        if canResetToStart { browser?.resetCurrent() }
    }

    private func setAddress(_ url: URL?) {
        guard node.url != url else { return }
        node.url = url
        if !space.isPrivate { browser?.model.changed() }
    }

    private func locationChanged() {
        defer { browser?.chromeChanged(self) }
        guard hasDocument, let previous = node.url,
              let url = webView.url, url.isWebPage, url != previous,
              url.scheme == previous.scheme, url.host() == previous.host(), url.port == previous.port else { return }
        if !webView.isLoading, url == webView.backForwardList.currentItem?.url {
            recordRoute(url)
            return
        }
        // During a history traversal, url and currentItem can differ or
        // both move ahead of the visible document before provisional load.
        // A real pushState/popstate while images load also changes both.
        // Only in that ambiguous interval, ask the live document in WebKit's
        // isolated client world. Discard replies overtaken by a navigation.
        let generation = documentGeneration
        AnglReadDocumentLocation(webView) { [weak self] location in
            guard let self, let browser, generation == documentGeneration,
                  webView.url == url, node.url != url,
                  let location, URL(string: location) == url else { return }
            recordRoute(url)
            browser.chromeChanged(self)
        }
    }

    private func recordRoute(_ url: URL) {
        if let title = webView.title, !title.isEmpty { node.title = String(title.prefix(512)) }
        setAddress(url)
        if !space.isPrivate {
            browser?.model.history?.record(url: url, title: node.title, typed: false)
            recordedVisit = true
        }
        browser?.titleChanged(self)
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 preferences: WKWebpagePreferences) async -> (WKNavigationActionPolicy, WKWebpagePreferences) {
        guard let browser, let url = action.request.url else { return (.cancel, preferences) }
        let scheme = url.scheme?.lowercased()
        let top = action.targetFrame?.isMainFrame != false
        if action.shouldPerformDownload, url.isWebPage || scheme == "blob" || scheme == "data" {
            return (top && action.sourceFrame.isMainFrame ? .download : .cancel, preferences)
        }
        guard url.isWebPage else {
            if !top && (scheme == "about" || scheme == "data" || scheme == "blob") {
                return (.allow, preferences)
            }
            if url.absoluteString == "about:blank", action.sourceFrame.isMainFrame, let origin = displayOrigin {
                openerOrigin = origin
                return (.allow, preferences)
            }
            if top, browser.currentPage === self, action.navigationType == .linkActivated,
               let scheme, ["mailto", "tel", "sms"].contains(scheme) {
                browser.confirmExternalLink(url)
            }
            return (.cancel, preferences)
        }
        guard top, action.targetFrame != nil else { return (.allow, preferences) }

        if action.navigationType == .linkActivated, action.request.httpMethod == "GET", browser.model.preferences.cleanURLs {
            let clean = CleanURL.clean(url)
            if clean != url {
                load(clean)
                return (.cancel, preferences)
            }
        }
        let policy = browser.model.policy(for: url, in: space)
        if policy.blocker {
            await ContentBlocker.shared.prepare()
            guard self.browser != nil else { return (.cancel, preferences) }
            if !ContentBlocker.shared.isAvailable { browser.blockerUnavailable() }
        }
        ContentBlocker.shared.apply(to: webView.configuration.userContentController, enabled: policy.blocker)
        preferences.allowsContentJavaScript = policy.javascript
        preferences.preferredContentMode = desktop ? .desktop : .recommended
        return (.allow, preferences)
    }

    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse) async -> WKNavigationResponsePolicy {
        let attachment = (response.response as? HTTPURLResponse)?
            .value(forHTTPHeaderField: "Content-Disposition")?.lowercased().hasPrefix("attachment") == true
        if attachment || !response.canShowMIMEType { return response.isForMainFrame ? .download : .cancel }
        return .allow
    }

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
        browser?.adopt(download, from: self)
    }

    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
        browser?.adopt(download, from: self)
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        failure = nil
        browser?.chromeChanged(self)
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        hasDocument = true
        documentGeneration &+= 1
        restoring = false
        recordedVisit = false
        pending = nil
        node.title = ""
        if let url = webView.backForwardList.currentItem?.url ?? webView.url, url.isWebPage, let browser {
            setAddress(url)
            webView.pageZoom = browser.model.policy(for: url, in: space).zoom
        } else {
            setAddress(nil)
        }
        browser?.chromeChanged(self)
        browser?.titleChanged(self)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        locationChanged()
        guard let browser, let url = node.url, url.isWebPage else { return }
        node.title = String((webView.title ?? "").prefix(512))
        if !space.isPrivate {
            if recordedVisit {
                browser.model.history?.updateTitle(url: url, title: node.title)
            } else {
                browser.model.history?.record(url: url, title: node.title, typed: false)
            }
            browser.model.changed()
            recordedVisit = true
        }
        browser.titleChanged(self)
        browser.chromeChanged(self)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        fail(error as NSError)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        fail(error as NSError)
    }

    private func fail(_ error: NSError) {
        if error.domain == NSURLErrorDomain, error.code == NSURLErrorCancelled { return }
        // A response handed off to WKDownload interrupts the provisional load
        // in WebKit's legacy error domain. The previous page stays visible.
        if error.domain == "WebKitErrorDomain" || error.domain == WKError.errorDomain,
           error.code == 102 || error.code == 204 {
            pending = nil
            return
        }
        let url = (error.userInfo[NSURLErrorFailingURLErrorKey] as? URL) ?? pending ?? webView.url ?? node.url
        failure = (url, error.localizedDescription)
        browser?.chromeChanged(self)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        failure = (node.url, "WebKit stopped this page. Reload to continue.")
        browser?.chromeChanged(self)
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        guard let browser, browser.currentPage === self, action.sourceFrame.isMainFrame, browser.canPresent,
              displayOrigin != nil,
              action.request.url.map({ $0.isWebPage || $0.absoluteString == "about:blank" }) != false else { return nil }
        return browser.openPopup(configuration: configuration, parent: node)
    }

    func webViewDidClose(_ webView: WKWebView) {
        guard popup, browser?.model.space === space else { return }
        browser?.closePopup(self)
    }

    func webView(_ webView: WKWebView, contextMenuConfigurationFor elementInfo: WKContextMenuElementInfo) async
      -> UIContextMenuConfiguration? {
        guard let link = elementInfo.linkURL, link.isWebPage else { return nil }
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] suggested in
            guard let self, let browser = self.browser, browser.currentPage === self else { return nil }
            let url = browser.cleaned(link)
            let child = UIAction("Open in Child Tab", "arrow.turn.down.right") { [weak self] in
                guard let self, self.browser?.currentPage === self else { return }
                self.browser?.openTab(url: url, parent: self.node)
            }
            let copy = UIAction("Copy Link", "doc.on.doc") { [weak self] in
                guard let self, self.browser?.currentPage === self else { return }
                UIPasteboard.general.url = url
            }
            let share = UIAction("Share Link", "square.and.arrow.up") { [weak self] in
                guard let self, self.browser?.currentPage === self else { return }
                self.browser?.share(url)
            }
            return UIMenu(title: url.displayHost, children: [child, copy, share] + suggested)
        }
    }

    func webView(_ webView: WKWebView, decideMediaCapturePermissionsFor origin: WKSecurityOrigin,
                 initiatedBy frame: WKFrameInfo, type: WKMediaCaptureType) async -> WKPermissionDecision {
        guard browser?.currentPage === self, frame.isMainFrame, origin.protocol == "https" else { return .deny }
        return .prompt
    }

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo) async {
        _ = await dialog(message, frame: frame, cancel: false)
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo) async -> Bool {
        await dialog(message, frame: frame, cancel: true) != nil
    }

    func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String,
                 defaultText: String?, initiatedByFrame frame: WKFrameInfo) async -> String? {
        await dialog(prompt, frame: frame, cancel: true, defaultText: defaultText ?? "")
    }

    private func dialog(_ message: String, frame: WKFrameInfo, cancel: Bool, defaultText: String? = nil) async -> String? {
        guard let browser, browser.currentPage === self, browser.canPresent, frame.isMainFrame,
              frame.securityOrigin.host == webView.url?.host() else { return nil }
        let origin = frame.securityOrigin.host
        let title = origin.isEmpty ? "Website message" : "Message from " + origin
        let alert = UIAlertController(title: title, message: String(message.prefix(1024)), preferredStyle: .alert)
        if let defaultText { alert.addTextField { $0.text = defaultText } }
        return await withCheckedContinuation { continuation in
            if cancel {
                alert.addAction(UIAlertAction(title: "Cancel", style: .cancel) { _ in continuation.resume(returning: nil) })
            }
            alert.addAction(UIAlertAction(title: "OK", style: .default) { [weak alert] _ in
                continuation.resume(returning: alert?.textFields?.first?.text ?? "")
            })
            browser.present(alert, animated: true)
        }
    }
}
