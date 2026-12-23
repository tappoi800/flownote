import UIKit

/// Over the export screen while the files are made: a bar over the whole export and its percent,
/// which note of how many, that note's name, and a small red button that stops it.
final class ExportProgressView: UIView {
    var onStop: (() -> Void)?

    private let card = UIView()
    private let titleLabel = UILabel()
    private let track = UIView()
    private let bar = UIView()
    private let percent = UILabel()
    private let count = UILabel()
    private let name = UILabel()
    private let stop = UIButton(type: .custom)
    private var fraction = 0.0
    private var hasCount = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = PagePanelStyle.background.withAlphaComponent(0.7)
        accessibilityIdentifier = "export.working"
        card.backgroundColor = .white
        card.layer.cornerRadius = 20
        card.layer.cornerCurve = .continuous
        card.layer.shadowColor = UIColor.black.cgColor
        card.layer.shadowOpacity = 0.15
        card.layer.shadowRadius = 16
        card.layer.shadowOffset = CGSize(width: 0, height: 4)
        titleLabel.text = "書き出し中"
        titleLabel.font = .systemFont(ofSize: 17, weight: .semibold)
        titleLabel.textAlignment = .center
        track.backgroundColor = PagePanelStyle.separator
        track.layer.cornerRadius = 3
        track.clipsToBounds = true
        bar.backgroundColor = GlassButton.blue
        bar.layer.cornerRadius = 3
        track.addSubview(bar)
        percent.font = .monospacedDigitSystemFont(ofSize: 15, weight: .semibold)
        percent.textAlignment = .right
        count.font = .monospacedDigitSystemFont(ofSize: 15, weight: .regular)
        count.textAlignment = .center
        name.font = .systemFont(ofSize: 13)
        name.textColor = ExportViewController.grey
        name.textAlignment = .center
        name.lineBreakMode = .byTruncatingMiddle
        for label in [titleLabel, percent, count] { label.textColor = .black }
        // The mark is 22 across, the button 44.
        let disc = UIView(frame: CGRect(x: 11, y: 11, width: 22, height: 22))
        disc.backgroundColor = PagePanelStyle.trashRed
        disc.layer.cornerRadius = 11
        disc.isUserInteractionEnabled = false
        let cross = UIImageView(image: UIImage(systemName: "xmark", withConfiguration: UIImage.SymbolConfiguration(pointSize: 10, weight: .bold)))
        cross.tintColor = .white
        cross.contentMode = .center
        cross.frame = disc.bounds
        disc.addSubview(cross)
        stop.addSubview(disc)
        stop.accessibilityLabel = "中止"
        stop.accessibilityIdentifier = "export.stop"
        stop.addAction(UIAction { [weak self] _ in self?.onStop?() }, for: .touchUpInside)
        addSubview(card)
        for part in [titleLabel, track, percent, count, name, stop] as [UIView] { card.addSubview(part) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func layoutSubviews() {
        super.layoutSubviews()
        let w = min(bounds.width - 32, 340), side: CGFloat = 22
        let h: CGFloat = hasCount ? 144 : 120
        // (Bounds and centre: a card growing keeps its middle.)
        card.frame = CGRect(x: ((bounds.width - w) / 2).rounded(), y: ((bounds.height - h) / 2 + 10).rounded(), width: w, height: h)
        titleLabel.frame = CGRect(x: 48, y: 16, width: w - 96, height: 24)
        stop.frame = CGRect(x: w - 48, y: 6, width: 44, height: 44)
        track.frame = CGRect(x: side, y: 62, width: w - 2 * side - 56, height: 6)
        percent.frame = CGRect(x: w - side - 50, y: 55, width: 50, height: 20)
        count.frame = CGRect(x: side, y: 84, width: w - 2 * side, height: 20)
        name.frame = CGRect(x: side, y: hasCount ? 108 : 86, width: w - 2 * side, height: 18)
        bar.frame = CGRect(x: 0, y: 0, width: track.bounds.width * CGFloat(fraction), height: 6)
    }

    /// `animated`: the bar grows on to the new place (evenly, until the next look).
    func show(_ state: ExportJob.State, animated: Bool) {
        let text = "\(Int(state.fraction * 100))%"
        if percent.text != text {
            percent.text = text
            track.accessibilityValue = text
        }
        count.text = "\(state.note + 1) / \(state.notes)冊目"
        name.text = state.isPacking ? "1つのファイルにまとめています" : state.title
        let several = state.notes > 1
        if several != hasCount || count.isHidden == several {
            hasCount = several
            count.isHidden = !several
            setNeedsLayout()
        }
        guard state.fraction != fraction else { return }
        fraction = state.fraction
        layoutIfNeeded()
        let width = track.bounds.width * CGFloat(fraction)
        UIView.animate(withDuration: animated ? 0.2 : 0, delay: 0, options: [.curveLinear, .beginFromCurrentState, .allowUserInteraction]) {
            self.bar.frame.size.width = width
        }
    }
}

// MARK: - The share sheet in the middle of the window

extension UIActivityViewController {
    /// On iPad: in the middle of the host's window, no arrow, and still there when the window
    /// changes its size or turns. (On iPhone it comes from below, as always.)
    func present(inMiddleBy host: UIViewController) {
        if UIDevice.current.userInterfaceIdiom == .pad, let popover = popoverPresentationController,
           let screen = host.view.window?.rootViewController?.view ?? host.view {
            screen.subviews.filter { $0 is MiddleOfWindow }.forEach { $0.removeFromSuperview() }
            let middle = MiddleOfWindow(frame: screen.bounds)
            screen.addSubview(middle)
            middle.popover = popover
            popover.delegate = middle
            popover.permittedArrowDirections = []
            popover.sourceView = middle
            popover.sourceRect = middle.middle
        }
        host.present(self, animated: true)
    }
}

/// Fills the window, unseen: what the share sheet is placed by.
private final class MiddleOfWindow: UIView, UIPopoverPresentationControllerDelegate {
    weak var popover: UIPopoverPresentationController?
    var middle: CGRect { CGRect(x: bounds.midX - 0.5, y: bounds.midY - 0.5, width: 1, height: 1) }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        isAccessibilityElement = false
        autoresizingMask = [.flexibleWidth, .flexibleHeight]
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard let popover, popover.sourceRect != middle else { return }
        popover.sourceRect = middle
        popover.containerView?.setNeedsLayout()
    }

    func popoverPresentationController(_ controller: UIPopoverPresentationController,
                                       willRepositionPopoverTo rect: UnsafeMutablePointer<CGRect>,
                                       in view: AutoreleasingUnsafeMutablePointer<UIView>) {
        rect.pointee = middle
    }

    func presentationControllerDidDismiss(_ controller: UIPresentationController) { removeFromSuperview() }
}
