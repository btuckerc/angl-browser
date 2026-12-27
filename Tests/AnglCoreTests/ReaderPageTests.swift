import Foundation
import Testing
import WebKit
@testable import AnglCore

/// The page scripts and the Blood tools together, in a real web view.
private let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
private let built = root.appendingPathComponent("build/blood", isDirectory: true)

@MainActor
@Suite(.serialized, .enabled(if: FileManager.default.fileExists(atPath: built.appendingPathComponent("angl-markdown").path), "run scripts/blood.sh first"))
struct ReaderPageTests {
    let tools = PageText(directory: built)
    let prose = String(repeating: "Tea is a drink made from leaves. ", count: 12)

    @Test func hiddenThingsStayOutAndBlocksStayApart() async throws {
        let page = try await Page("""
            <style>.gone{display:none}.unseen{visibility:hidden}.b{display:block}.c{display:contents}.i{display:inline}
            .sr{position:absolute;width:1px;height:1px;overflow:hidden}.pre{white-space:pre-wrap}</style>
            <main><h1>Tea</h1><p>\(prose)</p><p class=gone>SECRET1</p><p>a<span class=unseen>SECRET2<b style="visibility:visible">shown</b></span></p><span class=sr>SECRET3</span>
            <span class=b>first</span><span class=b>second</span><div class=c><p>contents</p></div><p><div class=i>in</div><div class=i>line</div></p>
            <div class=pre>one\ntwo</div><details><summary>More</summary><p>folded</p></details>
            <input value=SECRET4><input type=password value=SECRET5><textarea>SECRET6</textarea><form><div contenteditable>SECRET7</div></form><div contenteditable role="textbox group">SECRET8</div>
            <img src="data:image/gif;base64,R0lGODlhAQABAAAAACw=" data-src="/real.png" alt=Leaf><x-card></x-card></main>
            <script>document.querySelector('x-card').attachShadow({mode:'open'}).innerHTML='<p>from shadow <slot></slot></p>'</script>
            """)
        let text = try await page.markdown(tools)
        #expect(!text.contains("SECRET"))
        for part in ["# Tea", "shown", "first\n\nsecond", "contents", "inline", "folded", "from shadow", "![Leaf](https://page.test/real.png)"] {
            #expect(text.contains(part), "\(part) in \(text)")
        }
        #expect(!text.contains("one two"))
    }

    @Test func pageFurnitureStaysOutOfTheArticle() async throws {
        let page = try await Page("""
            <style>.frac{display:inline-block}.frac span{display:block}.side{position:sticky;top:0;width:200px}.bar{position:fixed;bottom:0;height:60px;width:100%}</style>
            <main><h2>Tea<a href="#tea" aria-label="Permalink: Tea"><svg></svg></a></h2><p>\(prose)</p><p>half is <span class=frac><span>1</span><span>2</span></span> of it</p></main>
            <div class=side>\(prose)SIDE</div><div class=bar>\(prose)BAR</div>
            """)
        let text = try await page.markdown(tools)
        #expect(text.contains("half is 1 2 of it") && !text.contains("Permalink") && !text.contains("SIDE") && !text.contains("BAR"), "\(text)")
    }

