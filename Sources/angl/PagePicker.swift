import AnglCore
import AppKit
import WebKit

extension BrowserWindowController {
    private var webPage: (tab: Tab, page: AnglWebView, url: URL)? {
        guard let t = active, let wv = t.webView, let url = wv.url, ["http", "https"].contains(url.scheme) else { return nil }
        return (t, wv, url)
    }

    // MARK: Hide Element

    /// Point at something on the page and it stays hidden on this site.
    func hideElement() {
        guard let (t, wv, url) = webPage else { toast("nothing to hide on this page", color: { $0.muted }); return }
        window?.makeFirstResponder(wv)
        toast("click what to hide · ↑ for more · ⎋ stops", color: { $0.secondary })
        let script = browser.web.scripts.source("pick-element.js"), accent = browser.theme.color.accent
        Task { [weak self, weak t, weak wv] in
            let picked = try? await wv?.callAsyncJavaScript(script, arguments: ["accent": accent],
                                                            contentWorld: InjectedScripts.world) as? String
            guard let self, let t, let picked, SiteOverrides.canHide(picked), t.webView === wv,
                  let host = SiteStore.key(for: url), t.webView?.url.flatMap(SiteStore.key(for:)) == host else { return }
            browser.updateSite(url) { o in if o.hidden?.contains(picked) != true { o.hidden = (o.hidden ?? []) + [picked] } }
            t.invalidatePolicy()
            toast("hidden on \(host) · “Show Hidden Elements” brings it back", color: { $0.secondary })
        }
    }

    func showHiddenElements() {
        guard let (t, _, url) = webPage, let hidden = t.policy?.hidden, !hidden.isEmpty else {
            toast("nothing hidden on this site", color: { $0.muted })
            return
        }
        // The choices may have been made on the parent site (example.com, for www2.example.com).
        browser.showHidden(on: url)
        t.invalidatePolicy()
        toast("showing \(hidden.count) hidden element\(hidden.count == 1 ? "" : "s")", color: { $0.secondary })
    }

    // MARK: Whole page as an image

    /// The page from top to bottom, not only what fits the window, into the downloads folder and the clipboard.
    func savePageImage() {
        guard let (t, wv, url) = webPage else { toast("no page to save", color: { $0.muted }); return }
        toast("capturing the page…", color: { $0.secondary })
        Task { [weak self] in
            // Pictures that load on the way down are fetched first, for at most 5 s and as far as one image reaches.
            let size = try? await wv.callAsyncJavaScript("""
                const x = scrollX, y = scrollY, end = Date.now() + 5000, pause = (ms) => new Promise((r) => setTimeout(r, ms));
                const bottom = Math.min(document.documentElement.scrollHeight, 16000);
                for (let at = 0; at < bottom && Date.now() < end; at += innerHeight) { scrollTo({ top: at, behavior: 'instant' }); await pause(80); }
                while (Date.now() < end && [...document.images].some((i) => !i.complete && i.getBoundingClientRect().top + scrollY < bottom)) await pause(80);
                scrollTo({ left: x, top: y, behavior: 'instant' });
                await pause(80);
                const d = document.documentElement; return [d.scrollWidth, Math.max(d.scrollHeight, document.body?.scrollHeight ?? 0), innerWidth, scrollX, scrollY]
                """,
                contentWorld: InjectedScripts.world) as? [Double]
            guard let self, let size, size.count == 5, size[2] > 0, t.webView === wv else { return }
            // CSS pixels to view points; very long pages stop at what an image can hold.
            let width = wv.pageRect.width, scale = width / size[2], backing = window?.backingScaleFactor ?? 2
            let height = min(size[1] * scale, 16_000 / backing)
            let cfg = WKSnapshotConfiguration()
            cfg.rect = NSRect(x: 0, y: -size[4] * scale, width: width, height: height)
            guard let image = try? await wv.takeSnapshot(configuration: cfg), let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
                toast("couldn't capture this page", color: { $0.danger })
                return
            }
            let png = await Task.detached { NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:]) }.value
            guard let png else { toast("couldn't capture this page", color: { $0.danger }); return }
            let pb = NSPasteboard.general
            pb.clearContents()
            pb.setData(png, forType: .png)
            let title = t.node.title.isEmpty ? url.host() ?? "page" : t.node.title
            browser.downloads.save(png, suggestedFilename: String(title.prefix(80)) + ".png", from: url)
        }
    }
}
