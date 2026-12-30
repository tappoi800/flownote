import UIKit

/// Counts the pages that have no memo (or an old one), and what making them costs. Off the main
/// thread; a note whose date and whose memos' date are as before is not read again.
enum AIMemoSurvey {
    struct Target {
        /// nil: not on this device yet.
        var id: UUID?
        var url: URL
        var title: String
        var modified: Date
    }

    /// One note, counted.
    private struct Look: Codable {
        var modified: Date
        var memos: Date?
        var pages = 0
        var blanks = 0
        var done = 0
        /// The pictures' tokens, together.
        var tokens = 0
    }

    // MARK: Which notes (main thread)

    /// The notes themselves (a shortcut is its note), each once; of folders all in them.
    static func targets(_ items: [HomeItem]) -> [Target] {
        let library = NoteLibrary.shared
        var entries: [NoteLibrary.Entry] = []
        for item in items {
            switch item {
            case .note(let entry): entries.append(entry)
            case .folder(let folder):
                let inside = folder.path + "/"
                entries += (library.entries + library.shortcuts).filter { $0.folder == folder.path || $0.folder.hasPrefix(inside) }
            }
        }
        return once(entries)
    }

    static func everything() -> [Target] { once(NoteLibrary.shared.entries) }

    private static func once(_ entries: [NoteLibrary.Entry]) -> [Target] {
        var ids = Set<UUID>(), places = Set<String>()
        var found: [Target] = []
        for entry in entries {
            guard places.insert(entry.key).inserted else { continue }
            if let id = entry.id, !ids.insert(id).inserted { continue }
            found.append(Target(id: entry.id, url: entry.url, title: entry.title, modified: entry.modified))
        }
        return found
    }

    // MARK: Counting

    private static let lock = NSLock()
    private static var kept: [String: Look]?
    private static let place = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("AIMemoLooks.json")

    private static func looks() -> [String: Look] {
        lock.lock()
        defer { lock.unlock() }
        if let kept { return kept }
        let read = (try? Data(contentsOf: place)).flatMap { try? JSONDecoder().decode([String: Look].self, from: $0) } ?? [:]
        kept = read
        return read
    }

    private static func keep(_ new: [String: Look]) {
        guard !new.isEmpty else { return }
        lock.lock()
        defer { lock.unlock() }
        let all = (kept ?? [:]).merging(new) { _, now in now }
        kept = all
        if let data = try? JSONEncoder().encode(all) { try? data.write(to: place, options: .atomic) }
    }

    /// `saves`: what was just written in the open ones is saved first (else counted as it is).
    static func plan(_ targets: [Target], saves: Bool) async -> AIMemoMaker.Plan {
        await AIFolder.prepared()
        var open: [UUID: NoteTOC] = await MainActor.run { () -> [UUID: NoteTOC] in
            if saves { NotificationCenter.default.post(name: .flowNoteFlushEdits, object: nil) }
            return NoteLibrary.shared.openNotes.mapValues { $0.document.toc }
        }
        if saves {
            for target in targets {
                if let id = target.id, open[id] != nil, let now = await AIMemoWork.saved(id) { open[id] = now.toc }
            }
        }
        let model = AISettings.memoModel
        let old = looks()
        var new: [String: Look] = [:]
        let dates = AIFolder.memos.map { AIFolder.files(in: $0) } ?? [:]
        var plan = AIMemoMaker.Plan()
        // (Made in this order: those written in last first.)
        for target in targets.sorted(by: { $0.modified > $1.modified }) {
            if Task.isCancelled { break }
            var look: Look?
            if let id = target.id {
                let name = id.uuidString
                let memos: Date? = dates[name] ?? nil
                let isAway = dates[name] != nil && memos == nil
                if let toc = open[id] {
                    if !isAway { look = count(toc, memos: memos, modified: target.modified) }
                } else if let last = old[name], last.modified == target.modified, last.memos == memos, !isAway {
                    look = last
                } else if !isAway, AILibrary.isHere(target.url.appendingPathComponent(NoteFormat.tocFile)),
                          let toc = try? NoteFileStore.readTOC(at: target.url) {
                    look = count(toc, memos: memos, modified: target.modified)
                    new[name] = look
                }
                if isAway { _ = AIMemoStore.shared.isAway(id) }
            }
            guard let look else {
                plan.away += 1
                plan.items.append(AIMemoWork.Item(note: target.id, url: target.url, title: target.title, pages: 0, only: nil))
                continue
            }
            plan.blanks += look.blanks
            plan.done += look.done
            guard look.pages > 0 else { continue }
            plan.pages += look.pages
            plan.notes += 1
            plan.cost += cost(look, model)
            plan.items.append(AIMemoWork.Item(note: target.id, url: target.url, title: target.title, pages: look.pages, only: nil))
        }
        keep(new)
        return plan
    }

