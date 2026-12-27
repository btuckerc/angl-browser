import AppKit
import WebKit

extension BrowserWindowController {
    /// Collect once per invocation. Filtering happens in the palette, without WebKit round trips.
    func jumpToHeading() {
        guard let page = active?.webView else { return }
        let url = page.url
        Task { [weak self] in
            let items = await PageHeadings.items(in: page)
            guard let self, self.active?.webView === page, page.url == url,
                  self.window?.isKeyWindow == true, !self.palette.isVisible else { return }
            guard !items.isEmpty else { self.toast("No headings on this page", color: { $0.secondary }); return }
            self.palette.showHeadings(items)
        }
    }
}

@MainActor
enum PageHeadings {
    // Recheck both ordinal and title when the user picks a row. A dynamic page may have
    // changed under the palette, and repeated section names are common.
    private static let script = #"""
        const nodes = (globalThis.__anglReader?.root ?? document).querySelectorAll('h1,h2,h3,h4,h5,h6,[role="heading"]');
        const label = node => {
            if (!node || node.closest('[hidden],[aria-hidden="true"]') || !node.getClientRects().length ||
                getComputedStyle(node).visibility !== 'visible') return '';
            return (node.getAttribute('aria-label') || node.innerText || node.textContent || '')
                .replace(/\s+/g, ' ').trim().slice(0, 180);
        };
        if (index >= 0) {
            const node = nodes[index];
            if (label(node) !== title) return false;
            node.scrollIntoView({block: 'start', behavior: 'instant'});
            return true;
        }
        const items = [];
        for (let i = 0; i < nodes.length && items.length < 500; ++i) {
            const node = nodes[i], text = label(node);
            if (!text) continue;
            const level = Number(node.getAttribute('aria-level') || node.tagName[1]);
            items.push({title: text, index: i, level: level >= 1 && level <= 6 ? level : 2});
        }
        return items;
        """#

    static func items(in page: AnglWebView) async -> [Suggestion] {
        let url = page.url
        let rows = try? await page.callAsyncJavaScript(script, arguments: ["index": -1, "title": ""],
                                                      contentWorld: InjectedScripts.world) as? [[String: Any]]
        return (rows ?? []).compactMap { row in
            guard let title = row["title"] as? String, let index = row["index"] as? Int,
                  let level = row["level"] as? Int else { return nil }
            return Suggestion(kind: .heading, title: title, detail: "", hint: "H\(level)") { [weak page] _ in
                guard let page, page.url == url, page.tab?.owner.active?.webView === page else { return }
                Task { @MainActor in
                    let jumped = try? await page.callAsyncJavaScript(script, arguments: ["index": index, "title": title],
                                                                    contentWorld: InjectedScripts.world) as? Bool
                    if jumped != true { page.tab?.owner.toast("Heading changed", color: { $0.secondary }) }
                }
            }
        }
    }
}
