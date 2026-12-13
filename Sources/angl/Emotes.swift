import AnglCore
import WebKit

@MainActor
final class TwitchEmoteBridge: NSObject, WKScriptMessageHandlerWithReply {
    static let shared = TwitchEmoteBridge()

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage,
                               replyHandler: @escaping @MainActor @Sendable (Any?, String?) -> Void) {
        guard message.frameInfo.securityOrigin.protocol == "https", ["twitch.tv", "www.twitch.tv", "m.twitch.tv"].contains(message.frameInfo.securityOrigin.host),
              let body = message.body as? [String: Any], let channel = body["channel"] as? String else { replyHandler([:], nil); return }
        let id = body["id"] as? String
        let settings = Browser.shared.settings.twitch
        Task { @MainActor in replyHandler(await TwitchEmotes.shared.emotes(channel: channel, twitchID: id, settings: settings), nil) }
    }
}
