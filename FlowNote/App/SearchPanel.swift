import UIKit

/// The look of search in a note, measured on Goodnotes' screen (points).
enum SearchStyle {
    /// The panel: 375 wide (its edge line included), from under the tool bar to the bottom.
    static let panelWidth: CGFloat = 375
    static var panelBackground: UIColor { ThemeColor.color("search.panelBackground", ThemeColor.hex(0xFAF7F3)) }
    static var panelEdge: UIColor { ThemeColor.color("search.panelEdge", ThemeColor.hex(0xD6CCC2)) }
    /// "検索" (17 pt semibold) centred 31 from the top; × centred 37.5 from the right.
    static let titleCentre: CGFloat = 31
    static let closeCentreFromRight: CGFloat = 37.5
    /// The field: 16 in, 60.5 from the top, 43 high, fully round, white with a soft shadow; the
    /// magnifier centred 22 in, the text from 41.5 (15 pt), the clear button (17 round, black
    /// with a white ×) centred 24.5 from its right.
    static let fieldTop: CGFloat = 60.5
    static let fieldHeight: CGFloat = 43
    static let side: CGFloat = 16
    /// The results start 16 under the field; each page 128 high.
    static let listGap: CGFloat = 16
    static let rowHeight: CGFloat = 128
    /// "Page N" (17 pt semibold) from 21.5, its top 10 in; the text around the match (13 pt,
    /// up to 4 lines, 16.75 apart) from 20, 44 down; the picture 110 square, 9.5 from the top
    /// and 9.5 from the right.
    static let pageX: CGFloat = 21.5
    static let textX: CGFloat = 20
    static let textTop: CGFloat = 44
    static let lineHeight: CGFloat = 16.75
    static let picture: CGFloat = 110
    static let pictureInset: CGFloat = 9.5
    /// The chosen page's row; the line between rows (16 in at both ends).
    static var chosen: UIColor { ThemeColor.color("search.chosen", ThemeColor.hex(0xE6DCD2)) }
    static var line: UIColor { ThemeColor.color("search.line", ThemeColor.hex(0xE6DED5)) }
    /// The colour behind a match (in the list's text); on the page and in the pictures it is
    /// laid over the page (`markOver`), which comes out the same on white and keeps text dark.
    static var match: UIColor { ThemeColor.color("search.match", ThemeColor.hex(0xF7E3C8)) }
    static var markOver: UIColor { ThemeColor.color("search.markOver", ThemeColor.hex(0xD9771E, alpha: 0.2)) }
    /// The foot: 48 high (above the bottom's safe area), nearly white with the list showing
    /// through; "一致するものがN件見つかりました" (13 pt grey) and ‹ › (28 round, a pale fill
    /// with a coloured chevron, 7 apart, 8 from the panel's right; 16 from the strip's).
    static let footHeight: CGFloat = 48
    static var message: UIColor { ThemeColor.color("search.message", ThemeColor.hex(0x8C8279)) }
    static var stepFill: UIColor { ThemeColor.color("search.stepFill", ThemeColor.hex(0xF3E2CF)) }
    static var stepMark: UIColor { ThemeColor.color("search.stepMark", ThemeColor.hex(0xC2611A)) }
    static let stepSize: CGFloat = 28
    /// The strip left at the bottom when the panel is closed: 60 high (above the safe area),
    /// white at 90 % (the note shows through); "閉じる" (14 pt, `closeBlue`) 17.5 in, the search word in a
    /// grey box (13 pt, 25 high, 8.5 around the text, 15.5 after "閉じる").
    static let stripHeight: CGFloat = 60
    static let stripBackground = UIColor(white: 1, alpha: 0.9)
    static var closeBlue: UIColor { ThemeColor.color("search.closeBlue", ThemeColor.hex(0xC2611A)) }
    static let chip = UIColor(white: 0, alpha: 0.09)
    static let chipText = UIColor(white: 0.45, alpha: 1)
    /// How the panel comes and goes, the strip too (as a tool switch).
    static let duration: TimeInterval = ChromeStyle.switchDuration

    static func messageText(_ count: Int) -> String {
        count == 0 ? "一致するものは見つかりませんでした" : "一致するものが\(count)件見つかりました"
    }

