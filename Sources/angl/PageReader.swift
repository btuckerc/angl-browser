import AppKit
import WebKit
import AnglCore

/// Reader and Copy Page as Markdown. `page-html.js` writes out what the page shows, the Blood tools find
/// the article in it, and `reader.js` shows that.
extension BrowserWindowController {
    func toggleReader() {
        guard let page = readablePage, !page.isReading else { return }
        page.isReading = true
        Task { [weak self] in
            defer { page.isReading = false }
            if await page.closeReader() { return }
            guard var source = await page.source(selection: false) else { self?.pageTextFailed("Reader can't read this page"); return }
            do {
                let tools = PageText.bundled
                let markdown = if let text = source.markdown { text } else {
                    try await tools.markdown(html: source.html, url: source.url, mode: .reader)
                }
                source.html = ""
                let html = try await tools.html(markdown: markdown)
                guard let self, self.active?.webView === page, page.url == source.page else { return }
                let shown = try await page.callAsyncJavaScript(Browser.shared.web.scripts.source("reader.js"), arguments: [
                    "token": source.token, "html": html, "markdown": markdown, "title": source.title, "lang": source.lang, "dir": source.dir,
                    // A page without this much prose is a menu or an app.
                    "minimum": source.isFile ? 1 : 250, "file": source.isFile,
                    "css": PageText.readerCSS,
                ], contentWorld: InjectedScripts.world)
                // An empty answer: the tab has gone on to another document.
                if let reason = shown as? String, !reason.isEmpty { self.pageTextFailed(reason) }
            } catch {
                self?.pageTextFailed("Reader can't read this page")
            }
        }
    }

    /// The selection if there is one, else the page's article.
    func copyPageMarkdown() {
        guard let page = readablePage else { return }
        Task { [weak self] in
            do {
                guard let source = await page.source(selection: true) else { self?.pageTextFailed("Couldn't read this page"); return }
                let markdown = if let text = source.markdown { text } else {
                    try await PageText.bundled.markdown(html: source.html, url: source.url, mode: source.isSelection ? .selection : .page)
                }
                guard let self else { return }
                guard !markdown.allSatisfy(\.isWhitespace) else { self.pageTextFailed("No text on this page"); return }
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(markdown, forType: .string)
                self.toast(source.isSelection ? "copied selection as Markdown" : "copied page as Markdown", color: { $0.secondary })
            } catch {
                self?.pageTextFailed("Couldn't read this page")
            }
        }
    }

    /// The active tab's page, unless it is one of angl's own.
    var readablePage: AnglWebView? {
        guard let page = active?.webView, let scheme = page.url?.scheme, scheme != InternalPages.scheme else { return nil }
        return page
    }

    private func pageTextFailed(_ text: String) { toast(text, color: { $0.secondary }) }
}

private extension PageText {
    static let bundled = PageText(directory: Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers", isDirectory: true))

    @MainActor static var readerCSS: String {
        Browser.shared.style.theme.cssVariables.replacingOccurrences(of: ":root", with: ":host")
            + Browser.shared.web.scripts.source("reader.css")
    }
}

private struct PageSource {
    var page: URL?
    var token, url, title, lang, dir, html: String
    var markdown: String?
    var isSelection, isFile: Bool
}

extension AnglWebView {
    /// The article as Copy Page as Markdown has it, whatever is selected, and the document it is of.
    func articleMarkdown() async throws -> (token: String, markdown: String)? {
        guard let source = await source(selection: false, forReader: false) else { return nil }
        if let markdown = source.markdown { return (source.token, markdown) }
        return (source.token, try await PageText.bundled.markdown(html: source.html, url: source.url, mode: .page))
    }
}

private extension AnglWebView {
    func closeReader() async -> Bool {
        let script = "const reader = globalThis.__anglReader; reader?.close(); return !!reader"
        return (try? await callAsyncJavaScript(script, contentWorld: InjectedScripts.world) as? Bool) ?? false
    }

    func source(selection: Bool, forReader: Bool? = nil) async -> PageSource? {
        let page = url
        guard let found = try? await callAsyncJavaScript(Browser.shared.web.scripts.source("page-html.js"), arguments: ["selection": selection, "forReader": forReader ?? !selection],
                                                         contentWorld: InjectedScripts.world) as? [String: Any] else { return nil }
        func text(_ key: String) -> String { found[key] as? String ?? "" }
        return PageSource(page: page, token: text("token"), url: text("url"), title: text("title"), lang: text("lang"), dir: text("dir"), html: text("html"),
                          markdown: found["markdown"] as? String, isSelection: found["selection"] as? Bool ?? false,
                          isFile: found["file"] as? Bool ?? false)
    }
}
