import UIKit

/// One window: the library and tabs of open notes (`RootViewController`). Several windows can
/// be open side by side; each remembers its own tabs. A note package tapped in the Files app
/// opens here, and "open in a new window" from the library arrives as a user activity.
final class SceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?
    private var themeObserver: NSObjectProtocol?
    private var root: RootViewController?

    func scene(
        _ scene: UIScene,
        willConnectTo session: UISceneSession,
        options connectionOptions: UIScene.ConnectionOptions
    ) {
        guard let windowScene = scene as? UIWindowScene else { return }
        let window = UIWindow(windowScene: windowScene)
        window.tintColor = ThemeColor.tint
        themeObserver = NotificationCenter.default.addObserver(forName: Theme.changed, object: nil, queue: .main) { [weak window] _ in
            window?.tintColor = ThemeColor.tint
        }
        let root = RootViewController(sessionID: session.persistentIdentifier)
        window.rootViewController = root
        window.makeKeyAndVisible()
        self.window = window
        // What every app run needs before the first note can show, done while the library is on screen.
        RendererResources.warmUp()
        NoteLibrary.shared.warmUp()
        self.root = root
        if UserDefaults.standard.bool(forKey: "FlowNoteWindowWatch") { CIWindows.watch() }
        if UserDefaults.standard.bool(forKey: "FlowNoteCISecondWindow"), UIApplication.shared.openSessions.count < 2 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                UIApplication.shared.requestSceneSessionActivation(nil, userActivity: nil, options: nil)
            }
        }
        receive(connectionOptions.urlContexts.map(\.url), in: session)
        for activity in connectionOptions.userActivities { open(activity) }
    }

    func scene(_ scene: UIScene, openURLContexts URLContexts: Set<UIOpenURLContext>) {
        // Files shared together arrive together: one sheet for all of them.
        receive(URLContexts.map(\.url), in: scene.session)
    }

    private func receive(_ urls: [URL], in session: UISceneSession) {
        guard !urls.isEmpty else { return }
        // CI: `flownote-ci://share?path=…` stands for that file (a URL type only CI builds have).
        let files = urls.map { url -> URL in
            guard let file = CIWindows.sharedFile(url) else { return url }
            CIWindows.receivedIn = session.persistentIdentifier
            CIWindows.watch()
            return file
        }
        root?.receive(files)
    }

    func sceneDidBecomeActive(_ scene: UIScene) {
        CIWindows.lastActive = scene.session.persistentIdentifier
    }

    func scene(_ scene: UIScene, continue userActivity: NSUserActivity) {
        open(userActivity)
    }

    private func open(_ activity: NSUserActivity) {
        guard activity.activityType == RootViewController.openNoteActivity,
              let text = activity.userInfo?["noteID"] as? String, let id = UUID(uuidString: text) else { return }
        root?.openNote(id: id)
    }

    func sceneDidEnterBackground(_ scene: UIScene) {
        root?.saveSession()
        NoteLibrary.shared.saveAll()
    }

    func sceneWillResignActive(_ scene: UIScene) {
        root?.saveSession()
    }
}
