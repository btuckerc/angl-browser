import UIKit
import WebKit

@objc(PairedHost)
@MainActor
final class PairedHost: NSObject, Host {
    func create(frame: CGRect, store: WKWebsiteDataStore) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = store
        configuration.allowsInlineMediaPlayback = true
        let view = WKWebView(frame: frame, configuration: configuration)
        view.allowsBackForwardNavigationGestures = true
        view.scrollView.contentInsetAdjustmentBehavior = .never
        return view
    }

    func show(_ view: WKWebView, replacing old: WKWebView?, in box: UIView, address: UILabel) {
        old?.removeFromSuperview()
        view.frame = box.bounds
        box.addSubview(view)
        address.text = view.url?.absoluteString
    }

    func navigate(to url: URL, view: WKWebView, address: UILabel) {
        address.text = url.absoluteString
        view.load(URLRequest(url: url))
    }
}
