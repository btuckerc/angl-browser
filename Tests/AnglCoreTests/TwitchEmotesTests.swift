@testable import AnglCore
import Foundation
import XCTest

@MainActor
final class TwitchEmotesTests: XCTestCase {
    private actor Fixtures {
        var seen: [String: Int] = [:]

        func response(_ path: String) async -> Data? {
            seen[path, default: 0] += 1
            // Let two tabs overlap without external network access.
            try? await Task.sleep(for: .milliseconds(5))
            let payload: String
            switch path {
            case "/v1/room/sample":
                payload = #"{"room":{"twitch_id":123},"sets":{"1":{"emoticons":[{"name":"room","urls":{"1":"//images.test/room"}},{"name":"wave","urls":{"1":"//images.test/other"}}]}}}"#
            case "/v1/set/global":
                payload = #"{"default_sets":[1],"sets":{"1":{"emoticons":[{"name":"welcome","urls":{"1":"//images.test/global"}}]}}}"#
            case "/3/cached/users/twitch/123":
                payload = #"{"channelEmotes":[{"code":"wave","id":"abc","imageType":"gif"},{"code":"dance","id":"xyz","imageType":"gif"}]}"#
            case "/3/cached/emotes/global":
                payload = #"[{"code":"room","id":"global"},{"code":"hello","id":"global"}]"#
            case "/v3/users/twitch/123":
                payload = #"{"emote_set":{"emotes":[{"name":"wave","flags":1,"data":{"host":{"url":"//images.test/7tv","files":[{"name":"1x.webp","static_name":"1x.png"},{"name":"2x.webp","static_name":"2x.png"}]}}}]}}"#
            case "/v3/emote-sets/global":
                payload = #"{"emotes":[{"name":"hello","data":{"host":{"url":"//images.test/7tv","files":[{"name":"1x.webp"}]}}}]}"#
            default:
                return nil
            }
            return Data(payload.utf8)
        }
    }

    func testConcurrentTabsShareRequestsAndHonorPrecedence() async {
        let fixtures = Fixtures()
        let service = TwitchEmotes { await fixtures.response($0.url!.path) }
        let settings = Settings().twitch
        async let a = service.emotes(channel: "Sample", twitchID: nil, settings: settings)
        async let b = service.emotes(channel: "sample", twitchID: nil, settings: settings)
        let (first, second) = await (a, b)
        XCTAssertEqual(first.count, 5)
        XCTAssertEqual(second.count, first.count)
        XCTAssertEqual(first["wave"]?["url1x"] as? String, "https://images.test/7tv/1x.webp")
        XCTAssertEqual(first["wave"]?["zeroWidth"] as? Bool, true)
        XCTAssertEqual(first["dance"]?["url1x"] as? String, "https://cdn.betterttv.net/emote/xyz/1x.gif")
        XCTAssertEqual(first["room"]?["url1x"] as? String, "https://images.test/room")
        XCTAssertEqual(first["hello"]?["url1x"] as? String, "https://images.test/7tv/1x.webp")
        XCTAssertTrue(JSONSerialization.isValidJSONObject(first))

        var still = settings
        still.animated = false
        let staticMap = await service.emotes(channel: "sample", twitchID: nil, settings: still)
        XCTAssertEqual(staticMap["wave"]?["url2x"] as? String, "https://images.test/7tv/2x.png")
        XCTAssertEqual(staticMap["dance"]?["url1x"] as? String, "https://cdn.betterttv.net/emote/xyz/1x.png")
        let counts = await fixtures.seen
        XCTAssertEqual(counts.count, 6)
        XCTAssertTrue(counts.values.allSatisfy { $0 == 1 })
    }

    func testDisabledProvidersAndInvalidChannelsSkipRequests() async {
        let fixtures = Fixtures()
        let service = TwitchEmotes { await fixtures.response($0.url!.path) }
        var settings = Settings().twitch
        _ = await service.emotes(channel: "invalid/channel", twitchID: "123", settings: settings)
        settings.emotes = false
        _ = await service.emotes(channel: "sample", twitchID: "123", settings: settings)
        settings.emotes = true
        settings.ffz = false
        settings.seventv = false
        settings.bttv = false
        _ = await service.emotes(channel: "sample", twitchID: "123", settings: settings)
        let disabled = await fixtures.seen
        XCTAssertTrue(disabled.isEmpty)
        settings.bttv = true
        let response = await service.emotes(channel: "sample", twitchID: "123", settings: settings)
        XCTAssertEqual(response["wave"]?["url1x"] as? String, "https://cdn.betterttv.net/emote/abc/1x.gif")
        let counts = await fixtures.seen
        XCTAssertEqual(counts, ["/3/cached/users/twitch/123": 1, "/3/cached/emotes/global": 1])
    }
}
