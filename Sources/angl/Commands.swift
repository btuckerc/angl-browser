import AnglCore
import AppKit
import UniformTypeIdentifiers

/// Every action angl offers: menu items, key chords (rebindable in keys.json) and palette entries
/// share this one table.
@MainActor
struct Command {
    enum Menu: String { case app, file, edit, view, history, tabs, workspaces, window, none }

    let id: String
    let title: String
    let menu: Menu
    let defaultChord: String
    /// nil window = no browser window open; commands that need one are disabled.
    let needsWindow: Bool
    let run: @MainActor (BrowserWindowController?) -> Void

    init(_ id: String, _ title: String, _ menu: Menu, _ chord: String = "", needsWindow: Bool = true,
         _ run: @escaping @MainActor (BrowserWindowController?) -> Void) {
        self.id = id; self.title = title; self.menu = menu; defaultChord = chord
        self.needsWindow = needsWindow; self.run = run
    }

    var chord: String {
        guard menu != .none else { return "" }
        if let override = Commands.overrides[id] { return override }
        if let parsed = Chord(defaultChord),
           Commands.claimedOverrideChords.contains(where: { $0.id != id && $0.chord == parsed }) {
            return ""
        }
        return defaultChord
    }
    var chordLabel: String { Chord(chord)?.label ?? "" }
}

/// "cmd+shift+t", "ctrl+tab", "cmd+opt+up". Parsed into an NSMenuItem key equivalent.
struct Chord: Equatable {
    var key: String
    var modifiers: NSEvent.ModifierFlags

    init(key: String, modifiers: NSEvent.ModifierFlags) {
        self.key = key.lowercased()
        self.modifiers = modifiers.intersection([.command, .shift, .option, .control])
    }

    init?(_ text: String) {
        let parts = text.lowercased().split(separator: "+").map(String.init)
        guard let last = parts.last, !last.isEmpty else { return nil }
        var m: NSEvent.ModifierFlags = []
        for p in parts.dropLast() {
            switch p {
            case "cmd", "command": m.insert(.command)
            case "shift": m.insert(.shift)
            case "opt", "alt", "option": m.insert(.option)
            case "ctrl", "control": m.insert(.control)
            default: return nil
            }
        }
        let named: [String: Int] = [
            "up": NSUpArrowFunctionKey, "down": NSDownArrowFunctionKey, "left": NSLeftArrowFunctionKey,
            "right": NSRightArrowFunctionKey, "tab": 0x09, "return": 0x0D, "esc": 0x1B, "delete": 0x08,
            "space": 0x20, "plus": 0x2B, "minus": 0x2D,
        ]
        if let code = named[last], let scalar = UnicodeScalar(code) {
            key = String(Character(scalar))
        } else if last.count == 1 {
            key = last
            // Shifted punctuation: AppKit matches the shifted character.
            let shifted: [String: String] = ["[": "{", "]": "}", "=": "+", "/": "?", "\\": "|", ";": ":", "'": "\"",
                                             ",": "<", ".": ">", "`": "~", "-": "_"]
            if m.contains(.shift), let s = shifted[last] { key = s }
        } else {
            return nil
        }
        modifiers = m
    }

    /// The key-down `event` is this chord.
    func matches(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
        return flags == modifiers && event.charactersIgnoringModifiers?.lowercased() == key.lowercased()
    }

    var label: String {
        var s = ""
        if modifiers.contains(.control) { s += "⌃" }
        if modifiers.contains(.option) { s += "⌥" }
        if modifiers.contains(.shift) { s += "⇧" }
        if modifiers.contains(.command) { s += "⌘" }
        let names: [Int: String] = [NSUpArrowFunctionKey: "↑", NSDownArrowFunctionKey: "↓", NSLeftArrowFunctionKey: "←",
                                    NSRightArrowFunctionKey: "→", 0x09: "⇥", 0x0D: "↩", 0x1B: "⎋", 0x08: "⌫", 0x20: "Space"]
        if let v = key.unicodeScalars.first.map({ Int($0.value) }), let n = names[v] { return s + n }
        return s + key.uppercased()
    }
}

@MainActor
enum Commands {
    /// keys.json: {"tab.new": "cmd+t", "tab.mute": ""}. Empty string unbinds.
    static var overrides: [String: String] = [:] { didSet { rebuildClaimedOverrides() } }
    /// Parsed chords explicitly assigned via `keys.json` to menu-registered commands.
    fileprivate static var claimedOverrideChords: [(id: String, chord: Chord)] = []
    /// Last non-zero radius seen, so toggling a custom radius to sharp and back preserves it in this session.
    private static var lastRoundedRadius: Double = 8

    static func noteRadius(_ radius: Double) {
        if radius > 0 { lastRoundedRadius = radius }
    }

    /// A keys.json with a mistake in it leaves the shortcuts as they were. Returns what is wrong.
    static func loadOverrides(_ paths: Paths) -> String? {
        do {
            overrides = try JSONFile.read([String: String].self, from: paths.keysFile) ?? [:]
            return nil
        } catch { return "keys.json: \(error.localizedDescription)" }
    }

