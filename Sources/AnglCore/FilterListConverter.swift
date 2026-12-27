import ContentBlockerConverter
import CryptoKit
import FilterEngine
import Foundation

/// Converts filter subscriptions using AdGuard's Safari converter.
public enum FilterListConverter {
    public static let maxRulesPerList = 150_000

    public struct Output: Sendable {
        public var chunks: [String]
        /// Rules in each of the chunks.
        public var counts: [Int]
        public var ruleCount: Int { counts.reduce(0, +) }
        public var skipped: Int
        public var advancedRulesText: String
        public var advancedRuleCount: Int
    }

    public static func convert(_ texts: [String]) -> Output {
        convert(texts, maxRulesPerList: maxRulesPerList)
    }

    static func convert(_ texts: [String], maxRulesPerList cap: Int) -> Output {
        let lines = texts.flatMap { $0.split(whereSeparator: \.isNewline).map(String.init) }
        let converter = ContentBlockerConverter()
        func convert(_ rules: [String], advanced: Bool) -> ConversionResult {
            converter.convertArray(rules: rules, safariVersion: .safari26, advancedBlocking: advanced, maxJsonSizeBytes: nil, progress: nil)
        }
        func fits(_ result: ConversionResult) -> Bool { result.discardedSafariRules == 0 && result.safariRulesCount <= cap }
        let all = convert(lines, advanced: true)
        var results = [all]
        if !fits(all) {
            // An exception cancels only what stands before it in the same list, and the converter puts each where
            // it cancels what it should: one from element hiding stands before the network rules. So
            // a list is never taken apart; each part of the rules becomes one of its own, with all exceptions.
            let exceptions = lines.filter(isException)
            // Sized so that the parts mostly fit at once, as each try costs a conversion.
            let repeated = convert(exceptions, advanced: false).safariRulesCount
            let ordinary = lines.filter { !isException($0) }
            func split(_ rules: ArraySlice<String>) {
                let result = convert(rules + exceptions, advanced: false)
                if fits(result) || rules.count < 2 { results.append(result); return }
                let middle = rules.startIndex + rules.count / 2
                split(rules[..<middle])
                split(rules[middle...])
            }
            // With no room beside the exceptions no part would ever fit: then keep what the converter kept.
            if repeated < cap, !ordinary.isEmpty {
                results = []
                let total = all.safariRulesCount + all.discardedSafariRules - repeated
                let parts = min(ordinary.count, max(2, (total + cap - repeated - 1) / (cap - repeated)))
                for part in 0..<parts { split(ordinary[(ordinary.count * part / parts)..<(ordinary.count * (part + 1) / parts)]) }
            }
        }
        return Output(
            chunks: results.map(\.safariRulesJSON),
            counts: results.map { max(1, $0.safariRulesCount) },
            skipped: all.errorsCount + results.reduce(0) { $0 + $1.discardedSafariRules },
            advancedRulesText: all.advancedRulesText ?? "",
            advancedRuleCount: all.advancedRulesCount
        )
    }

    /// Whether a rule only takes away from others, and so has to stand in every list.
    private static func isException(_ line: String) -> Bool {
        line.drop(while: \.isWhitespace).hasPrefix("@@") || line.contains("#@") || line.contains("badfilter")
    }

    /// Returns the indexed, URL-specific set of advanced cosmetic/scriptlet rules.
    public static func advancedEntries(for url: URL, storageURL: URL, indexURL: URL) throws -> [AdvancedEntry] {
        try AdvancedRuleLookup(storageURL: storageURL, indexURL: indexURL).entries(for: url)
    }

    public struct AdvancedEntry: Codable, Equatable, Sendable {
        public enum Kind: String, Codable, Sendable { case scriptlet, extendedCSS, cssInject }
        public var kind: Kind
        public var content: String
    }

    public struct ScriptletInvocation: Sendable {
        public var name: String
        public var arguments: [String]
    }

