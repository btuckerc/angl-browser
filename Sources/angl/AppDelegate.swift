import AnglCore
import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var pendingURLs: [URL] = []
    private var lockFD: Int32 = -1

    func applicationWillFinishLaunching(_ notification: Notification) {
        // Text in pages and fields stays exactly as typed (Search.app did the same).
        let off = [
            "WebAutomaticQuoteSubstitutionEnabled", "WebAutomaticDashSubstitutionEnabled", "WebAutomaticTextReplacementEnabled",
            "WebAutomaticSpellingCorrectionEnabled", "WebContinuousSpellCheckingEnabled", "WebGrammarCheckingEnabled",
            "NSAutomaticQuoteSubstitutionEnabled", "NSAutomaticDashSubstitutionEnabled", "NSAutomaticTextReplacementEnabled",
            "NSAutomaticSpellingCorrectionEnabled", "NSAutomaticCapitalizationEnabled", "NSAutomaticPeriodSubstitutionEnabled",
        ]
        UserDefaults.standard.register(defaults: Dictionary(uniqueKeysWithValues: off.map { ($0, false) }))
        UserDefaults.standard.register(defaults: ["NSQuitAlwaysKeepsWindows": false])
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let profile = Profiles.current()
        let paths = Paths(profile: profile)
        try? paths.ensureDirectories()
        guard lockProfile(paths) else {
            // This profile is already open in another angl: bring that one forward instead.
            for app in NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "")
            where app != NSRunningApplication.current {
                app.activate()
            }
            NSApp.terminate(nil)
            return
        }
        let browser = Browser(profile: profile)
        Browser.shared = browser
        let keysProblem = Commands.loadOverrides(paths)
        NSApp.mainMenu = Commands.buildMainMenu()
        browser.start()
        let restored = browser.restoreSession()
        if !pendingURLs.isEmpty {
            browser.open(urls: pendingURLs, external: true)
            pendingURLs = []
        } else if !restored {
            browser.newWindow()
        }
        browser.reportProblems(adding: keysProblem)
        prewarmSpellChecker()
    }

    /// The first focus of an address or command field starts the shared spell checker (~10 ms on the
    /// main thread, from the field editor's text checking). Start it after launch instead, once no
    /// input has arrived for a second, so it lands on neither launch nor a scroll or keystroke.
    private func prewarmSpellChecker() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            guard !NSSpellChecker.sharedSpellCheckerExists else { return }
            let idle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
            if idle >= 1 { _ = NSSpellChecker.shared } else { self?.prewarmSpellChecker() }
        }
    }

    /// One running instance per profile: an flock on the profile's state directory.
    private func lockProfile(_ paths: Paths) -> Bool {
        let fd = open(paths.stateDir.appendingPathComponent(".lock").path, O_CREAT | O_RDWR, 0o644)
        guard fd >= 0 else { return true }
        if flock(fd, LOCK_EX | LOCK_NB) != 0 { close(fd); return false }
        lockFD = fd
        return true
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        let handled = urls.filter { ["http", "https", "file"].contains($0.scheme ?? "") }
        guard let b = Browser.shared else { pendingURLs += handled; return }
        b.open(urls: handled, external: true)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        // bringForward's own reopen event: the window it is bringing back may still be deminiaturizing.
        if !flag, Date() < AppDelegate.selfOpenUntil { return false }
        if !flag, let b = Browser.shared { if b.windows.isEmpty { b.reopenLastWindow() } else { b.windows.last?.showWindow(nil) } }
        return true
    }

    private static var selfOpenUntil = Date.distantPast

    /// Brings angl forward for a click another process received: the Picture in Picture window
    /// belongs to PIPAgent, so the frontmost app keeps activation and NSApp.activate() is ignored.
    /// LaunchServices activates angl as `open -a angl` does; with another profile's angl running it
    /// can't tell the two apart, so that case falls back to the forced activation macOS 14 deprecated.
    static func bringForward() {
        guard !NSApp.isActive else { return }
        NSApp.activate()
        let me = NSRunningApplication.current
        let instances = NSRunningApplication.runningApplications(withBundleIdentifier: me.bundleIdentifier ?? "")
        guard instances == [me] else {
            (NSApp as LegacyActivation).activate(ignoringOtherApps: true)
            return
        }
        let cfg = NSWorkspace.OpenConfiguration()
        cfg.activates = true
        cfg.addsToRecentItems = false
        cfg.promptsUserIfNeeded = false
        selfOpenUntil = Date().addingTimeInterval(2)
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: cfg)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        let m = NSMenu()
        m.addItem(ClosureMenuItem("New Window") { Browser.shared?.newWindow() })
        return m
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let b = Browser.shared else { return .terminateNow }
        let downloads = b.downloads.active
        if !downloads.isEmpty {
            let alert = NSAlert()
            alert.messageText = downloads.count == 1 ? "Quit and stop downloading \(downloads[0].filename)?"
                : "Quit and stop \(downloads.count) downloads?"
            alert.informativeText = "What has arrived so far stays in the downloads folder, incomplete."
            alert.addButton(withTitle: "Quit")
            alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else { return .terminateCancel }
        }
        b.willTerminate()
        let wipe = b.workspaces.containers.filter(\.clearOnQuit)
        let privacy = b.settings.privacy
        let forget = privacy.forgetOnQuit ? b.workspaces.containers.filter { !$0.clearOnQuit } : []
        guard !wipe.isEmpty || !forget.isEmpty else { return .terminateNow }
        Task { @MainActor in
            for c in wipe { await b.web.clearData(of: c) }
            for c in forget { await b.web.forgetSites(in: c, keeping: privacy.keepSignedIn) }
            NSApp.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}

/// NSApplication.activate(ignoringOtherApps:) through a protocol, so the deprecated call doesn't warn.
@MainActor private protocol LegacyActivation { func activate(ignoringOtherApps: Bool) }
extension NSApplication: LegacyActivation {}