    @Test func selectionCopiesOnlyItself() async throws {
        let page = try await Page("<p>before</p><ul id=l><li>one</li><li>two</li></ul><p>after</p>")
        _ = try await page.view.evaluateJavaScript("getSelection().selectAllChildren(document.getElementById('l'))")
        let source = try await page.source(selection: true)
        #expect(source["selection"] as? Bool == true)
        let text = try await tools.markdown(html: source["html"] as! String, url: "", mode: .selection)
        #expect(text == "- one\n- two\n")
        _ = try await page.view.evaluateJavaScript("""
            document.body.innerHTML = '<p>one <b>two <span style="display:none">HIDDEN</span>three</b> four</p>';
            const b = document.querySelector('b'); getSelection().setBaseAndExtent(document.querySelector('p').firstChild, 1, b.lastChild, 2); 0
            """)
        let part = try await page.source(selection: true)
        #expect(try await tools.markdown(html: part["html"] as! String, url: "", mode: .selection) == "ne **two th**\n")
        _ = try await page.view.evaluateJavaScript("""
            document.body.innerHTML = '<p>before</p><x-card><p>slotted</p></x-card><p>after</p>';
            document.querySelector('x-card').attachShadow({mode: 'open'}).innerHTML = '<p>card</p><slot></slot>'; getSelection().selectAllChildren(document.body); 0
            """)
        // One word inside a component's own tree is that word, not the page.
        _ = try await page.view.evaluateJavaScript("""
            { const t = document.querySelector('x-card').shadowRoot.firstChild.firstChild; getSelection().setBaseAndExtent(t, 0, t, 2) } 0
            """)
        let word = try await page.source(selection: true)
        #expect(word["html"] as? String == "ca")
        _ = try await page.view.evaluateJavaScript("""
            document.body.insertAdjacentHTML('beforeend', '<details><summary>More</summary><p>FOLDED</p></details>'); getSelection().selectAllChildren(document.body); 0
            """)
        let folded = try await page.source(selection: true)
        #expect((folded["html"] as! String).contains("More") && !(folded["html"] as! String).contains("FOLDED"))
        _ = try await page.view.evaluateJavaScript("document.querySelector('details').remove(); getSelection().selectAllChildren(document.body); 0")
        let whole = try await page.source(selection: true)
        #expect(try await tools.markdown(html: whole["html"] as! String, url: "", mode: .selection) == "before\n\ncard\n\nslotted\n\nafter\n")
    }

