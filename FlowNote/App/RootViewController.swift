import UIKit

/// Hosts the note and a small switch in the top-right corner to compare the Ink version
/// (default) with the earlier PencilKit version. Each version keeps its own ink while the
/// window is open.
final class RootViewController: UIViewController {
    private lazy var inkNote = InkNoteViewController()
    private lazy var pencilKitNote = PencilKitNoteViewController()
    private let modeSwitch = UISegmentedControl(items: ["Ink", "PencilKit"])
    private var current: UIViewController?

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemGray5

        modeSwitch.selectedSegmentIndex = UserDefaults.standard.string(forKey: "FlowNoteMode") == "PencilKit" ? 1 : 0
        modeSwitch.addTarget(self, action: #selector(modeChanged), for: .valueChanged)
        modeSwitch.backgroundColor = .systemBackground.withAlphaComponent(0.85)
        modeSwitch.translatesAutoresizingMaskIntoConstraints = false
        modeSwitch.accessibilityIdentifier = "modeSwitch"
        view.addSubview(modeSwitch)
        NSLayoutConstraint.activate([
            modeSwitch.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 8),
            modeSwitch.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -12),
        ])
        show(modeSwitch.selectedSegmentIndex == 1 ? pencilKitNote : inkNote)
    }

    @objc private func modeChanged() {
        show(modeSwitch.selectedSegmentIndex == 1 ? pencilKitNote : inkNote)
    }

    private func show(_ child: UIViewController) {
        guard child !== current else { return }
        if let current {
            current.willMove(toParent: nil)
            current.view.removeFromSuperview()
            current.removeFromParent()
        }
        addChild(child)
        child.view.frame = view.bounds
        child.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.insertSubview(child.view, belowSubview: modeSwitch)
        child.didMove(toParent: self)
        current = child
    }
}
