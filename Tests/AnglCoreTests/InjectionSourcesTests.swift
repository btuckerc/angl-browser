import AnglCore
import Foundation
import XCTest

final class InjectionSourcesTests: XCTestCase {
    private let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()
    private let resources = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private var inject: URL { resources.appendingPathComponent("web/inject") }

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: inject, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: resources)
    }

    func testPackedScriptsMatchCheckoutAndRemainCached() throws {
        var bundled = InjectionSources(resources: resources)
        var checkout = InjectionSources(resources: root.appendingPathComponent("Resources"))
        for name in ["adguard-scriptlets.js", "darkreader.js"] {
            let path = inject.appendingPathComponent(name + ".blood")
            try FileManager.default.copyItem(at: root.appendingPathComponent("packaging/inject/" + name + ".blood"), to: path)
            let expected = try Data(contentsOf: root.appendingPathComponent("Resources/web/inject/" + name))
            XCTAssertTrue(checkout.source(name).utf8.elementsEqual(expected))
            let script = bundled.source(name)
            XCTAssertTrue(script.utf8.elementsEqual(expected))
            try FileManager.default.removeItem(at: path)
            XCTAssertTrue(bundled.source(name).utf8.elementsEqual(expected))
            if name == "adguard-scriptlets.js" {
                let subset = ScriptletLibrary(script).source(for: ["set-constant"])
                XCTAssertTrue(subset.contains("set-constant"))
                XCTAssertLessThan(subset.utf8.count, expected.count)
            }
        }
    }

    func testDamagedStreamsAndFallback() throws {
        let name = "darkreader.js"
        let path = inject.appendingPathComponent(name + ".blood")
        let data = try Data(contentsOf: root.appendingPathComponent("packaging/inject/darkreader.js.blood"))
        var checksum = data
        checksum[checksum.count - 1] ^= 1
        var wrongLength = data
        wrongLength[0] ^= 1
        for bad in [Data(), data.prefix(3), data.dropLast(), checksum, wrongLength,
                    Data([255, 255, 255, 255]) + data, data + [0], Data(count: 1_048_577)] {
            try bad.write(to: path)
            var sources = InjectionSources(resources: resources)
            XCTAssertEqual(sources.source(name), "")
        }
        try Data("fallback".utf8).write(to: inject.appendingPathComponent(name))
        try data.write(to: inject.appendingPathComponent("dark.js.blood"))
        var sources = InjectionSources(resources: resources)
        XCTAssertEqual(sources.source(name), "fallback")
        XCTAssertEqual(sources.source("dark.js"), "")
    }
}
