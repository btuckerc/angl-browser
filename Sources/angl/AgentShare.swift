import AppKit
import WebKit
import AnglCore

/// The tab that the user shares with agents, if any. `angl --mcp` is the agents' end (AgentServer);
/// this is the app's. Only the user starts it, for one tab at one website, and nothing listens otherwise.
@MainActor
final class AgentShare {
    static let shared = AgentShare()
    /// A share that no agent has used for this long ends.
    private static let idle: TimeInterval = 30 * 60

    @MainActor
    private final class Share {
        let tab: Tab
        let page: AnglWebView
        let site: SharedSite
        let link: AgentLink
        var lines: [String] = []
        var address = ""
        var doing: String?
        /// While something that an agent did takes effect, the tab stays at the site (`holds`).
        var steering = false
        var refused: String?
        var used = Date()
        /// By the clock: a timer can be late, and stands still while the Mac sleeps.
        var isOver: Bool { Date().timeIntervalSince(used) >= AgentShare.idle }
        init(tab: Tab, page: AnglWebView, site: SharedSite, link: AgentLink) {
            self.tab = tab; self.page = page; self.site = site; self.link = link
        }
        var here: Bool { tab.webView === page && site.covers(page.url) }
    }

    private var share: Share?
    /// References handed out so far. They run on from share to share, so an old one never means a new thing.
    private var refs = 0
    private var queue: Task<Void, Never>?
    private var expiry: Timer?

    var tab: Tab? { share?.tab }

    func isSharing(_ tab: Tab) -> Bool { share.map { $0.tab === tab && $0.here } ?? false }

    static func canShare(_ tab: Tab?) -> Bool { SharedSite(tab?.webView?.url) != nil }

    /// The menu command: shares the tab, or ends that. On another website of a shared tab it moves the share there.
    func toggle(_ tab: Tab) {
        if let share, share.tab === tab, share.here { stop(); return }
        guard let page = tab.webView, let site = SharedSite(page.url) else { return }
        stop(quietly: true)
        do {
            let link = try AgentLink(at: Browser.shared.paths.agentSocket) { request in await AgentShare.shared.answer(request) }
            share = Share(tab: tab, page: page, site: site, link: link)
        } catch {
            tab.owner.toast("Couldn't share the tab", color: { $0.warn })
            return
        }
        keepAlive()
        refresh()
    }

    func stop(quietly: Bool = false) {
        guard let old = share else { return }
        share = nil
        // What an agent set off must not go on afterwards.
        if old.steering { old.page.stopLoading() }
        expiry?.invalidate()
        old.link.stop()
        refresh()
        if !quietly { old.tab.owner.toast("no longer shared with agents", color: { $0.secondary }) }
    }

    func ended(_ tab: Tab) { if share?.tab === tab { stop() } }

    func changed(_ tab: Tab) { if share?.tab === tab { refresh() } }

    /// Whether an agent's action is under way in the tab. Then nothing there opens apps, tabs or downloads, and `url`
    /// has to be of the shared site, wherever a redirect, a script or a rule of the user's would lead.
    func holds(_ tab: Tab, from url: URL? = nil) -> Bool {
        guard let share, share.tab === tab, share.steering else { return false }
        if let url, share.site.covers(url) { return false }
        share.refused = url?.host() ?? "something outside the page"
        return true
    }

    func isSteering(_ tab: Tab) -> Bool { share.map { $0.tab === tab && $0.steering } ?? false }

    private func keepAlive() {
        share?.used = Date()
        expiry?.invalidate()
        expiry = Timer.scheduledTimer(withTimeInterval: Self.idle, repeats: false) { _ in MainActor.assumeIsolated { AgentShare.shared.stop() } }
    }

    private func refresh() {
        for w in Browser.shared.windows {
            guard let share, w === share.tab.owner else { w.agentBar.show(nil); continue }
            w.agentBar.show((share.here ? "Shared with agents: \(share.site.host)" : "Paused for agents: this page isn't \(share.site.host)")
                + (share.doing.map { "  ·  " + $0 } ?? ""))
        }
    }

    // MARK: Requests

    private nonisolated func answer(_ request: Data) async -> Data {
        let result = await enqueue(request)
        return result
    }

