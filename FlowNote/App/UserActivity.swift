import QuartzCore
import UIKit

/// When the screen was last touched or moved: the pen, a finger, keys, a note or list scrolling,
/// a screen changing. Work that can wait (reading handwriting, drawing covers, taking text out of
/// PDFs) runs only once everything has been still for a while. Any thread.
final class UserActivity {
    static let shared = UserActivity()

    private let lock = NSLock()
    /// (The start of the app counts as something moving: the first screen comes first.)
    private var last: CFTimeInterval = CACurrentMediaTime()
    private var touching = false
    /// Called at once whenever something is touched or moves (on that thread; must be quick).
    private var onBusy: [() -> Void] = []

    init() {
        // Touches a window never saw the end of (the app put away).
        NotificationCenter.default.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            self?.touched(down: false)
        }
        // Typing on the screen's keyboard (it is not in the app's windows).
        for name in [UITextView.textDidChangeNotification, UITextField.textDidChangeNotification] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { [weak self] _ in self?.moved() }
        }
    }

    /// Something moved (a scroll, a key, the pen hovering, a screen changing).
    func moved() {
        lock.lock()
        last = CACurrentMediaTime()
        let bodies = onBusy
        lock.unlock()
        bodies.forEach { $0() }
    }

    /// The pen or a finger: `down` while any is on the screen.
    func touched(down: Bool) {
        lock.lock()
        touching = down
        lock.unlock()
        moved()
    }

    func whenBusy(_ body: @escaping () -> Void) {
        lock.lock()
        onBusy.append(body)
        lock.unlock()
    }

    /// Seconds since anything was touched or moved (0 while the pen or a finger is down).
    var idle: TimeInterval {
        lock.lock()
        defer { lock.unlock() }
        let since = CACurrentMediaTime() - last
        // (A finger down for two minutes with nothing coming from it: not there any more.)
        return touching && since < 120 ? 0 : since
    }

    /// Runs `body` on the main thread once the start of the app is over: a screen is there and
    /// nothing was touched or moved for `seconds`.
    func whenSettled(_ seconds: TimeInterval = 2, _ body: @escaping () -> Void) {
        let left = seconds - idle
        guard left > 0 else { return body() }
        DispatchQueue.main.asyncAfter(deadline: .now() + left + 0.05) { self.whenSettled(seconds, body) }
    }

    /// Background work only: waits until everything has been still for `seconds`.
    func waitUntilStill(_ seconds: TimeInterval) {
        while idle < seconds { Thread.sleep(forTimeInterval: 0.25) }
    }
}

/// The app's windows: every touch and key passes here first.
enum FocusTrial { static let how = UserDefaults.standard.string(forKey: "FlowNoteFocus") ?? "none" }

final class UnfocusedView: UIView {
    override var focusItemContainer: UIFocusItemContainer? { FocusTrial.how == "view" ? nil : super.focusItemContainer }
    override var preferredFocusEnvironments: [UIFocusEnvironment] { FocusTrial.how == "view" ? [] : super.preferredFocusEnvironments }
}

final class ActivityWindow: UIWindow {
    override var focusItemContainer: UIFocusItemContainer? { FocusTrial.how == "window" ? nil : super.focusItemContainer }
    override var preferredFocusEnvironments: [UIFocusEnvironment] { FocusTrial.how == "window" ? [] : super.preferredFocusEnvironments }
    override func sendEvent(_ event: UIEvent) {
        if event.type == .touches {
            let down = event.allTouches?.contains { $0.phase != .ended && $0.phase != .cancelled } ?? false
            UserActivity.shared.touched(down: down)
        } else {
            UserActivity.shared.moved()
        }
        super.sendEvent(event)
    }
}