    public static func scriptletInvocation(_ content: String) -> ScriptletInvocation? {
        guard content.last == ")", let (name, arguments) = try? ScriptletParser.parse(cosmeticRuleContent: content) else { return nil }
        return ScriptletInvocation(name: name, arguments: arguments)
    }

    /// Content-hashed WebKit rule-list identifier (`<prefix>-<sha12>`), matching chunk IDs so
    /// rule updates compile once and old versions are pruned automatically.
    public static func ruleListIdentifier(prefix: String, encoded: String) -> String {
        let digest = SHA256.hash(data: Data(encoded.utf8)).prefix(6).map { String(format: "%02x", $0) }.joined()
        return "\(prefix)-\(digest)"
    }

    /// WebKit writes a list it compiles as `ContentRuleList` and six random characters, and names it at the end.
    /// What an interrupted compile leaves behind (some 90 MB) it never removes, nor lists among its identifiers.
    public static func removeUnfinishedLists(in dir: URL, before: Date) {
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey])) ?? []
        for file in files where file.lastPathComponent.wholeMatch(of: /ContentRuleList[A-Za-z0-9]{6}/) != nil {
            guard let values = try? file.resourceValues(forKeys: [.contentModificationDateKey, .isRegularFileKey]), values.isRegularFile == true,
                  let changed = values.contentModificationDate, changed < before else { continue }
            try? FileManager.default.removeItem(at: file)
        }
    }

    public static func fontBlockList() -> String {
        "[{\"action\":{\"type\":\"block\"},\"trigger\":{\"url-filter\":\".*\",\"resource-type\":[\"font\"]}}]"
    }

    /// Uploader thumbnails on YouTube's own pages, for youtube-frames.js: WebKit starts fetching
    /// an img's first src before the script can swap it for a video still. Only the resized card
    /// images (`?sqp=`) loaded by the top frame are blocked (the script runs there). The script
    /// marks the originals it puts back, in imgs and inline CSS backgrounds (the masthead ad's
    /// player poster), with `angl-original`.
    public static func youtubeThumbnailBlockList() -> String {
        let hosts = ["youtube.com", "www.youtube.com", "m.youtube.com"]
        var rules: [[String: Any]] = ["hq720", "maxresdefault", "sddefault", "hqdefault", "mqdefault"].map { name in
            ["trigger": ["url-filter": "^https?://i[0-9]?\\.ytimg\\.com/vi(_webp)?/[^/]+/\(name)(_custom_[0-9]+)?\\.[a-z]+\\?sqp=",
                         "resource-type": ["image"], "if-domain": hosts, "load-context": ["top-frame"]],
             "action": ["type": "block"]]
        }
        rules.append(["trigger": ["url-filter": "[?&]angl-original", "resource-type": ["image"]],
                      "action": ["type": "ignore-previous-rules"]])
        let data = try! JSONSerialization.data(withJSONObject: rules, options: [.sortedKeys])
        return String(decoding: data, as: UTF8.self)
    }
}

/// Runtime reader for the prebuilt SafariConverterLib advanced-rule index.
public final class AdvancedRuleLookup {
    private let storage: FilterRuleStorage
    private let engine: FilterEngine

    public init(storageURL: URL, indexURL: URL) throws {
        storage = try FilterRuleStorage(fileURL: storageURL)
        engine = try FilterEngine(storage: storage, indexFileURL: indexURL)
    }

    public func entries(for url: URL) -> [FilterListConverter.AdvancedEntry] {
        engine.findAll(for: Request(url: url)).compactMap { rule in
            guard let content = rule.cosmeticContent else { return nil }
            if rule.action.contains(.scriptlet) {
                return FilterListConverter.AdvancedEntry(kind: .scriptlet, content: content)
            }
            if rule.action.contains(.extendedCSS) {
                return FilterListConverter.AdvancedEntry(kind: .extendedCSS, content: content)
            }
            if rule.action.contains(.cssInject) {
                return FilterListConverter.AdvancedEntry(kind: .cssInject, content: content)
            }
            return nil
        }
    }
}

