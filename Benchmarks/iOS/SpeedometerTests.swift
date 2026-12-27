#if targetEnvironment(simulator) && !DEBUG
import UIKit
import WebKit
import XCTest
@testable import Angl

// The launcher adds this file only to a disposable copy of the test target.
// Neither the benchmark scripts nor a JavaScript bridge ship in the app.
final class SpeedometerTests: XCTestCase {
    @MainActor
    func testPairedRuns() async throws {
        try await runPairedChecks()
    }

    @MainActor
    private func runPairedChecks() async throws {
        let fixture = try BrowserFixture(test: self)
        defer { fixture.finish() }
        let browser = fixture.browser
        browser.hideSidebar = true
        browser.view.setNeedsLayout()
        browser.view.layoutIfNeeded()
        let initial = speedometerRoot.appending(path: "index.html")
        let first = try await fixture.load(initial, title: "Speedometer 3.1")
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = first.configuration.websiteDataStore
        let reference = WKWebView(frame: first.convert(first.bounds, to: fixture.window), configuration: configuration)
        reference.scrollView.contentInsetAdjustmentBehavior = .never
        defer { reference.removeFromSuperview() }
        var dimensions: [Int]?
        var serial = 0
        for round in 1...speedometerRounds {
            let sequence = round.isMultiple(of: 2) ? [reference, first] : [first, reference]
            for view in sequence {
                serial += 1
                let url = initial.appending(queryItems: [URLQueryItem(name: "trial", value: String(serial))])
                let bare = view === reference
                if bare {
                    fixture.window.addSubview(view)
                    view.load(URLRequest(url: url))
                } else {
                    reference.removeFromSuperview()
                    browser.navigate(url)
                }
                try await waitUntil { !view.isLoading && view.url == url && view.title == "Speedometer 3.1" }
                try await Task.sleep(for: .seconds(1))
                _ = try await view.evaluateJavaScript(Self.run)
                let deadline = ContinuousClock.now + .seconds(310)
                // Speedometer updates document.title after navigating to its
                // summary. Read its completed data independently of that event.
                var outcome: [String: Any]?
                while outcome == nil {
                    if ContinuousClock.now >= deadline { throw URLError(.timedOut) }
                    try await Task.sleep(for: .seconds(2))
                    outcome = try await view.evaluateJavaScript("window.anglResult || null") as? [String: Any]
                }
                let result = try XCTUnwrap(outcome)
                if let error = result["error"] as? String {
                    XCTFail(error)
                    return
                }
                let scores = try XCTUnwrap(result["scores"] as? [Double])
                let size = try XCTUnwrap(result["size"] as? [Int])
                XCTAssertEqual(scores.count, 10)
                XCTAssertTrue(scores.allSatisfy { $0.isFinite && $0 > 0 })
                XCTAssertEqual(result["suites"] as? Int, 20)
                XCTAssertEqual(size.count, 3)
                if let dimensions { XCTAssertEqual(size, dimensions) }
                dimensions = size
                var row = result
                row["host"] = bare ? "WKWebView" : "angl"
                row["round"] = round
                let data = try JSONSerialization.data(withJSONObject: row, options: .sortedKeys)
                print("ANGL_SPEEDOMETER " + String(decoding: data, as: UTF8.self))
            }
        }
    }

    private static let run = """
    void new Promise((resolve, reject) => {
        const size = [innerWidth, innerHeight, devicePixelRatio];
        if (document.hidden || innerWidth < 850 || innerHeight < 650)
            return reject(new Error("Unexpected viewport or visibility " + size));
        const client = window.benchmarkClient;
        const finish = client.didFinishLastIteration.bind(client);
        const abort = () => reject(new Error("Benchmark interrupted"));
        const timeout = setTimeout(() => reject(new Error("Benchmark timed out")), 300000);
        document.addEventListener("visibilitychange", abort);
        window.addEventListener("resize", abort);
        client.handleError = error => reject(new Error(String(error)));
        client.didFinishLastIteration = metrics => {
            clearTimeout(timeout);
            finish(metrics);
            resolve({ size, suites: client.suitesCount, userAgent: navigator.userAgent,
                scores: client._measuredValuesList.map(item => item.score),
                displayed: document.getElementById("result-number").textContent });
        };
        client.start();
    }).catch(error => ({ error: String(error) })).then(result => {
        window.anglResult = result;
    });
    """
}
#endif
