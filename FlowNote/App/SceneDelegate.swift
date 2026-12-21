import UIKit

/// One window: the library and tabs of open notes (`RootViewController`). Several windows can
/// be open side by side; each remembers its own tabs. A note package tapped in the Files app
/// opens here, and "open in a new window" from the library arrives as a user activity.
final class SceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?
    private var themeObserver: NSObjectProtocol?
    private var root: RootViewController?
    private static var ciWindowsMade = 0
    private static var ciWindowsSized = 0
    /// The windows (their sessions' ids), the one used last first: 「別ウィンドウで開く」 sends a
    /// tab to the one used last of the others. Remembered (a window made small may be
    /// disconnected, and stay so after the app restarts); a window goes when it is closed.
    private static let windowsUsedKey = "FlowNote.windowsUsed"
    static var windowsUsed: [String] {
        get { UserDefaults.standard.stringArray(forKey: windowsUsedKey) ?? [] }
        set { UserDefaults.standard.set(newValue, forKey: windowsUsedKey) }
    }

    func scene(
        _ scene: UIScene,
        willConnectTo session: UISceneSession,
        options connectionOptions: UIScene.ConnectionOptions
    ) {
        guard let windowScene = scene as? UIWindowScene else { return }
        // Files shared to FlowNote go to a window already open (the one used last), never a new one.
        windowScene.activationConditions.canActivateForTargetContentIdentifierPredicate = NSPredicate(format: "TRUEPREDICATE")
        Self.takeSharedFiles(in: windowScene)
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
        // CI: windows smaller than the screen (if iPadOS keeps to it), each a little different.
        if UserDefaults.standard.string(forKey: "FlowNoteCIWindowScenario") != nil {
            let n = CGFloat(Self.ciWindowsSized % 3)
            Self.ciWindowsSized += 1
            windowScene.sizeRestrictions?.maximumSize = CGSize(width: 640 + 60 * n, height: 760 + 60 * n)
        }
        if UserDefaults.standard.bool(forKey: "FlowNoteCISecondWindow"), UIApplication.shared.connectedScenes.count < 2 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                UIApplication.shared.requestSceneSessionActivation(nil, userActivity: nil, options: nil)
            }
        }
        // CI: the windows' home screens with these folders open ("a|b": the first window a, the next b).
        if let folders = UserDefaults.standard.string(forKey: "FlowNoteCIOpenFolders") {
            let parts = folders.split(separator: "|").map(String.init)
            let index = Self.ciWindowsMade
            Self.ciWindowsMade += 1
            if index < parts.count {
                // Opened once the remembered tabs are back (or now, if they are already).
                root.ciFolderPending = parts[index]
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak root] in root?.ciOpenPendingFolder() }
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
        CIWindows.receivedIn = session.persistentIdentifier
        // CI: `flownote-ci://share?path=…` stands for that file (a URL type only CI builds have).
        let files = urls.map { url -> URL in
            guard let file = CIWindows.sharedFile(url) else { return url }
            CIWindows.watch()
            return file
        }
        root?.receive(files)
    }

    func sceneDidBecomeActive(_ scene: UIScene) {
        CIWindows.lastActive = scene.session.persistentIdentifier
        let open = Set(UIApplication.shared.openSessions.map(\.persistentIdentifier))
        Self.windowsUsed = [scene.session.persistentIdentifier] + Self.windowsUsed.filter { $0 != scene.session.persistentIdentifier && open.contains($0) }
        Self.takeSharedFiles(in: scene)
    }

    func sceneDidDisconnect(_ scene: UIScene) {
        // A window closed: it no longer asks for shared files (the one used next will).
        scene.activationConditions.prefersToActivateForTargetContentIdentifierPredicate = NSPredicate(format: "FALSEPREDICATE")
    }

    /// Without this every window may take a shared file in but none asks to, and iPadOS opens a
    /// new window for each file. The window used last asks for them; the others do not.
    static func takeSharedFiles(in chosen: UIScene) {
        for scene in UIApplication.shared.connectedScenes {
            scene.activationConditions.prefersToActivateForTargetContentIdentifierPredicate =
                NSPredicate(format: scene === chosen ? "TRUEPREDICATE" : "FALSEPREDICATE")
        }
        // While it is still connecting it is not among them yet.
        chosen.activationConditions.prefersToActivateForTargetContentIdentifierPredicate = NSPredicate(format: "TRUEPREDICATE")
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
        // A window put away (or the app to the background): the marked handwriting is read in
        // the time iOS gives; what is left, later (charging, or the next launch).
        if UIApplication.shared.applicationState == .background {
            HandwritingReader.shared.readInBackground()
            HandwritingReader.scheduleProcessing()
        } else {
            HandwritingReader.shared.readSoon("a window was put away")
        }
    }

    func sceneWillResignActive(_ scene: UIScene) {
        root?.saveSession()
    }
}