    private static func rebuildClaimedOverrides() {
        let menuIDs = Set(all.filter { $0.menu != .none }.map(\.id))
        claimedOverrideChords = overrides.compactMap { id, raw in
            guard menuIDs.contains(id), let chord = Chord(raw) else { return nil }
            return (id, chord)
        }
    }

    /// True when an explicit `keys.json` override on a menu command matches `event`.
    static func isClaimedByOverride(_ event: NSEvent) -> Bool {
        claimedOverrideChords.contains { $0.chord.matches(event) }
    }

    /// Shortcut labels for sidebar toggle (primary and fallback, deduplicated).
    static var sidebarShortcutLabel: String {
        var labels: [String] = []
        for id in ["view.sidebar", "view.sidebarAlt"] {
            if let label = chord(id)?.label, !label.isEmpty, !labels.contains(label) { labels.append(label) }
        }
        return labels.joined(separator: " / ")
    }

    /// Not for pages to take, or to hold up.
    static func isReserved(_ event: NSEvent) -> Bool {
        event.modifierFlags.contains(.command)
            && ["tab.new", "tab.close", "tab.reopen", "window.new", "window.close"].contains { chord($0)?.matches(event) == true }
    }

    /// A tooltip with the shortcut the command has now.
    static func tip(_ text: String, _ id: String) -> String {
        chord(id).map { "\(text) (\($0.label))" } ?? text
    }

    static func command(_ id: String) -> Command? { all.first { $0.id == id } }

    static func chord(_ id: String) -> Chord? { command(id).flatMap { Chord($0.chord) } }