/// Artifacts generated from filter subscriptions.
public struct FilterListManifest: Codable, Sendable {
    public struct Chunk: Codable, Sendable {
        public var id: String
        public var file: String
        public var rules: Int
    }

    public var generated: Date
    public var skipped: Int
    public var chunks: [Chunk]
    public var advancedRules: Int
    public var conversionSeconds: Double
    /// The rules as text, no longer kept; older builds expect the name.
    public var advancedRulesFile: String
    public var advancedStorageFile: String
    public var advancedIndexFile: String
    /// URLs of the enabled lists this was built from, in order (nil: built before this was recorded).
    public var sources: [String]?
    /// Names of enabled lists whose download failed; the build used the rest.
    public var failed: [String]?

    /// A chunk's rules as WebKit compiles them. Builds from before compression have plain JSON.
    public static func encodedRules(of chunk: Chunk, in dir: URL) throws -> String {
        let data = try Data(contentsOf: dir.appendingPathComponent(chunk.file))
        guard chunk.file.hasSuffix(".lzfse") else { return String(decoding: data, as: UTF8.self) }
        return String(decoding: try (data as NSData).decompressed(using: .lzfse) as Data, as: UTF8.self)
    }

    /// What a manifest for these settings must have been built from.
    public static func sources(for lists: [FilterList]) -> [String] { lists.filter(\.enabled).map(\.url) }

    /// A download that can be a list: not empty, and not a web page (a Wi-Fi sign-in, a parked domain).
    static func isList(_ text: String) -> Bool {
        text.first { !$0.isWhitespace && $0 != "\u{feff}" }.map { $0 != "<" } ?? false
    }

