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
    /// The note a link is made to (`-FlowNoteLinkProbe YES`: made with three pages).
    static let linkTarget = "リンク先ノート"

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
        for (k, name) in ["probeCaretOn", "probeCaretOff", "probeReset", "probeHoldBox", "probePenTapLink", "probePutDown"].enumerated() {
            let b = UIButton(type: .system, primaryAction: UIAction { [weak self, weak editor] _ in
                switch name {
                case "probeCaretOn": TextSelectionView.emptyIsCaret = true
                case "probeCaretOff": TextSelectionView.emptyIsCaret = false
                case "probeHoldBox":
                    // The box held (as a tap with the text tool). After the finger's tap on this
                    // button is over (the page sees it too: it would put the box down again).
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                        guard let editor, let e = editor.elementsForTesting.last(where: \.isText) else { return }
                        editor.setToolForTesting(.text)
                        editor.tapForTesting(at: e.center, pencil: true)
                        self?.update(editor)
                    }
                case "probePutDown":
                    // The held box put down, and the pen again.
                    guard let editor else { return }
                    editor.placeSelectionForTesting()
                    editor.setToolForTesting(.pen)
                    self?.update(editor)
                case "probePenTapLink":
                    // A pen tap on the note link (iOS's tests cannot use a pencil).
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                        guard let editor, let box = editor.lastBoxTextForTesting,
                              let r = box.lineRects(box.string.range(of: Self.linkTarget)).first else { return }
                        editor.setToolForTesting(.pen)
                        editor.tapForTesting(at: CGPoint(x: r.midX, y: r.midY).applying(box.toCanvas), pencil: true)
                        self?.update(editor)
                    }
                default: editor?.textSelection.reset()
                }
            })
            // Where a tap lands (in the corner, under the home bar, it did not).
            // (x 140 is the zoom button's.)
            b.frame = CGRect(x: 20 + CGFloat(40 * (k < 3 ? k : k + 1)), y: editor.view.bounds.height - 120, width: 30, height: 30)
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
        // On the window: still read when another tab shows (a link opened as a tab).
        (editor.view.window ?? editor.view).addSubview(label)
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
            // A link to a note put in (`-FlowNoteLinkProbe`): its text and where it is.
            if let s = spot(editor, box, box.string.range(of: Self.linkTarget)) { parts.append("noteLink=\(s)") }
            parts.append("boxText=\(box.string.replacingOccurrences(of: ";", with: ","))")
        }
        // The link viewer, and the note the window shows.
        // The window's (the probe's label is on it: still there when another tab shows).
        let root = (label.window ?? editor.view.window)?.rootViewController
        if let viewer = root?.presentedViewController as? LinkViewerViewController {
            parts.append("viewer=\(viewer.note.title)@\(viewer.reader.currentPageIndex)")
            // The viewer's buttons (bottom), scroll bar (top of its run), first page (top): window points.
            let buttons = max(viewer.tabButton.convert(viewer.tabButton.bounds, to: nil).maxY,
                              viewer.closeButtonFrameInWindow.maxY)
            parts.append("vButtons=\(Int(buttons.rounded(.up)));vBar=\(Int(viewer.reader.scrollBarTopForTesting))")
            parts.append("vPage=\(Int(viewer.reader.firstPageTopForTesting));vOffset=\(Int(viewer.reader.scrollOffsetForTesting))")
            parts.append("vZoom=\(String(format: "%.2f", viewer.reader.zoomScaleForTesting))")
        } else {
            parts.append("viewer=")
        }
        if let shown = (root as? RootViewController)?.shownNoteForTesting { parts.append("tab=\(shown.title)@\(shown.page)") }
        parts.append("notice=\(editor.noticeForTesting ?? "")")
        parts.append("tool=\(editor.toolForTesting);held=\(editor.heldElementForTesting == nil ? 0 : 1);writing=\(editor.isWritingTextForTesting ? 1 : 0)")
        parts.append("bar=\(editor.selectionBarItemsForTesting.map(\.rawValue).joined(separator: " "));barShown=\(editor.lassoBarShownForTesting ? 1 : 0)")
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
        parts.append("caret=\(TextSelectionView.emptyIsCaret ? "on" : "off");source=\(editor.textSelection.source == nil ? "none" : "set");zoom=\(String(format: "%.2f", editor.zoomScaleForTesting))")
        parts.append("events=\(events.joined(separator: " | "))")
        if !events.isEmpty, events.count != printed {
            printed = events.count
        }
        label.accessibilityLabel = parts.joined(separator: ";")
    }

    /// Watches for the magnifier (iOS's own view, found by its class name).
    private func tick() {
        guard let editor else { return }
        let began = CACurrentMediaTime()
        // This probe's own time is not the app's: the meter leaves it out.
        defer { meter.probeTook(CACurrentMediaTime() - began) }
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
        if showing != loupeShowing {
            if showing {
                meter.start()
            } else {
                let kind = editor.textSelection.source is BoxText ? "box" : "pdf"
                let line = "LOUPE METER \(kind): \(meter.stop())"
                print(line)
                // The app's own output is not in the CI log: the line is kept in a file there.
                if let dir = ProcessInfo.processInfo.environment["FLOWNOTE_SCREEN_DIR"] {
                    let url = URL(fileURLWithPath: dir).appendingPathComponent("loupe-meter.txt")
                    let old = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
                    try? Data((old + line + "\n").utf8).write(to: url)
                }
            }
        }
        loupeShowing = showing
        update(editor)
    }

    private let meter = LoupeMeter()

    private func collect(_ view: UIView, into found: inout [String]) {
        let name = String(describing: type(of: view))
        if !view.isHidden, view.alpha > 0.01, name.range(of: "loupe", options: .caseInsensitive) != nil
            || name.range(of: "magnif", options: .caseInsensitive) != nil {
            found.append(name)
        }
        for sub in view.subviews { collect(sub, into: &found) }
    }
}


