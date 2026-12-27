import Foundation
import Testing
@testable import AnglCore

/// Runs the tools scripts/blood.sh builds, in the sandbox angl runs them in.
private let built = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    .appendingPathComponent("build/blood", isDirectory: true)

@Suite(.enabled(if: FileManager.default.fileExists(atPath: built.appendingPathComponent("angl-markdown").path), "run scripts/blood.sh first"))
struct PageTextTests {
    let tools = PageText(directory: built)

    @Test func articleWithoutThePageAroundIt() async throws {
        let prose = String(repeating: "Tea is a drink made from leaves. ", count: 12)
        let page = """
            <body><nav><a href=/>Home</a></nav><main><h1>Tea</h1><p>\(prose)<a href="/green">Green tea</a></p>
            <table><tr><th>Kind<th>Price</tr><tr><td>Green<td>4</tr></table><pre><code class=language-js>\na &lt; b\n  c</code></pre></main>
            <footer>Legal</footer>
            """
        let text = try await tools.markdown(html: page, url: "https://tea.test/all/", mode: .page)
        #expect(text.hasPrefix("# Tea\n"))
        #expect(text.contains("[Green tea](https://tea.test/green)"))
        #expect(text.contains("| Kind | Price |"))
        #expect(text.contains("```js\na < b\n  c\n```"))
        #expect(!text.contains("Home") && !text.contains("Legal"))
    }

    @Test func aBoxNamedForItsSidebarsKeepsItsArticle() async throws {
        let prose = String(repeating: "Tea is a drink made from leaves. ", count: 12)
        let page = """
            <body><div class=layout-2-sidebars><main><h1>Tea</h1><p>\(prose)</p><div class=cookie-note>Cookies</div></main>
            <div class=sidebar><p>Aside \(prose)</p></div></div><div><p>An advertisement of some length, for a cloud.</p></div>
            """
        let text = try await tools.markdown(html: page, url: "", mode: .page)
        #expect(text.hasPrefix("# Tea\n") && !text.contains("Aside") && !text.contains("Cookies") && !text.contains("cloud"))
    }

    @Test func commentsAndTeasersAreNotTheArticle() async throws {
        let prose = String(repeating: "Tea is a drink made from leaves. ", count: 12)
        let comments = (1...30).map { "<article class=comment-body><p>COMMENT \($0) \(prose)</p></article>" }.joined()
        let page = "<body><main><article class=post><h1>Tea</h1><p>\(prose)</p></article><div id=comments>\(comments)</div><div class=related-posts><article>TEASER</article></div></main>"
        let text = try await tools.markdown(html: page, url: "", mode: .page)
        #expect(text.hasPrefix("# Tea\n") && !text.contains("COMMENT") && !text.contains("TEASER"))
    }

    @Test func footnotesAreNotesInMarkdownAndLinksInTheReader() async throws {
        let page = """
            <body><p>\(String(repeating: "Words before the note. ", count: 20))<sup id=r1><a href="#n1">1</a></sup></p>
            <ol><li id=n1>The note itself. <a href="#r1">↩</a></li></ol>
            """
        #expect(try await tools.markdown(html: page, url: "https://a.test/", mode: .page).contains("[^1]: The note itself."))
        #expect(try await tools.markdown(html: page, url: "https://a.test/", mode: .reader).contains("[1](https://a.test/#n1)"))
    }

    @Test func markdownBecomesHTML() async throws {
        let html = try await tools.html(markdown: "# Tea\n\nH<sub>2</sub>O and **leaves**\n\n| a |\n|---|\n| 1<br>2 |\n")
        #expect(html.contains("<h1>Tea</h1>") && html.contains("H<sub>2</sub>O") && html.contains("<td>1<br>2</td>"))
    }

    @Test func largeAndHostilePagesEndInAnAnswer() async throws {
        // More than a pipe holds in both directions.
        let long = String(repeating: "<p>A paragraph of ordinary length &amp; content.</p>\n", count: 60_000)
        #expect(try await tools.markdown(html: long, url: "", mode: .selection).utf8.count > 2_000_000)
        let nested = String(repeating: "<div class=sidebar>", count: 400) + String(repeating: "<i>x</i>", count: 100_000) + "<main>\(long.prefix(4000))</main>"
        #expect(try await tools.markdown(html: nested, url: "", mode: .page).contains("ordinary"))
        let titles = String(repeating: "<div>", count: 50_000) + String(repeating: "<h1></h1>", count: 50_000) + "<p>\(long.prefix(4000))"
        #expect(try await tools.markdown(html: titles, url: "", mode: .page).contains("ordinary"))
        let deep = String(repeating: "<div><b>", count: 100_000) + "end"
        #expect(try await tools.markdown(html: deep, url: "", mode: .page).contains("end"))
        #expect(try await tools.html(markdown: String(repeating: "> ", count: 50_000) + "end").contains("end"))
        await #expect(throws: PageText.Failure.tooLarge) {
            try await tools.markdown(html: String(repeating: "x", count: PageText.limit), url: "", mode: .page)
        }
    }

    @Test func aStuckOrDyingToolIsAnError() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        func answer(_ body: String, timeout: TimeInterval = 10) async throws -> String {
            let source = dir.appendingPathComponent("tool.c"), cc = Process()
            try "#include <stdio.h>\n#include <unistd.h>\nint main(void) { \(body) }".write(to: source, atomically: true, encoding: .utf8)
            cc.executableURL = URL(fileURLWithPath: "/usr/bin/cc")
            cc.arguments = [source.path, "-o", dir.appendingPathComponent("angl-article").path]
            try cc.run()
            cc.waitUntilExit()
            // More than a pipe holds, and none of these tools reads it.
            return try await PageText(directory: dir, timeout: timeout).html(markdown: String(repeating: "x", count: 1 << 20))
        }
        #expect(try await answer("puts(\"fine\"); return 0;") == "fine\n")
        await #expect(throws: PageText.Failure.failed(3)) { try await answer("return 3;") }
        await #expect(throws: PageText.Failure.tooLarge) { try await answer("for (;;) puts(\"more\");") }
        await #expect(throws: PageText.Failure.timedOut) { try await answer("for (;;) pause();", timeout: 0.5) }
    }

    @Test func theSandboxRefusesFiles() throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/sandbox-exec")
        p.arguments = ["-D", "TOOL=/bin/cat", "-p", PageText.profile, "/bin/cat", "/etc/hosts"]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try p.run()
        p.waitUntilExit()
        #expect(p.terminationReason == .exit && p.terminationStatus == 1)
    }
}