    /// One at a time, in the order they came.
    private func enqueue(_ request: Data) async -> Data {
        if share?.isOver == true { stop() }
        // Meant for what is shared now, not for what may be when its turn comes.
        let before = queue, asked = share
        let task = Task { @MainActor () -> Data in
            await before?.value
            let message = (try? JSONSerialization.jsonObject(with: request)) as? [String: Any] ?? [:]
            var result: [String: Any]
            do {
                guard let asked, share === asked else { throw Refusal(text: Self.unshared) }
                defer { asked.steering = false }
                result = try await run(asked, message["tool"] as? String ?? "", message["arguments"] as? [String: Any] ?? [:])
            } catch let refusal as Refusal {
                result = AgentServer.text(refusal.text, isError: true)
            } catch {
                result = AgentServer.text("The page didn't answer. It may be loading, or show a dialog that the user has to answer.", isError: true)
            }
            // Whatever it found out: once the user has stopped, nobody gets it.
            if asked == nil || share !== asked { result = AgentServer.text(Self.unshared, isError: true) }
            return AgentServer.encode(result) ?? Data("{}".utf8)
        }
        queue = Task { _ = await task.value }
        return await task.value
    }

    static nonisolated let unshared = "No tab is shared. Ask the user to choose “Share Tab with Agents” in angl's Tabs menu, on the page they mean."

    private struct Refusal: Error { let text: String }

    private func run(_ share: Share, _ tool: String, _ arguments: [String: Any]) async throws -> [String: Any] {
        guard share.here else { throw away(share) }
        keepAlive()
        // The address is the next page's already, while the document is still the last one's.
        try await loaded(share, 5)
        guard share === self.share else { throw Refusal(text: Self.unshared) }
        guard share.here else { throw away(share) }
        func did(_ text: String) { share.doing = text; refresh() }
        switch tool {
        case "page":
            did("reads the page")
            try await look(share)
            return AgentServer.text(told(share, from: max(1, (arguments["from"] as? Int) ?? 1)))
        case "article":
            did("reads the article")
            let token = try await script(share, "check")["token"] as? String
            guard let article = try? await Self.within(20, { try await share.page.articleMarkdown() }), article.token == token, !article.markdown.isEmpty else {
                throw Refusal(text: "There is no article here. Use page.")
            }
            _ = try await script(share, "check")
            return AgentServer.text(String(article.markdown.prefix(200_000)))
        case "screenshot":
            did("takes a screenshot")
            return ["content": [["type": "image", "mimeType": "image/jpeg", "data": try await picture(share).base64EncodedString()]], "isError": false]
        case "click", "fill", "scroll":
            if share.lines.isEmpty { try await look(share) }
            steer(share)
            let answer = try await script(share, tool, ["ref": arguments["ref"] as? String ?? "", "text": arguments["text"] as? String ?? "",
                                                        "submit": arguments["submit"] as? Bool ?? false, "to": arguments["to"] as? String ?? ""])
            let done = answer["done"] as? String ?? ""
            did(done.prefix(1).lowercased() + done.dropFirst())
            return try await changes(share, done)
        case "navigate":
            let to = arguments["to"] as? String ?? ""
            steer(share)
            try go(share, to)
            did("opens \(to.prefix(80))")
            return try await changes(share, "Opened \(to)")
        default: throw Refusal(text: "Unknown tool")
        }
    }

    private func away(_ share: Share) -> Refusal {
        Refusal(text: "The tab has left \(share.site.host), which is all the user shared. It works again when the tab is back there; or ask the user to share the page it is on now.")
    }

    private func steer(_ share: Share) {
        share.refused = nil
        share.steering = true
    }

    private func go(_ share: Share, _ to: String) throws {
        let list = share.page.backForwardList
        switch to {
        case "reload": share.page.reload()
        case "back", "forward":
            guard let item = to == "back" ? list.backItem : list.forwardItem else { throw Refusal(text: "There is no page to go \(to) to.") }
            guard share.site.covers(item.url) else { throw Refusal(text: "That page is of another website, which the user did not share.") }
            share.page.go(to: item)
        default:
            guard let url = URL(string: to, relativeTo: share.page.url)?.absoluteURL, share.site.covers(url) else {
                throw Refusal(text: "Only addresses of \(share.site.host) are shared.")
            }
            share.tab.navigate(url)
        }
    }

