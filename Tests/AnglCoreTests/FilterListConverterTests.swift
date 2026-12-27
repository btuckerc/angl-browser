import Foundation
import XCTest
import FilterEngine
@testable import AnglCore

final class FilterListConverterTests: XCTestCase {
    func testNetworkBlockAndExceptionAreConvertedBySafariConverter() throws {
        let output = FilterListConverter.convert(["||ads.example^", "@@||ads.example/allowed^"])
        let chunks = try XCTUnwrap(output.chunks.first)
        let rules = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(chunks.utf8)) as? [[String: Any]])
        XCTAssertTrue(rules.contains { ($0["action"] as? [String: String])?["type"] == "block" })
        XCTAssertTrue(rules.contains { ($0["action"] as? [String: String])?["type"] == "ignore-previous-rules" })
    }

    func testEmptyConversionProducesValidNonemptyRuleList() throws {
        let output = FilterListConverter.convert([""])
        XCTAssertEqual(output.chunks.count, 1)
        XCTAssertEqual(output.ruleCount, 1)
        let rules = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(try XCTUnwrap(output.chunks.first).utf8)) as? [[String: Any]])
        XCTAssertEqual(rules.count, 1)
        XCTAssertEqual((rules[0]["action"] as? [String: String])?["type"], "ignore-previous-rules")
    }

    func testChunksPackConvertedRulesAndRepeatGlobalExceptions() throws {
        let rules = (0..<5).map { "||ad\($0).example^" } + ["@@||allowed.example^"]
        let output = FilterListConverter.convert([rules.joined(separator: "\n")], maxRulesPerList: 3)
        XCTAssertEqual(output.chunks.count, 3)
        XCTAssertEqual(output.ruleCount, 8)
        for (chunk, count) in zip(output.chunks, output.counts) {
            let decoded = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(chunk.utf8)) as? [[String: Any]])
            XCTAssertEqual(decoded.count, count)
            XCTAssertLessThanOrEqual(decoded.count, 3)
            XCTAssertTrue(decoded.contains { ($0["action"] as? [String: String])?["type"] == "ignore-previous-rules" })
        }
    }

    /// What WebKit would do: the type of each rule in order, by its trigger's domains or filter.
    private func order(_ chunk: String) throws -> [String] {
        let rules = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(chunk.utf8)) as? [[String: Any]])
        return try rules.map { try XCTUnwrap(($0["action"] as? [String: Any])?["type"] as? String) }
    }

    func testAnExceptionFromHidingLeavesNetworkBlockingOn() throws {
        let rules = ["example.org##.ad", "||ads.example^", "||tracker.example^$important", "@@||example.org^$elemhide", "@@||ads.example/fine|"]
        let whole = FilterListConverter.convert([rules.joined(separator: "\n")])
        XCTAssertEqual(try order(try XCTUnwrap(whole.chunks.first)),
                       ["css-display-none", "ignore-previous-rules", "block", "ignore-previous-rules", "block"])
        // Split over several lists, too.
        let parts = FilterListConverter.convert([rules.joined(separator: "\n")], maxRulesPerList: 3)
        XCTAssertEqual(try parts.chunks.map(order), [
            ["css-display-none", "ignore-previous-rules", "ignore-previous-rules"],
            ["ignore-previous-rules", "block", "ignore-previous-rules"],
            ["ignore-previous-rules", "ignore-previous-rules", "block"],
        ])
    }

    func testMoreExceptionsThanFitStillEnd() throws {
        let rules = (0..<200).map { "||ad\($0).example^" } + (0..<5).map { "@@||fine\($0).example^" }
        XCTAssertEqual(FilterListConverter.convert([rules.joined(separator: "\n")], maxRulesPerList: 3).chunks.count, 1)
    }

    func testBadfilterReachesRulesOfOtherLists() throws {
        let output = FilterListConverter.convert(["||a.example^\n||b.example^\n||c.example^", "||a.example^$badfilter"], maxRulesPerList: 1)
        XCTAssertFalse(output.chunks.joined().contains("a\\\\.example"))
        XCTAssertTrue(output.chunks.joined().contains("b\\\\.example"))
    }

    func testScriptletArgumentsKeepTheirBackslashes() throws {
        let call = try XCTUnwrap(FilterListConverter.scriptletInvocation(#"//scriptlet("prevent-setTimeout", "/\$\('.*show/", 'it\'s, "a"', '')"#))
        XCTAssertEqual(call.name, "prevent-setTimeout")
        XCTAssertEqual(call.arguments, [#"/\$\('.*show/"#, #"it's, "a""#, ""])
        for bad in ["//scriptlet()", "//scriptlet('a", "//scriptlet('a'", "alert(1)", "//scriptlet('a\\')"] {
            XCTAssertNil(FilterListConverter.scriptletInvocation(bad), bad)
        }
    }

    func testScriptletBecomesDomainIndexedAdvancedEntry() throws {
        let output = FilterListConverter.convert(["youtube.com#%#//scriptlet('json-prune', 'adPlacements')"])
        XCTAssertEqual(output.advancedRuleCount, 1)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = directory.appendingPathComponent("rules")
        let index = directory.appendingPathComponent("index")
        let lines = output.advancedRulesText.split(whereSeparator: \.isNewline).map(String.init)
        let storage = try FilterRuleStorage(from: lines, for: .safari26, fileURL: source)
        try FilterEngine(storage: storage).write(to: index)

        let matching = try FilterListConverter.advancedEntries(for: URL(string: "https://www.youtube.com/watch?v=x")!, storageURL: source, indexURL: index)
        let unrelated = try FilterListConverter.advancedEntries(for: URL(string: "https://example.org/")!, storageURL: source, indexURL: index)
        XCTAssertEqual(matching, [.init(kind: .scriptlet, content: "//scriptlet('json-prune', 'adPlacements')")])
        let invocation = try XCTUnwrap(FilterListConverter.scriptletInvocation(matching[0].content))
        XCTAssertEqual(invocation.name, "json-prune")
        XCTAssertEqual(invocation.arguments, ["adPlacements"])
        XCTAssertTrue(unrelated.isEmpty)
    }

    func testOnlyOldUnfinishedListsAreRemoved() throws {
        let files = FileManager.default, dir = files.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try files.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: dir) }
        let old = ["ContentRuleList07SkTR", "ContentRuleList-angl-7cb48a5c0e58", "ContentRuleList-fonts", "ContentRuleList-com.apple.WebPrivacy", "notes"]
        for name in old + ["ContentRuleListNewOne"] { try Data("x".utf8).write(to: dir.appendingPathComponent(name)) }
        for name in old { try files.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -200_000)], ofItemAtPath: dir.appendingPathComponent(name).path) }
        FilterListConverter.removeUnfinishedLists(in: dir, before: Date(timeIntervalSinceNow: -86400))
        XCTAssertEqual(Set(try files.contentsOfDirectory(atPath: dir.path)), Set(old.dropFirst() + ["ContentRuleListNewOne"]))
        FilterListConverter.removeUnfinishedLists(in: dir.appendingPathComponent("missing"), before: Date())
    }

    func testChunksReadBackCompressedAndPlain() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let rules = String(repeating: #"[{"trigger":{"url-filter":"ü"}}]"#, count: 500)
        try Data(rules.utf8).write(to: dir.appendingPathComponent("a.json"))
        try (Data(rules.utf8) as NSData).compressed(using: .lzfse).write(to: dir.appendingPathComponent("b.json.lzfse"))
        for file in ["a.json", "b.json.lzfse"] {
            XCTAssertEqual(try FilterListManifest.encodedRules(of: .init(id: "x", file: file, rules: 1), in: dir), rules)
        }
        XCTAssertThrowsError(try FilterListManifest.encodedRules(of: .init(id: "x", file: "c.json", rules: 1), in: dir))
    }

    func testRuleListIdentifierHashesContentDeterministically() {
        let a = FilterListConverter.ruleListIdentifier(prefix: "angl-fonts", encoded: FilterListConverter.fontBlockList())
        let b = FilterListConverter.ruleListIdentifier(prefix: "angl-fonts", encoded: FilterListConverter.fontBlockList())
        let c = FilterListConverter.ruleListIdentifier(prefix: "angl-fonts", encoded: "[]")
        XCTAssertEqual(a, b)
        XCTAssertNotEqual(a, c)
        XCTAssertTrue(a.hasPrefix("angl-fonts-"))
        XCTAssertEqual(a.count, "angl-fonts-".count + 12)
    }
}