    /// The ranges of `text` that match `query` the way search matches (full / half width,
    /// case and spaces do not matter).
    static func matchRanges(of query: String, in text: String) -> [NSRange] {
        let key = SearchIndex.normalize(query)
        guard !key.isEmpty else { return [] }
        var folded = ""
        var owners: [String.Index] = []  // for each character of `folded`, the character of `text` it came from
        for i in text.indices {
            let part = SearchIndex.normalize(String(text[i]))
            folded += part
            owners += Array(repeating: i, count: part.count)
        }
        var result: [NSRange] = []
        var from = folded.startIndex
        while from < folded.endIndex, let range = folded.range(of: key, range: from..<folded.endIndex) {
            let a = folded.distance(from: folded.startIndex, to: range.lowerBound)
            let b = folded.distance(from: folded.startIndex, to: range.upperBound) - 1
            let start = owners[a], end = text.index(after: owners[b])
            result.append(NSRange(start..<end, in: text))
            from = range.upperBound
        }
        return result
    }

    /// The text around the matches with the matches coloured.
    static func highlighted(_ text: String, query: String) -> NSAttributedString {
        let style = NSMutableParagraphStyle()
        style.minimumLineHeight = lineHeight
        style.maximumLineHeight = lineHeight
        style.lineBreakMode = .byCharWrapping
        let result = NSMutableAttributedString(string: text, attributes: [
            .font: UIFont.systemFont(ofSize: 13), .foregroundColor: UIColor.black, .paragraphStyle: style,
        ])
        for range in matchRanges(of: query, in: text) {
            result.addAttribute(.backgroundColor, value: match, range: range)
        }
        return result
    }

    /// A step button: ‹ or ›.
    static func stepButton(_ forward: Bool, _ action: @escaping () -> Void) -> UIButton {
        let b = UIButton(type: .custom, primaryAction: UIAction { _ in action() })
        let symbol = UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold)
        b.setImage(UIImage(systemName: forward ? "chevron.right" : "chevron.left", withConfiguration: symbol), for: .normal)
        b.tintColor = stepMark
        b.backgroundColor = stepFill
        b.layer.cornerRadius = stepSize / 2
        b.accessibilityLabel = forward ? "次の一致" : "前の一致"
        b.accessibilityIdentifier = forward ? "search.next" : "search.previous"
        return b
    }
}

/// One page of results: its hits (in page order), what the row shows.
struct SearchPageRow {
    var pageID: UUID
    var pageIndex: Int
    /// The indices of its hits in the whole list.
    var hits: [Int]
    var text: String

    /// The hits grouped by page, in page order (several matches on a page make one row; their
    /// lines once each).
    static func rows(_ hits: [NoteSearch.Hit]) -> [SearchPageRow] {
        var rows: [SearchPageRow] = []
        for (i, hit) in hits.enumerated() {
            if let last = rows.last, last.pageID == hit.pageID {
                rows[rows.count - 1].hits.append(i)
                if !last.text.components(separatedBy: "\n").contains(hit.snippet) {
                    rows[rows.count - 1].text += "\n" + hit.snippet
                }
            } else {
                rows.append(SearchPageRow(pageID: hit.pageID, pageIndex: hit.pageIndex, hits: [i], text: hit.snippet))
            }
        }
        return rows
    }
}

/// The picture of the part of a page around a match: the page (background and ink) with every
/// match on it coloured, the match's text about as large as the list's titles.
enum SearchPicture {
    private static let queue = DispatchQueue(label: "flownote.search-pictures", qos: .userInitiated)

    /// The part of the page shown: `side` points square on screen; the match 30 % in from the
    /// left and 35 % down, kept on the page where it can be.
    static func region(around mark: CGRect, page: CGSize, side: CGFloat) -> CGRect {
        let scale = min(max(20 / max(mark.height, 1), 0.4), 3)
        let size = side / scale
        var x = mark.minX - 0.3 * size, y = mark.midY - 0.35 * size
        x = min(max(x, 0), max(page.width - size, 0))
        y = min(max(y, 0), max(page.height - size, 0))
        return CGRect(x: x, y: y, width: size, height: size)
    }