    private static func count(_ toc: NoteTOC, memos: Date?, modified: Date) -> Look {
        autoreleasepool { () -> Look in
            var look = Look(modified: modified, memos: memos)
            let file = memos == nil ? nil : AIMemoStore.shared.file(toc.id)
            for page in toc.pages {
                if file?.pages[page.id.uuidString]?.hash == AIMemoFile.hash(page, toc) {
                    look.done += 1
                } else if AIMemoFile.isBlank(page, toc) {
                    look.blanks += 1
                } else {
                    look.pages += 1
                    look.tokens += tokens(page)
                }
            }
            return look
        }
    }

    /// A page's picture: a token per 28 × 28 pixels.
    private static func tokens(_ page: NotePage) -> Int {
        let width = AIPageDrawing.width(page)
        let height = page.width > 0 ? width * CGFloat(page.height / page.width) : width
        return Int((width / 28).rounded(.up) * (height / 28).rounded(.up))
    }

    /// About: the pictures, the words around each, the answers.
    private static func cost(_ look: Look, _ model: AIModel) -> Double {
        let words = model.cost(AIUsage(input: 800, output: 700)) * Double(look.pages)
        let pictures = model.cost(AIUsage(input: 1000)) * Double(look.tokens) / 1000
        return words + pictures
    }
}

/// "AIメモを作る", wherever it is pressed: counted, asked, begun.
@MainActor
enum AIMemoAsk {
    static func ask(_ targets: [AIMemoSurvey.Target], from host: UIViewController, started: (() -> Void)? = nil) {
        guard AIKey.isSet else {
            let how = "設定の「AIに聞く」で API キーを入れると使えます。"
            return host.present(ConfirmDialog(title: "API キーがありません", message: how, action: nil), animated: true)
        }
        let window = host.view.aiWindow
        var work: Task<Void, Never>?
        let waiting = AIWaiting("数えています…", on: host) { work?.cancel() }
        work = Task { [weak host] in
            let plan = await AIMemoSurvey.plan(targets, saves: true)
            guard !Task.isCancelled else { return }
            waiting.end { [weak host] in
                guard let host, host.view.window != nil, host.presentedViewController == nil else { return }
                host.present(dialog(plan, window: window, started: started), animated: true)
            }
        }
    }

    private static func number(_ value: Int) -> String {
        NumberFormatter.localizedString(from: NSNumber(value: value), number: .decimal)
    }

    private static func dialog(_ plan: AIMemoMaker.Plan, window: String, started: (() -> Void)?) -> ConfirmDialog {
        var also: [String] = []
        if plan.blanks > 0 { also.append("白紙の\(number(plan.blanks))ページは送りません。") }
        if plan.done > 0 { also.append("できている\(number(plan.done))ページは、そのまま使います。") }
        guard !plan.items.isEmpty else {
            let why = plan.done > 0 ? "前に作ったときから変わったページはありません。" : "メモを作るページはありません。"
            return ConfirmDialog(title: "AIメモを作る必要はありません", message: ([why] + also).joined(separator: "\n"), action: nil)
        }
        var lines: [String] = []
        if plan.pages > 0 {
            let cost = "約\(AISettings.dollars(plan.cost))（\(AISettings.memoModel.title)）"
            lines.append("\(number(plan.notes))冊・\(number(plan.pages))ページ、\(cost)")
            lines.append("ページの画像を Anthropic に送ります。")
        }
        if plan.away > 0 {
            let more = plan.pages > 0 ? "上の数と金額には入っていません。" : "ページの数と金額は、まだ分かりません。"
            lines.append("まだ端末にない\(number(plan.away))冊は、落としてから作ります。\(more)")
        }
        let message = (lines + also).joined(separator: "\n")
        return ConfirmDialog(title: "AIメモを作りますか？", message: message, action: "作る", destructive: false) {
            AIMemoMaker.shared.start(plan, window: window)
            started?()
        }
    }
}

