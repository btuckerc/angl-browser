# angl on Windows, iPhone and iPad

The [Windows guide](../Windows/README.md) covers installation, keyboard shortcuts and rebuilding. The [iPhone and iPad guide](../iOS/README.md) covers touch gestures, keyboard controls and TestFlight builds. Both ports use the repository name **angl** and the version in [VERSION](../VERSION).

## What each port does

Both have an address and command palette, tree tabs, bookmarks, history, reopening closed tabs, private browsing, per-site controls and Spaces that can share or isolate website data. Restoring a normal session loads the selected page first. Neither port depends on the Mac running.

| | Windows | iPhone and iPad |
| --- | --- | --- |
| Platform tested | Windows 11 x64 | iOS and iPadOS simulators |
| Native UI | C++20 and Win32 | Swift 6 and UIKit |
| Web engine | Chromium via Evergreen WebView2 | WebKit via WKWebView |
| Build | MSVC with /O2 and link-time optimization | Swift with -O and whole-module optimization |
| Website data | One WebView2 environment, profiles per container, InPrivate for private tabs | Named WebKit stores per container and an ephemeral store for Private |
| Session and library | Windows SQLite | The Mac's AnglCore models, JSON and SQLite |
| Browser defaults | The optional installer registers an HTTP and HTTPS candidate in Windows Settings | The beta has no default-browser entitlement |

A Space isolates website storage when created with a separate container. Regular Spaces share native browsing history and bookmarks. Private browsing leaves downloads or shares you choose to keep. A browser session restores addresses and relationships. Save work before relying on restoration of a form or a tab's back stack. There is no cross-platform data sync.

Both applications ship the same [short host list](../Shared/hosts.txt). This is a limited filter for selected web resources. The desktop subscription conversion pipeline, advanced scriptlets, password vault integrations, split view and snapshots are outside these initial ports.

## Using the beta

The Windows installer and portable ZIP contain the same unsigned x64 program. The portable copy runs from an extracted folder. The installer adds a Start menu entry and makes angl available in Default apps. The iOS beta installs through TestFlight on iOS and iPadOS 18 or later.

Keep these beta limitations in mind.

- Windows history can show an **On entry** label from an earlier visit to a page whose URL you later revisited and deleted. The deleted URL disappears, but another history entry can retain that earlier title. **Clear History** removes the full history.
- iPhone and iPad support one download at a time. To finish or cancel it, open the browser menu in the Space where the transfer began.
- On iPhone or iPad, cancelling a download can dismiss a preview drawn solely as a background image in an otherwise empty popup. The original tab remains open.

## How the choices were made

An engine controls page parsing, JavaScript, layout, painting and most page memory. The host creates views, handles input, manages state and draws controls. Each port keeps browser controls native and delegates page execution to the engine. This lets us measure the two costs separately.

### Windows

The leading alternatives were WebView2 and the [Chromium Embedded Framework](https://chromiumembedded.github.io/cef/general_usage). Both use Chromium. WebView2 has a shared system runtime, COM interfaces for Win32 and [separate profiles in one data folder](https://learn.microsoft.com/en-us/microsoft-edge/webview2/concepts/multi-profile-support). Its [Evergreen distribution](https://learn.microsoft.com/en-us/microsoft-edge/webview2/concepts/distribution) receives engine updates separately from the browser. CEF can provide more control over engine builds and patch timing, with the cost of maintaining and distributing the runtime. A comparison against cefclient is a test of the two hosts and their browser configurations. It cannot establish the performance of every possible CEF browser.

We also checked three other embedding paths. Mozilla documents [GeckoView](https://mozilla.github.io/geckoview/) for Android. A Windows Firefox integration would need a different host and an update path. [WebKit on Windows](https://docs.webkit.org/Ports/WindowsPort.html) has a buildable Cairo port and a MiniBrowser test application. Shipping it would give angl responsibility for distributing and updating another engine. [Servo 0.9.0](https://servo.org/blog/2026/12/11/servo-0.9.0-release/) still requires experimental web-platform features to load Google Docs. These were compatibility and distribution decisions. We did not time those three engines.

The Windows app uses one environment, shares each container's storage between its tabs, and starts a renderer on demand. The first container uses the default profile inside angl's own data folder. This does not open the user's Edge profile. Inactive tabs can request a lower memory target. These choices follow [Microsoft's WebView2 performance guidance](https://learn.microsoft.com/en-us/microsoft-edge/webview2/concepts/performance). The [Winbox comparison](../Benchmarks/Windows/README.md) measures startup, navigation, page work and private commit separately.

WebView2 is an embedded browser. Some services restrict embedded sign-in, including [Google OAuth flows](https://learn.microsoft.com/en-us/microsoft-edge/webview2/concepts/browser-features#google-authentication). Availability of a website in Edge or Chrome does not guarantee the same sign-in or payment flow inside angl. The app uses standard runtime identification.

### iPhone and iPad

[App Review guideline 2.5.6](https://developer.apple.com/app-store/review/guidelines/#software-requirements) requires WebKit for general web browsing unless Apple grants an alternative engine entitlement. Apple publishes separate programs for the [European Union](https://developer.apple.com/support/alternative-browser-engines/) and [Japan](https://developer.apple.com/support/alternative-browser-engines-jp/). A single generally distributable TestFlight build for both iPhone and iPad uses the public WKWebView framework and WebKit JavaScript. This is a distribution constraint. There is no claim that WebKit wins every engine benchmark. The [default browser capability](https://developer.apple.com/documentation/Xcode/preparing-your-app-to-be-the-default-browser) is separate.

The iOS app compiles the existing Swift tab, search, settings, bookmarks and history models directly. UIKit manages the adaptive sidebar and toolbars. WebKit compiles resource filters once per list revision and keeps page content separate from browser commands. Inactive views can be evicted while their tab metadata stays in the tree. The [iOS comparison](../Benchmarks/iOS/README.md) tests angl against a plain WKWebView on the same simulator.

### Language

Windows uses the SDK's native C++ interface and iOS uses Swift for both UIKit and the shared models. A [small Objective-C header](../iOS/Support/DocumentLocation.h) calls public WebKit methods for two fixed document checks. This keeps the app compatible with the iOS 18.5 simulator, where the equivalent Swift overload required an unavailable library.

Two experiments keep the engine constant and change the language used for the native controls. See [C++ and Rust on Winbox](../Benchmarks/WindowsLanguage/README.md) and [Swift and Objective-C on iOS](../Benchmarks/iOSLanguage/README.md). Rewriting a host function in C or assembly does not replace the JavaScript compiler or renderer inside the chosen system engines. Hosting the UI in Go or Python would require integrating a language runtime with the platform APIs. No full-browser speed ranking of those languages was performed.

The relevant decision is whether changing the host reduces time the user waits or memory the machine consumes. The measurements use the same page work, document the device and runtime and separate launch, tab switching and page work. They do not predict performance on every site, hardware configuration or OS release.

See the [experiment guide](../Benchmarks/README.md) for the raw observations, validation commands and offline comparison chart.
