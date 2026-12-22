import BackgroundTasks
import UIKit

@main
final class AppDelegate: UIResponder, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
    ) -> Bool {
        // Pages copied 24 hours ago or more are thrown away (also checked whenever they are
        // looked at, and when the app comes back).
        PageClipboard.shared.removeIfExpired()
        NotificationCenter.default.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { _ in
            PageClipboard.shared.removeIfExpired()
        }
        // Handwriting: what is left over is read while charging, unused.
        _ = BGTaskScheduler.shared.register(forTaskWithIdentifier: HandwritingReader.processingTask, using: .main) { task in
            HandwritingReader.shared.run(task)
        }
        // (Not in tests and CI runs: they read when they mean to.)
        let ciRun = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
            || ProcessInfo.processInfo.arguments.contains { $0.hasPrefix("-FlowNote") && !$0.hasPrefix("-FlowNoteLarge")
                && !$0.hasPrefix("-FlowNoteRunToken") && !$0.hasPrefix("-FlowNoteHomeLayout") }
        if !ciRun {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                UserActivity.shared.whenSettled {
                    HandwritingReader.shared.begin()
                    HandwritingReader.shared.markEveryNoteOnce()
                }
            }
        }
        return true
    }

    func application(
        _ application: UIApplication,
        configurationForConnecting connectingSceneSession: UISceneSession,
        options: UIScene.ConnectionOptions
    ) -> UISceneConfiguration {
        UISceneConfiguration(name: "Default Configuration", sessionRole: connectingSceneSession.role)
    }

    /// Windows closed for good (with ✕, or the app closed from the app switcher): their own
    /// remembered tabs go; the last tabs remembered by any window stay (`TabSessionStore`).
    func application(_ application: UIApplication, didDiscardSceneSessions sceneSessions: Set<UISceneSession>) {
        let store = TabSessionStore(defaults: .standard)
        for session in sceneSessions { store.forget(window: session.persistentIdentifier) }
        let gone = Set(sceneSessions.map(\.persistentIdentifier))
        SceneDelegate.windowsUsed.removeAll { gone.contains($0) }
    }
}