    /// Waits until the page is at rest, and tells what is new there.
    private func changes(_ share: Share, _ action: String) async throws -> [String: Any] {
        var done: String { action + (share.refused.map { "\nThe page then tried to open \($0), which the user did not share, so angl stopped it. Ask them to do that step." } ?? "") }
        let old = share.lines, address = share.address
        for attempt in 0..<4 {
            try await Task.sleep(for: .milliseconds(attempt == 0 ? 150 : 400))
            try await loaded(share, 10)
            guard share === self.share else { throw Refusal(text: Self.unshared) }
            guard share.here else { return AgentServer.text(done + "\n" + away(share).text) }
            // The document can go away while it is read: then look at the next one.
            do { try await look(share, "rest"); break } catch {
                if error is Refusal || error is CancellationError || attempt == 3 { throw error }
            }
        }
        if share.address.split(separator: "#").first != address.split(separator: "#").first { return AgentServer.text(done + "\n" + told(share, from: 1)) }
        return AgentServer.text(done + "\n" + PageChange.describe(from: old, to: share.lines))
    }

    private func loaded(_ share: Share, _ seconds: Double) async throws {
        let end = Date().addingTimeInterval(seconds)
        while share.page.isLoading, share === self.share, Date() < end { try await Task.sleep(for: .milliseconds(100)) }
    }

    private func look(_ share: Share, _ how: String = "look") async throws {
        let found = try await script(share, how)
        share.lines = found["lines"] as? [String] ?? []
        share.address = found["url"] as? String ?? ""
        share.lines.insert("\(found["title"] as? String ?? "") <\(share.address)>", at: 0)
        if let selection = found["selection"] as? String, !selection.isEmpty { share.lines.insert("The user has selected: “\(selection)”", at: 1) }
    }

    private func told(_ share: Share, from: Int) -> String {
        var out = "", next = from
        for line in share.lines.dropFirst(from - 1) {
            guard out.utf8.count + line.utf8.count < 40_000 || out.isEmpty else { return out + "(\(share.lines.count - next + 1) more lines: page from \(next))" }
            out += line + "\n"
            next += 1
        }
        return out.isEmpty ? "Nothing there." : out
    }

    /// Runs agent.js, which looks for itself whether the document is still of the shared website.
    private func script(_ share: Share, _ op: String, _ more: [String: Any] = [:]) async throws -> [String: Any] {
        guard share === self.share, share.here else { throw away(share) }
        var arguments: [String: Any] = ["op": op, "site": share.site.host, "secure": share.site.secure, "next": refs, "ref": "", "text": "", "submit": false, "to": ""]
        arguments.merge(more) { $1 }
        let source = Browser.shared.web.scripts.source("agent.js"), page = share.page
        let found = try await Self.within(10) { try await page.callAsyncJavaScript(source, arguments: arguments, contentWorld: InjectedScripts.world) as? [String: Any] ?? [:] }
        if found["off"] != nil { throw share.here ? Refusal(text: "The page is still loading. Try again.") : away(share) }
        if let next = found["next"] as? Int { refs = max(refs, next) }
        if let error = found["error"] as? String { throw Refusal(text: error) }
        return found
    }

    /// A page can hold an answer back for ever, as with a dialog that nobody closes.
    private static func within<T>(_ seconds: Double, _ work: @escaping @MainActor () async throws -> T) async throws -> T {
        let first = First<T>()
        return try await withCheckedThrowingContinuation { done in
            first.done = done
            Task { @MainActor in
                do { first.finish(.success(.init(value: try await work()))) } catch { first.finish(.failure(error)) }
            }
            first.limit = Task { @MainActor in
                try? await Task.sleep(for: .seconds(seconds))
                first.finish(.failure(CancellationError()))
            }
        }.value
    }

    /// Never leaves the main actor.
    private struct Found<T>: @unchecked Sendable { let value: T }

    @MainActor
    private final class First<T> {
        var done: CheckedContinuation<Found<T>, Error>?
        var limit: Task<Void, Never>?
        func finish(_ result: Result<Found<T>, Error>) {
            done?.resume(with: result)
            done = nil
            limit?.cancel()
        }
    }

    // MARK: Screenshots

