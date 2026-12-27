import Foundation
import Testing
import WebKit
@testable import AnglCore

/// agent.js in a real web view: what an agent gets to see and do on a page.
@MainActor
@Suite(.serialized)
struct AgentPageTests {
    private func run(_ page: Page, _ op: String, site: String = "page.test", secure: Bool = true, ref: String = "", text: String = "", submit: Bool = false, to: String = "", next: Int = 0) async throws -> [String: Any] {
        try await page.run(page.script("agent.js"), ["op": op, "site": site, "secure": secure, "next": next, "ref": ref, "text": text, "submit": submit, "to": to]) as? [String: Any] ?? [:]
    }
    private func lines(_ page: Page) async throws -> String { (try await run(page, "look")["lines"] as? [String] ?? []).joined(separator: "\n") }
    private func ref(_ page: Page, _ name: String) async throws -> String {
        let text = try await lines(page)
        let match = try #require(text.firstMatch(of: try Regex("\"\(name)\" (e\\d+)")), "\(name) in \(text)")
        return String(try #require(match.output[1].substring))
    }
    private func js(_ page: Page, _ script: String) async throws -> String? { try await page.view.evaluateJavaScript("String(\(script))") as? String }

    @Test func thePageAsText() async throws {
        let page = try await Page("""
            <title>Shop</title><style>.no{display:none}.off{visibility:hidden}</style>
            <h1>Your cart</h1><table><tr><td>Tea</td><td>2 €</td><td><button onclick="x()">Remove</button></td></tr></table>
            <p class=no>GONE1</p><p class=off>GONE2</p><ul><li>one</li><li>two</li></ul>
            <label>Name <input value="Ada"></label><select aria-label=Size><option>S<option selected>M</select>
            <input type=checkbox aria-label=Gift checked><a href="/help?x=1">Help</a><a href="https://other.test/secret-path">Out</a>
            <div style="cursor:pointer">Boxy</div><x-c></x-c><iframe srcdoc="FRAMED"></iframe>
            <script>document.querySelector('x-c').attachShadow({mode:'open'}).innerHTML='<button>Inside</button>'</script>
            """)
        let text = try await lines(page)
        for part in ["# Your cart", "Tea | 2 € | [button \"Remove\" e1]", "- one\n- two", "[field \"Name\" e", "(filled in)]", "of [\"S\",\"M\"]]", "[checkbox \"Gift\"", "checked]",
                     "→ /help?x=1]", "→ https://other.test]", "[clickable \"Boxy\"", "[button \"Inside\"", "[embedded frame, not shared]"] {
            #expect(text.contains(part), "\(part) in \(text)")
        }
        #expect(!text.contains("GONE") && !text.contains("Ada") && !text.contains("FRAMED") && !text.contains("secret-path"))
        // A reference stays with its element, and counts on in the next document.
        #expect(try await lines(page) == text)
        let next = try await Page("<button>New</button>")
        #expect((try await run(next, "look", next: 40)["lines"] as? [String])?.joined().contains("e41") == true)
    }

    @Test func hugeAndHostilePagesEndInTime() async throws {
        let page = try await Page("<div id=d></div>")
        _ = try await page.view.evaluateJavaScript("""
            { let up = d; for (let i = 0; i < 400; i++) { const e = document.createElement('div'); e.setAttribute('role', 'button'); e.append('word '.repeat(50)); up.append(e); up = e; }
              const f = document.createDocumentFragment(); for (let i = 0; i < 60000; i++) { const e = document.createElement('p'); e.textContent = 'line ' + i; f.append(e); } document.body.append(f); 0 }
            """)
        let start = ContinuousClock.now
        let found = try await run(page, "look")
        #expect((found["lines"] as? [String])?.isEmpty == false)
        _ = try await run(page, "masks")
        #expect(ContinuousClock.now - start < .seconds(5))
        // A form of thousands of labelled fields.
        let form = try await Page("<form id=f></form>")
        _ = try await form.view.evaluateJavaScript("""
            f.innerHTML = Array.from({length: 4000}, (_, i) => `<label for=a${i}>Field ${i}</label><input id=a${i}>`).join('') + '<label>PIN <input value=HUSH></label>';
            0
            """)
        let again = ContinuousClock.now
        let text = try await lines(form)
        #expect(text.contains("\"Field 3999\"") && !text.contains("HUSH"))
        #expect((try await run(form, "masks"))["rects"] != nil)
        #expect(ContinuousClock.now - again < .seconds(3))
        let long = try await Page("<p>\(String(repeating: "word ", count: 3000))END</p>")
        let told = try await lines(long)
        #expect(told.hasSuffix("word END") && told.split(whereSeparator: \.isWhitespace).filter { $0 == "word" }.count == 3000)
        // Nesting deeper than a script can follow: what comes before is still told.
        let deep = try await Page("<p>Before</p><div id=d></div>")
        _ = try await deep.view.evaluateJavaScript("{ let up = d; for (let i = 0; i < 3000; i++) { const e = document.createElement('div'); up.append(e); up = e; } up.append('Bottom'); 0 }")
        #expect(try await lines(deep).hasPrefix("Before"))
    }

    @Test func secretsStayWithTheUser() async throws {
        let page = try await Page("""
            <label>Password <input id=p type=password value=HUSH1></label><input autocomplete="section-a cc-number" aria-label=Number value=HUSH2>
            <input name=cvv aria-label=Check value=HUSH3><input autocomplete=one-time-code aria-label=Code value=HUSH4><label>Card number <input value=HUSH5></label>
            <span id=t>Card number</span><input aria-labelledby="none t" value=HUSH6 title=Third><select autocomplete=cc-exp-month aria-label=Month><option>HUSH7<option selected>HUSH8</select>
            <label><input type=checkbox id=show> Show password</label><button>Forgot password</button>
            <span id=u>Card
                number</span><input id=w aria-labelledby=u value=HUSH9><label>Name on card <input autocomplete=CC-NAME value=HUSH10></label>
            <label>Address <textarea id=a>HUSH11</textarea></label><input name=user aria-label=User value=HUSH12><iframe srcdoc=x style="position:absolute;left:10px;top:300px;width:100px;height:50px;border:0"></iframe>
            """)
        #expect(!(try await lines(page)).contains("HUSH"))
        // Showing the password doesn't make it one for agents, nor does a selection in it.
        _ = try await page.view.evaluateJavaScript("p.type = 'text'; p.focus(); p.select(); 0")
        let after = try await run(page, "look")
        #expect(!"\(after)".contains("HUSH"), "\(after)")
        for name in ["Password", "Number", "Check", "Code", "Card number", "Name on card", "Month"] {
            let answer = try await run(page, "fill", ref: ref(page, name), text: "mine")
            #expect((answer["error"] as? String)?.contains("for the user") == true, "\(name) \(answer)")
        }
        #expect(try await js(page, "p.value") == "HUSH1")
        #expect(try await js(page, "w.value") == "HUSH9")
        #expect((try await run(page, "fill", ref: try #require(try await lines(page).firstMatch(of: /Card number" (e\d+) \(for the user to fill in\)\] Name on/).map { String($0.output.1) }), text: "mine"))["error"] != nil)
        // Nor what is in any other field, however it is selected.
        for select in ["a.focus(); a.select()", "getSelection().selectAllChildren(document.body)", "w.focus(); w.select()"] {
            _ = try await page.view.evaluateJavaScript("\(select); 0")
            let all = try await run(page, "look")
            #expect(!"\(all)".contains("HUSH"), "\(select) \(all)")
        }
        // What only speaks of a password is no secret.
        for name in ["Show password", "Forgot password"] { #expect(try await run(page, "click", ref: ref(page, name))["error"] == nil) }
        let masks = try #require(try await run(page, "masks")["rects"] as? [[Double]])
        #expect(masks.count == 12 && masks.contains([10, 300, 100, 50]), "\(masks)")
    }

    @Test func anotherSiteGetsAndGivesNothing() async throws {
        let page = try await Page("<button onclick='window.hit=1'>Go</button>")
        let go = try await ref(page, "Go")
        for op in ["look", "rest", "check", "masks", "click", "scroll"] {
            #expect(try await run(page, op, site: "elsewhere.test", ref: go).keys.sorted() == ["off"], "\(op)")
        }
        try await Task.sleep(for: .milliseconds(100))
        #expect(try await js(page, "window.hit") == "undefined")
    }

    @Test func clicksAndWordsReachThePage() async throws {
        let page = try await Page("""
            <button id=b onclick="this.textContent='Done'">Go</button><button disabled>Never</button>
            <input id=i aria-label=Name oninput="window.typed=this.value" onchange="window.changed=1"><select id=s aria-label=Size><option value=1>Small<option value=2>Large</select>
            <div id=e contenteditable role=textbox aria-label=Note>old</div>
            <form id=f onsubmit="window.sent=new FormData(this).get('q');return false"><input name=q aria-label=Query></form>
            <div style="position:relative;width:200px;height:40px"><button style="width:200px;height:40px">Under</button><div id=over style="position:absolute;inset:0">Banner</div></div>
            """)
        #expect(try await run(page, "click", ref: ref(page, "Go"))["done"] as? String == "Clicked “Go”")
        #expect(try await run(page, "fill", ref: ref(page, "Name"), text: "Grace")["error"] == nil)
        #expect(try await run(page, "fill", ref: ref(page, "Size"), text: "large")["error"] == nil)
        #expect(try await run(page, "fill", ref: ref(page, "Size"), text: "huge")["error"] != nil)
        #expect(try await run(page, "fill", ref: ref(page, "Note"), text: "new")["error"] == nil)
        #expect(try await run(page, "fill", ref: ref(page, "Query"), text: "tea", submit: true)["error"] == nil)
        try await Task.sleep(for: .milliseconds(200))
        #expect(try await js(page, "[b.textContent, window.typed, window.changed, s.value, e.textContent, window.sent].join()") == "Done,Grace,1,2,new,tea")
        #expect((try await run(page, "click", ref: ref(page, "Under"))["error"] as? String)?.contains("covered by something else: Banner") == true)
        #expect((try await run(page, "click", ref: ref(page, "Never"))["error"] as? String)?.contains("disabled") == true)
        #expect((try await run(page, "click", ref: "e999")["error"] as? String)?.contains("no e999") == true)
    }

    @Test func whatLeavesTheSiteIsRefused() async throws {
        let page = try await Page("""
            <base href="https://page.test/"><a href="https://other.test/">Other</a><a href="//page.test.evil.test/">Close</a><a href="mailto:a@b.test">Mail</a><a href="/f.zip" download>File</a>
            <a href="/new" target=_blank>Tab</a><a href="http://page.test/">Plain</a><a href="https://other.test/"><span role=button>Nested</span></a>
            <form action="https://other.test/pay"><button>Pay</button><input aria-label=Sum></form><form action="/ok"><button formaction="https://other.test/x">Sneaky</button><button formaction="https://other.test/x"><span role=button aria-label=Inner>i</span> \(String(repeating: "outer ", count: 40))</button></form><input type=file aria-label=Upload>
            """)
        for (name, why) in [("Other", "did not share"), ("Close", "did not share"), ("Mail", "another app"), ("File", "download"), ("Tab", "another tab"), ("Plain", "did not share"),
                            ("Pay", "did not share"), ("Sneaky", "did not share"), ("Inner", "did not share"), ("Upload", "choose a file")] {
            let answer = try await run(page, "click", ref: ref(page, name))
            #expect((answer["error"] as? String)?.contains(why) == true, "\(name) \(answer)")
        }
        #expect((try await run(page, "fill", ref: ref(page, "Sum"), text: "1", submit: true)["error"] as? String)?.contains("did not share") == true)
        #expect(page.view.url?.host() == "page.test")
    }
}
