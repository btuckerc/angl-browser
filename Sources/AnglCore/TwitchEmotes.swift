import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

private struct Emote: Sendable {
    let url1x: String
    let url2x: String
    let static1x: String?
    let static2x: String?
    let zeroWidth: Bool
}

/// Parse and merge provider metadata off the UI thread. The WebKit bridge passes a
/// channel name, never a URL. Channel entries outrank globals, then 7TV > BTTV > FFZ.
public actor TwitchEmotes {
    public static let shared = TwitchEmotes()
    typealias Load = @Sendable (URLRequest) async -> Data?
    private typealias Map = [String: Emote]
    private struct Entry { let map: Map; let expires: Date }
    private var channels: [String: Entry] = [:]
    private var globals: [String: Map] = [:]
    private var pending: [String: Task<Map, Never>] = [:]
    private let load: Load

    init(load: @escaping Load = { request in
        var request = request
        request.timeoutInterval = 8
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else { return nil }
        return data
    }) {
        self.load = load
    }

    public func emotes(channel: String, twitchID: String?, settings: Settings.Twitch) async -> [String: [String: any Sendable]] {
        let login = channel.lowercased()
        guard settings.emotes, settings.seventv || settings.bttv || settings.ffz,
              login.range(of: #"^[a-z0-9_]{1,25}$"#, options: .regularExpression) != nil else { return [:] }
        let id = twitchID.flatMap { UInt64($0).map(String.init) }
        let key = "\(login):\(id ?? ""):\(settings.bttv):\(settings.ffz):\(settings.seventv)"

        // Overlap the channel lookup with one serial lane of global lookups. Concurrent
        // tabs join the existing task for each provider instead of duplicating the work.
        async let globalMaps = globalEmotes(settings)
        let channelMap: Map
        if let cached = channels[key], cached.expires > Date() {
            channelMap = cached.map
        } else {
            let task = pending[key] ?? Task(priority: .utility) { [load] in
                await Self.fetchChannel(login: login, id: id, settings: settings, load: load)
            }
            pending[key] = task
            channelMap = await task.value
            if pending.removeValue(forKey: key) != nil {
                channels[key] = Entry(map: channelMap, expires: Date().addingTimeInterval(600))
                if channels.count > 20, let oldest = channels.min(by: { $0.value.expires < $1.value.expires })?.key {
                    channels.removeValue(forKey: oldest)
                }
            }
        }
        // Build the bridge response directly. Don't copy the cached channel map just
        // to merge globals, or send unused provider and animation metadata to WebKit.
        var result: [String: [String: any Sendable]] = [:]
        let maps = [channelMap] + (await globalMaps)
        result.reserveCapacity(maps.reduce(0) { $0 + $1.count })
        for map in maps {
            for (code, emote) in map where result[code] == nil {
                let url1x = settings.animated ? emote.url1x : emote.static1x ?? emote.url1x
                let url2x = settings.animated ? emote.url2x : emote.static2x ?? emote.url2x
                result[code] = ["url1x": url1x, "url2x": url2x, "zeroWidth": emote.zeroWidth]
            }
        }
        return result
    }

    private func globalEmotes(_ settings: Settings.Twitch) async -> [Map] {
        var maps: [Map] = []
        let providers = [("7tv", settings.seventv), ("bttv", settings.bttv), ("ffz", settings.ffz)]
        for (provider, enabled) in providers where enabled {
            if let cached = globals[provider] { maps.append(cached); continue }
            let task = pending[provider] ?? Task(priority: .utility) { [load] in
                await Self.fetchGlobal(provider, load: load)
            }
            pending[provider] = task
            let map = await task.value
            if pending[provider] == task { pending[provider] = nil }
            if !map.isEmpty { globals[provider] = map; maps.append(map) }
        }
        return maps
    }

    private static func json(_ url: String, load: Load) async -> Any? {
        guard let url = URL(string: url), let data = await load(URLRequest(url: url)) else { return nil }
        return try? JSONSerialization.jsonObject(with: data)
    }
    private static func fetchChannel(login: String, id pageID: String?, settings: Settings.Twitch, load: Load) async -> [String: Emote] {
        var m: [String: Emote] = [:]
        // FFZ's room record carries the Twitch user ID; the page DOM rarely does.
        let ffzRoom = settings.ffz ? await json("https://api.frankerfacez.com/v1/room/\(login)", load: load) as? [String: Any] : nil
        let ffzID = (ffzRoom?["room"] as? [String: Any])?["twitch_id"].map { "\($0)" }
        var id = pageID ?? ffzID
        if id == nil, settings.seventv || settings.bttv { id = await twitchID(login: login, load: load) }
        if settings.seventv, let id, let obj = await json("https://7tv.io/v3/users/twitch/\(id)", load: load) as? [String: Any],
           let set = obj["emote_set"] as? [String: Any], let entries = set["emotes"] as? [[String: Any]] {
            for e in entries { if let em = seven(e), let name = e["name"] as? String { m[name] = em } }
        }
        if settings.bttv, let id, let obj = await json("https://api.betterttv.net/3/cached/users/twitch/\(id)", load: load) as? [String: Any] {
            for k in ["channelEmotes", "sharedEmotes"] { for e in obj[k] as? [[String: Any]] ?? [] { if let em = bttv(e), let name = e["code"] as? String, m[name] == nil { m[name] = em } } }
        }
        if settings.ffz, let sets = ffzRoom?["sets"] as? [String: Any] {
            var ffz: [String: Emote] = [:]
            appendFFZ(sets, to: &ffz)
            for (name, em) in ffz where m[name] == nil { m[name] = em }
        }
        return m
    }

    /// Login → Twitch user ID via Twitch's own web GraphQL endpoint (public web client ID).
    private static func twitchID(login: String, load: Load) async -> String? {
        guard let url = URL(string: "https://gql.twitch.tv/gql") else { return nil }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("kimne78kx3ncx6brgo4mv6wki5h1ko", forHTTPHeaderField: "Client-Id")
        req.httpBody = try? JSONSerialization.data(withJSONObject: ["query": "query{user(login:\"\(login)\"){id}}"])
        guard let data = await load(req),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let user = (obj["data"] as? [String: Any])?["user"] as? [String: Any] else { return nil }
        return user["id"] as? String
    }
    private static func fetchGlobal(_ p: String, load: Load) async -> [String: Emote] {
        var m: [String: Emote] = [:]
        switch p {
        case "bttv":
            for e in await json("https://api.betterttv.net/3/cached/emotes/global", load: load) as? [[String: Any]] ?? [] { if let x = bttv(e), let n = e["code"] as? String { m[n] = x } }
        case "ffz":
            if let o = await json("https://api.frankerfacez.com/v1/set/global", load: load) as? [String: Any],
               let defaults = o["default_sets"] as? [NSNumber] {
                let sets = o["sets"] as? [String: Any] ?? [:]
                for id in defaults { let key = id.stringValue; if let s = sets[key] as? [String: Any] { appendFFZ([key: s], to: &m) } }
            }
        default:
            if let o = await json("https://7tv.io/v3/emote-sets/global", load: load) as? [String: Any], let a = o["emotes"] as? [[String: Any]] { for e in a { if let x = seven(e), let n = e["name"] as? String { m[n] = x } } }
        }
        return m
    }
    private static func bttv(_ e: [String: Any]) -> Emote? {
        guard let id = e["id"] as? String else { return nil }
        let animated = e["imageType"] as? String == "gif"
        let ext = animated ? "gif" : (e["imageType"] as? String ?? "png")
        let base = "https://cdn.betterttv.net/emote/\(id)/"
        return Emote(url1x: base + "1x.\(ext)", url2x: base + "2x.\(ext)", static1x: animated ? base + "1x.png" : nil, static2x: animated ? base + "2x.png" : nil, zeroWidth: false)
    }
    private static func seven(_ e: [String: Any]) -> Emote? {
        guard let data = e["data"] as? [String: Any], let host = data["host"] as? [String: Any], let url = host["url"] as? String,
              let files = host["files"] as? [[String: Any]], let file2 = files.first(where: { ($0["name"] as? String)?.contains("2x") == true }) ?? files.first,
              let file1 = files.first(where: { ($0["name"] as? String)?.contains("1x") == true }) ?? files.first else { return nil }
        let base = url.hasPrefix("//") ? "https:" + url : "https://" + url
        let path1 = file1["name"] as? String ?? ""
        let path2 = file2["name"] as? String ?? ""
        let static1 = file1["static_name"] as? String
        let static2 = file2["static_name"] as? String
        return Emote(url1x: base + "/" + path1, url2x: base + "/" + path2, static1x: static1.map { base + "/" + $0 }, static2x: static2.map { base + "/" + $0 }, zeroWidth: ((e["flags"] as? Int) ?? 0) & 1 != 0)
    }
    private static func appendFFZ(_ sets: [String: Any], to map: inout [String: Emote]) {
        for s in sets.values.compactMap({ $0 as? [String: Any] }) {
            for e in s["emoticons"] as? [[String: Any]] ?? [] {
                guard let name = e["name"] as? String else { continue }
                let urls = e["urls"] as? [String: String] ?? [:]
                guard let url = urls["1"] ?? urls["2"] else { continue }
                let full = url.hasPrefix("//") ? "https:" + url : url
                map[name] = Emote(url1x: full, url2x: urls["2"].map { $0.hasPrefix("//") ? "https:" + $0 : $0 } ?? full, static1x: nil, static2x: nil, zeroWidth: false)
            }
        }
    }
}
