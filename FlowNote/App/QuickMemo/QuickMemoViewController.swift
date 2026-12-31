import UIKit
import UIKit.UIGestureRecognizerSubclass

/// The quick memo's screen, over the whole window (not one of its tabs): ×, 「クイックメモ」, a new
/// memo and 「保存」 where a note has its tabs; under them the same editor as any note's.
/// `RootViewController` opens, changes and closes it.
final class QuickMemoViewController: UIViewController {
    var record: QuickMemo.Open
    private(set) var editor: InkNoteViewController?
    var note: NoteDocument? { editor?.note }
    /// A new memo is being made: nothing is written in the old one meanwhile.
    var isBusy = false {
        didSet {
            content.isUserInteractionEnabled = !isBusy
            bar.isReady = editor != nil && !isBusy
        }
    }

    var onClose: (() -> Void)?
    var onNew: (() -> Void)?
    var onSave: (() -> Void)?

    private let band = UIView()
    private let bar: QuickMemoBar
    private let content = UIView()
    private var themeObserver: NSObjectProtocol?

    init(record: QuickMemo.Open) {
        self.record = record
        bar = QuickMemoBar(usual: record.usual)
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    deinit { themeObserver.map(NotificationCenter.default.removeObserver) }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemGray5
        view.accessibilityViewIsModal = true
        view.accessibilityIdentifier = "quickMemo"
        band.backgroundColor = ChromeStyle.band
        themeObserver = NotificationCenter.default.addObserver(forName: Theme.changed, object: nil, queue: .main) { [weak self] _ in
            self?.band.backgroundColor = ChromeStyle.band
            self?.bar.showTheme()
        }
        bar.close.addAction(UIAction { [weak self] _ in self?.onClose?() }, for: .touchUpInside)
        bar.add.addAction(UIAction { [weak self] _ in self?.onNew?() }, for: .touchUpInside)
        bar.save.addAction(UIAction { [weak self] _ in self?.onSave?() }, for: .touchUpInside)
        for part in [content, band, bar] as [UIView] {
            part.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(part)
        }
        NSLayoutConstraint.activate([
            band.topAnchor.constraint(equalTo: view.topAnchor),
            band.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            band.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            band.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            bar.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            bar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            bar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            bar.heightAnchor.constraint(equalToConstant: ChromeStyle.tabStripHeight),
            content.topAnchor.constraint(equalTo: bar.bottomAnchor),
            content.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            content.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
    }

    /// The memo to write in, in place of the one before.
    func show(_ next: InkNoteViewController) {
        loadViewIfNeeded()
        if let old = editor {
            old.willMove(toParent: nil)
            old.view.removeFromSuperview()
            old.removeFromParent()
        }
        editor = next
        addChild(next)
        next.view.frame = content.bounds
        next.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        content.addSubview(next.view)
        next.didMove(toParent: self)
        bar.isReady = !isBusy
    }
}

/// The row where a note has its tabs.
private final class QuickMemoBar: UIView {
    let close = UIButton(type: .system)
    let add = UIButton(type: .system)
    let save = UIButton(type: .system)
    private let title = UILabel()
    var isReady = false { didSet { showReady() } }

    init(usual: Bool) {
        super.init(frame: .zero)
        directionalLayoutMargins = .zero
        title.text = QuickMemo.name
        title.font = ChromeStyle.tabFont
        title.textColor = .white
        title.textAlignment = .center
        title.accessibilityTraits = .header
        close.accessibilityLabel = "閉じる"
        close.accessibilityIdentifier = "quickMemo.close"
        add.accessibilityLabel = "新しいメモ"
        add.accessibilityIdentifier = "quickMemo.new"
        add.tintColor = .white
        save.setTitle("保存", for: .normal)
        save.titleLabel?.font = .systemFont(ofSize: 15, weight: .semibold)
        save.tintColor = .white
        save.accessibilityIdentifier = "quickMemo.save"
        add.isHidden = usual
        save.isHidden = usual
        for part in [title, close, add, save] as [UIView] { addSubview(part) }
        showTheme()
        showReady()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func showTheme() {
        backgroundColor = ChromeStyle.band
        close.setImage(ChromeStyle.icon("quickclose"), for: .normal)
        close.tintColor = ChromeStyle.home
        add.setImage(ChromeStyle.icon("quicknew"), for: .normal)
    }

    private func showReady() {
        for button in [add, save] {
            button.isEnabled = isReady
            button.alpha = isReady ? 1 : 0.4
        }
    }

    /// × is where the tabs have the home mark (`TabStripView`): right of the window's own buttons.
    private var closeX: CGFloat {
        let safe = safeAreaInsets.left
        if #available(iOS 26.0, *) {
            let controls = layoutGuide(for: .margins(cornerAdaptation: .horizontal)).layoutFrame.minX
            if controls > safe + 1 { return controls + ChromeStyle.homeAfterControls }
        }
        return safe + ChromeStyle.homeCentre
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let height = ChromeStyle.tabHeight, top = bounds.height - height
        close.frame = CGRect(x: closeX - 22, y: top, width: 44, height: height)
        let right = bounds.width - safeAreaInsets.right - 8
        save.frame = CGRect(x: right - 56, y: top, width: 56, height: height)
        add.frame = CGRect(x: save.frame.minX - 48, y: top, width: 44, height: height)
        let width = ceil(title.intrinsicContentSize.width)
        // In the middle of the window (in a very narrow one, between the buttons).
        let from = close.frame.maxX, to = add.isHidden ? right : add.frame.minX
        let x = max(min((bounds.width - width) / 2, to - width), from)
        title.frame = CGRect(x: x, y: top, width: max(min(width, to - x), 0), height: height)
    }
}

extension UIBarButtonItem {
    /// The home screen's button for the quick memo.
    static func quickMemo(from screen: UIViewController) -> UIBarButtonItem {
        let item = UIBarButtonItem(image: HomeIcon.image("chrome-quickmemo"), primaryAction: UIAction { [weak screen] _ in
            (screen?.view.window?.rootViewController as? RootViewController)?.openQuickMemo()
        })
        item.accessibilityLabel = QuickMemo.name
        item.accessibilityIdentifier = "home.quickMemo"
        return item
    }
}

/// 「保存しました　名前をつける」 for a moment after a memo is closed. It takes no touches itself
/// (the Pencil writes through it, and it goes then); a finger on it is looked for on the window.
final class QuickMemoBand: UIView, UIGestureRecognizerDelegate {
    private static let height: CGFloat = 38
    private let label = UILabel()
    private let action = UILabel()
    private weak var root: RootViewController?
    private var onName: (() -> Void)?
    private var showing = 0
    private lazy var press: UILongPressGestureRecognizer = {
        // (A press, not a tap: a button under the band would keep a tap for itself.)
        let press = UILongPressGestureRecognizer(target: self, action: #selector(pressed(_:)))
        press.minimumPressDuration = 0
        press.allowedTouchTypes = [UITouch.TouchType.direct, .indirectPointer].map { NSNumber(value: $0.rawValue) }
        press.delegate = self
        return press
    }()
    private lazy var pencil: PencilWatch = {
        let watch = PencilWatch(target: nil, action: nil)
        watch.onDown = { [weak self] in self?.hide() }
        return watch
    }()

    init() {
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        layer.zPosition = 899
        backgroundColor = UIColor(white: 0.16, alpha: 0.96)
        layer.cornerRadius = Self.height / 2
        layer.cornerCurve = .continuous
        label.text = "保存しました"
        label.font = .systemFont(ofSize: 14, weight: .medium)
        label.textColor = .white
        action.text = "名前をつける"
        action.font = .systemFont(ofSize: 14, weight: .bold)
        action.textColor = UIColor(red: 0.55, green: 0.78, blue: 1, alpha: 1)
        action.textAlignment = .center
        addSubview(label)
        addSubview(action)
        isAccessibilityElement = true
        accessibilityLabel = "保存しました　名前をつける"
        accessibilityTraits = .button
        accessibilityIdentifier = "quickMemo.band"
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func accessibilityActivate() -> Bool {
        name()
        return true
    }

    func show(in root: RootViewController, onName: @escaping () -> Void) {
        hide()
        self.root = root
        self.onName = onName
        showing += 1
        let now = showing
        alpha = 1
        root.view.addSubview(self)
        root.view.addGestureRecognizer(press)
        root.view.addGestureRecognizer(pencil)
        place()
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
            guard let self, self.showing == now, self.superview != nil else { return }
            UIView.animate(withDuration: 0.25, animations: { self.alpha = 0 }, completion: { _ in
                if self.showing == now { self.hide() }
            })
        }
    }

    func hide() {
        guard superview != nil else { return }
        showing += 1
        onName = nil
        removeFromSuperview()
        press.view?.removeGestureRecognizer(press)
        pencil.view?.removeGestureRecognizer(pencil)
    }

    /// At the bottom in the middle, over the AI bands when there are some.
    func place() {
        guard let root, superview != nil else { return }
        let words = ceil(label.intrinsicContentSize.width), button = ceil(action.intrinsicContentSize.width) + 28
        let size = CGSize(width: 18 + words + button, height: Self.height), window = root.view.bounds
        frame = CGRect(x: ((window.width - size.width) / 2).rounded(), y: window.height - root.aiBandInset - root.aiBandsHeight - size.height,
                       width: size.width, height: size.height)
        label.frame = CGRect(x: 18, y: 0, width: words, height: size.height)
        action.frame = CGRect(x: 18 + words, y: 0, width: button, height: size.height)
    }

    private func name() {
        let act = onName
        hide()
        act?()
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        touch.type != .pencil && bounds.contains(touch.location(in: self))
    }

    /// What is under the band waits for whether it was a tap on the band.
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
        other is UITapGestureRecognizer
    }

    @objc private func pressed(_ press: UILongPressGestureRecognizer) {
        guard press.state == .ended, action.frame.contains(press.location(in: self)) else { return }
        name()
    }
}

/// Sees the Pencil come down anywhere, and keeps nothing from anyone.
private final class PencilWatch: UIGestureRecognizer {
    var onDown: (() -> Void)?

    override init(target: Any?, action: Selector?) {
        super.init(target: target, action: action)
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
        allowedTouchTypes = [NSNumber(value: UITouch.TouchType.pencil.rawValue)]
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        state = .failed
        DispatchQueue.main.async { [weak self] in self?.onDown?() }
    }

    override func canPrevent(_ preventedGestureRecognizer: UIGestureRecognizer) -> Bool { false }
    override func canBePrevented(by preventingGestureRecognizer: UIGestureRecognizer) -> Bool { false }
}

/// 設定 → クイックメモ.
final class QuickMemoSettingsViewController: UITableViewController {
    override func viewDidLoad() {
        super.viewDidLoad()
        title = QuickMemo.name
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "cell")
    }

    override func numberOfSections(in tableView: UITableView) -> Int { QuickMemo.mode == .new ? 2 : 1 }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        section == 0 ? QuickMemo.Mode.allCases.count : QuickMemo.Span.allCases.count
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        section == 0 ? "開き方" : "続きを開く時間"
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        section == 0 ? nil : "最後に書いてからこの時間のうちは、同じメモの続きを開きます。"
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "cell", for: indexPath)
        var content = cell.defaultContentConfiguration()
        let isOn: Bool
        if indexPath.section == 0 {
            let mode = QuickMemo.Mode.allCases[indexPath.row]
            content.text = mode.title
            isOn = mode == QuickMemo.mode
            cell.accessibilityIdentifier = "quickMemo.mode.\(mode.rawValue)"
        } else {
            let span = QuickMemo.Span.allCases[indexPath.row]
            content.text = span.title
            isOn = span == QuickMemo.span
            cell.accessibilityIdentifier = "quickMemo.span.\(span.rawValue)"
        }
        cell.contentConfiguration = content
        cell.accessoryType = isOn ? .checkmark : .none
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        if indexPath.section == 0 {
            QuickMemo.mode = QuickMemo.Mode.allCases[indexPath.row]
        } else {
            QuickMemo.span = QuickMemo.Span.allCases[indexPath.row]
        }
        tableView.reloadData()
    }
}