    @Test func selectionsInOddPlaces() async throws {
        let page = try await Page("<main><h1>Tea</h1><p>\(prose)</p><p id=pay>Pay <span aria-hidden=true>$19.99</span> now</p><pre>    x</pre><x-card></x-card></main>")
        func copy(_ select: String) async throws -> String {
            _ = try await page.view.evaluateJavaScript("{ \(select) } 0")
            let source = try await page.source(selection: true)
            #expect(source["selection"] as? Bool == true)
            return try await tools.markdown(html: source["html"] as! String, url: "", mode: .selection)
        }
        #expect(try await copy("getSelection().selectAllChildren(document.getElementById('pay'))") == "Pay $19.99 now\n")
        // Blank is not the same as nothing selected.
        #expect(try await copy("const t = document.querySelector('pre').firstChild; getSelection().setBaseAndExtent(t, 0, t, 4)").allSatisfy(\.isWhitespace))
        // The two ends have only the shadow root in common.
        #expect(try await copy("""
            const root = document.querySelector('x-card').attachShadow({mode: 'open'}); root.innerHTML = '<p>first</p><p>second</p>';
            getSelection().setBaseAndExtent(root.firstChild.firstChild, 2, root.lastChild.firstChild, 3)
            """) == "rst\n\nsec\n")
    }

    @Test func readerShowsTheArticleAndPutsThePageBack() async throws {
        // The strictest policy a page can set must not stop it, nor may the article bring code along.
        let page = try await Page("""
            <title>Page title</title><style>html{font-size:3px;overflow:hidden;display:flex}</style>
            <main><h2 id=top>Leaves</h2><p>\(prose)<a href="#top">up</a> <a href="javascript:alert(1)">bad</a> <a href="/x">good</a></p>
            <p>&lt;img src=x onerror=alert(1)&gt; <b>bold</b></p><p>\(prose)</p></main><div style="height:4000px"></div>
            """, policy: "default-src 'none'; style-src 'unsafe-inline'; require-trusted-types-for 'script'; trusted-types 'none'")
        _ = try await page.view.evaluateJavaScript("scrollTo(0, 900)")
        #expect(try await page.show(tools) as? Bool == true)
        let state = try await page.run("""
            const {root} = __anglReader, a = root.querySelector('article');
            return {h1: a.querySelector('h1').textContent, links: [...a.querySelectorAll('a')].map(x => x.getAttribute('href')), code: a.querySelectorAll('script,[onerror]').length,
              bold: a.querySelector('strong')?.textContent, text: a.textContent.includes('<img src=x'), body: getComputedStyle(document.body).display, height: a.offsetHeight, y: scrollY,
              root: getComputedStyle(document.documentElement).display, size: getComputedStyle(a).fontSize}
            """) as! [String: Any]
        #expect(state["h1"] as? String == "Page title")
        #expect(state["links"] as? [String] == ["https://page.test/#top", "https://page.test/x"])
        #expect(state["code"] as? Int == 0 && state["bold"] as? String == "bold" && state["text"] as? Bool == true)
        #expect(state["body"] as? String == "none" && state["root"] as? String == "block" && state["size"] as? String == "18px")
        #expect((state["height"] as? Int ?? 0) > 100 && state["y"] as? Int == 0)
        // Copying from the reader gives its article, not the page hidden behind it.
        #expect(try await page.source(selection: false)["markdown"] as? String != nil)
        _ = try await page.run("__anglReader.close()")
        #expect(try await page.run("return [scrollY, getComputedStyle(document.body).display, typeof __anglReader, document.querySelectorAll('angl-reader').length].join()") as? String == "900,block,undefined,0")
    }

    @Test func formulasAreDrawnInTheReaderAndTeXInMarkdown() async throws {
        let page = try await Page("""
            <main><h1>Roots</h1><p>\(prose) The roots of <span class=mwe-math-element><span style="position:absolute;overflow:hidden;width:1px;height:1px">
            <math alttext="{\\displaystyle x^{2}}"><msup><mi>x</mi><mn>2</mn></msup><annotation encoding="application/x-tex">{\\displaystyle x^{2}}</annotation></math></span></span> are two.</p></main>
            """)
        #expect(try await page.markdown(tools).contains("The roots of ${\\displaystyle x^{2}}$ are two."))
        #expect(try await page.show(tools) as? Bool == true)
        #expect(try await page.run("return __anglReader.root.querySelector('p math msup')?.textContent + __anglReader.root.querySelectorAll('annotation').length") as? String == "x20")
        #expect(try #require(await page.source(selection: false)["markdown"] as? String).contains("The roots of ${\\displaystyle x^{2}}$ are two."))
    }

    @Test func mathJax2DrawsEachFormulaOnce() async throws {
        let page = try await Page("""
            <main><h1>Roots</h1><p>\(prose) From <span class=MathJax_Preview></span><span class=MathJax id=MathJax-Element-1-Frame><span class=MJX_Assistive_MathML><math><mi>x</mi></math></span></span>
            <script type="math/tex" id=MathJax-Element-1>x_1</script> to <script type="math/tex" id=MathJax-Element-2>y_1*z_1*</script>.</p></main>
            """)
        #expect(try await page.show(tools) as? Bool == true)
        let text = try await page.run("return __anglReader.root.querySelector('p').textContent.replace(/\\s+/g, ' ')") as? String
        _ = try await page.run("__anglReader.close()")
        _ = try await page.view.evaluateJavaScript("document.querySelector('p').innerHTML += ' then <mjx-container class=MathJax><mjx-math></mjx-math><mjx-assistive-mml><math><mi>q</mi></math></mjx-assistive-mml></mjx-container>'; 0")
        #expect(try await page.markdown(tools).contains("then $q$"))
        #expect(text?.hasSuffix("From x to $y_1*z_1*$.") == true, "\(text ?? "")")
    }

    @Test func aHostilePageCannotHideOrDressTheReader() async throws {
        let page = try await Page("""
            <style>*{margin:0;padding:0} :not(:defined){visibility:hidden;display:none} html.locked{overflow:hidden!important} body.app{display:block!important}</style>
            <script>document.documentElement.className='locked'; document.body.className='app'</script>
            <main><h1>Tea</h1><p>\(prose) \u{E000}0\u{E001}</p><p><math style="position:fixed" onclick="alert(1)"><mtext>t<iframe src=x></iframe></mtext><mi href="javascript:1">y</mi></math></p>
            <p><a id=out href="/x"><x-icon></x-icon></a></p></main>
            """)
        #expect(try await page.show(tools) as? Bool == true)
        #expect(try await page.run("""
            const host = document.querySelector('angl-reader'), style = getComputedStyle(host), math = __anglReader.root.querySelector('math');
            return [style.visibility, style.display, style.paddingTop, getComputedStyle(document.documentElement).overflow, getComputedStyle(document.body).display,
              math.attributes.length, math.querySelectorAll('iframe,[href]').length, math.textContent].join()
            """) as? String == "visible,block,56px,visible,none,0,0,ty")
        // Even a page that breaks the way out gets shown again.
        _ = try await page.view.evaluateJavaScript("{ const i = document.createElement('img'); i.name = 'adoptedStyleSheets'; document.body.append(i); 0 }")
        _ = try? await page.run("__anglReader.close()")
        #expect(try await page.run("return getComputedStyle(document.body).display + typeof __anglReader") as? String == "blockundefined")
    }

    @Test func anArticleStaysWithItsDocumentAndOutOfModalDialogs() async throws {
        let page = try await Page("<main><h1>Tea</h1><p>\(prose)</p></main><dialog>Consent</dialog>")
        #expect(try await page.show(tools, token: "another document") as? String == "")
        _ = try await page.view.evaluateJavaScript("document.querySelector('dialog').showModal()")
        #expect(try await page.show(tools) as? String == "Close the page's dialog first")
        #expect(try await page.run("return getComputedStyle(document.body).display") as? String == "block")
        _ = try await page.view.evaluateJavaScript("document.querySelector('dialog').close(); document.documentElement.style.setProperty('overflow', 'hidden', 'important')")
        #expect(try await page.show(tools) as? String == "Reader can't cover this page")
        #expect(try await page.run("return getComputedStyle(document.body).display + document.querySelectorAll('angl-reader').length") as? String == "block0")
    }

    @Test func wordsInBlocksOfAnyKindStayApart() async throws {
        let page = try await Page("""
            <style>x-para,strong{display:block}.pane{position:fixed;width:300px;height:500px;overflow:auto}</style>
            <div class=pane><main><h1>Tea</h1><p>\(prose)</p><x-para>One.</x-para><x-para>Two.</x-para><strong>Title</strong>text</main></div>
            """)
        let text = try await page.markdown(tools)
        #expect(text.contains("One.\n\nTwo.") && text.contains("**Title**\n\ntext"), "\(text)")
    }

    @Test func namesAndLayoutsThatMislead() async throws {
        let page = try await Page("""
            <style>.col{display:inline-block}.slide{position:absolute}</style><img name=title src="">
            <div aria-hidden=true><div class=col><main><h1>Tea</h1><p>\(prose)</p><div>One.</div><div>Two.</div><div class=slide>left</div><div class=slide>right</div></main></div></div>
            """)
        let text = try await page.markdown(tools)
        #expect(text.hasPrefix("# Tea") && text.contains("One.\n\nTwo.") && text.contains("left right"), "\(text)")
    }

    @Test func linksInShadowTreesAreReported() async throws {
        let page = try await Page("<a href='/icon'><x-icon></x-icon></a><script>document.querySelector('x-icon').attachShadow({mode:'open'}).innerHTML='<b>i</b>'</script><main><h1>Tea</h1><p>\(prose)<a href='/in'>in</a></p></main>")
        // status.js posts to the app; stand in for it.
        _ = try await page.run("globalThis.seen = []; Object.defineProperty(window, 'webkit', {value: {messageHandlers: {anglStatus: {postMessage: (m) => seen.push(m.type + m.href)}}}, configurable: true})")
        _ = try await page.run(page.script("status.js"))
        _ = try await page.run("document.querySelector('x-icon').shadowRoot.firstChild.dispatchEvent(new MouseEvent('mouseover', {bubbles: true, composed: true}))")
        #expect(try await page.show(tools) as? Bool == true)
        let seen = try await page.run("""
            const [p, a] = ['p', 'a'].map((s) => __anglReader.root.querySelector(s));
            a.dispatchEvent(new MouseEvent('mouseover', {bubbles: true, composed: true, relatedTarget: p}));
            a.dispatchEvent(new MouseEvent('mouseout', {bubbles: true, composed: true, relatedTarget: p}));
            return seen.join()
            """) as? String
        // document.host is the form here, and the form's root the document.
        _ = try await page.view.evaluateJavaScript("document.body.insertAdjacentHTML('beforeend', '<form name=host></form>'); 0")
        _ = try await page.run("document.querySelector('form').dispatchEvent(new MouseEvent('mouseover', {bubbles: true}))")
        // A router on the document must not hear of the reader's clicks.
        #expect(try await page.run("""
            let heard = 0; document.addEventListener('click', () => heard++);
            __anglReader.root.querySelector('p').dispatchEvent(new MouseEvent('click', {bubbles: true, composed: true})); return heard
            """) as? Int == 0)
        #expect(seen == "hoverhttps://page.test/icon,hoverhttps://page.test/in,hovernull")
    }

    @Test func aTextFileLoadsNoPictures() async throws {
        let requests = Requests()
        let page = try await Page("<pre>text</pre>", requests: requests)
        let html = "<p>Tea</p><p><img src='probe://other/a.png' alt=Leaf> <img src='probe://page/b.png'> <a href='probe://page/x'><img src='probe://other/c.png' alt=Badge></a></p>"
        func show(file: Bool) async throws {
            let token = try await page.source(selection: false)["token"]!
            #expect(try await page.run(page.script("reader.js"), ["token": token, "html": html, "markdown": "", "title": "", "lang": "", "dir": "ltr", "minimum": 1, "file": file, "css": page.script("reader.css")]) as? Bool == true)
            try await Task.sleep(for: .milliseconds(500))
        }
        try await show(file: true)
        #expect(requests.seen.isEmpty, "\(requests.seen)")
        #expect(try await page.run("return [...__anglReader.root.querySelectorAll('a,img')].map(a => a.textContent + '=' + a.href).join()") as? String
            == "Leaf=probe://other/a.png,Image=probe://page/b.png,Badge=probe://page/x")
        // An ordinary page's pictures do load, so the recorder works.
        _ = try await page.run("__anglReader.close()")
        try await show(file: false)
        #expect(requests.seen.sorted() == ["probe://other/a.png", "probe://other/c.png", "probe://page/b.png"], "\(requests.seen)")
    }

    @Test func aPageWithoutProseIsLeftAlone() async throws {
        let page = try await Page("<nav><a href=/a>A</a></nav><button>Go</button>")
        #expect(try await page.show(tools) as? String == "No article on this page")
        #expect(try await page.run("return getComputedStyle(document.body).display") as? String == "block")
    }
}

private final class Requests: NSObject, WKURLSchemeHandler {
    var seen: [String] = []
    func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
        seen.append(task.request.url!.absoluteString)
        task.didFailWithError(URLError(.cancelled))
    }
    func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) {}
}

@MainActor
private final class Page: NSObject, WKNavigationDelegate {
    let view: WKWebView
    private var loaded: CheckedContinuation<Void, Never>?
    private let world = WKContentWorld.world(name: "angl")

    init(_ html: String, policy: String = "", requests: Requests? = nil) async throws {
        let config = WKWebViewConfiguration()
        if let requests { config.setURLSchemeHandler(requests, forURLScheme: "probe") }
        view = WKWebView(frame: NSRect(x: 0, y: 0, width: 900, height: 700), configuration: config)
        super.init()
        view.navigationDelegate = self
        let meta = policy.isEmpty ? "" : "<meta http-equiv=\"Content-Security-Policy\" content=\"\(policy)\">"
        await withCheckedContinuation { loaded = $0; view.loadHTMLString("<!doctype html>" + meta + html, baseURL: URL(string: requests == nil ? "https://page.test/" : "probe://page/")) }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { loaded?.resume(); loaded = nil }

    func run(_ script: String, _ arguments: [String: Any] = [:]) async throws -> Any? {
        try await view.callAsyncJavaScript(script, arguments: arguments, contentWorld: world)
    }
    func script(_ name: String) throws -> String {
        try String(contentsOf: root.appendingPathComponent("Resources/web/inject/\(name)"), encoding: .utf8)
    }
    func source(selection: Bool, forReader: Bool = false) async throws -> [String: Any] {
        try await run(script("page-html.js"), ["selection": selection, "forReader": forReader]) as? [String: Any] ?? [:]
    }
    func markdown(_ tools: PageText) async throws -> String {
        let s = try await source(selection: false, forReader: false)
        return try await tools.markdown(html: s["html"] as! String, url: s["url"] as! String, mode: .page)
    }
    func show(_ tools: PageText, token: String? = nil) async throws -> Any? {
        let source = try await source(selection: false, forReader: true)
        let markdown = try await tools.markdown(html: source["html"] as! String, url: source["url"] as! String, mode: .reader)
        return try await run(script("reader.js"), [
            "token": token ?? source["token"]!, "html": tools.html(markdown: markdown), "markdown": markdown, "title": "Page title", "lang": "en", "dir": "ltr",
            "minimum": 250, "file": false, "css": Theme().cssVariables.replacingOccurrences(of: ":root", with: ":host") + script("reader.css")])
    }
}