    static func draw(note: NoteDocument, pageID: UUID, around mark: CGRect, marks: [CGRect], side: CGFloat,
                     done: @escaping (UIImage?) -> Void) {
        guard let index = note.toc.pages.firstIndex(where: { $0.id == pageID }) else { return done(nil) }
        let page = note.toc.pages[index]
        let size = CGSize(width: page.width, height: page.height)
        let region = region(around: mark, page: size, side: side)
        let paper = note.paper(of: page), pdf = note.pdfPage(of: page), overlay = note.overlayPage(of: page)
        let fit = page.background.kind == .template, unit = note.toc.unitWidth, images = note.images
        let render: ([PageStroke]) -> Void = { ink in
            queue.async {
                let format = UIGraphicsImageRendererFormat()
                format.scale = 2
                let scale = side / region.width
                let image = UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format).image { context in
                    let cg = context.cgContext
                    UIColor.white.setFill()
                    cg.fill(CGRect(x: 0, y: 0, width: side, height: side))
                    cg.scaleBy(x: scale, y: scale)
                    cg.translateBy(x: -region.minX, y: -region.minY)
                    PageArt.draw(paper: paper, pdf: pdf, fitPDF: fit, size: size, overlay: overlay, in: cg)
                    SearchStyle.markOver.setFill()
                    for m in marks { cg.fill(m.insetBy(dx: -1.5, dy: -1)) }
                    InkDrawing.draw(ink, unit: CGFloat(unit) / 1000, images: images, in: cg)
                }
                DispatchQueue.main.async { done(image) }
            }
        }
        if let ink = note.cachedInk(index) { return render(ink) }
        note.loadInk(index) { [weak note] in
            guard let note, let index = note.toc.pages.firstIndex(where: { $0.id == pageID }) else { return done(nil) }
            render(note.cachedInk(index) ?? [])
        }
    }
}

/// A page of results: "Page N", the text around the matches, the picture at the right.
final class SearchHitCell: UITableViewCell {
    static let id = "searchHit"
    let pageLabel = UILabel()
    let textView = UILabel()
    let picture = UIImageView()
    private let line = UIView()
    var showsLine = true { didSet { line.isHidden = !showsLine } }
    var pictureFor: UUID?

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        backgroundColor = .clear
        selectionStyle = .none
        pageLabel.font = .systemFont(ofSize: 17, weight: .semibold)
        pageLabel.textColor = .black
        textView.numberOfLines = 4
        picture.backgroundColor = .white
        picture.contentMode = .scaleToFill
        picture.clipsToBounds = true
        line.backgroundColor = SearchStyle.line
        for v in [pageLabel, textView, picture, line] { contentView.addSubview(v) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    var isChosen = false { didSet { backgroundColor = isChosen ? SearchStyle.chosen : .clear } }

    override func layoutSubviews() {
        super.layoutSubviews()
        let w = contentView.bounds.width, h = contentView.bounds.height
        let p = SearchStyle.picture, inset = SearchStyle.pictureInset
        picture.frame = CGRect(x: w - inset - p, y: inset, width: p, height: p)
        pageLabel.frame = CGRect(x: SearchStyle.pageX, y: 10, width: picture.frame.minX - 15 - SearchStyle.pageX, height: 22)
        let textWidth = picture.frame.minX - 15 - SearchStyle.textX
        let fits = textView.sizeThatFits(CGSize(width: textWidth, height: .greatestFiniteMagnitude)).height
        textView.frame = CGRect(x: SearchStyle.textX, y: SearchStyle.textTop, width: textWidth,
                                height: min(fits, 4 * SearchStyle.lineHeight + 1))
        line.frame = CGRect(x: SearchStyle.side, y: h - 1, width: w - 2 * SearchStyle.side, height: 1)
    }
}

/// The search panel, out of the left edge under the tool bar: "検索" and ×, the field, the pages
/// with matches, and at the foot how many there are with ‹ ›. Runs the search as the word is
/// typed (off the main thread); the note is told which match to show.
final class SearchPanelView: UIView, UITableViewDataSource, UITableViewDelegate, UITextFieldDelegate {
    private let note: NoteDocument
    private let titleLabel = UILabel()
    private let closeButton = UIButton(type: .system)
    private let fieldBox = UIView()
    private let magnifier = UIImageView()
    let field = UITextField()
    private let clearButton = UIButton(type: .custom)
    let table = UITableView(frame: .zero, style: .plain)
    private let foot = UIVisualEffectView(effect: UIBlurEffect(style: .extraLight))
    private let footShade = UIView()
    let messageLabel = UILabel()
    private lazy var previousButton = SearchStyle.stepButton(false) { [weak self] in self?.onStep?(-1) }
    private lazy var nextButton = SearchStyle.stepButton(true) { [weak self] in self?.onStep?(1) }
    private let edge = UIView()

