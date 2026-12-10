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
    /// The picture and the field: moved up together over the keyboard (`layout`); the keyboard's
    /// layout guide moves them with the keyboard's own animation.
    private let middle = UIView()
    private let picture = UIImageView()
    let nameField = UITextField()
    private var creating = false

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
        // Lays the screen out again whenever the keyboard moves (inside its animation).
        let follower = UIView()
        follower.isHidden = true
        follower.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(follower)
        NSLayoutConstraint.activate([
            follower.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            follower.widthAnchor.constraint(equalToConstant: 1),
            follower.topAnchor.constraint(equalTo: view.topAnchor),
            follower.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor),
        ])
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
        let guide = view.keyboardLayoutGuide.layoutFrame
        // The keyboard is up when its guide is taller than the safe area's bottom inset.
        let keyboardTop = guide.height > view.safeAreaInsets.bottom + 1 ? guide.minY : nil
        let placed = Self.layout(in: view.bounds, keyboardTop: keyboardTop)
        picture.frame = placed.picture
        picture.isHidden = placed.picture.height < 1
        nameField.frame = placed.field
    }

    static let fieldGap: CGFloat = 16
    /// Under the × and ✓.
    static var buttonsBottom: CGFloat { closeCentre.y + GlassButton.size / 2 + 12 }

    /// Where the picture and the field go in `bounds`. With no keyboard (or one below the field)
    /// they are where Goodnotes has them; else the field sits `fieldGap` over the keyboard and the
    /// picture over it, made smaller (down to nothing) when there is no room for it under the
    /// buttons. The field never goes under the buttons.
    static func layout(in bounds: CGRect, keyboardTop: CGFloat?) -> (picture: CGRect, field: CGRect) {
        let w = bounds.width
        let fieldWidth = min(field.width, w - 40)
        let gap = fieldTop - (pictureTop + picture.height)
        var top = fieldTop
        if let keyboardTop {
            top = max(buttonsBottom, min(fieldTop, keyboardTop - fieldGap - field.height))
        }
        let fieldFrame = CGRect(x: (w - fieldWidth) / 2, y: top, width: fieldWidth, height: field.height)
        // The picture: as big as it is, keeping its gap to the field; smaller when the space
        // between the buttons and the field is too low for it.
        let room = top - buttonsBottom
        let shownGap = min(gap, max(room * 0.15, 8))
        let height = min(picture.height, max(0, room - shownGap))
        let scale = height / picture.height
        let pictureWidth = picture.width * scale
        let pictureFrame = CGRect(x: (w - pictureWidth) / 2, y: top - shownGap - height, width: pictureWidth, height: height)
        return (height < 24 ? CGRect(x: w / 2, y: top, width: 0, height: 0) : pictureFrame, fieldFrame)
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
