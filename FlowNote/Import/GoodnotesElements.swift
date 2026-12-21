import CoreGraphics
import CoreText
import Foundation

/// Goodnotes' text boxes and pictures as FlowNote's own elements (editable: moved, resized,
/// written in), looking as they did:
/// - where they were and as large (FlowNote's page units: 1000 = the note's unit width);
/// - a text box: its text, font (by its family name; one this iPad does not have becomes
///   Helvetica Neue, as the pasted picture always drew it), size (points, as FlowNote's text),
///   colour, inner margins and width (the frame plus half a character, as the picture laid it
///   out, so no line breaks where it did not);
/// - not a text box with a fill (FlowNote's boxes have none): it stays a picture.
/// Turned elements: Goodnotes' records read here have no angle (none is read).
enum GoodnotesElements {
    /// A text box, or nil when it cannot be shown as it was.
    static func textBox(frame: CGRect, text: String, font: String?, fontSize: CGFloat?, textColor: [Float]?,
                        fill: [Float]?, inset: CGFloat, inkPerPoint k: CGFloat) -> (element: PageElement, substitute: String?)? {
        guard !text.isEmpty, frame.width > 0, frame.height > 0 else { return nil }
        if let fill, fill.count == 4, fill[3] > 0 { return nil }
        let size = fontSize ?? 24 / GoodnotesImport.unitsPerPoint
        let (family, substitute) = Self.family(font)
        var color: [Float] = [0, 0, 0]
        if let c = textColor, c.count == 4, c[3] > 0 { color = Array(c.prefix(3)) }
        let run = TextRun(t: text, font: family, size: Float(size), b: nil, i: nil, align: nil, c: color, l: nil)
        let i = Float(inset * k)
        var element = PageElement(x: Float(frame.minX * k), y: Float(frame.minY * k), w: Float((frame.width + size / 2) * k),
                                  h: nil, r: nil, image: nil, text: [run], wrap: nil, inset: [i, i, i, i])
        // The first line where the picture had it: the picture (Core Text) puts its baseline at
        // the font's ascent; FlowNote's boxes (TextKit) at the tallest font on the line, which
        // is lower when characters come from another font (Japanese: Hiragino's taller ascent).
        let lower = firstBaseline(element) - CTFontGetAscent(GoodnotesImport.Overlay.font(family, size: size))
        element.y -= Float(lower * k)
        return (element, substitute)
    }

    /// The first line's baseline below the text's top in a FlowNote box (points).
    static func firstBaseline(_ e: PageElement) -> CGFloat {
        let (manager, _, storage) = PageText.layout(e, width: PageText.layoutWidth(e))
        return withExtendedLifetime(storage) {
            guard storage.length > 0 else { return 0 }
            let line = manager.lineFragmentRect(forGlyphAt: 0, effectiveRange: nil)
            return line.minY + manager.location(forGlyphAt: 0).y
        }
    }

    /// A picture, at `frame` (points); its file in the note is `NoteImages.file(for: data)`.
    static func picture(frame: CGRect, data: Data, inkPerPoint k: CGFloat) -> (element: PageElement, file: String)? {
        guard frame.width > 0, frame.height > 0, GoodnotesImport.image(data) != nil else { return nil }
        let file = NoteImages.file(for: data)
        let box = CGRect(x: frame.minX * k, y: frame.minY * k, width: frame.width * k, height: frame.height * k)
        return (PageElement.picture(file, frame: box), file)
    }

    /// The font family for Goodnotes' font name, and the font it stands for when this iPad does
    /// not have that one (nil: the same).
    static func family(_ name: String?) -> (family: String, substitute: String?) {
        let font = GoodnotesImport.Overlay.font(name, size: 12)
        let family = CTFontCopyFamilyName(font) as String
        guard let name, !name.isEmpty else { return (family, nil) }
        let same = family == name || (CTFontCopyPostScriptName(font) as String) == name || (CTFontCopyFullName(font) as String) == name
        return (family, same ? nil : name)
    }
}

