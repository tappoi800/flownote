import UIKit

/// The new-folder screen (Goodnotes' layout, measured on its screen): over the whole window, the
/// home screen blurred behind it. At the top × (closes, makes nothing), "新規フォルダ" and ✓; in
/// the middle the folder's picture (the theme's, 178 × 152.5), and under it the name field (576.5
/// × 30, round ends), the keyboard up at once. ✓ makes the folder where the list is ("名称未設定"
/// when the name is empty; a number after a name already there).
final class NewFolderViewController: UIViewController, UITextFieldDelegate {
    static let closeCentre = CGPoint(x: 100.5, y: 53.5)
    static let doneRight: CGFloat = 32.25
    static let titleCentre: CGFloat = 53.25
    static let picture = CGSize(width: 178, height: 152.5)
    static let pictureTop: CGFloat = 246.5
    static let field = CGSize(width: 576.5, height: 30)
    static let fieldTop: CGFloat = 444.5
    static let emptyName = "名称未設定"

    private let folder: String
    private let onCreated: (Result<URL, Error>) -> Void
    private let blur = UIVisualEffectView(effect: UIBlurEffect(style: .systemUltraThinMaterialLight))
    private let closeButton = GlassButton(.close)
    let doneButton = GlassButton(.done)
    private let titleLabel = UILabel()
    /// The picture and the field: moved up together when the keyboard would cover the field.
    private let middle = UIView()
    private let picture = UIImageView()
    let nameField = UITextField()
    private var keyboardTop: CGFloat?
    private var creating = false
    private var observers: [NSObjectProtocol] = []

    deinit { observers.forEach(NotificationCenter.default.removeObserver) }

    /// The folder goes into `folder` ("" the top); `onCreated` gets it (after the screen has gone).
    init(folder: String, onCreated: @escaping (Result<URL, Error>) -> Void) {
        self.folder = folder
        self.onCreated = onCreated
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .overFullScreen
        modalTransitionStyle = .crossDissolve
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        view.accessibilityIdentifier = "newFolder"
        view.addSubview(blur)
        titleLabel.text = "新規フォルダ"
        titleLabel.font = .systemFont(ofSize: 17, weight: .semibold)
        titleLabel.textAlignment = .center
        closeButton.accessibilityIdentifier = "newFolder.close"
        closeButton.addAction(UIAction { [weak self] _ in self?.close() }, for: .touchUpInside)
        doneButton.accessibilityIdentifier = "newFolder.done"
        doneButton.addAction(UIAction { [weak self] _ in self?.create() }, for: .touchUpInside)
        picture.image = HomeFolderPicture.image(size: Self.picture)
        picture.contentMode = .scaleAspectFit
        picture.isAccessibilityElement = false
        nameField.backgroundColor = .white
        nameField.layer.cornerRadius = Self.field.height / 2
        nameField.layer.borderWidth = 1
        nameField.layer.borderColor = NewItemColors.fieldEdge.cgColor
        nameField.font = .systemFont(ofSize: 17)
        nameField.textAlignment = .center
        nameField.attributedPlaceholder = NSAttributedString(string: Self.emptyName,
                                                             attributes: [.foregroundColor: NewItemColors.placeholder])
        nameField.returnKeyType = .done
        nameField.delegate = self
        nameField.accessibilityIdentifier = "newFolder.name"
        middle.addSubview(picture)
        middle.addSubview(nameField)
        for part in [middle, closeButton, doneButton, titleLabel] as [UIView] { view.addSubview(part) }
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: UIResponder.keyboardWillChangeFrameNotification, object: nil,
                                            queue: .main) { [weak self] note in self?.keyboardMoved(note) })
        observers.append(center.addObserver(forName: UIResponder.keyboardWillHideNotification, object: nil,
                                            queue: .main) { [weak self] note in self?.keyboardMoved(note, hiding: true) })
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        nameField.becomeFirstResponder()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let w = view.bounds.width, size = GlassButton.size
        blur.frame = view.bounds
        closeButton.frame = CGRect(x: Self.closeCentre.x - size / 2, y: Self.closeCentre.y - size / 2, width: size, height: size)
        doneButton.frame = CGRect(x: w - Self.doneRight - size / 2, y: Self.closeCentre.y - size / 2, width: size, height: size)
        titleLabel.frame = CGRect(x: 160, y: Self.titleCentre - 12, width: w - 320, height: 24)
        middle.frame = view.bounds
        picture.frame = CGRect(x: (w - Self.picture.width) / 2, y: Self.pictureTop, width: Self.picture.width, height: Self.picture.height)
        let fieldWidth = min(Self.field.width, w - 40)
        nameField.frame = CGRect(x: (w - fieldWidth) / 2, y: Self.fieldTop, width: fieldWidth, height: Self.field.height)
        placeMiddle()
    }

    /// Up as far as the keyboard needs (the field 20 over it), never past the buttons.
    private func placeMiddle() {
        guard let keyboardTop else { return middle.transform = .identity }
        let needed = nameField.frame.maxY + 20 - keyboardTop
        let most = Self.pictureTop - (Self.closeCentre.y + GlassButton.size / 2 + 12)
        middle.transform = CGAffineTransform(translationX: 0, y: -min(max(needed, 0), most))
    }

    private func keyboardMoved(_ note: Notification, hiding: Bool = false) {
        if hiding {
            keyboardTop = nil
        } else if let end = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect {
            let frame = view.convert(end, from: nil)
            keyboardTop = frame.minY < view.bounds.maxY ? frame.minY : nil
        }
        let duration = note.userInfo?[UIResponder.keyboardAnimationDurationUserInfoKey] as? Double ?? 0.25
        UIView.animate(withDuration: duration) { self.placeMiddle() }
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        create()
        return false
    }

    /// The name to make the folder with ("名称未設定" for an empty one).
    static func folderName(_ typed: String?) -> String {
        let name = (typed ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? emptyName : name
    }

    private func close() {
        nameField.resignFirstResponder()
        dismiss(animated: true)
    }

    private func create() {
        guard !creating else { return }
        creating = true
        doneButton.isEnabled = false
        NoteLibrary.shared.createFolder(named: Self.folderName(nameField.text), in: folder) { [weak self] result in
            guard let self else { return }
            self.nameField.resignFirstResponder()
            let done = self.onCreated
            self.dismiss(animated: true) { done(result) }
        }
    }
}