/// "メモがないページ：1,240ページ（85冊）［まとめて作る］": all notes. Counted when it comes on
/// the screen (`count`), in the background.
final class AIMemoMissingView: UIStackView {
    weak var host: UIViewController?
    /// Its height may be another now.
    var onChange: (() -> Void)?
    private let label = UILabel()
    private let button = UIButton(type: .system)
    private var counting: Task<Void, Never>?
    private var observers: [NSObjectProtocol] = []
    private var wasWorking = false

    init() {
        super.init(frame: .zero)
        axis = .vertical
        alignment = .center
        spacing = 10
        label.numberOfLines = 0
        label.textAlignment = .center
        label.font = .preferredFont(forTextStyle: .subheadline)
        label.textColor = .secondaryLabel
        var config = UIButton.Configuration.tinted()
        config.title = "まとめて作る"
        config.cornerStyle = .capsule
        button.configuration = config
        button.accessibilityIdentifier = "ai.makeAll"
        button.addAction(UIAction { [weak self] _ in self?.ask() }, for: .touchUpInside)
        button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        addArrangedSubview(label)
        addArrangedSubview(button)
        button.isHidden = true
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: AIMemoMaker.changed, object: nil, queue: .main) { [weak self] _ in
            guard let self, self.window != nil, AIMemoMaker.shared.isWorking != self.wasWorking else { return }
            self.count()
        })
        observers.append(center.addObserver(forName: .flowNoteLibraryChecked, object: nil, queue: .main) { [weak self] _ in
            guard let self, self.window != nil else { return }
            self.count()
        })
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError("init(coder:) is not used") }

    deinit {
        counting?.cancel()
        observers.forEach(NotificationCenter.default.removeObserver)
    }

    private func show(_ text: String, button shows: Bool) {
        guard label.text != text || button.isHidden == shows else { return }
        label.text = text
        button.isHidden = !shows
        onChange?()
    }

    func count() {
        counting?.cancel()
        wasWorking = AIMemoMaker.shared.isWorking
        isHidden = !AIKey.isSet
        guard !isHidden else { return }
        guard !wasWorking else { return show("AIメモを作っています…", button: false) }
        show("数えています…", button: false)
        let library = NoteLibrary.shared
        let targets = AIMemoSurvey.everything()
        // (The list of notes is not there yet: counted when it is.)
        guard !targets.isEmpty || library.isFresh else { return }
        counting = Task { [weak self] in
            let plan = await AIMemoSurvey.plan(targets, saves: false)
            guard !Task.isCancelled else { return }
            self?.show(plan)
        }
    }

    private func show(_ plan: AIMemoMaker.Plan) {
        func number(_ value: Int) -> String { NumberFormatter.localizedString(from: NSNumber(value: value), number: .decimal) }
        var lines: [String] = []
        if plan.pages > 0 { lines.append("メモがないページ：\(number(plan.pages))ページ（\(number(plan.notes))冊）") }
        if plan.away > 0 { lines.append("確認できていないノート：\(number(plan.away))冊") }
        if lines.isEmpty { lines.append("すべてのノートにメモがあります") }
        show(lines.joined(separator: "\n"), button: !plan.items.isEmpty)
    }

    private func ask() {
        guard let host else { return }
        AIMemoAsk.ask(AIMemoSurvey.everything(), from: host)
    }
}
