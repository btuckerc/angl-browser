#if targetEnvironment(simulator) && !DEBUG
import UIKit
import WebKit
import XCTest
@testable import Angl

/// Run with scripts/build.sh performance SIMULATOR-ID. The app is optimized with
/// test visibility enabled. The archive never includes this benchmark or its server.
final class BrowserPerformanceTests: XCTestCase {
    @MainActor
    func testLocalWorkload() async throws {
        let server = try LoopbackServer()
        defer { server.stop() }
        let url = try await server.start().appending(path: "perf")
        let fixture = try BrowserFixture(test: self)
        defer { fixture.finish() }
        let browser = fixture.browser
        let first = try await fixture.load(url, title: "Rendered")
        XCTAssertTrue(ContentBlocker.shared.isAvailable)

        // Same engine, store, origin and viewport, without angl's delegate or
        // content filters. Alternate order to spread out simulator scheduling noise.
        let config = WKWebViewConfiguration()
        config.websiteDataStore = first.configuration.websiteDataStore
        let reference = WKWebView(frame: first.convert(first.bounds, to: fixture.window), configuration: config)
        reference.scrollView.contentInsetAdjustmentBehavior = .never
        var values: [String: [Double]] = [:]
        var serial = 0
        for round in 0...12 {
            let sequence = round.isMultiple(of: 2) ? [first, reference] : [reference, first]
            for view in sequence {
                serial += 1
                let trial = url.appending(queryItems: [URLQueryItem(name: "round", value: String(serial))])
                let bare = view === reference
                if bare { fixture.window.addSubview(view) }
                else { reference.removeFromSuperview() }
                if bare { view.load(URLRequest(url: trial)) }
                else { browser.navigate(trial) }
                try await waitUntil { !view.isLoading && view.url == trial && view.title == "Rendered" }
                let raw = try await view.evaluateJavaScript("window.result")
                let result = try XCTUnwrap(raw as? [Double])
                XCTAssertEqual(result.count, 4)
                XCTAssertEqual(result.last, 600)
                guard round != 0 else { continue }
                let name = bare ? "reference" : "angl"
                values[name + ".renderMs", default: []].append(result[0])
                values[name + ".mutationMs", default: []].append(result[1])
            }
        }
        reference.removeFromSuperview()
        // Measure the synchronous cost of selecting an already live tab.
        let a = browser.model.current
        browser.openTab(url: url)
        let b = browser.model.current
        try await waitUntil { browser.currentPage?.webView.title == "Rendered" }
        for _ in 0..<28 { browser.model.newTab(url: url) }
        for step in 0..<42 {
            let start = ContinuousClock.now
            browser.model.select(step.isMultiple(of: 2) ? a : b)
            browser.showCurrent()
            let elapsed = start.duration(to: .now).components
            if step >= 2 {
                values["angl.switch30Ms", default: []].append(
                    Double(elapsed.seconds) * 1000 + Double(elapsed.attoseconds) / 1e15)
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(browser.model.tree.allTabs.count, 30)
        let data = try JSONSerialization.data(withJSONObject: values, options: [.sortedKeys])
        print("ANGL_METRICS " + String(decoding: data, as: UTF8.self))
    }
}
#endif