/// CI: while the magnifier shows: the display's frames (main thread), how long the main thread
/// was busy in each, iOS's questions to the selection and the time answering them, and the
/// frames the renderer drew.
final class LoupeMeter: NSObject {
    private var link: CADisplayLink?
    private var observer: CFRunLoopObserver?
    private var times: [CFTimeInterval] = []
    private var busy: [CFTimeInterval] = []
    private var busyNow: CFTimeInterval = 0
    private var woke: CFTimeInterval = 0
    private var started: CFTimeInterval = 0

    func start() {
        times.removeAll()
        busy.removeAll()
        busyNow = 0
        probeNow = 0
        probeAll = 0
        started = CACurrentMediaTime()
        TextSelectionView.asked = 0
        TextSelectionView.answering = 0
        TextSelectionView.measuring = true
        RenderStats.start()
        let link = CADisplayLink(target: self, selector: #selector(tick(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        link.add(to: .main, forMode: .common)
        self.link = link
        let activities = CFRunLoopActivity.afterWaiting.rawValue | CFRunLoopActivity.beforeWaiting.rawValue
        observer = CFRunLoopObserverCreateWithHandler(nil, activities, true, 0) { [weak self] _, activity in
            guard let self else { return }
            let now = CACurrentMediaTime()
            if activity == .afterWaiting { self.woke = now } else if self.woke > 0 { self.busyNow += now - self.woke; self.woke = 0 }
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
    }

    private var probeNow: CFTimeInterval = 0
    private var probeAll: CFTimeInterval = 0

    /// The probe's own time on the main thread (left out of the app's).
    func probeTook(_ t: CFTimeInterval) {
        guard link != nil else { return }
        probeNow += t
        probeAll += t
    }

    @objc private func tick(_ link: CADisplayLink) {
        times.append(link.timestamp)
        busy.append(max(busyNow - probeNow, 0))
        busyNow = 0
        probeNow = 0
    }

    func stop() -> String {
        link?.invalidate()
        link = nil
        if let observer { CFRunLoopRemoveObserver(CFRunLoopGetMain(), observer, .commonModes) }
        observer = nil
        TextSelectionView.measuring = false
        let drawn = RenderStats.stop()
        let cpu = RenderStats.renderCPU
        let seconds = max(CACurrentMediaTime() - started, 0.001)
        let gaps = zip(times.dropFirst(), times).map { ($0 - $1) * 1000 }
        let frames = max(times.count, 1)
        func ms(_ v: Double) -> String { String(format: "%.2f", v) }
        let sortedBusy = busy.map { $0 * 1000 }.sorted()
        let p50 = sortedBusy.isEmpty ? 0 : sortedBusy[sortedBusy.count / 2]
        let p95 = sortedBusy.isEmpty ? 0 : sortedBusy[min(sortedBusy.count - 1, sortedBusy.count * 95 / 100)]
        return "\(ms(seconds))s, display frames \(times.count) (\(ms(Double(times.count) / seconds))/s), gaps over 20ms \(gaps.filter { $0 > 20 }.count), longest gap \(ms(gaps.max() ?? 0))ms; "
            + "main busy per frame (without this probe's \(ms(probeAll * 1000))ms) median \(ms(p50))ms p95 \(ms(p95))ms max \(ms(sortedBusy.last ?? 0))ms; "
            + "selection questions \(TextSelectionView.asked) (\(ms(Double(TextSelectionView.asked) / Double(frames))) per frame), answering \(ms(TextSelectionView.answering * 1000))ms in all (\(ms(TextSelectionView.answering * 1000 / Double(frames)))ms per frame); "
            + "renderer drew \(drawn.count) frames (\(ms(Double(drawn.count) / seconds))/s), its CPU median \(ms(cpu.median))ms max \(ms(cpu.max))ms; "
            + "languages \(Bundle.main.preferredLocalizations) of \(Locale.preferredLanguages.prefix(2))"
    }
}