/// Notes imported from Goodnotes before their text boxes and images came in as FlowNote's own
/// (they were pasted in the page's picture): those become editable once, when the note opens
/// (`NoteDocument.prepare`, in the background, before it shows), in the same way as at import.
///
/// - Kept as they were, and not converted: sticky notes; text boxes with a fill or with lines
///   written on them (the lines are only in the picture); anything whose data is missing.
/// - The page's picture is drawn again without what was converted (cut out where each was;
///   under an image nothing showed anyway). The old picture, the old table of contents and the
///   page files changed are kept in `imported/goodnotes/before/`, and `elements.json` stays.
/// - `converted.json` records what was done (so it is done once); `revert` puts the pictures
///   back and takes out the elements that are still as they were made (moved or changed ones
///   stay).
/// - Not in a shared (iCloud) folder: only notes on this iPad.
enum GoodnotesUpgrade {
    static let markerFile = "imported/goodnotes/converted.json"
    static let beforeFolder = "imported/goodnotes/before"

    struct Marker: Codable {
        var date: Date
        /// "done" or "reverted".
        var state: String
        var oldOverlay: UUID
        var newOverlay: UUID
        /// Per page id: the elements added to it (to take out again).
        var added: [String: [PageElement]]
        var fonts: [String]
        /// Elements left in the picture.
        var kept: Int
    }

    static func marker(_ url: URL) -> Marker? {
        (try? Data(contentsOf: url.appendingPathComponent(markerFile))).flatMap { try? JSONDecoder().decode(Marker.self, from: $0) }
    }

