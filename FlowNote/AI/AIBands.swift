import UIKit

/// The small bands at the bottom of a window, in the middle: what a question asked in it (or
/// memos being made) is doing, then what came of it. They take no touches themselves — the Pencil
/// writes right through them — a tap of a finger on one is looked for on the window's root view.
final class AIBandStack: UIView, UIGestureRecognizerDelegate {
    private enum Item {
        case run(AIRun)
        case job(AIMemoMaker.Job)
    }

    private enum Part { case body, action, close }

    private let sessionID: String
    private weak var root: RootViewController?
    private var items: [Item] = []
    private var bands: [AIBand] = []
    private var observers: [NSObjectProtocol] = []

    init(sessionID: String) {
        self.sessionID = sessionID
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        isHidden = true
        // Over whatever comes on the window (not in the order of its views).
        layer.zPosition = 900
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    deinit { observers.forEach(NotificationCenter.default.removeObserver) }

    func start(in root: RootViewController) {
        self.root = root
        root.view.addSubview(self)
        // (A press, not a tap: a button under a band would keep a tap for itself.)
        let tap = UILongPressGestureRecognizer(target: self, action: #selector(pressed(_:)))
        tap.minimumPressDuration = 0
        tap.allowedTouchTypes = [UITouch.TouchType.direct, .indirectPointer].map { NSNumber(value: $0.rawValue) }
        tap.delegate = self
        root.view.addGestureRecognizer(tap)
        for name in [AIRunner.changed, AIMemoMaker.changed] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in self?.refresh() })
        }
        refresh()
    }

    /// The bands as things are, in their place.
    func refresh() {
        guard let root, superview != nil else { return }
        let jobs = AIMemoMaker.shared.jobs.filter { $0.window == sessionID && $0.state != .stopped }.map(Item.job)
        let runs = AIRunner.shared.runs.filter { $0.window == sessionID && !AIRunner.shared.isWatched($0.chat) }.map(Item.run)
        items = Array((jobs + runs).suffix(3))
        guard !items.isEmpty else {
            isHidden = true
            return
        }
        isHidden = false
        while bands.count < items.count {
            let band = AIBand()
            addSubview(band)
            bands.append(band)
        }
        let window = root.view.bounds
        let most = min(window.width - 24, 520)
        var y: CGFloat = 0
        for (index, band) in bands.enumerated() {
            guard index < items.count else {
                band.isHidden = true
                continue
            }
            band.isHidden = false
            let said = words(items[index])
            band.show(said.text, action: said.action)
            let width = min(band.wantedWidth, most)
            band.frame = CGRect(x: (most - width) / 2, y: y, width: width, height: AIBand.height)
            y += AIBand.height + 8
        }
        let height = y - 8
        frame = CGRect(x: (window.width - most) / 2, y: window.height - root.aiBandInset - height, width: most, height: height)
    }

    private func words(_ item: Item) -> (text: String, action: String?) {
        switch item {
        case .run(let run):
            switch run.state {
            case .working: return (run.status, nil)
            case .ended(let found): return (found ? "見つかりました" : "見つかりませんでした", "開く")
            case .failed(let why): return (why, "もう一度")
            }
        case .job(let job):
            let now = job.status, notes = job.items.count, isOne = notes == 1
            switch job.state {
            case .working:
                if now.waits { return ("通信を待っています…（続きから自動で再開します）", nil) }
                let left = now.minutesLeft.map { "・残り" + Self.time($0) } ?? ""
                let pages = "\(Self.number(now.made))/\(Self.number(now.total))"
                if isOne { return ("\(job.items[0].title) のAIメモを作っています… \(pages)\(left)", nil) }
                return ("AIメモを作っています… \(Self.number(now.note))/\(Self.number(notes))冊（\(pages)ページ）\(left)", nil)
            case .ended:
                var bad: [String] = []
                if now.failedPages > 0 { bad.append("できなかったページ：\(now.failedPages)") }
                if now.failedNotes > 0 { bad.append("できなかったノート：\(now.failedNotes)冊") }
                let made = notes - now.failedNotes
                guard made > 0, now.failedPages == 0 || now.failedPages < now.made else { return (bad.joined(separator: "、"), nil) }
                let done = isOne ? "AIメモができました" : "AIメモができました（\(made)冊）"
                return (([done] + bad).joined(separator: "　"), isOne ? "見る" : nil)
            case .failed(let why): return ("AIメモ：\(why)", "続ける")
            case .stopped: return ("", nil)
            }
        }
    }

    private static func number(_ value: Int) -> String {
        NumberFormatter.localizedString(from: NSNumber(value: value), number: .decimal)
    }

    private static func time(_ minutes: Int) -> String {
        if minutes >= 60 { return "約\(Int((Double(minutes) / 60).rounded()))時間" }
        return minutes > 10 ? "約\(min((minutes + 4) / 5 * 5, 55))分" : "約\(max(minutes, 1))分"
    }

    // MARK: Taps

    private func part(at point: CGPoint) -> (Item, Part)? {
        guard !isHidden else { return nil }
        for (index, item) in items.enumerated() where index < bands.count && bands[index].frame.contains(point) {
            let x = point.x - bands[index].frame.minX
            if x > bands[index].closeX { return (item, .close) }
            return (item, x > bands[index].actionX ? .action : .body)
        }
        return nil
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        touch.type != .pencil && part(at: touch.location(in: self)) != nil
    }

    /// What is under a band waits for whether it was a tap on the band.
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
        other is UITapGestureRecognizer
    }

    /// Where the finger went down.
    private var down: Part?

    @objc private func pressed(_ press: UILongPressGestureRecognizer) {
        let now = part(at: press.location(in: self))
        if press.state == .began { down = now?.1 }
        guard press.state == .ended, let (item, part) = now, part == down, let root else { return }
        switch item {
        case .run(let run): pressed(run, part, root)
        case .job(let job): pressed(job, part, root)
        }
    }

    private func pressed(_ run: AIRun, _ part: Part, _ root: RootViewController) {
        switch (run.state, part) {
        case (.working, .close):
            AIStopAlert.ask(root) { AIRunner.shared.stop(run) }
        case (.working, _):
            break
        case (_, .close):
            AIRunner.shared.putAway(run)
        case (.failed, .action):
            AIRunner.shared.retry(run.chat, window: sessionID)
        default:
            AIRunner.shared.putAway(run)
            root.showAIChat(run.chat)
        }
    }

    private func pressed(_ job: AIMemoMaker.Job, _ part: Part, _ root: RootViewController) {
        switch (job.state, part) {
        case (.working, .close):
            AIStopAlert.ask(root, title: "AIメモを作るのをやめますか？", message: "できた分は残り、続きから始められます。") {
                if job.state == .working { AIMemoMaker.shared.stop(job) }
            }
        case (.working, _):
            break
        case (_, .close):
            AIMemoMaker.shared.putAway(job)
        case (.failed, .action):
            AIMemoMaker.shared.goOn(job)
        case (.ended, _):
            AIMemoMaker.shared.putAway(job)
            let one = job.items[0]
            if job.items.count == 1, job.status.failedNotes == 0 { root.showAIMemos(of: one.note, at: one.url) }
        default:
            break
        }
    }
}