    private(set) var hits: [NoteSearch.Hit] = []
    private(set) var rows: [SearchPageRow] = []
    private(set) var query = ""
    private(set) var current: Int?
    private var pictures: [UUID: UIImage] = [:]
    private var generation = 0
    private static let queue = DispatchQueue(label: "flownote.search", qos: .userInitiated)

    var onClose: (() -> Void)?
    /// New results for the word typed (all of them; empty for none).
    var onResults: (([NoteSearch.Hit], String) -> Void)?
    /// A page of results was tapped: go to this hit.
    var onChoose: ((Int) -> Void)?
    var onStep: ((Int) -> Void)?

    init(note: NoteDocument) {
        self.note = note
        super.init(frame: .zero)
        backgroundColor = SearchStyle.panelBackground
        accessibilityIdentifier = "searchPanel"
        titleLabel.text = "検索"
        titleLabel.font = .systemFont(ofSize: 17, weight: .semibold)
        titleLabel.textAlignment = .center
        closeButton.setImage(UIImage(systemName: "xmark", withConfiguration: UIImage.SymbolConfiguration(pointSize: 17, weight: .regular)),
                             for: .normal)
        closeButton.tintColor = .black
        closeButton.accessibilityLabel = "検索パネルを閉じる"
        closeButton.accessibilityIdentifier = "search.closePanel"
        closeButton.addAction(UIAction { [weak self] _ in self?.onClose?() }, for: .touchUpInside)
        fieldBox.backgroundColor = .white
        fieldBox.layer.cornerRadius = SearchStyle.fieldHeight / 2
        fieldBox.layer.shadowColor = UIColor.black.cgColor
        fieldBox.layer.shadowOpacity = 0.07
        fieldBox.layer.shadowRadius = 6
        fieldBox.layer.shadowOffset = CGSize(width: 0, height: 1)
        fieldBox.layer.borderColor = UIColor(white: 0, alpha: 0.06).cgColor
        fieldBox.layer.borderWidth = 0.5
        magnifier.image = UIImage(systemName: "magnifyingglass", withConfiguration: UIImage.SymbolConfiguration(pointSize: 17, weight: .medium))
        magnifier.tintColor = .black
        magnifier.contentMode = .center
        field.font = .systemFont(ofSize: 15)
        field.textColor = .black
        field.returnKeyType = .search
        field.autocorrectionType = .no
        field.delegate = self
        field.accessibilityIdentifier = "search.field"
        field.addAction(UIAction { [weak self] _ in self?.queryChanged() }, for: .editingChanged)
        let clearImage = UIImage(systemName: "xmark.circle.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 17))
        clearButton.setImage(clearImage?.withRenderingMode(.alwaysOriginal).withTintColor(.black), for: .normal)
        clearButton.accessibilityLabel = "消去"
        clearButton.accessibilityIdentifier = "search.clear"
        clearButton.addAction(UIAction { [weak self] _ in
            self?.field.text = ""
            self?.queryChanged()
        }, for: .touchUpInside)
        clearButton.isHidden = true
        table.backgroundColor = .clear
        table.separatorStyle = .none
        table.rowHeight = SearchStyle.rowHeight
        table.dataSource = self
        table.delegate = self
        table.keyboardDismissMode = .onDrag
        table.register(SearchHitCell.self, forCellReuseIdentifier: SearchHitCell.id)
        footShade.backgroundColor = UIColor(white: 1, alpha: 0.75)
        foot.contentView.addSubview(footShade)
        messageLabel.font = .systemFont(ofSize: 13)
        messageLabel.textColor = SearchStyle.message
        messageLabel.textAlignment = .right
        messageLabel.adjustsFontSizeToFitWidth = true
        messageLabel.minimumScaleFactor = 0.8
        for v in [messageLabel, previousButton, nextButton] as [UIView] { foot.contentView.addSubview(v) }
        edge.backgroundColor = SearchStyle.panelEdge
        for v in [table, titleLabel, closeButton, fieldBox, foot, edge] as [UIView] { addSubview(v) }
        for v in [magnifier, field, clearButton] as [UIView] { fieldBox.addSubview(v) }
        updateFoot()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func layoutSubviews() {
        super.layoutSubviews()
        let w = bounds.width - 1, h = bounds.height
        edge.frame = CGRect(x: w, y: 0, width: 1, height: h)
        titleLabel.frame = CGRect(x: 60, y: SearchStyle.titleCentre - 11, width: w - 120, height: 22)
        closeButton.frame = CGRect(x: w - SearchStyle.closeCentreFromRight - 22, y: SearchStyle.titleCentre - 22, width: 44, height: 44)
        fieldBox.frame = CGRect(x: SearchStyle.side, y: SearchStyle.fieldTop, width: w - 2 * SearchStyle.side, height: SearchStyle.fieldHeight)
        let fw = fieldBox.bounds.width, fh = fieldBox.bounds.height
        magnifier.frame = CGRect(x: 22 - 12, y: fh / 2 - 12, width: 24, height: 24)
        clearButton.frame = CGRect(x: fw - 24.5 - 22, y: fh / 2 - 22, width: 44, height: 44)
        field.frame = CGRect(x: 41.5, y: 0, width: fw - 41.5 - 48, height: fh)
        let footHeight = SearchStyle.footHeight + safeAreaInsets.bottom
        foot.frame = CGRect(x: 0, y: h - footHeight, width: w, height: footHeight)
        footShade.frame = foot.bounds
        let s = SearchStyle.stepSize, cy = SearchStyle.footHeight / 2
        nextButton.frame = CGRect(x: w - 8 - s, y: cy - s / 2, width: s, height: s)
        previousButton.frame = CGRect(x: nextButton.frame.minX - 7 - s, y: cy - s / 2, width: s, height: s)
        messageLabel.frame = CGRect(x: 16, y: cy - 10, width: previousButton.frame.minX - 15.5 - 16, height: 20)
        let top = SearchStyle.fieldTop + SearchStyle.fieldHeight + SearchStyle.listGap
        table.frame = CGRect(x: 0, y: top, width: w, height: h - top)
        table.contentInset.bottom = footHeight
        table.verticalScrollIndicatorInsets.bottom = footHeight
    }

    /// The field takes the cursor (the word can be changed at once).
    func focus() { field.becomeFirstResponder() }

    /// A word put in from outside (the home search); `run` searches it.
    func setQuery(_ text: String) {
        field.text = text
        clearButton.isHidden = text.isEmpty
    }

    private func queryChanged() {
        let text = field.text ?? ""
        clearButton.isHidden = text.isEmpty
        run(text)
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        textField.resignFirstResponder()
        return true
    }

    /// Searches the note for `text` (off the main thread); the latest word wins.
    func run(_ text: String) {
        generation += 1
        let mine = generation
        let toc = note.toc, url = note.url
        Self.queue.async {
            let found = NoteSearch.search(text, toc: toc, note: url)
            DispatchQueue.main.async { [weak self] in
                guard let self, mine == self.generation else { return }
                self.show(found, query: text)
                self.onResults?(found, text)
            }
        }
    }

    /// Shows `hits` for `text` (also used by tests and the CI screens).
    func show(_ found: [NoteSearch.Hit], query text: String) {
        hits = found
        query = text
        rows = SearchPageRow.rows(found)
        pictures.removeAll()
        current = nil
        table.reloadData()
        updateFoot()
    }

    /// Hit `index` is the one shown: its page's row is chosen (and scrolled to if `scroll`).
    func setCurrent(_ index: Int?, scroll: Bool) {
        current = index
        for case let cell as SearchHitCell in table.visibleCells {
            guard let path = table.indexPath(for: cell) else { continue }
            style(cell, row: path.row)
        }
        if scroll, let row = chosenRow {
            table.scrollToRow(at: IndexPath(row: row, section: 0), at: .none, animated: true)
        }
        updateFoot()
    }

    var chosenRow: Int? {
        guard let current else { return nil }
        return rows.firstIndex { $0.hits.contains(current) }
    }

    private func updateFoot() {
        messageLabel.text = query.isEmpty ? "" : SearchStyle.messageText(hits.count)
        let on = !hits.isEmpty
        foot.isHidden = query.isEmpty
        previousButton.isEnabled = on
        nextButton.isEnabled = on
    }

    // MARK: Table

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { rows.count }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: SearchHitCell.id, for: indexPath) as! SearchHitCell
        let row = rows[indexPath.row]
        let number = note.toc.pages.firstIndex(where: { $0.id == row.pageID }).map { $0 + 1 } ?? row.pageIndex + 1
        cell.pageLabel.text = "Page \(number)"
        cell.textView.attributedText = SearchStyle.highlighted(row.text, query: query)
        cell.accessibilityIdentifier = "search.row.\(indexPath.row)"
        style(cell, row: indexPath.row)
        cell.pictureFor = row.pageID
        cell.picture.image = pictures[row.pageID]
        if cell.picture.image == nil, let first = row.hits.first, hits.indices.contains(first) {
            let hit = hits[first]
            let marks = row.hits.flatMap { hits[$0].marks.isEmpty ? hits[$0].rects : hits[$0].marks }
            let around = hit.marks.first ?? hit.rects.first ?? .zero
            SearchPicture.draw(note: note, pageID: row.pageID, around: around, marks: marks, side: SearchStyle.picture) { [weak self, weak cell] image in
                guard let self else { return }
                self.pictures[row.pageID] = image
                if cell?.pictureFor == row.pageID { cell?.picture.image = image }
            }
        }
        return cell
    }