    static let all: [Command] = {
        var c: [Command] = [
            Command("app.about", "About angl", .app, needsWindow: false) { w in open(w, InternalPages.url("about")) },
            Command("app.shortcuts", "Keyboard Shortcuts", .none, needsWindow: false) { w in open(w, InternalPages.url("about", fragment: "keys")) },
            Command("app.settings", "Settings…", .app, "cmd+,", needsWindow: false) { w in open(w, InternalPages.url("settings")) },

            Command("tab.new", "New Tab", .file, "cmd+t", needsWindow: false) { w in
                (w ?? Browser.shared.newWindow()).newTab()
            },
            Command("window.new", "New Window", .file, "cmd+n", needsWindow: false) { _ in Browser.shared.newWindow() },
            Command("tab.reopen", "Reopen Closed Tab or Window", .file, "cmd+shift+t", needsWindow: false) { Browser.shared.reopenClosed(in: $0) },
            Command("file.open", "Open File…", .file, "cmd+o", needsWindow: false) { w in
                // A peek or a small window has a page waiting to be opened properly.
                if let w, w.peek != nil { w.keepPeek(); return }
                if let w, w.little { w.moveToMainWindow(); return }
                let panel = NSOpenPanel()
                panel.allowsMultipleSelection = true
                panel.allowedContentTypes = [.html, .webArchive, .pdf, .image, .svg, .plainText, .json, .xml, .movie, .audio]
                guard panel.runModal() == .OK else { return }
                Browser.shared.open(urls: panel.urls)
            },
            Command("nav.location", "Open Location…", .file, "cmd+l") { $0?.focusURLField() },
            Command("palette", "Command Palette…", .file, "cmd+k") { $0?.openPalette() },
            Command("tab.close", "Close Tab", .file, "cmd+w") { $0?.closeActive(subtree: false) },
            Command("tab.closeSubtree", "Close Tab and Children", .file, "cmd+opt+w") { $0?.closeActive(subtree: true) },
            Command("window.close", "Close Window", .file, "cmd+shift+w") { $0?.window?.performClose(nil) },
            Command("snapshot.take", "Take Snapshot", .file, "cmd+shift+s") { w in
                if Browser.shared.takeSnapshot(auto: false) != nil {
                    w?.toast("snapshot saved", color: { $0.ok })
                }
            },
            Command("bookmark.add", "Bookmark Page", .file, "cmd+d") { $0?.bookmarkActive() },
            Command("page.print", "Print…", .file, "cmd+p") { $0?.printActive() },
            Command("page.image", "Save Full Page as Image", .file) { $0?.savePageImage() },
            Command("page.share", "Share…", .file) { $0?.sharePage() },
            Command("import.safari", "Import Safari Bookmarks", .file, needsWindow: false) { w in runImport("safari", w) },
            Command("import.chrome", "Import Chrome Bookmarks and History", .file, needsWindow: false) { w in runImport("chrome", w) },
            Command("import.arc", "Import Spaces and Tabs from Arc", .file, needsWindow: false) { w in runImport("arc", w) },
            Command("import.html", "Import Bookmarks File…", .file, needsWindow: false) { w in runImport("html", w) },
            Command("import.search", "Import Tabs from Search", .file, needsWindow: false) { w in runImport("search", w) },

            Command("find", "Find…", .edit, "cmd+f") { $0?.showFind() },
            Command("page.headings", "Jump to Heading…", .edit, "cmd+shift+f") { $0?.jumpToHeading() },
            Command("page.copyMarkdown", "Copy Page as Markdown", .edit) { $0?.copyPageMarkdown() },
            Command("find.next", "Find Next", .edit, "cmd+g") { $0?.findNext(backwards: false) },
            Command("find.prev", "Find Previous", .edit, "cmd+shift+g") { $0?.findNext(backwards: true) },
            Command("find.selection", "Use Selection for Find", .edit, "cmd+e") { $0?.findSelection() },
            Command("nav.copyURL", "Copy Clean URL", .edit, "cmd+shift+c") { $0?.copyCleanURL() },
            Command("nav.copyMarkdown", "Copy Link as Markdown", .edit, "cmd+opt+shift+c") { $0?.copyMarkdownLink() },

            Command("view.sidebar", "Toggle Sidebar", .view, "cmd+s") { $0?.toggleSidebar() },
            Command("view.sidebarAlt", "Toggle Sidebar", .view, "cmd+shift+l") { $0?.toggleSidebar() },
            Command("view.corners", "Toggle Rounded Corners", .view, needsWindow: false) { w in
                let current = Browser.shared.theme.radius
                let next: Double
                if current > 0 {
                    lastRoundedRadius = current
                    next = 0
                } else {
                    next = lastRoundedRadius > 0 ? lastRoundedRadius : 8
                }
                do {
                    try Browser.shared.setTheme(path: "radius", value: next)
                    w?.toast(next > 0 ? "rounded corners" : "sharp corners", color: { $0.secondary })
                } catch {
                    w?.toast((error as? PageCommands.Failure)?.message ?? error.localizedDescription, color: { $0.warn })
                }
            },
            Command("view.focus", "Focus Mode", .view, "cmd+shift+\\") { $0?.toggleFocusMode() },
            Command("passwords.fill", "Fill Login", .edit, "cmd+\\") { w in if let tab = w?.active { Passwords.shared.fillFocused(in: tab) } },
            Command("passwords.login", "Log In to Bitwarden…", .edit) { w in
                if let window = w?.window { Task { await Passwords.shared.logIn(in: window) } }
            },
            Command("passwords.lock", "Lock Bitwarden", .edit) { _ in Passwords.shared.lock(revoke: true) },
            Command("passwords.logout", "Log Out of Bitwarden", .edit) { _ in Passwords.shared.logOut() },
            Command("nav.reload", "Reload", .view, "cmd+r") { $0?.active?.reload(fromOrigin: false) },
            Command("nav.reloadOrigin", "Reload from Origin", .view, "cmd+shift+r") { $0?.active?.reload(fromOrigin: true) },
            Command("nav.stop", "Stop", .view, "cmd+.") { $0?.active?.webView?.stopLoading() },
            Command("view.zoomIn", "Zoom In", .view, "cmd+=") { $0?.zoom(by: 0.1) },
            Command("view.zoomOut", "Zoom Out", .view, "cmd+-") { $0?.zoom(by: -0.1) },
            Command("view.zoomReset", "Actual Size", .view, "cmd+0") { $0?.zoom(by: nil) },
            Command("page.reader", "Toggle Reader", .view, "cmd+opt+r") { $0?.toggleReader() },
            Command("site.panel", "Site Settings…", .view, "cmd+shift+i") { $0?.showSitePanel() },
            Command("site.js", "Toggle JavaScript for Site", .view, "cmd+shift+j") { w in
                w?.changeSite { p, o in o.javascript = !p.javascript }
            },
            Command("site.dark", "Cycle Dark Mode for Site", .view, "cmd+shift+d") { w in
                w?.changeSite { p, o in o.dark = p.dark == .auto ? .force : p.dark == .force ? .off : .auto }
            },
            Command("site.square", "Toggle Square Website Corners for Site", .view, "cmd+shift+u") { w in
                w?.changeSite { p, o in o.square = !p.square }
            },
            Command("site.blocker", "Toggle Blocker for Site", .view) { w in w?.changeSite { p, o in o.blocker = !p.blocker } },
            Command("site.fonts", "Toggle Web Fonts for Site", .view) { w in
                w?.changeSite { p, o in o.blockRemoteFonts = !p.blockRemoteFonts }
            },
            Command("site.hide", "Hide Element…", .view, "cmd+shift+h") { $0?.hideElement() },
            Command("site.showHidden", "Show Hidden Elements", .view) { $0?.showHiddenElements() },
            Command("dev.inspector", "Web Inspector", .view, "cmd+opt+i") { $0?.active?.showInspector() },

            Command("nav.back", "Back", .history, "cmd+[") { $0?.active?.webView?.goBack() },
            Command("nav.forward", "Forward", .history, "cmd+]") { $0?.active?.webView?.goForward() },
            Command("page.history", "Show History", .history, "cmd+y", needsWindow: false) { w in open(w, InternalPages.url("history")) },
            Command("page.downloads", "Show Downloads", .history, "cmd+opt+l", needsWindow: false) { w in
                open(w, InternalPages.url("downloads"))
            },
            Command("page.snapshots", "Show Snapshots", .history, needsWindow: false) { w in open(w, InternalPages.url("snapshots")) },
            Command("page.sites", "Show Site Settings", .history, needsWindow: false) { w in open(w, InternalPages.url("sites")) },

            Command("tab.next", "Next Tab", .tabs, "ctrl+tab") { $0?.controlTab(1) },
            Command("tab.prev", "Previous Tab", .tabs, "ctrl+shift+tab") { $0?.controlTab(-1) },
            Command("tab.nextAlt", "Next Tab", .tabs, "cmd+shift+]") { $0?.selectTab(offset: 1) },
            Command("tab.prevAlt", "Previous Tab", .tabs, "cmd+shift+[") { $0?.selectTab(offset: -1) },
            Command("tab.parent", "Parent Tab", .tabs, "cmd+opt+up") { $0?.selectParent() },
            Command("tab.child", "First Child Tab", .tabs, "cmd+opt+down") { $0?.selectFirstChild() },
            Command("tab.pin", "Pin / Unpin Tab", .tabs, "cmd+shift+p") { w in w?.active.map { w?.togglePin($0) } },
            Command("tab.mute", "Mute / Unmute Tab", .tabs, "cmd+shift+m") { w in w?.active?.toggleMute() },
            Command("tab.pip", "Picture in Picture", .tabs, "cmd+opt+p") { w in w?.active?.togglePictureInPicture() },
            Command("tab.share", "Share Tab with Agents", .tabs) { w in w?.active.map { AgentShare.shared.toggle($0) } },
            Command("tab.duplicate", "Duplicate Tab", .tabs) { w in w?.active.map { w?.duplicate($0) } },
            Command("tab.rename", "Rename Tab…", .tabs) { w in w?.shownNode.map { w?.rename($0) } },
            Command("tab.moveWindow", "Move Tab to New Window", .tabs) { w in w?.shownNode.map { w?.moveToNewWindow([$0]) } },
            Command("tab.closeDuplicates", "Close Duplicate Tabs", .tabs) { $0?.closeDuplicates() },
            Command("split.toggle", "Split View / Exit Split", .tabs, "cmd+opt+\\") { $0?.toggleSplitChooser() },
            Command("split.left", "Focus Left Pane", .tabs, "cmd+opt+left") { $0?.focusSplitPane(left: true) },
            Command("split.right", "Focus Right Pane", .tabs, "cmd+opt+right") { $0?.focusSplitPane(left: false) },
            Command("tab.unload", "Unload Other Tabs", .tabs) { $0?.unloadOthers() },
            Command("sidebar.focus", "Focus Sidebar", .tabs, "cmd+shift+e") { $0?.focusSidebar() },
            Command("handoff.last", "Open Page in Other Browser", .tabs, "cmd+shift+o") { $0?.handoffActive(engine: nil) },

            Command("ws.next", "Next Space", .workspaces, "ctrl+shift+right") { $0?.cycleWorkspace(by: 1) },
            Command("ws.prev", "Previous Space", .workspaces, "ctrl+shift+left") { $0?.cycleWorkspace(by: -1) },
            Command("ws.edit", "Edit Spaces…", .workspaces, needsWindow: false) { w in open(w, InternalPages.url("spaces")) },

            Command("blocker.update", "Update Block Lists", .none, needsWindow: false) { w in
                Browser.shared.web.blocker.update(settings: Browser.shared.settings)
                w?.toast("updating block lists…", color: { $0.secondary })
            },
            Command("app.defaultBrowser", "Make angl the Default Browser", .none, needsWindow: false) { w in
                Task { @MainActor in
                    do {
                        for scheme in ["http", "https"] {
                            try await NSWorkspace.shared.setDefaultApplication(at: Bundle.main.bundleURL, toOpenURLsWithScheme: scheme)
                        }
                        w?.toast("angl is the default browser", color: { $0.ok })
                    } catch {
                        w?.toast(error.localizedDescription, color: { $0.danger })
                    }
                }
            },
        ]
        for i in 1...9 {
            c.append(Command("tab.\(i)", i == 9 ? "Last Tab" : "Tab \(i)", .tabs, "cmd+\(i)") { $0?.selectTab(index: i == 9 ? -1 : i - 1) })
        }
        for i in 1...9 {
            c.append(Command("ws.\(i)", "Space \(i)", .workspaces, "ctrl+\(i)") { $0?.switchWorkspace(index: i - 1) })
        }
        return c
    }()

