import CryptoKit
import Foundation
import WebKit

/// WebKit evaluates compiled rules in the engine, without bouncing individual
/// requests back to the app. The same host list ships in the Windows executable.
@MainActor
final class ContentBlocker {
    static let shared = ContentBlocker()

    private var rules: WKContentRuleList?
    private var preparing: Task<Void, Never>?
    private let installed = NSHashTable<WKUserContentController>.weakObjects()
    var isAvailable: Bool { rules != nil }

    func prepare() async {
        guard rules == nil else { return }
        if let preparing { return await preparing.value }
        let task = Task {
            guard let file = Bundle.main.url(forResource: "hosts", withExtension: "txt"),
                  let store = WKContentRuleListStore.default(),
                  let source = try? String(contentsOf: file, encoding: .utf8),
                  let encoded = try? Self.encode(source) else { return }
            let digest = SHA256.hash(data: Data(encoded.utf8)).prefix(10)
            let id = "angl-hosts-" + digest.map { String(format: "%02x", $0) }.joined()
            if let cached = try? await store.contentRuleList(forIdentifier: id) {
                rules = cached
            } else {
                rules = try? await store.compileContentRuleList(forIdentifier: id, encodedContentRuleList: encoded)
            }
        }
        preparing = task
        await task.value
        preparing = nil
    }

    /// One user content controller per live tab. Preserve all unrelated rules.
    func apply(to controller: WKUserContentController, enabled: Bool) {
        guard let rules, installed.contains(controller) != enabled else { return }
        if enabled {
            controller.add(rules)
            installed.add(controller)
        } else {
            controller.remove(rules)
            installed.remove(controller)
        }
    }

    nonisolated static func encode(_ source: String) throws -> String {
        let domains = source.split(whereSeparator: \.isNewline)
        guard !domains.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
        let rules: [[String: Any]] = try domains.map { domain in
            guard domain.contains("."), !domain.hasPrefix("."), !domain.hasSuffix("."),
                  !domain.contains(".."),
                  domain.utf8.allSatisfy({ (97...122).contains($0) || (48...57).contains($0) || $0 == 45 || $0 == 46 })
            else { throw CocoaError(.fileReadCorruptFile) }
            let escaped = domain.replacingOccurrences(of: ".", with: #"\."#)
            // Anchor at the host, including a possible subdomain and port. Never
            // block a document navigation or a URL that names an ad host in its path.
            let pattern = #"^https?://([^/:@?#]+\.)?\#(escaped)\.?(:[0-9]+)?/"#
            let types = ["image", "style-sheet", "script", "font", "raw", "svg-document", "media", "ping", "fetch"]
            return ["trigger": ["url-filter": pattern, "resource-type": types], "action": ["type": "block"]]
        }
        let json = try JSONSerialization.data(withJSONObject: rules, options: [.sortedKeys, .withoutEscapingSlashes])
        return String(decoding: json, as: UTF8.self)
    }
}
