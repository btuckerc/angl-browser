import Foundation

/// What the URL field / palette input means.
public enum OmniboxInput: Equatable, Sendable {
    case navigate(URL)
    case command(String)
    /// Restrict suggestions: "t " tabs, "h " history, "b " bookmarks, "c " closed tabs, "a " archived tabs.
    case filter(Scope, String)
    case empty

    public enum Scope: String, Sendable {
        case tabs = "t", history = "h", bookmarks = "b", archive = "a", closed = "c"

        /// Preserve an existing custom search engine bound to "c".
        public func prefix(in settings: Settings.Search) -> String {
            self == .closed && settings.keywords["c"] != nil ? ":c" : rawValue
        }
    }
}

public enum Omnibox {
    public static func parse(_ raw: String, settings: Settings.Search) -> OmniboxInput {
        // Keep the separator in "b " so a scope can list items before the first search term.
        let input = raw.drop(while: { $0.isWhitespace })
        guard !input.isEmpty else { return .empty }
        if input.hasPrefix(">") {
            return .command(input.dropFirst().trimmingCharacters(in: .whitespacesAndNewlines))
        }
        if let space = input.firstIndex(of: " ") {
            let head = String(input[..<space])
            let rest = input[input.index(after: space)...].trimmingCharacters(in: .whitespacesAndNewlines)
            if head == OmniboxInput.Scope.closed.prefix(in: settings) { return .filter(.closed, rest) }
            if let scope = OmniboxInput.Scope(rawValue: head), scope != .closed { return .filter(scope, rest) }
            if let template = settings.keywords[head], !rest.isEmpty,
               let url = Settings.searchURL(template: template, query: rest) {
                return .navigate(url)
            }
        }
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if let url = urlIfAddress(text) { return .navigate(url) }
        return Settings.searchURL(template: settings.engine, query: text).map(OmniboxInput.navigate) ?? .empty
    }

    /// Treat input as an address when it has a scheme we handle, or looks like host[:port][/path]
    /// with a dot or is localhost / an IP. Anything with a space is a search.
    public static func urlIfAddress(_ text: String) -> URL? {
        guard !text.contains(" ") else { return nil }
        let lower = text.lowercased()
        for scheme in ["http://", "https://", "angl:", "file://", "about:", "data:"] where lower.hasPrefix(scheme) {
            return URL(string: text)
        }
        if lower.hasPrefix("view-source:") { return nil }
        // host[:port][/...]
        let hostPart = lower.split(whereSeparator: { "/?#".contains($0) }).first.map(String.init) ?? lower
        let host = hostPart.split(separator: ":").first.map(String.init) ?? hostPart
        let isIP = host.range(of: #"^\d{1,3}(\.\d{1,3}){3}$"#, options: .regularExpression) != nil
        let hasPort = hostPart.range(of: #":\d{1,5}$"#, options: .regularExpression) != nil
        let tld = host.split(separator: ".").last.map(String.init) ?? ""
        let looksLikeDomain = host.contains(".") && !host.hasPrefix(".") && !host.hasSuffix(".")
            && tld.range(of: #"^[a-z][a-z0-9-]{1,62}$"#, options: .regularExpression) != nil
            && host.range(of: #"^[a-z0-9.-]+$"#, options: .regularExpression) != nil
        guard looksLikeDomain || isIP || host == "localhost" || (hasPort && !host.isEmpty) else { return nil }
        let local = isIP || host == "localhost" || host.hasSuffix(".local") || host.hasSuffix(".i2p") || hasPort
        return URL(string: (local ? "http://" : "https://") + text)
    }

    /// What the URL field shows for a page: no scheme for http(s), no trailing slash on bare hosts.
    public static func display(_ url: URL) -> String {
        var s = url.absoluteString
        for p in ["https://", "http://"] where s.hasPrefix(p) { s.removeFirst(p.count) }
        if s.hasSuffix("/"), s.filter({ $0 == "/" }).count == 1 { s.removeLast() }
        return s
    }

    /// Plain HTTP over the public internet: anyone on the way can read or change the page. Local names,
    /// private and Tailscale addresses, and the encrypted .onion and .i2p networks don't count.
    public static func isInsecure(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "http", let host = url.host()?.lowercased(), !host.isEmpty else { return false }
        if host.contains(":") {
            return !(host == "::1" || ["fe8", "fe9", "fea", "feb", "fc", "fd"].contains(where: host.hasPrefix))
        }
        let parts = host.split(separator: ".")
        let ip = parts.compactMap { UInt8($0) }
        if parts.count == 4, ip.count == 4 {
            return switch (ip[0], ip[1]) {
            case (127, _), (10, _), (192, 168), (169, 254), (172, 16...31), (100, 64...127): false
            default: true
            }
        }
        return parts.count > 1 && !["local", "localhost", "internal", "lan", "home", "test", "onion", "i2p"].contains(parts.last.map(String.init) ?? "")
            && !host.hasSuffix(".home.arpa") && !host.hasSuffix(".ts.net")
    }

    /// `[title](url)`, with what would end either part early escaped.
    public static func markdownLink(title: String, url: URL) -> String {
        var text = title.split(whereSeparator: \.isNewline).joined(separator: " ")
        for c in ["\\", "[", "]"] { text = text.replacingOccurrences(of: c, with: "\\" + c) }
        let link = url.absoluteString.replacingOccurrences(of: "(", with: "%28").replacingOccurrences(of: ")", with: "%29")
        return "[\(text)](\(link))"
    }
}

/// Tracking-parameter stripping for navigations and copied URLs.
public enum CleanURL {
    static let exact: Set<String> = [
        "fbclid", "gclid", "gclsrc", "dclid", "msclkid", "mc_cid", "mc_eid", "igshid", "yclid", "twclid",
        "_hsenc", "_hsmi", "mkt_tok", "oly_anon_id", "oly_enc_id", "vero_id", "wickedid", "ttclid", "srsltid",
    ]

    public static func clean(_ url: URL) -> URL {
        guard var c = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let query = c.percentEncodedQuery, !query.isEmpty else { return url }
        // Only decode names for comparison. A queryItems round trip turns
        // encoded '+' signs into literal '+' and changes form-style searches.
        let items = query.split(separator: "&", omittingEmptySubsequences: false)
        let kept = items.filter { item in
            let raw = item.prefix { $0 != "=" }
            guard let n = raw.removingPercentEncoding?.lowercased() else { return true }
            return !(n.hasPrefix("utm_") || exact.contains(n))
        }
        guard kept.count != items.count else { return url }
        c.percentEncodedQuery = kept.isEmpty ? nil : kept.joined(separator: "&")
        return c.url ?? url
    }
}
