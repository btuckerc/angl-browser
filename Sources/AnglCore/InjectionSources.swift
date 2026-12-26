import CZlib
import Foundation

/// One cache per InjectedScripts. A checkout has plain JS, a packaged app has two Blood streams.
public struct InjectionSources {
    private let directory: URL
    private var cache: [String: String] = [:]

    public init(resources: URL = Bundle.main.resourceURL ?? URL(fileURLWithPath: "Resources")) {
        directory = resources.appendingPathComponent("web/inject", isDirectory: true)
    }

    public mutating func source(_ name: String) -> String {
        if let cached = cache[name] { return cached }
        let url = directory.appendingPathComponent(name)
        let packed = name == "darkreader.js" || name == "adguard-scriptlets.js"
        let decoded = packed ? Self.unpack(url.appendingPathExtension("blood")) : nil
        let script = decoded ?? (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        cache[name] = script
        return script
    }

    // Little-endian UTF-8 byte count followed by exactly one zlib stream (including Adler-32).
    private static func unpack(_ url: URL) -> String? {
        let limit = 1 << 20
        guard let file = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? file.close() }
        guard let data = try? file.read(upToCount: limit + 1), (5...limit).contains(data.count) else { return nil }
        let size = Int(UInt32(littleEndian: data.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }))
        guard (1...limit).contains(size) else { return nil }
        var output = [UInt8](repeating: 0, count: size)
        var written = uLong(size)
        var consumed = uLong(data.count - 4)
        let result = data.withUnsafeBytes { bytes in
            uncompress2(&output, &written, bytes.bindMemory(to: UInt8.self).baseAddress! + 4, &consumed)
        }
        guard result == Z_OK, written == size, consumed == data.count - 4 else { return nil }
        return String(validating: output, as: UTF8.self)
    }
}
