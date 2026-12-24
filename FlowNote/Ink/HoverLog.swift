import UIKit

/// What iOS asks of the text selection (`TextSelectionView`) while no finger touches it: a Pencil
/// held over the screen cannot be tried in the simulator, so the iPad itself notes it. Each thing
/// once (per build), into the frame log's file (「ログを書き出す」), whether or not frames are
/// recorded. Only kinds of events, touches and interactions: no text, no names. Main thread only.
enum HoverLog {
    private static let defaultsKey = "FlowNoteHoverLogSeen"
    private static let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"
    /// Lines written already (this build's), and what was looked at in this run (a quick key).
    private static var seen: Set<String> = {
        guard let kept = UserDefaults.standard.dictionary(forKey: defaultsKey), kept["build"] as? String == build else { return [] }
        return Set(kept["lines"] as? [String] ?? [])
    }()
    private static var keys: Set<Int> = []

    /// `key`: tells the same thing apart cheaply (asked up to 120 times a second); `line` is only
    /// made the first time.
    static func note(_ key: Int, _ line: () -> String) {
        guard keys.insert(key).inserted else { return }
        let text = line()
        guard seen.count < 80, seen.insert(text).inserted else { return }
        UserDefaults.standard.set(["build": build, "lines": Array(seen)], forKey: defaultsKey)
        FrameLog.shared.append("かざしの記録（版 \(build)） \(text)\n")
    }

    /// The log was cleared: noted anew.
    static func forget() {
        keys.removeAll()
        seen.removeAll()
        UserDefaults.standard.removeObject(forKey: defaultsKey)
    }

    static var linesForTesting: Set<String> { seen }

    static func name(_ type: UIEvent.EventType?) -> String {
        switch type {
        case nil: return "nil"
        case .touches: return "touches"
        case .hover: return "hover"
        case .scroll: return "scroll"
        case .transform: return "transform"
        case .motion: return "motion"
        case .presses: return "presses"
        case .remoteControl: return "remoteControl"
        case .some(let other): return "\(other.rawValue)"
        }
    }

    static func name(_ type: UITouch.TouchType) -> String {
        switch type {
        case .direct: return "direct"
        case .indirect: return "indirect"
        case .pencil: return "pencil"
        case .indirectPointer: return "indirectPointer"
        @unknown default: return "\(type.rawValue)"
        }
    }

    /// The kinds of interactions on `view`.
    static func interactions(_ view: UIView) -> String {
        let names = view.interactions.map { String(describing: type(of: $0)) }
        return names.isEmpty ? "なし" : names.joined(separator: ",")
    }
}