    private func style(_ cell: SearchHitCell, row: Int) {
        let chosen = chosenRow
        cell.isChosen = row == chosen
        // No line next to the chosen row (its grey reaches the edges).
        cell.showsLine = row != chosen && row + 1 != chosen && row < rows.count - 1
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        guard let first = rows[indexPath.row].hits.first else { return }
        field.resignFirstResponder()
        onChoose?(first)
    }
}

/// What stays at the bottom of the note when the panel is closed with ×: "閉じる", the search
/// word in its box (tap: the panel again, the cursor in its field), how many matches and ‹ ›.
/// The note shows through it.
final class SearchStripView: UIView {
    let closeButton = UIButton(type: .system)
    let chip = UIButton(type: .custom)
    let messageLabel = UILabel()
    private lazy var previousButton = SearchStyle.stepButton(false) { [weak self] in self?.onStep?(-1) }
    private lazy var nextButton = SearchStyle.stepButton(true) { [weak self] in self?.onStep?(1) }

    var onEnd: (() -> Void)?
    var onReopen: (() -> Void)?
    var onStep: ((Int) -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = SearchStyle.stripBackground
        accessibilityIdentifier = "searchStrip"
        closeButton.setTitle("閉じる", for: .normal)
        closeButton.setTitleColor(SearchStyle.closeBlue, for: .normal)
        closeButton.titleLabel?.font = .systemFont(ofSize: 14)
        closeButton.accessibilityIdentifier = "search.end"
        closeButton.addAction(UIAction { [weak self] _ in self?.onEnd?() }, for: .touchUpInside)
        chip.backgroundColor = SearchStyle.chip
        chip.layer.cornerRadius = 6
        chip.layer.cornerCurve = .continuous
        chip.titleLabel?.font = .systemFont(ofSize: 13)
        chip.setTitleColor(SearchStyle.chipText, for: .normal)
        chip.titleLabel?.lineBreakMode = .byTruncatingTail
        chip.accessibilityIdentifier = "search.word"
        chip.addAction(UIAction { [weak self] _ in self?.onReopen?() }, for: .touchUpInside)
        messageLabel.font = .systemFont(ofSize: 13)
        messageLabel.textColor = SearchStyle.message
        messageLabel.textAlignment = .right
        for v in [closeButton, chip, messageLabel, previousButton, nextButton] as [UIView] { addSubview(v) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func show(query: String, count: Int) {
        chip.setTitle(query, for: .normal)
        messageLabel.text = SearchStyle.messageText(count)
        previousButton.isEnabled = count > 0
        nextButton.isEnabled = count > 0
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let left = safeAreaInsets.left, right = bounds.width - safeAreaInsets.right
        let cy = SearchStyle.stripHeight / 2, s = SearchStyle.stepSize
        closeButton.sizeToFit()
        closeButton.frame = CGRect(x: left + 17.5, y: cy - 22, width: closeButton.bounds.width, height: 44)
        nextButton.frame = CGRect(x: right - 16 - s, y: cy - s / 2, width: s, height: s)
        previousButton.frame = CGRect(x: nextButton.frame.minX - 6 - s, y: cy - s / 2, width: s, height: s)
        let messageWidth = messageLabel.sizeThatFits(CGSize(width: 400, height: 20)).width
        messageLabel.frame = CGRect(x: previousButton.frame.minX - 13 - messageWidth, y: cy - 10, width: messageWidth, height: 20)
        let chipX = closeButton.frame.maxX + 15.5
        let text = chip.titleLabel?.sizeThatFits(CGSize(width: 400, height: 25)).width ?? 0
        let chipWidth = min(text + 17, max(messageLabel.frame.minX - 16 - chipX, 40))
        chip.frame = CGRect(x: chipX, y: cy - 12.5, width: chipWidth, height: 25)
    }
}