/// One band: a line, what can be pressed, ×.
private final class AIBand: UIView {
    static let height: CGFloat = 44
    private static let font = UIFont.systemFont(ofSize: 15, weight: .medium)
    private let label = UILabel()
    private let action = UILabel()
    private let close = UIImageView(image: UIImage(systemName: "xmark", withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold)))

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = UIColor(white: 0.16, alpha: 0.96)
        layer.cornerRadius = Self.height / 2
        layer.cornerCurve = .continuous
        label.font = Self.font
        label.textColor = .white
        label.lineBreakMode = .byTruncatingMiddle
        action.font = .systemFont(ofSize: 15, weight: .bold)
        action.textColor = UIColor(red: 0.55, green: 0.78, blue: 1, alpha: 1)
        action.textAlignment = .center
        close.tintColor = UIColor(white: 1, alpha: 0.8)
        close.contentMode = .center
        for part in [label, action, close] as [UIView] { addSubview(part) }
        isAccessibilityElement = true
        accessibilityIdentifier = "ai.band"
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func show(_ text: String, action title: String?) {
        guard label.text != text || action.text != title else { return }
        label.text = text
        action.text = title
        accessibilityLabel = [text, title ?? ""].joined(separator: " ")
        setNeedsLayout()
    }

    private var actionWidth: CGFloat { action.text == nil ? 0 : ceil(action.intrinsicContentSize.width) + 24 }
    var wantedWidth: CGFloat { 20 + ceil(label.intrinsicContentSize.width) + actionWidth + Self.height + 4 }
    /// Where what can be pressed, and ×, begin.
    var closeX: CGFloat { bounds.width - Self.height }
    var actionX: CGFloat { action.text == nil ? closeX : closeX - actionWidth }

    override func layoutSubviews() {
        super.layoutSubviews()
        close.frame = CGRect(x: closeX, y: 0, width: Self.height, height: bounds.height)
        action.frame = CGRect(x: actionX, y: 0, width: actionWidth, height: bounds.height)
        label.frame = CGRect(x: 20, y: 0, width: max(actionX - 24, 0), height: bounds.height)
    }
}
