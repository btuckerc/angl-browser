import UIKit

@main
final class AppDelegate: UIResponder, UIApplicationDelegate {
    func application(_ application: UIApplication,
                     configurationForConnecting session: UISceneSession,
                     options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        let configuration = UISceneConfiguration(name: nil, sessionRole: session.role)
        configuration.delegateClass = SceneDelegate.self
        return configuration
    }
}

final class SceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?
    private var browser: BrowserViewController?
    private var privacyCover: UIView?

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options: UIScene.ConnectionOptions) {
        guard let scene = scene as? UIWindowScene else { return }
        let model = BrowserModel(directory: URL.applicationSupportDirectory.appending(path: "angl"))
        let browser = BrowserViewController(model: model)
        self.browser = browser
        let window = UIWindow(windowScene: scene)
        window.tintColor = Chrome.accent
        window.rootViewController = browser
        self.window = window
        window.makeKeyAndVisible()
        open(options.urlContexts)
    }

    func scene(_ scene: UIScene, openURLContexts contexts: Set<UIOpenURLContext>) {
        open(contexts)
    }

    private func open(_ contexts: Set<UIOpenURLContext>) {
        guard let browser else { return }
        for context in contexts where context.url.isWebPage {
            browser.openTab(url: context.url)
        }
    }

    func sceneWillResignActive(_ scene: UIScene) {
        guard let window, browser?.model.isPrivate == true, privacyCover == nil else { return }
        let cover = UIView(frame: window.bounds)
        cover.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        cover.backgroundColor = Chrome.base
        window.addSubview(cover)
        privacyCover = cover
    }

    func sceneDidBecomeActive(_ scene: UIScene) {
        privacyCover?.removeFromSuperview()
        privacyCover = nil
    }

    func sceneDidEnterBackground(_ scene: UIScene) { browser?.model.flush() }
    func sceneDidDisconnect(_ scene: UIScene) { browser?.model.flush() }
}
