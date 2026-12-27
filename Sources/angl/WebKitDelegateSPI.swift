import AnglCore
import AppKit
import WebKit

/// Delegate calls WebKit makes only through private protocols. WebKit looks each selector up before
/// calling it, so one that is missing from a WebKit version just leaves that feature out.
extension Tab {
    /// Download Linked File, Download Image, Download Video in the page's context menu.
    @objc(_webView:contextMenuDidCreateDownload:)
    func webView(_ webView: WKWebView, contextMenuDidCreate download: WKDownload) {
        browser.downloads.adopt(download)
    }

    /// The PDF viewer's save button: the data is already here, so it goes straight to the downloads folder.
    @objc(_webView:saveDataToFile:suggestedFilename:mimeType:originatingURL:)
    func webView(_ webView: WKWebView, saveDataToFile data: Data, suggestedFilename: String, mimeType: String,
                 originatingURL: URL) {
        browser.downloads.save(data, suggestedFilename: suggestedFilename, from: originatingURL)
    }

    /// `window.print()` and the PDF viewer's print button. The page's script waits for the completion.
    @objc(_webView:printFrame:pdfFirstPageSize:completionHandler:)
    func webView(_ webView: WKWebView, printFrame frame: Any, pdfFirstPageSize size: CGSize,
                 completionHandler: @escaping () -> Void) {
        // A page in the background doesn't get to put a sheet over the one being read.
        if owner.active === self { owner.printActive() }
        completionHandler()
    }

    /// `beforeunload`: the page has unsaved work.
    @objc(_webView:runBeforeUnloadConfirmPanelWithMessage:initiatedByFrame:completionHandler:)
    func webView(_ webView: WKWebView, runBeforeUnloadConfirmPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (Bool) -> Void) {
        Task {
            let r = await panel("Changes you made may not be saved.", title: "Leave this page?", buttons: ["Leave", "Stay"])
            completionHandler(r == .alertFirstButtonReturn)
        }
    }

    /// Single-page sites (YouTube, GitHub) move between pages with pushState, which never finishes a
    /// load. Type 1 is a push; anchors, replacements and back/forward aren't new visits.
    @objc(_webView:navigation:didSameDocumentNavigation:)
    func webView(_ webView: WKWebView, navigation: WKNavigation?, didSameDocumentNavigation type: Int) {
        guard type == 1, let url = webView.url else { return }
        browser.history?.record(url: url, title: webView.title, typed: false)
        // The page usually retitles itself a moment later, which the title observer records.
    }
}
