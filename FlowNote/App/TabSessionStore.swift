import Foundation

/// Where the tabs of each window are remembered (UserDefaults), twice: per window (scene
/// session), and the last ones any window remembered. iPadOS forgets a window when the app is
/// closed from the app switcher (and may after a restart): the first window of the next run
/// then has nothing of its own and gets the last tabs instead.
struct TabSessionStore {
    static let lastKey = "FlowNote.session.last"
    let defaults: UserDefaults

    static func key(_ window: String) -> String { "FlowNote.session.\(window)" }

    func save(_ data: Data, window: String) {
        defaults.set(data, forKey: Self.key(window))
        defaults.set(data, forKey: Self.lastKey)
    }

    /// The window's own tabs; for the first window of an app run with none, the last ones.
    func load(window: String, firstWindow: Bool) -> Data? {
        defaults.data(forKey: Self.key(window)) ?? (firstWindow ? defaults.data(forKey: Self.lastKey) : nil)
    }

    func forget(window: String) {
        defaults.removeObject(forKey: Self.key(window))
    }
}