    private static func open(_ w: BrowserWindowController?, _ url: URL) {
        (w ?? Browser.shared.frontWindow ?? Browser.shared.newWindow()).openInternal(url)
    }

    private static func runImport(_ source: String, _ w: BrowserWindowController?) {
        Task { @MainActor in
            do {
                let (n, folder) = try await Importing.run(source, window: w)
                if !folder.isEmpty { w?.toast("imported \(n) into \(folder)", color: { $0.ok }) }
            } catch {
                w?.toast((error as? PageCommands.Failure)?.message ?? error.localizedDescription, color: { $0.danger })
            }
        }
    }

    // MARK: Palette verbs

    /// A palette row: title, detail, and what Return does.
    struct Entry {
        var title: String
        var detail: String
        var hint: String
        var run: @MainActor (BrowserWindowController?) -> Void
    }

    /// Commands matching `text` plus argument verbs ("js off", "profile mom", "dark force").
    static func palette(_ text: String, window: BrowserWindowController?) -> [Entry] {
        let q = text.lowercased()
        let words = q.split(separator: " ").map(String.init)
        var out: [Entry] = []
        let verb = words.first ?? ""
        let arg = words.dropFirst().joined(separator: " ")
        func onOff(_ name: String, _ title: String, _ change: @escaping (Bool, inout SiteOverrides) -> Void) {
            guard !verb.isEmpty, name.hasPrefix(verb) || verb.hasPrefix(name) else { return }
            for v in ["on", "off"] where arg.isEmpty || v.hasPrefix(arg) {
                out.append(Entry(title: "\(title) \(v)", detail: "this site", hint: "") { w in
                    w?.changeSite { _, o in change(v == "on", &o) }
                })
            }
        }
        onOff("js", "JavaScript") { on, o in o.javascript = on }
        onOff("square", "Square website corners") { on, o in o.square = on }
        onOff("blocker", "Blocker") { on, o in o.blocker = on }
        onOff("fonts", "Web fonts") { on, o in o.blockRemoteFonts = !on }
        if !verb.isEmpty, "dark".hasPrefix(verb) || verb == "dark" {
            for m in DarkMode.allCases where arg.isEmpty || m.rawValue.hasPrefix(arg) {
                out.append(Entry(title: "Dark \(m.rawValue)", detail: "this site", hint: "") { w in
                    w?.changeSite { _, o in o.dark = m }
                })
            }
        }
        if "profile".hasPrefix(verb), !verb.isEmpty {
            var names = Paths.existingProfiles()
            if !arg.isEmpty, Paths.isValidProfileName(arg), !names.contains(arg) { names.insert(arg, at: 0) }
            for n in names where arg.isEmpty || n.hasPrefix(arg) {
                out.append(Entry(title: "Profile \(n)", detail: n == Browser.shared.paths.profile ? "current" : "open in new instance", hint: "") { _ in
                    try? Paths(profile: n).ensureDirectories()
                    try? Profiles.launch(n)
                })
            }
        }
        if "open".hasPrefix(verb), !verb.isEmpty {
            for e in Handoff.installed where arg.isEmpty || e.name.lowercased().hasPrefix(arg) {
                out.append(Entry(title: "Open in \(e.name)", detail: "hand off this page", hint: "") { w in w?.handoffActive(engine: e) })
            }
        }
        if "container".hasPrefix(verb), !verb.isEmpty {
            for c in Browser.shared.workspaces.containers where arg.isEmpty || c.name.lowercased().hasPrefix(arg) {
                out.append(Entry(title: "Move tab to container \(c.name)", detail: c.proxy?.label ?? "", hint: "") { w in
                    w?.active.map { w?.move($0, toContainer: c.id) }
                })
            }
        }
        if "space".hasPrefix(verb), !verb.isEmpty {
            for (i, ws) in Browser.shared.workspaces.workspaces.enumerated() where arg.isEmpty || ws.name.lowercased().hasPrefix(arg) {
                let hint = i < 9 ? (chord("ws.\(i + 1)")?.label ?? "") : ""
                out.append(Entry(title: "Space \(ws.name)", detail: "", hint: hint) { w in
                    w?.switchWorkspace(index: i)
                })
            }
        }
        // Commands bound to two chords (Next Tab: ⌃⇥ and ⌘⇧]) show as one row with both.
        // Typed text that starts the title comes first, then text that starts a word of it, then the rest;
        // titles ending in a number (Tab 1…, Space 1…, a Space named "Work 1") last unless a digit was typed.
        // Verb rows and commands share the ranking; verb rows first, menu order within each rank.
        let digit = q.contains(where: \.isNumber)
        func rank(_ title: String) -> Int {
            let t = title.lowercased()
            return !digit && t.last?.isNumber == true ? 3
                : q.isEmpty || t.hasPrefix(q) ? 0
                : t.split(separator: " ").contains(where: { $0.hasPrefix(verb) }) ? 1 : 2
        }
        var commands: [(rank: Int, entry: Entry)] = out.map { (rank($0.title), $0) }
        var row: [String: Int] = [:]
        for c in all {
            let hay = (c.title + " " + c.id.replacingOccurrences(of: ".", with: " ") + " " + (synonyms[c.id] ?? "")).lowercased()
            guard q.isEmpty || words.allSatisfy({ hay.contains($0) }) else { continue }
            if !CommandRouter.isEnabled(c, in: window) { continue }
            if let i = row[c.title] {
                commands[i].entry.hint = [commands[i].entry.hint, c.chordLabel].filter { !$0.isEmpty }.joined(separator: " ")
                continue
            }
            row[c.title] = commands.count
            commands.append((rank(c.title), Entry(title: c.title, detail: "", hint: c.chordLabel) { w in c.run(w) }))
        }
        let order = commands.indices.sorted { a, b in
            commands[a].rank != commands[b].rank ? commands[a].rank < commands[b].rank : a < b
        }
        return order.map { commands[$0].entry }
    }

