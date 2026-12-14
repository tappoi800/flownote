import UIKit

// MARK: - CI: a tab sent to another window

extension RootViewController {
    private static var scenarioStarted = false

    /// CI (`-FlowNoteCIWindowScenario <name>`, run by WindowScenarioUITests, which makes a window
    /// small with ⌘M when the label says `step=minimize…`): windows made, then 「別ウィンドウで開く」
    /// for the note 窓テスト, the windows before and after written to window-scenario-<name>.json
    /// (each window: on screen or not, place, size, key or not, tabs).
    /// - one: W1 (窓テスト), a window W2 made and closed before → a new window.
    /// - small: W1 (窓テスト), W2 made small → a new window; W2 as it was.
    /// - back: W1 (窓テスト2) behind W2 (窓テスト, the one sent) → W1.
    /// - three: W1 (窓テスト2) behind, W2 (窓テスト), W3 made last and made small → W1.
    /// - front-<way>: as three, W1 then brought to the front that way (`ciBringForward`).
    /// Copy is on in all.
    func runWindowScenario(_ name: String) {
        guard !Self.scenarioStarted else { return }
        Self.scenarioStarted = true
        if name.hasPrefix("front-") { Self.ciFrontWay = String(name.dropFirst(6)) }
        // 93-<scenario>: the same, sent as build 93 did it (to compare).
        Self.ciBuild93 = name.hasPrefix("93-")
        let scenario = Self.ciBuild93 ? String(name.dropFirst(3)) : name
        CIWindows.watch()
        CIWindows.step = "setup"
        let app = UIApplication.shared
        guard let mine = view.window?.windowScene?.session else { return }
        // Windows of earlier runs closed: this one alone.
        for session in app.openSessions where session !== mine { app.requestSceneSessionDestruction(session, options: nil) }
        if name == "reset" {
            CIWindows.step = "done"
            return finishCIRun()
        }
        let library = NoteLibrary.shared
        CIWindows.step = "setup-notes"
        library.refreshList { [weak self] _ in
            // Made on the first run; their ids are known once the list is read again.
            if !library.entries.contains(where: { $0.title == "窓テスト" }) { _ = try? library.createBlank(title: "窓テスト", pages: 2, in: "") }
            if !library.entries.contains(where: { $0.title == "窓テスト2" }) { _ = try? library.createBlank(title: "窓テスト2", pages: 1, in: "") }
            library.refreshList { [weak self] _ in
            guard let self else { return }
            guard let sent = library.entries.first(where: { $0.title == "窓テスト" })?.url,
                  let other = library.entries.first(where: { $0.title == "窓テスト2" })?.url,
                  let sentID = library.id(of: sent), let otherID = library.id(of: other) else {
                return self.ciFail(name, "the notes 窓テスト / 窓テスト2 could not be made")
            }
            CIWindows.step = "setup-restore"
            // Once the remembered tabs are back (closing and opening tabs meanwhile is undone by them).
            Self.ciWait(60, until: { !self.ciRestoring }) { _ in DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                self.ciCloseAllTabs()
                Self.ciSetup = []
                var names = [mine.persistentIdentifier: "W1"]
                var minimized = "-"
                let finish = { (source: UISceneSession, copy: Bool, expected: String) in
                    self.ciSendAndRecord(name, source: source, copy: copy, expected: expected, names: names, minimized: minimized)
                }
                // Each window made smaller than the screen (by the UI test, as a person does) once it is there.
                let made = { (id: UUID, title: String, window: String, then: @escaping (UISceneSession) -> Void) in
                    Self.ciNewWindow(opening: id, title: title) { session in
                        guard let session else { return self.ciFail(name, "\(window) was not made") }
                        names[session.persistentIdentifier] = window
                        Self.ciResize(session, window) { then(session) }
                    }
                }
                Self.ciResize(mine, "W1") {
                    switch scenario {
                    case "one":
                        self.openNote(at: sent, fades: false) {
                            made(otherID, "窓テスト2", "W2") { w2 in
                                // Closed as the window's close does it (iPadOS may keep its session).
                                CIWindows.step = "close-W2"
                                UIApplication.shared.requestSceneSessionDestruction(w2, options: nil)
                                Self.ciWait(15, until: { w2.scene == nil }) { ok in
                                    Self.ciSetup.append(ok ? "W2: closed" : "W2: still connected")
                                    DispatchQueue.main.asyncAfter(deadline: .now() + 3) { finish(mine, true, "new") }
                                }
                            }
                        }
                    case "back":
                        self.openNote(at: other, fades: false) {
                            made(sentID, "窓テスト", "W2") { w2 in finish(w2, true, "W1") }
                        }
                    case "small":
                        self.openNote(at: sent, fades: false) {
                            made(otherID, "窓テスト2", "W2") { w2 in
                                // Made small only: as build 93 (to W2 while it is connected, else a new window).
                                Self.ciMinimize(w2, "W2") { minimized = $0; finish(mine, true, w2.scene == nil ? "new" : "W2") }
                            }
                        }
                    case "three", _ where name.hasPrefix("front-"):
                        self.openNote(at: other, fades: false) {
                            made(sentID, "窓テスト", "W2") { w2 in
                                made(otherID, "窓テスト2", "W3") { w3 in
                                    // Build 93 took the one used last, W3 (made small but connected).
                                    Self.ciMinimize(w3, "W3") { minimized = $0; finish(w2, true, Self.ciBuild93 && w3.scene != nil ? "W3" : "W1") }
                                }
                            }
                        }
                    default:
                        self.ciFail(name, "no such scenario")
                    }
                }
            } }
            }
        }
    }

    /// What making the windows smaller came to (in the report).
    private static var ciSetup: [String] = []
    /// front-<way>: how the window a tab was handed to is brought forward, and what came of it.
    static var ciFrontWay: String?
    /// 93-<scenario>: 「別ウィンドウで開く」 as build 93 did it.
    static var ciBuild93 = false
    static var ciFrontResult = "-"

    /// One way of bringing an existing window to the front (CI tries each; none is used by the
    /// app until one leaves every other window as it was):
    /// - plain: `requestSceneSessionActivation(session, nil, nil)`
    /// - requesting: with options naming the window asking (`requestingScene`)
    /// - standard: those options with `UIWindowSceneStandardPlacement`
    static func ciBringForward(_ target: UIWindowScene, from mine: UIWindowScene?, way: String) {
        var options: UIWindowScene.ActivationRequestOptions?
        switch way {
        case "plain": options = nil
        case "requesting", "standard":
            let made = UIWindowScene.ActivationRequestOptions()
            made.requestingScene = mine
            if way == "standard" { made.placement = UIWindowSceneStandardPlacement() }
            options = made
        default:
            ciFrontResult = "no such way"
            return
        }
        ciFrontResult = "asked"
        UIApplication.shared.requestSceneSessionActivation(target.session, userActivity: nil, options: options) { error in
            ciFrontResult = "error: \(error.localizedDescription)"
        }
    }

    private static func ciCoversScreen(_ session: UISceneSession) -> Bool {
        guard let scene = session.scene as? UIWindowScene else { return false }
        let space = scene.coordinateSpace
        return space.convert(space.bounds, to: scene.screen.coordinateSpace).insetBy(dx: -1, dy: -1).contains(scene.screen.bounds)
    }

    /// A window covering the screen: the UI test asked (`step=resize-W…`) to drag its corner in.
    private static func ciResize(_ session: UISceneSession, _ name: String, then: @escaping () -> Void) {
        guard ciCoversScreen(session) else {
            ciSetup.append("\(name): smaller than the screen when made")
            return then()
        }
        CIWindows.step = "resize-\(name)"
        ciWait(25, until: { !ciCoversScreen(session) }) { ok in
            ciSetup.append(ok ? "\(name): made smaller" : "\(name): still the whole screen")
            CIWindows.step = "resized-\(name)"
            DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: then)
        }
    }

    private func ciFail(_ name: String, _ why: String) {
        CIWindows.step = "done"
        let report: [String: Any] = ["scenario": name, "failed": why]
        CIWindows.result = (try? JSONSerialization.data(withJSONObject: report)).map { String(decoding: $0, as: UTF8.self) } ?? ""
        if let data = try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted]) {
            try? data.write(to: ciDocuments.appendingPathComponent("window-scenario-\(name).json"))
        }
        finishCIRun()
    }

    /// The windows before, 「別ウィンドウで開く」 from `source` (its open tab: 窓テスト), the windows 6 s after.
    private func ciSendAndRecord(_ name: String, source: UISceneSession, copy: Bool, expected: String, names: [String: String], minimized: String) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
            guard let self else { return }
            guard let root = Self.ciRoot(source), let note = root.ciOpenNote, note.title == "窓テスト" else {
                return self.ciFail(name, "the source window does not show 窓テスト")
            }
            CIWindows.step = "before"
            let before = Self.ciWindows(names)
            // What build 94 did here: any other session (connected or not) took the tab, the
            // one on screen used last first, else the one used last of all.
            let others = UIApplication.shared.openSessions.filter { $0 !== source }
            let used = SceneDelegate.windowsUsed
            func rank(_ s: UISceneSession) -> Int { used.firstIndex(of: s.persistentIdentifier) ?? .max }
            let shown = others.filter { $0.scene?.activationState == .foregroundActive || $0.scene?.activationState == .foregroundInactive }
            let old = (shown.isEmpty ? others : shown).min { rank($0) < rank($1) }
            let build94 = old.map { names[$0.persistentIdentifier] ?? String($0.persistentIdentifier.prefix(8)) + ($0.scene == nil ? " (not connected)" : " (connected)") } ?? "new window"
            root.openInOtherWindow(note, copy: copy)
            DispatchQueue.main.asyncAfter(deadline: .now() + 6) { [weak self] in
                guard let self else { return }
                let report: [String: Any] = ["scenario": name, "source": names[source.persistentIdentifier] ?? "?", "copy": copy,
                                             "expected": expected, "minimized": minimized, "build94": build94,
                                             "front": Self.ciFrontWay ?? "-", "frontResult": Self.ciFrontResult,
                                             "before": before, "after": Self.ciWindows(names), "setup": Self.ciSetup]
                CIWindows.result = (try? JSONSerialization.data(withJSONObject: report)).map { String(decoding: $0, as: UTF8.self) } ?? ""
                if let data = try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted]) {
                    try? data.write(to: self.ciDocuments.appendingPathComponent("window-scenario-\(name).json"))
                }
                CIWindows.step = "done"
                self.finishCIRun()
            }
        }
    }

    private static func ciRoot(_ session: UISceneSession) -> RootViewController? {
        (session.scene as? UIWindowScene)?.windows.compactMap { $0.rootViewController as? RootViewController }.first
    }

    /// Polls `done` every 0.25 s for up to `timeout` s.
    private static func ciWait(_ timeout: Double, until done: @escaping () -> Bool, then: @escaping (Bool) -> Void) {
        let end = Date().addingTimeInterval(timeout)
        func check() {
            if done() { return then(true) }
            if Date() > end { return then(false) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: check)
        }
        check()
    }

    /// A new window (asked of iPadOS, as when there is no other window) with the note in a tab.
    private static func ciNewWindow(opening id: UUID, title: String, then: @escaping (UISceneSession?) -> Void) {
        let known = Set(UIApplication.shared.openSessions.map(\.persistentIdentifier))
        let activity = NSUserActivity(activityType: openNoteActivity)
        activity.userInfo = ["noteID": id.uuidString]
        UIApplication.shared.requestSceneSessionActivation(nil, userActivity: activity, options: nil)
        var made: UISceneSession?
        ciWait(15, until: {
            made = UIApplication.shared.openSessions.first { !known.contains($0.persistentIdentifier) }
            guard let found = made, let root = ciRoot(found) else { return false }
            return root.ciOpenNote?.title == title
        }) { _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { then(made) }
        }
    }

    /// Waits for the UI test to make `session`'s window small (⌘M, as a person does); says what came of it.
    private static func ciMinimize(_ session: UISceneSession, _ name: String, then: @escaping (String) -> Void) {
        CIWindows.step = "minimize-\(name)"
        ciWait(40, until: {
            guard let scene = session.scene else { return true }
            return scene.activationState == .background || scene.activationState == .unattached
        }) { ok in
            let state = session.scene.map { "connected, state \($0.activationState.rawValue)" } ?? "disconnected"
            CIWindows.step = "minimized"
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                let now = session.scene.map { "connected, state \($0.activationState.rawValue)" } ?? "disconnected"
                then(ok ? "\(name): \(state), 3 s later \(now)" : "\(name): not made small (\(state))")
            }
        }
    }

    /// Every window (named W1, W2, …): connected or not, its state (`activationState`: 0 in front
    /// and active, 1 in front and inactive, 2 in the background), its place and size on the
    /// screen, whether that is the whole screen, its tabs and the open one (a window not
    /// connected: its remembered tabs).
    private static func ciWindows(_ names: [String: String]) -> [[String: Any]] {
        UIApplication.shared.openSessions.map { session -> [String: Any] in
            var row: [String: Any] = ["name": names[session.persistentIdentifier] ?? String(session.persistentIdentifier.prefix(8))]
            if let scene = session.scene as? UIWindowScene, let root = ciRoot(session) {
                let space = scene.coordinateSpace, screen = scene.screen.bounds
                let f = space.convert(space.bounds, to: scene.screen.coordinateSpace)
                let tabs = root.ciTabs
                row["connected"] = true
                row["state"] = scene.activationState.rawValue
                row["frame"] = [f.minX, f.minY, f.width, f.height].map { Double($0.rounded()) }
                row["wholeScreen"] = f.insetBy(dx: -1, dy: -1).contains(screen)
                row["tabs"] = tabs.titles
                row["open"] = tabs.selected ?? -1
                row["key"] = scene.windows.contains { $0.isKeyWindow }
            } else {
                let tabs = ciRememberedTabs(session.persistentIdentifier)
                row["connected"] = false
                row["state"] = -1
                row["tabs"] = tabs.titles
                row["open"] = tabs.selected ?? -1
            }
            return row
        }.sorted { ($0["name"] as? String ?? "") < ($1["name"] as? String ?? "") }
    }
}