    /// `bundled`: the build that came with the app, in use until there is one in `dir`.
    public static func build(lists: [FilterList], into dir: URL, bundled: URL? = nil) async throws -> FilterListManifest {
        let enabled = lists.filter(\.enabled)
        var downloaded: [(Int, String)] = []
        await withTaskGroup(of: (Int, String?).self) { group in
            for (index, list) in enabled.enumerated() {
                group.addTask {
                    guard let url = URL(string: list.url) else { return (index, nil) }
                    do {
                        let (data, response) = try await URLSession.shared.data(for: URLRequest(url: url, timeoutInterval: 30))
                        guard (response as? HTTPURLResponse).map({ (200..<300).contains($0.statusCode) }) == true,
                              let text = String(data: data, encoding: .utf8), isList(text) else { return (index, nil) }
                        return (index, text)
                    } catch { return (index, nil) }
                }
            }
            for await (index, text) in group { if let text { downloaded.append((index, text)) } }
        }
        guard !downloaded.isEmpty else { throw BuildError.allListsFailed }
        let failed = enabled.indices.filter { i in !downloaded.contains { $0.0 == i } }.map { enabled[$0].name }
        // A build without one of its lists doesn't replace a complete one, until that is two weeks old: the list may be gone.
        let complete = [dir, bundled].compactMap { $0 }.contains {
            guard let m = try? JSONFile.read(FilterListManifest.self, from: $0.appendingPathComponent("manifest.json")) else { return false }
            return m.sources == enabled.map(\.url) && m.failed?.isEmpty != false && Date().timeIntervalSince(m.generated) < 14 * 86_400
        }
        if !failed.isEmpty, complete {
            throw BuildError.someListsFailed(failed)
        }
        let conversionStart = Date()
        let output = FilterListConverter.convert(downloaded.sorted { $0.0 < $1.0 }.map(\.1))
        let conversionSeconds = Date().timeIntervalSince(conversionStart)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let previousManifest = try? JSONFile.read(FilterListManifest.self, from: dir.appendingPathComponent("manifest.json"))
        var chunks: [Chunk] = []
        for (content, count) in zip(output.chunks, output.counts) {
            let digest = SHA256.hash(data: Data(content.utf8)).map { String(format: "%02x", $0) }.joined()
            let id = "angl-" + String(digest.prefix(12))
            // Tens of MB of JSON that is only read to compile it. Compressed, it is two.
            let filename = "\(id).json.lzfse"
            try (Data(content.utf8) as NSData).compressed(using: .lzfse).write(to: dir.appendingPathComponent(filename), options: .atomic)
            chunks.append(Chunk(id: id, file: filename, rules: count))
        }
        // Content-hashed advanced files keep any active older generation immutable until the new
        // manifest compiles and takes over (avoiding in-place truncation during background updates).
        let advancedPrefix = FilterListConverter.ruleListIdentifier(prefix: "advanced", encoded: "safari26/1\n" + output.advancedRulesText)
        let advancedRulesFile = "\(advancedPrefix).rules"
        let advancedStorageFile = "\(advancedPrefix).storage"
        let advancedIndexFile = "\(advancedPrefix).index"
        let storageURL = dir.appendingPathComponent(advancedStorageFile)
        let indexURL = dir.appendingPathComponent(advancedIndexFile)
        if !FileManager.default.fileExists(atPath: storageURL.path) || !FileManager.default.fileExists(atPath: indexURL.path) {
            let tmpStorage = dir.appendingPathComponent(".\(advancedStorageFile).tmp-\(UUID().uuidString)")
            let tmpIndex = dir.appendingPathComponent(".\(advancedIndexFile).tmp-\(UUID().uuidString)")
            defer {
                try? FileManager.default.removeItem(at: tmpStorage)
                try? FileManager.default.removeItem(at: tmpIndex)
            }
            let ruleLines = output.advancedRulesText.split(whereSeparator: \.isNewline).map(String.init)
            let storage = try FilterRuleStorage(from: ruleLines, for: .safari26, fileURL: tmpStorage)
            let engine = try FilterEngine(storage: storage)
            try engine.write(to: tmpIndex)
            if FileManager.default.fileExists(atPath: storageURL.path) {
                _ = try FileManager.default.replaceItemAt(storageURL, withItemAt: tmpStorage)
            } else {
                try FileManager.default.moveItem(at: tmpStorage, to: storageURL)
            }
            if FileManager.default.fileExists(atPath: indexURL.path) {
                _ = try FileManager.default.replaceItemAt(indexURL, withItemAt: tmpIndex)
            } else {
                try FileManager.default.moveItem(at: tmpIndex, to: indexURL)
            }
        }

        let manifest = FilterListManifest(
            generated: Date(), skipped: output.skipped, chunks: chunks,
            advancedRules: output.advancedRuleCount, conversionSeconds: conversionSeconds,
            advancedRulesFile: advancedRulesFile, advancedStorageFile: advancedStorageFile,
            advancedIndexFile: advancedIndexFile, sources: enabled.map(\.url),
            failed: failed
        )
        try JSONFile.write(manifest, to: dir.appendingPathComponent("manifest.json"))

        // Retain the new generation plus the immediately preceding generation (in case a running
        // browser is still using it while chunks compile); prune any older artifacts.
        var retained = Set(chunks.map(\.file)).union([advancedStorageFile, advancedIndexFile])
        if let prev = previousManifest {
            retained.formUnion(prev.chunks.map(\.file))
            retained.formUnion([prev.advancedStorageFile, prev.advancedIndexFile])
        }
        let existingFiles = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        for file in existingFiles {
            let name = file.lastPathComponent
            let isChunk = name.hasPrefix("angl-") && ["json", "lzfse"].contains(file.pathExtension)
            let isAdvanced = name.hasPrefix("advanced") && ["rules", "storage", "index"].contains(file.pathExtension)
            if (isChunk || isAdvanced) && !retained.contains(name) {
                try? FileManager.default.removeItem(at: file)
            }
        }
        return manifest
    }

    public enum BuildError: Error, CustomStringConvertible {
        case allListsFailed, someListsFailed([String])
        public var description: String {
            switch self {
            case .allListsFailed: "no list could be downloaded"
            case .someListsFailed(let names): "couldn't download \(names.joined(separator: ", ")); keeping the lists from before"
            }
        }
    }
}