    /// Converts the note at `url` if it has not been. Returns what it did (nil: nothing to do or
    /// it failed, leaving the note as it was).
    @discardableResult
    static func runIfNeeded(_ url: URL, device: String = NoteFormat.deviceTag) -> Marker? {
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.appendingPathComponent(GoodnotesImport.elementsFile).path),
              !fm.fileExists(atPath: url.appendingPathComponent(markerFile).path) else { return nil }
        do {
            return try run(url, device: device)
        } catch {
            print("GOODNOTES UPGRADE failed: \(error)")
            return nil
        }
    }

    private static func run(_ url: URL, device: String) throws -> Marker? {
        let fm = FileManager.default
        var toc = try NoteFileStore.readTOC(at: url)
        let kept = try JSONDecoder().decode([GoodnotesImport.KeptElement].self,
                                            from: Data(contentsOf: url.appendingPathComponent(GoodnotesImport.elementsFile)))
        // Only notes from before (nothing converted at import).
        guard !kept.isEmpty, !kept.contains(where: { $0.converted == true }) else { return nil }
        // The pages' picture: one PDF made at import; its pages in the order of the imported
        // pages that had elements (each element listed with its page then).
        guard let oldID = toc.allPages.compactMap({ $0.overlay?.attachment }).first,
              let oldEntry = toc.attachments.first(where: { $0.id == oldID }),
              let provider = CGDataProvider(url: url.appendingPathComponent(oldEntry.file) as CFURL),
              let oldPDF = CGPDFDocument(provider) else { return nil }
        let importPages = Array(Set(kept.map(\.page))).sorted()
        let k = 1000 / CGFloat(toc.unitWidth)

        // What becomes an element, per picture page.
        var added: [Int: [PageElement]] = [:]   // picture page -> elements
        var cut: [Int: [CGRect]] = [:]          // picture page -> frames taken out (points)
        var pictures: [String: Data] = [:]
        var fonts = Set<String>()
        var left = 0
        var records: [Int: [ProtoMessage]] = [:]
        for element in kept.sorted(by: { ($0.page, $0.z) < ($1.page, $1.z) }) {
            guard let index = importPages.firstIndex(of: element.page), element.frame.count == 4 else { left += 1; continue }
            let frame = CGRect(x: element.frame[0], y: element.frame[1], width: element.frame[2], height: element.frame[3])
            switch element.kind {
            case "image":
                guard let file = element.file, let data = try? Data(contentsOf: url.appendingPathComponent(file)),
                      let made = GoodnotesElements.picture(frame: frame, data: data, inkPerPoint: k) else { left += 1; continue }
                added[index, default: []].append(made.element)
                cut[index, default: []].append(frame)
                pictures[made.file] = data
            case "textBox":
                guard element.strokes == nil, let text = element.text else { left += 1; continue }
                // The inner margin is in the original record (Goodnotes units: as the frame).
                if records[element.page] == nil {
                    let pb = url.appendingPathComponent("imported/goodnotes/page-\(element.page).pb")
                    records[element.page] = (try? Data(contentsOf: pb)).flatMap { try? ProtoStream.records($0) } ?? []
                }
                var inset: CGFloat = 0
                if let list = records[element.page], element.record < list.count,
                   let content = list[element.record].message(21)?.message(32) {
                    let gnInset = CGFloat(content.message(10)?.float(1) ?? 0)
                    let gnWidth = CGFloat(content.message(2)?.float(1) ?? 0) + 2 * gnInset
                    if gnWidth > 0 { inset = gnInset * frame.width / gnWidth }
                }
                guard let made = GoodnotesElements.textBox(frame: frame, text: text, font: element.font,
                                                           fontSize: element.fontSize.map { CGFloat($0) }, textColor: element.textColor,
                                                           fill: element.fill, inset: inset, inkPerPoint: k) else { left += 1; continue }
                if let substitute = made.substitute { fonts.insert("\(substitute) → \(made.element.text?.first?.font ?? "")") }
                added[index, default: []].append(made.element)
                cut[index, default: []].append(frame)
            default:
                left += 1
            }
        }
        guard !added.isEmpty else { return nil }

        // Kept first: the old picture and table of contents.
        let before = url.appendingPathComponent(beforeFolder)
        try fm.createDirectory(at: before.appendingPathComponent("pages"), withIntermediateDirectories: true)
        try NoteFileStore.atomicWrite(Data(contentsOf: url.appendingPathComponent(oldEntry.file)), to: before.appendingPathComponent("overlay.pdf"))
        try NoteFileStore.atomicWrite(Data(contentsOf: url.appendingPathComponent(NoteFormat.tocFile)),
                                      to: before.appendingPathComponent(NoteFormat.tocFile))

        // The new picture: every page as it was, without what was converted.
        let data = NSMutableData()
        guard let consumer = CGDataConsumer(data: data as CFMutableData),
              let context = CGContext(consumer: consumer, mediaBox: nil, nil) else { return nil }
        for number in 1...oldPDF.numberOfPages {
            guard let page = oldPDF.page(at: number) else { continue }
            var box = page.getBoxRect(.mediaBox)
            let boxData = Data(bytes: &box, count: MemoryLayout<CGRect>.size)
            context.beginPDFPage([kCGPDFContextMediaBox as String: boxData] as CFDictionary)
            context.saveGState()
            if let frames = cut[number - 1] {
                // Everything but the frames (PDF space: y up).
                context.addRect(box)
                for f in frames { context.addRect(CGRect(x: box.minX + f.minX, y: box.maxY - f.maxY, width: f.width, height: f.height)) }
                context.clip(using: .evenOdd)
            }
            context.drawPDFPage(page)
            context.restoreGState()
            context.endPDFPage()
        }
        context.closePDF()
        let newID = UUID()
        let newEntry = NoteAttachment(id: newID, file: NoteFormat.attachmentFile(newID), sha256: NoteDocument.sha256(data as Data))
        try NoteFileStore.atomicWrite(data as Data, to: url.appendingPathComponent(newEntry.file))
        for (name, bytes) in pictures {
            let file = url.appendingPathComponent(name)
            try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            if !fm.fileExists(atPath: file.path) { try NoteFileStore.atomicWrite(bytes, to: file) }
        }

        // The pages: the elements under their ink (a new page file each), the new picture.
        var addedByPage: [String: [PageElement]] = [:]
        func update(_ page: inout NotePage) throws {
            guard let overlay = page.overlay, overlay.attachment == oldID else { return }
            page.overlay = NoteOverlay(attachment: newID, page: overlay.page)
            guard let elements = added[overlay.page] else { return }
            var list: [PageStroke] = []
            if let ink = page.ink {
                try fm.copyItem(at: url.appendingPathComponent(ink), to: before.appendingPathComponent(ink))
                list = try NoteFileStore.readInk(at: url, file: ink)
            }
            let strokes = list.filter { $0.e == nil }, own = list.compactMap(\.e)
            let all = elements + own
            let revision = (page.ink.flatMap(NoteFormat.parsePageFile)?.revision ?? 0) + 1
            let file = NoteFormat.pageInkFile(page: page.id, revision: revision, device: device)
            try NoteFileStore.atomicWrite(NoteFormat.encoder().encode(PageInkFile(strokes: strokes + all.map(PageStroke.element))),
                                          to: url.appendingPathComponent(file))
            page.history = Array(([page.inkMark] + (page.history ?? [])).prefix(30))
            page.ink = file
            page.elements = all.count
            let used = Set(all.compactMap(\.image)).sorted()
            page.images = used.isEmpty ? nil : used
            addedByPage[page.id.uuidString] = elements
        }
        for i in toc.pages.indices { try update(&toc.pages[i]) }
        for i in toc.trash.indices { try update(&toc.trash[i].page) }
        // The old picture stays listed until reverted or the note is saved without it: nothing is
        // lost if this stops half way (the marker is written last but one).
        toc.attachments.append(newEntry)
        let marker = Marker(date: Date(), state: "done", oldOverlay: oldID, newOverlay: newID, added: addedByPage,
                            fonts: fonts.sorted(), kept: left)
        try NoteFileStore.atomicWrite(JSONEncoder().encode(marker), to: url.appendingPathComponent(markerFile))
        toc.modified = Date()
        try NoteFileStore.atomicWrite(NoteFormat.encoder().encode(toc), to: url.appendingPathComponent(NoteFormat.tocFile))
        print("GOODNOTES UPGRADE \(addedByPage.values.map(\.count).reduce(0, +)) elements on \(addedByPage.count) pages, \(left) kept as pictures")
        return marker
    }

    /// Puts the pictures back as they were: the elements still as they were made are taken out
    /// (others stay: they were moved or written in), the pages show the old picture again.
    /// The note must not be open.
    static func revert(_ url: URL, device: String = NoteFormat.deviceTag) throws {
        guard var marker = marker(url), marker.state == "done" else { return }
        let fm = FileManager.default
        var toc = try NoteFileStore.readTOC(at: url)
        let before = url.appendingPathComponent(beforeFolder)
        // The old picture back (its file, if it went when the note was saved).
        let oldFile = NoteFormat.attachmentFile(marker.oldOverlay)
        if !fm.fileExists(atPath: url.appendingPathComponent(oldFile).path) {
            try NoteFileStore.atomicWrite(Data(contentsOf: before.appendingPathComponent("overlay.pdf")), to: url.appendingPathComponent(oldFile))
        }
        if !toc.attachments.contains(where: { $0.id == marker.oldOverlay }) {
            let data = try Data(contentsOf: url.appendingPathComponent(oldFile))
            toc.attachments.append(NoteAttachment(id: marker.oldOverlay, file: oldFile, sha256: NoteDocument.sha256(data)))
        }
        func restore(_ page: inout NotePage) throws {
            guard let overlay = page.overlay, overlay.attachment == marker.newOverlay else { return }
            page.overlay = NoteOverlay(attachment: marker.oldOverlay, page: overlay.page)
            guard let added = marker.added[page.id.uuidString], let ink = page.ink else { return }
            let list = try NoteFileStore.readInk(at: url, file: ink)
            var remaining = added
            let kept = list.filter { stroke in
                guard let e = stroke.e, let i = remaining.firstIndex(of: e) else { return true }
                remaining.remove(at: i)
                return false
            }
            let revision = (NoteFormat.parsePageFile(ink)?.revision ?? 0) + 1
            let file = NoteFormat.pageInkFile(page: page.id, revision: revision, device: device)
            try NoteFileStore.atomicWrite(NoteFormat.encoder().encode(PageInkFile(strokes: kept)), to: url.appendingPathComponent(file))
            page.history = Array(([page.inkMark] + (page.history ?? [])).prefix(30))
            page.ink = file
            let elements = kept.compactMap(\.e)
            page.elements = elements.isEmpty ? nil : elements.count
            let used = Set(elements.compactMap(\.image)).sorted()
            page.images = used.isEmpty ? nil : used
        }
        for i in toc.pages.indices { try restore(&toc.pages[i]) }
        for i in toc.trash.indices { try restore(&toc.trash[i].page) }
        toc.modified = Date()
        try NoteFileStore.atomicWrite(NoteFormat.encoder().encode(toc), to: url.appendingPathComponent(NoteFormat.tocFile))
        marker.state = "reverted"
        try NoteFileStore.atomicWrite(JSONEncoder().encode(marker), to: url.appendingPathComponent(markerFile))
    }
}