    private func picture(_ share: Share) async throws -> Data {
        let page = share.page
        guard page.window != nil, page.isShown, page.pageRect.width > 1 else { throw Refusal(text: "The tab is behind others. Ask the user to bring it to the front, or use page.") }
        let size = page.pageRect.size, factor = min(1, 1400 / size.width), configuration = WKSnapshotConfiguration()
        configuration.rect = page.snapshotRect
        configuration.snapshotWidth = NSNumber(value: size.width * factor / (page.window?.backingScaleFactor ?? 1))
        for _ in 0..<3 {
            // What may not be seen must be where it was before and after the picture was taken.
            let before = try await script(share, "masks")
            let image = try await Self.within(10) { try await page.takeSnapshot(configuration: configuration) }
            let after = try await script(share, "masks")
            guard let rects = before["rects"] as? [[Double]], rects == after["rects"] as? [[Double]], let width = before["width"] as? Double, width > 0 else { continue }
            guard (before["scale"] as? Double) == 1, page.magnification == 1 else { throw Refusal(text: "The user has zoomed into the page. Use page.") }
            let scale = size.width / width
            guard page.pageRect.size == size else { continue }
            guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * factor), pixelsHigh: Int(size.height * factor), bitsPerSample: 8,
                                                samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { break }
            bitmap.size = size
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
            image.draw(in: NSRect(origin: .zero, size: size))
            NSColor.black.setFill()
            for r in rects where r.count == 4 {
                NSRect(x: r[0] * scale, y: size.height - (r[1] + r[3]) * scale, width: r[2] * scale, height: r[3] * scale).insetBy(dx: -2, dy: -2).fill()
            }
            NSGraphicsContext.restoreGraphicsState()
            guard let data = bitmap.representation(using: .jpeg, properties: [.compressionFactor: 0.75]) else { break }
            return data
        }
        throw Refusal(text: "The page moves too much for a picture. Use page.")
    }
}

/// Above the page for as long as a tab of the window is shared, whichever tab is in front.
final class AgentBar: FlatView {
    private let text = NSTextField(labelWithString: "")
    private let stop = GlyphButton(size: 22)
    private var style: Style?
    weak var owner: BrowserWindowController?

    init() {
        super.init(frame: .zero)
        isHidden = true
        text.lineBreakMode = .byTruncatingTail
        stop.text = "Stop"
        stop.action = { AgentShare.shared.stop() }
        stop.toolTip = "Stop sharing the tab with agents"
        addSubview(text)
        addSubview(stop)
    }

    required init?(coder: NSCoder) { fatalError() }

    func applyStyle(_ s: Style) {
        style = s
        fill = s.raised
        borderColor = s.accent
        edges = .bottom
        text.font = s.ui
        text.textColor = s.primary
        stop.font = s.ui
        stop.tint = s.accent
        stop.hoverFill = s.selected
        stop.cornerRadius = s.smallRadius
        needsLayout = true
    }

    func show(_ message: String?) {
        if let message, text.stringValue != message { text.stringValue = message }
        guard isHidden != (message == nil) else { return }
        isHidden = message == nil
        owner?.layoutStrips()
    }

    override func layout() {
        super.layout()
        let width = ceil(("Stop" as NSString).size(withAttributes: [.font: stop.font]).width) + 20
        stop.frame = NSRect(x: bounds.width - width - 6, y: 3, width: width, height: 22)
        let h = ceil(text.intrinsicContentSize.height)
        text.frame = NSRect(x: 10, y: (bounds.height - h) / 2, width: max(0, stop.frame.minX - 16), height: h)
    }

    /// A click on the words brings the shared tab to the front.
    override func mouseDown(with event: NSEvent) {
        if let tab = AgentShare.shared.tab { owner?.activate(tab) }
    }
}

/// `angl --mcp [--profile NAME]`: the MCP server that an agent starts. Speaks JSON-RPC on the standard streams.
enum AgentCommand {
    static func main() -> Never {
        let socket = Paths(profile: Profiles.current()).agentSocket
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0"
        let server = AgentServer(version: version) { tool, arguments in
            guard let request = AgentServer.encode(["tool": tool, "arguments": arguments]) else { return AgentServer.text("Unreadable arguments", isError: true) }
            guard let answer = AgentLink.ask(request, at: socket) else { return AgentServer.text(AgentShare.unshared, isError: true) }
            return (try? JSONSerialization.jsonObject(with: answer) as? [String: Any]) ?? AgentServer.text("angl didn't answer. Look at the page before you try again.", isError: true)
        }
        signal(SIGPIPE, SIG_DFL)
        while let line = readLine(strippingNewline: true) {
            guard !line.isEmpty, let answer = server.answer(Data(line.utf8)) else { continue }
            FileHandle.standardOutput.write(answer + Data("\n".utf8))
        }
        exit(0)
    }
}