    // MARK: Menus

    static func buildMainMenu() -> NSMenu {
        let main = NSMenu()
        func submenu(_ title: String) -> NSMenu {
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            let m = NSMenu(title: title)
            item.submenu = m
            main.addItem(item)
            return m
        }
        func systemItem(_ title: String, action: Selector, key: String, modifiers: NSEvent.ModifierFlags = [.command]) -> NSMenuItem {
            let claimed = !key.isEmpty && claimedOverrideChords.contains { $0.chord == Chord(key: key, modifiers: modifiers) }
            let item = NSMenuItem(title: title, action: action, keyEquivalent: claimed ? "" : key)
            if !claimed, !key.isEmpty { item.keyEquivalentModifierMask = modifiers }
            return item
        }

        /// Lays out a menu: command ids, "-" for a separator, and named submenus. Commands of `menu` not named come last.
        func lay(_ menu: Command.Menu, _ groups: [Group], in m: NSMenu) {
            var placed: Set<String> = []
            func put(_ groups: [Group], in m: NSMenu) {
                for g in groups {
                    switch g {
                    case .ids(let ids):
                        if m.items.last?.isSeparatorItem == false { m.addItem(.separator()) }
                        for c in ids.compactMap(command) { placed.insert(c.id); m.addItem(item(c)) }
                    case .sub(let title, let groups):
                        let i = NSMenuItem(title: title, action: nil, keyEquivalent: "")
                        i.submenu = NSMenu(title: title)
                        put(groups, in: i.submenu!)
                        m.addItem(i)
                    }
                }
            }
            put(groups, in: m)
            let rest = all.filter { $0.menu == menu && !placed.contains($0.id) }.map(\.id)
            if !rest.isEmpty { put([.ids(rest)], in: m) }
        }

        let app = submenu("angl")
        lay(.app, [.ids(["app.about"]), .ids(["app.settings"])], in: app)
        app.addItem(.separator())
        let services = NSMenuItem(title: "Services", action: nil, keyEquivalent: "")
        services.submenu = NSMenu(title: "Services")
        NSApp.servicesMenu = services.submenu
        app.addItem(services)
        app.addItem(.separator())
        app.addItem(systemItem("Hide angl", action: #selector(NSApplication.hide(_:)), key: "h"))
        app.addItem(systemItem("Hide Others", action: #selector(NSApplication.hideOtherApplications(_:)), key: "h", modifiers: [.command, .option]))
        app.addItem(systemItem("Show All", action: #selector(NSApplication.unhideAllApplications(_:)), key: ""))
        app.addItem(.separator())
        app.addItem(systemItem("Quit angl", action: #selector(NSApplication.terminate(_:)), key: "q"))

        lay(.file, [
            .ids(["tab.new", "window.new", "file.open", "nav.location", "palette"]),
            .ids(["tab.close", "tab.closeSubtree", "window.close", "tab.reopen"]),
            .ids(["bookmark.add", "snapshot.take", "page.image", "page.share"]),
            .sub("Import From", [.ids(["import.safari", "import.chrome", "import.arc", "import.html", "import.search"])]),
            .ids(["page.print"]),
        ], in: submenu("File"))

        let edit = submenu("Edit")
        edit.addItem(systemItem("Undo", action: Selector(("undo:")), key: "z"))
        edit.addItem(systemItem("Redo", action: Selector(("redo:")), key: "z", modifiers: [.command, .shift]))
        edit.addItem(.separator())
        edit.addItem(systemItem("Cut", action: #selector(NSText.cut(_:)), key: "x"))
        edit.addItem(systemItem("Copy", action: #selector(NSText.copy(_:)), key: "c"))
        edit.addItem(systemItem("Paste", action: #selector(NSText.paste(_:)), key: "v"))
        edit.addItem(systemItem("Paste and Match Style", action: #selector(NSTextView.pasteAsPlainText(_:)), key: "v", modifiers: [.command, .option, .shift]))
        edit.addItem(systemItem("Select All", action: #selector(NSText.selectAll(_:)), key: "a"))
        lay(.edit, [
            .ids(["find", "find.next", "find.prev", "find.selection", "page.headings"]),
            .ids(["nav.copyURL", "nav.copyMarkdown", "page.copyMarkdown"]),
            .ids(["passwords.fill", "passwords.login", "passwords.lock", "passwords.logout"]),
        ], in: edit)
        edit.addItem(.separator())
        for (title, items) in [
            ("Spelling", [("Show Spelling and Grammar", #selector(NSText.showGuessPanel(_:))), ("Check Document Now", #selector(NSText.checkSpelling(_:))),
                          ("Check Spelling While Typing", #selector(NSTextView.toggleContinuousSpellChecking(_:)))]),
            ("Speech", [("Start Speaking", #selector(NSTextView.startSpeaking(_:))), ("Stop Speaking", #selector(NSTextView.stopSpeaking(_:)))]),
        ] {
            let i = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            i.submenu = NSMenu(title: title)
            for (name, action) in items { i.submenu?.addItem(NSMenuItem(title: name, action: action, keyEquivalent: "")) }
            edit.addItem(i)
        }

        let view = submenu("View")
        lay(.view, [
            .ids(["nav.reload", "nav.reloadOrigin", "nav.stop"]),
            .ids(["view.zoomIn", "view.zoomOut", "view.zoomReset"]),
            .ids(["view.sidebar", "view.sidebarAlt", "view.focus", "view.corners"]),
            .ids(["page.reader"]),
            .sub("This Site", [.ids(["site.js", "site.blocker", "site.fonts", "site.square", "site.dark"]),
                               .ids(["site.hide", "site.showHidden"]), .ids(["site.panel"])]),
            .ids(["dev.inspector"]),
        ], in: view)
        view.addItem(.separator())
        view.addItem(systemItem("Enter Full Screen", action: #selector(NSWindow.toggleFullScreen(_:)), key: "f", modifiers: [.command, .control]))

        let history = submenu("History")
        lay(.history, [.ids(["nav.back", "nav.forward"]), .ids(["page.history", "page.downloads", "page.snapshots", "page.sites"])], in: history)
        let closed = NSMenuItem(title: "Recently Closed", action: nil, keyEquivalent: "")
        closed.submenu = NSMenu(title: "Recently Closed")
        closed.submenu?.delegate = RecentlyClosedMenu.shared
        history.insertItem(closed, at: 3)

        lay(.tabs, [
            .ids(["tab.next", "tab.prev", "tab.nextAlt", "tab.prevAlt", "tab.parent", "tab.child"]),
            .ids(["tab.pin", "tab.mute", "tab.pip", "tab.duplicate", "tab.rename", "tab.moveWindow", "handoff.last", "tab.share"]),
            .ids(["split.toggle", "split.left", "split.right"]),
            .ids(["tab.closeDuplicates", "tab.unload"]),
            .ids(["sidebar.focus"]),
        ], in: submenu("Tabs"))
        lay(.workspaces, [.ids(["ws.next", "ws.prev"]), .ids((1...9).map { "ws.\($0)" }), .ids(["ws.edit"])], in: submenu("Spaces"))

        let window = submenu("Window")
        window.addItem(systemItem("Minimize", action: #selector(NSWindow.performMiniaturize(_:)), key: "m"))
        window.addItem(systemItem("Zoom", action: #selector(NSWindow.performZoom(_:)), key: ""))
        window.addItem(.separator())
        window.addItem(systemItem("Bring All to Front", action: #selector(NSApplication.arrangeInFront(_:)), key: ""))
        NSApp.windowsMenu = window
        // macOS adds the field that finds menu items by name.
        let help = submenu("Help")
        if let c = command("app.shortcuts") { help.addItem(item(c)) }
        NSApp.helpMenu = help
        return main
    }

    private enum Group {
        case ids([String])
        case sub(String, [Group])
    }

    /// Second shortcuts for a command that already has a row, and tab numbers: they work without filling the menu.
    private static func isKeyOnly(_ id: String) -> Bool {
        ["view.sidebarAlt", "tab.nextAlt", "tab.prevAlt"].contains(id) || (id.hasPrefix("tab.") && id.dropFirst(4).allSatisfy(\.isNumber))
    }

    /// Other words people look for a command by.
    private static let synonyms: [String: String] = [
        "tab.unload": "memory sleep suspend discard", "site.hide": "zap block remove cosmetic", "page.image": "screenshot capture full page png",
        "tab.pip": "video popout", "tab.share": "ai mcp claude codex", "passwords.fill": "password autofill", "site.blocker": "ads adblock trackers", "view.corners": "radius square",
        "page.snapshots": "backup session restore", "snapshot.take": "backup session save", "import.arc": "migrate", "import.chrome": "migrate",
        "tab.closeDuplicates": "dedupe", "window.new": "open", "nav.reloadOrigin": "hard refresh cache", "nav.reload": "refresh",
        "view.focus": "zen distraction", "dev.inspector": "devtools developer console", "handoff.last": "chrome safari firefox",
        "split.toggle": "side by side", "page.reader": "article read", "app.settings": "preferences options",
    ]

    private static func item(_ c: Command) -> NSMenuItem {
        let item = NSMenuItem(title: c.title, action: #selector(CommandRouter.runCommand(_:)), keyEquivalent: "")
        item.target = CommandRouter.shared
        item.representedObject = c.id
        if let chord = Chord(c.chord) {
            item.keyEquivalent = chord.key
            item.keyEquivalentModifierMask = chord.modifiers
        }
        if isKeyOnly(c.id) {
            item.isHidden = true
            item.allowsKeyEquivalentWhenHidden = true
        }
        return item
    }
}

/// Menu target: runs commands against the front browser window.
@MainActor
final class CommandRouter: NSObject, NSMenuItemValidation {
    static let shared = CommandRouter()
    /// The window the last command ran in.
    private weak var repeating: BrowserWindowController?

    @objc func runCommand(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String, let c = Commands.command(id) else { return }
        // ⌘W held down closes the tabs of this window, not the next window's too.
        let window = Browser.shared.frontWindow
        if NSApp.currentEvent?.type == .keyDown, NSApp.currentEvent?.isARepeat == true, id.hasSuffix(".close") || id.hasPrefix("tab.close"),
           window !== repeating { return }
        repeating = window
        c.run(Browser.shared.frontWindow)
    }

    /// Also puts the current state into the item: what a toggle would do now, a tick, a Space's name.
    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        guard let id = item.representedObject as? String, let c = Commands.command(id) else { return true }
        let w = Browser.shared?.frontWindow
        describe(item, id, w)
        return Self.isEnabled(c, in: w)
    }

    private func describe(_ item: NSMenuItem, _ id: String, _ w: BrowserWindowController?) {
        guard let b = Browser.shared else { return }
        if id.hasPrefix("ws."), let i = Int(id.dropFirst(3)) {
            let all = b.workspaces.workspaces
            item.isHidden = i > all.count
            item.title = i <= all.count ? all[i - 1].name : "Space \(i)"
            item.state = i <= all.count && all[i - 1].id == w?.workspaceID ? .on : .off
            return
        }
        let page = w?.active?.url.flatMap { ["http", "https"].contains($0.scheme) ? b.policy(for: $0) : nil }
        switch id {
        case _ where id.hasPrefix("import."): item.title = item.title.replacingOccurrences(of: "Import ", with: "")
        case "file.open": item.title = w?.peek != nil ? "Open as Tab" : w?.little == true ? "Open in Main Window" : "Open File…"
        case "tab.close":
            let picked = w?.peek == nil ? w?.sidebar.pickedNodes ?? [] : []
            item.title = picked.isEmpty ? "Close Tab" : picked.contains(where: \.isFolder) ? "Close Selection" : "Close \(picked.count) Tabs"
        case "tab.pin": item.title = w.flatMap { w in w.shownNode.map(w.tree.isPinned) } == true ? "Unpin Tab" : "Pin Tab"
        case "tab.mute": item.title = w?.active?.muted == true ? "Unmute Tab" : "Mute Tab"
        case "tab.share": item.state = w?.active.map(AgentShare.shared.isSharing) == true ? .on : .off
        case "split.toggle": item.title = w?.isSplit == true ? "Exit Split View" : "Split View…"
        case "view.sidebar": item.title = w?.sidebarHidden == true ? "Show Sidebar" : "Hide Sidebar"
        case "view.focus": item.state = w?.focusMode == true ? .on : .off
        case "view.corners": item.title = "Rounded Corners"; item.state = b.theme.radius > 0 ? .on : .off
        case "site.js": item.title = "JavaScript"; item.state = page?.javascript == true ? .on : .off
        case "site.blocker": item.title = "Blocker"; item.state = page?.blocker == true ? .on : .off
        case "site.fonts": item.title = "Web Fonts"; item.state = page?.blockRemoteFonts == false ? .on : .off
        case "site.square": item.title = "Square Website Corners"; item.state = page?.square == true ? .on : .off
        case "site.dark": item.title = "Dark Mode" + (page.map { ": " + $0.dark.rawValue.capitalized } ?? "")
        default: break
        }
    }

    /// One rule for the menus and the palette.
    static func isEnabled(_ c: Command, in w: BrowserWindowController?) -> Bool {
        if c.needsWindow && w == nil { return false }
        if c.id.hasPrefix("ws."), let i = Int(c.id.dropFirst(3)) { return i <= Browser.shared?.workspaces.workspaces.count ?? 0 }
        switch c.id {
        case "nav.back": return w?.active?.webView?.canGoBack ?? false
        case "nav.forward": return w?.active?.webView?.canGoForward ?? false
        case "nav.stop": return w?.active?.isLoading ?? false
        case "tab.reopen": return Browser.shared?.canReopen ?? false
        case "find.next", "find.prev", "find.selection", "page.print", "page.headings", "page.image", "page.share",
             "view.zoomIn", "view.zoomOut", "view.zoomReset", "dev.inspector": return w?.active?.webView != nil
        case "nav.reload", "nav.reloadOrigin", "nav.copyURL", "nav.copyMarkdown", "bookmark.add", "tab.duplicate", "tab.moveWindow": return w?.active?.url != nil
        case "site.js", "site.blocker", "site.fonts", "site.square", "site.dark", "site.panel", "site.hide":
            return ["http", "https"].contains(w?.active?.url?.scheme)
        case "site.showHidden": return w?.active?.url.map { Browser.shared?.policy(for: $0).hidden.isEmpty == false } ?? false
        case "page.reader", "page.copyMarkdown": return w?.readablePage != nil
        case "tab.share":
            return w?.active.map(AgentShare.shared.isSharing) == true || AgentShare.canShare(w?.active)
        case "split.toggle": return Browser.shared?.settings.tabs.splitView ?? false
        case "split.left", "split.right": return w?.isSplit ?? false
        default: return true
        }
    }
}

/// History › Recently Closed: tabs and windows, newest first, looked up when the menu opens.
@MainActor
final class RecentlyClosedMenu: NSObject, NSMenuDelegate {
    static let shared = RecentlyClosedMenu()

    // Nothing here has a shortcut: key presses mustn't build the menu.
    func menuHasKeyEquivalent(_ menu: NSMenu, for event: NSEvent, target: AutoreleasingUnsafeMutablePointer<AnyObject?>,
                              action: UnsafeMutablePointer<Selector?>) -> Bool { false }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        for entry in Browser.shared.recentlyClosed(limit: 15) {
            let item = ClosureMenuItem(String(entry.title.prefix(70))) { entry.reopen() }
            item.image = Browser.shared.style.siteIcon(for: entry.url)
            menu.addItem(item)
        }
        if menu.items.isEmpty { menu.addItem(ClosureMenuItem("Nothing Closed", enabled: false) {}) }
    }
}
