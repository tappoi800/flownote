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
        root.receive(connectionOptions.urlContexts.map(\.url))
        for activity in connectionOptions.userActivities { open(activity) }
    }

    func scene(_ scene: UIScene, openURLContexts URLContexts: Set<UIOpenURLContext>) {
        // Files shared together arrive together: one sheet for all of them.
        root?.receive(URLContexts.map(\.url))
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
