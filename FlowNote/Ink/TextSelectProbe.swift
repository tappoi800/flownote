import UIKit

/// CI (`-FlowNoteOpenDemo YES -FlowNoteTextSelectProbe YES`): a note of one PDF page made here
/// (text, a web link), a text box with a web address written on it, and an element
/// "textSelectProbe" whose label tells the UI test where things are on screen (window points)
/// and what the finger did: the text selected, copied, the links opened (only noted), the paste
/// menu, the magnifier. While the magnifier shows, a file "loupe-now" is written in
/// `FLOWNOTE_SCREEN_DIR` (the CI step takes a screenshot of the simulator then).
final class TextSelectProbe {
    static let shared = TextSelectProbe()

    static let pdfWord = "quick"
    static let pdfJapanese = "日本語"
    static let pdfLinkURL = "https://example.com/flownote-link"
    static let boxText = "Visit www.example.org/docs now"
    static let boxWord = "Visit"
    static let boxLink = "www.example.org"

    private weak var editor: InkNoteViewController?
    private var label: UILabel?
    private var timer: Timer?
    private var loupeSeen: Set<String> = []
    private var loupeShowing = false
    private var loupeShots = 0
    private var started = false
    private var events: [String] = []
    private var printed = 0

    /// The note's page: lines of text (English and Japanese) and a web link.
    static func demoPDF() -> Data {
        let size = CGSize(width: 595, height: 842)
        return UIGraphicsPDFRenderer(bounds: CGRect(origin: .zero, size: size)).pdfData { context in
            context.beginPage()
            let title: [NSAttributedString.Key: Any] = [.font: UIFont.boldSystemFont(ofSize: 30), .foregroundColor: UIColor.black]
            let body: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 20), .foregroundColor: UIColor.black]
            "Text selection".draw(at: CGPoint(x: 50, y: 50), withAttributes: title)
            "The \(pdfWord) brown fox jumps over the lazy dog.".draw(at: CGPoint(x: 50, y: 130), withAttributes: body)
            "\(pdfJapanese)の文章もえらべます。".draw(at: CGPoint(x: 50, y: 180), withAttributes: body)
            let link = "Website: \(pdfLinkURL)"
            let linkAttributes: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 20), .foregroundColor: UIColor.systemBlue]
            let origin = CGPoint(x: 50, y: 230)
            link.draw(at: origin, withAttributes: linkAttributes)
            let w = (link as NSString).size(withAttributes: linkAttributes)
            // The link's rectangle in the PDF's own space (y up).
            if let url = URL(string: pdfLinkURL) {
                UIGraphicsSetPDFContextURLForRect(url, CGRect(x: origin.x, y: size.height - origin.y - w.height, width: w.width, height: w.height))
            }
        }
    }

    func start(_ editor: InkNoteViewController) {
        guard !started else { return }
        started = true
        self.editor = editor
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in self?.setUp() }
    }

    private func setUp() {
        guard let editor else { return }
        // A text box with a web address, then the pen again.
        let page = editor.pageFrameForTesting(0)
        editor.setToolForTesting(.text)
        editor.tapForTesting(at: CGPoint(x: page.minX + page.width * 0.1, y: page.minY + page.height * 0.42), pencil: true)
        editor.typeForTesting(Self.boxText)
        editor.endTextEditingForTesting()
        editor.setToolForTesting(.pen)
        editor.fillClipboardForTesting()
        editor.nameScrollViewForTesting()
        editor.textSelection.log = { [weak self] line in
            guard let self else { return }
            // From each touch on text (a new hit) on, the questions in order (repeats once).
            if line.hasPrefix("hit box") || line.hasPrefix("hit pdf"), !(self.events.first?.hasPrefix("hit") ?? false) || self.events.count > 4 {
                if !(self.events.last?.hasPrefix("hit") ?? false) { self.events.removeAll() }
            }
            if self.events.last != line, self.events.count < 80 { self.events.append(line) }
        }
        // A button the test presses to zoom in on the PDF's word (if pinching cannot).
        let zoom = UIButton(type: .system, primaryAction: UIAction { [weak self, weak editor] _ in
            guard let editor, let pdf = editor.pdfTextForTesting(0) else { return }
            let range = pdf.string.range(of: Self.pdfWord)
            if let r = pdf.lineRects(range).first {
                editor.zoomForTesting(2.2, around: CGPoint(x: r.midX, y: r.midY).applying(pdf.toCanvas))
            }
            self?.update(editor)
        })
        zoom.frame = CGRect(x: 140, y: editor.view.bounds.height - 120, width: 30, height: 30)
        zoom.accessibilityIdentifier = "probeZoom"
        // Buttons the test presses: nothing selected told as a caret at the start (as before), and not.
        // And one that lets the text go (as when the page changes), to compare.
        for (k, name) in ["probeCaretOn", "probeCaretOff", "probeReset"].enumerated() {
            let b = UIButton(type: .system, primaryAction: UIAction { [weak editor] _ in
                switch name {
                case "probeCaretOn": TextSelectionView.emptyIsCaret = true
                case "probeCaretOff": TextSelectionView.emptyIsCaret = false
                default: editor?.textSelection.reset()
                }
            })
            // Where a tap lands (in the corner, under the home bar, it did not).
            b.frame = CGRect(x: 20 + CGFloat(40 * k), y: editor.view.bounds.height - 120, width: 30, height: 30)
            b.accessibilityIdentifier = name
            b.alpha = 0.05
            editor.view.addSubview(b)
        }
        zoom.alpha = 0.05
        editor.view.addSubview(zoom)

        let label = UILabel(frame: CGRect(x: 0, y: editor.view.bounds.height - 4, width: 4, height: 4))
        label.alpha = 0.05
        label.isAccessibilityElement = true
        label.accessibilityIdentifier = "textSelectProbe"
        label.isUserInteractionEnabled = false
        editor.view.addSubview(label)
        self.label = label
        timer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in self?.tick() }
        update(editor)
    }

    private func window(_ editor: InkNoteViewController, canvas p: CGPoint) -> CGPoint {
        editor.view.convert(editor.screenPointForTesting(p), to: nil)
    }

    private func spot(_ editor: InkNoteViewController, _ text: SelectableText, _ range: NSRange) -> String? {
        guard range.location != NSNotFound, let r = text.lineRects(range).first else { return nil }
        let p = window(editor, canvas: CGPoint(x: r.midX, y: r.midY).applying(text.toCanvas))
        return "\(Int(p.x)),\(Int(p.y))"
    }

    func update(_ editor: InkNoteViewController) {
        guard let label else { return }
        var parts: [String] = []
        if let pdf = editor.pdfTextForTesting(0) {
            parts.append("ready=1")
            if let s = spot(editor, pdf, pdf.string.range(of: Self.pdfWord)) { parts.append("pdfWord=\(s)") }
            if let s = spot(editor, pdf, pdf.string.range(of: Self.pdfJapanese)) { parts.append("pdfJa=\(s)") }
            if let link = pdf.links.first {
                let p = window(editor, canvas: CGPoint(x: link.rect.midX, y: link.rect.midY).applying(pdf.toCanvas))
                parts.append("pdfLink=\(Int(p.x)),\(Int(p.y))")
            }
        } else {
            parts.append("ready=0")
        }
        if let box = editor.lastBoxTextForTesting {
            if let s = spot(editor, box, box.string.range(of: Self.boxWord)) { parts.append("boxWord=\(s)") }
            if let s = spot(editor, box, box.string.range(of: Self.boxLink)) { parts.append("boxLink=\(s)") }
        }
        let page = editor.pageFrameForTesting(0)
        let blank = window(editor, canvas: CGPoint(x: page.midX, y: page.minY + page.height * 0.8))
        parts.append("blank=\(Int(blank.x)),\(Int(blank.y))")
        // The selection's ends (window points): the start's top and the end's bottom.
        let rects = editor.textSelectionRectsForTesting.map { editor.view.convert($0, to: nil) }
        if let first = rects.first, let last = rects.last {
            parts.append("selStart=\(Int(first.minX)),\(Int(first.midY))")
            parts.append("selEnd=\(Int(last.maxX)),\(Int(last.midY))")
            parts.append("selRects=" + rects.map { "\(Int($0.minX)) \(Int($0.minY)) \(Int($0.width)) \(Int($0.height))" }.joined(separator: "/"))
        }
        parts.append("sel=\(editor.selectedTextForTesting ?? "")")
        parts.append("copied=\(editor.copiedTextsForTesting.last ?? "")")
        parts.append("opened=\(editor.openedLinksForTesting.map(\.absoluteString).joined(separator: " "))")
        parts.append("paste=\(editor.pasteMenuShownForTesting ? 1 : 0)")
        parts.append("strokes=\(editor.inkStrokeCountForTesting)")
        parts.append("loupe=\(loupeSeen.sorted().joined(separator: " "))")
        parts.append("caret=\(TextSelectionView.emptyIsCaret ? "on" : "off");source=\(editor.textSelection.source == nil ? "none" : "set");zoom=\(String(format: "%.2f", editor.scrollView.zoomScale))"
        parts.append("events=\(events.joined(separator: " | "))")
        if !events.isEmpty, events.count != printed {
            printed = events.count
        }
        label.accessibilityLabel = parts.joined(separator: ";")
    }

    /// Watches for the magnifier (iOS's own view, found by its class name).
    private func tick() {
        guard let editor else { return }
        var found: [String] = []
        for scene in UIApplication.shared.connectedScenes {
            guard let windows = (scene as? UIWindowScene)?.windows else { continue }
            for window in windows { collect(window, into: &found) }
        }
        let showing = !found.isEmpty
        if showing {
            loupeSeen.formUnion(found)
            if !loupeShowing, loupeShots < 4, let dir = ProcessInfo.processInfo.environment["FLOWNOTE_SCREEN_DIR"] {
                loupeShots += 1
                try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
                try? Data("\(loupeShots)".utf8).write(to: URL(fileURLWithPath: dir).appendingPathComponent("loupe-now"))
            }
        }
        loupeShowing = showing
        update(editor)
    }

    private func collect(_ view: UIView, into found: inout [String]) {
        let name = String(describing: type(of: view))
        if !view.isHidden, view.alpha > 0.01, name.range(of: "loupe", options: .caseInsensitive) != nil
            || name.range(of: "magnif", options: .caseInsensitive) != nil {
            found.append(name)
        }
        for sub in view.subviews { collect(sub, into: &found) }
    }
}
