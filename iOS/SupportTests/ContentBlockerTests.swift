import WebKit
import XCTest
@testable import Angl

final class ContentBlockerTests: XCTestCase {
    func testMatchingOnlyHostAndSubdomains() throws {
        let json = try ContentBlocker.encode("doubleclick.net\r\n")
        let rules = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [[String: Any]])
        let trigger = try XCTUnwrap(rules.first?["trigger"] as? [String: Any])
        let pattern = try XCTUnwrap(trigger["url-filter"] as? String)
        let types = try XCTUnwrap(trigger["resource-type"] as? [String])
        XCTAssertFalse(types.contains("document"))
        XCTAssertTrue(types.contains("script"))
        for url in ["https://doubleclick.net/", "http://ad.doubleclick.net:8080/x",
                    "https://a.b.doubleclick.net./index.js"] {
            XCTAssertNotNil(url.range(of: pattern, options: .regularExpression), url)
        }
        for url in ["https://notdoubleclick.net/", "https://doubleclick.net.example/",
                    "https://example.com/?ads.doubleclick.net/", "https://doubleclick.net@other.org/",
                    "https://example.com/ad.doubleclick.net/", "https://doubleclickxnet/"] {
            XCTAssertNil(url.range(of: pattern, options: .regularExpression), url)
        }
        for bad in ["", ".*", "host", ".host", "a..b", "a/b.c", "a.com\n*"] {
            XCTAssertThrowsError(try ContentBlocker.encode(bad))
        }
    }

    @MainActor
    func testRealWebKitCompilesBundleAndRestoresCache() async {
        let blocker = ContentBlocker()
        let other = Task { await blocker.prepare() }
        await blocker.prepare()
        await other.value
        XCTAssertTrue(blocker.isAvailable)
        let controller = WKUserContentController()
        for enabled in [true, true, false, false, true] {
            blocker.apply(to: controller, enabled: enabled)
        }
        let next = ContentBlocker()
        await next.prepare()
        XCTAssertTrue(next.isAvailable)
    }
}
