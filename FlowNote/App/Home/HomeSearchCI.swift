import UIKit

/// CI only: the home search and the move screen on screen (screenshots), and their speed with
/// a large library. Every note, folder and PDF here is made by the app itself.
///
/// `-FlowNoteHomeSearchShot <kind>`:
/// - `recent`: the search screen with nothing typed (the recent words, made up here);
/// - `results`: a word that matches folder and note names and the text of a PDF note, with a
///   shortcut among the notes; `none`: a word nothing matches;
/// - `scope`: opened inside a folder (「このフォルダのみ」); launched with `-FlowNoteHomeFolder 化学`;
/// - `open`: a note found by its text, opened (the strip at the bottom);
/// - `move`, `move-copy`, `move-sync`: the move screen for a note (as it opens, 「コピーして移動」
///   on, the list open); `move-folder`: for a folder (it and the notes grey);
/// - `shortcut`: a folder holding a shortcut (its mark), with `-FlowNoteHomeFolder 化学`.
///
/// `-FlowNoteHomeSearchTiming YES`: 200 notes of 25 PDF pages (5000 pages) in 30 folders;
/// how long the notes' text takes to get ready (first time, and read again from the cache), how
/// long from a word to its results, and the frames while the screen opens, scrolls and closes.
/// Results in Documents/home-search-timing.json.
extension RootViewController {
    static let ciRecentWords = ["フーリエ変換", "ラプラス", "偏微分方程式", "電磁気", "マクスウェル方程式", "ベクトル解析",
                                "複素数", "固有値", "グリーン関数", "境界条件"]

    /// A PDF whose pages carry these lines (drawn here).
    static func ciTextPDF(_ pages: [[String]]) -> Data {
        UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 595, height: 842)).pdfData { context in
            for lines in pages {
                context.beginPage()
                for (i, line) in lines.enumerated() {
                    (line as NSString).draw(at: CGPoint(x: 50, y: 60 + CGFloat(i) * 28), withAttributes: [.font: UIFont.systemFont(ofSize: 16)])
                }
            }
        }
    }

    private func ciSeedSearchNotes() {
        let library = NoteLibrary.shared
        guard (try? library.existingDirectory("電磁気学")) == nil else { return }
        _ = try? library.createFolder(named: "電磁気学")
        _ = try? library.createFolder(named: "まとめ")
        let first = try? library.createBlank(title: "電磁気 第1回", pages: 2, in: "電磁気学")
        _ = try? library.createBlank(title: "電磁気 第2回", pages: 2, in: "電磁気学")
        _ = try? library.createBlank(title: "力学 第1回", pages: 2)
        let pdf = Self.ciTextPDF([["物理のまとめ", "力学と熱"], ["電磁気のまとめ", "電場と磁場、円偏波"]])
        _ = try? library.create(title: "物理まとめ", pdf: pdf, in: "まとめ")
        if let first, let id = try? NoteFileStore.readTOC(at: first).id { _ = try? library.makeShortcut(to: id, in: "まとめ") }
    }

    func runHomeSearchShot(_ kind: String) {
        let library = NoteLibrary.shared
        let home = homeScreen
        if kind == "recent" {
            let history = HomeSearchHistory()
            history.clear()
            for word in Self.ciRecentWords.reversed() { history.add(word) }
        }
        if ["results", "none", "open", "shortcut"].contains(kind) { ciSeedSearchNotes() }
        if kind == "shortcut", let demo = library.list().first(where: { $0.folder == "" && !$0.title.hasPrefix("力学") }), let id = demo.id {
            _ = try? library.makeShortcut(to: id, in: "化学")
        }
        library.refreshList { _ in
            home.reload()
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.homeSearchShotStep(kind) }
        }
    }

    private func homeSearchShotStep(_ kind: String) {
        let home = homeScreen
        let library = NoteLibrary.shared
        switch kind {
        case "recent", "scope", "results", "none", "open":
            home.openSearch()
            guard kind != "recent" else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                guard let search = home.searchScreen else { return }
                switch kind {
                case "scope": search.searchWord("講義")
                case "none": search.searchWord("該当しない言葉")
                default: search.searchWord("電磁気")
                }
                guard kind == "open" else { return }
                // Wait for the notes' text, then open the note found by it.
                LibraryText.shared.update(library.entries) {
                    search.searchWord("円偏波")
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                        if let found = search.results.first(where: { !$0.byName }) { search.open(found) }
                    }
                }
            }
        case "move", "move-copy", "move-sync", "move-folder":
            let item: HomeItem? = kind == "move-folder"
                ? library.folders.first.map(HomeItem.folder)
                : library.entries.first.map(HomeItem.note)
            guard let item else { return }
            home.showMove([item])
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                guard let stack = home.presentedViewController as? UINavigationController,
                      let picker = stack.topViewController as? PlacePickerViewController else { return }
                if let documents = picker.rows.first { picker.toggle(documents) }
                guard kind == "move-copy" || kind == "move-sync",
                      let options = picker.view.subviews.compactMap({ $0 as? MoveOptionsView }).first else { return }
                options.copySwitch.setOn(true, animated: false)
                options.copySwitch.sendActions(for: .valueChanged)
            }
        default:
            break
        }
    }

    // MARK: - Timing

    func runHomeSearchTiming() {
        let library = NoteLibrary.shared
        let progress = ciDocuments.appendingPathComponent("ci-progress.txt")
        func note(_ text: String) { try? Data(text.utf8).write(to: progress) }
        if (try? library.existingDirectory("検索棚01")) == nil {
            note("making 200 notes")
            // Two PDFs of 25 pages: one most notes share, one with a rare word (page 13) in two notes.
            let common = Self.ciTextPDF((1...25).map { page in
                (1...20).map { line in "第\(page)章 \(line)行目 電磁気学の基礎と応用、ベクトル解析と微分方程式の計算例 \(page * 100 + line)" }
            })
            let rare = Self.ciTextPDF((1...25).map { page in
                (1...20).map { line in page == 13 && line == 7 ? "円偏波と楕円偏波の違い" : "第\(page)章 \(line)行目 光学と波動の基礎 \(page * 100 + line)" }
            })
            for f in 1...30 { _ = try? library.createFolder(named: String(format: "検索棚%02d", f)) }
            for n in 1...200 {
                let folder = String(format: "検索棚%02d", n % 30 + 1)
                _ = try? library.create(title: String(format: "検索計測%03d", n), pdf: n % 100 == 7 ? rare : common, in: folder)
            }
        }
        note("waiting for the import extraction")
        let started = CACurrentMediaTime()
        func whenIdle(_ then: @escaping () -> Void) {
            if SearchIndexer.shared.isIdle || CACurrentMediaTime() - started > 120 { return then() }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { whenIdle(then) }
        }
        whenIdle {
            library.refreshList { [weak self] entries in
                guard let self else { return }
                note("text, cold")
                try? FileManager.default.removeItem(at: LibraryText.shared.folder)
                let cold = CACurrentMediaTime()
                LibraryText.shared.update(entries) {
                    let coldSeconds = CACurrentMediaTime() - cold
                    let again = LibraryText(folder: LibraryText.shared.folder)
                    let warm = CACurrentMediaTime()
                    again.update(entries) {
                        let warmSeconds = CACurrentMediaTime() - warm
                        note("screens")
                        self.measureHomeSearch(["notes": entries.count, "pages": entries.reduce(0) { $0 + $1.pageCount },
                                                "textColdSeconds": coldSeconds, "textWarmSeconds": warmSeconds,
                                                "textReady": LibraryText.shared.readyCount])
                    }
                }
            }
        }
    }

    private func measureHomeSearch(_ base: [String: Any]) {
        // A note left open by an earlier run comes back as a tab: the home screen first.
        showHome(fade: false)
        let home = homeScreen
        var result = base
        var frames: [[String: Any]] = []
        var times: [String: [Double]] = [:]
        // Each step: frames recorded 0.4 s before it and `after` seconds after it.
        let steps: [(String, Double, () -> Void)] = [
            ("open", 1.0, { home.openSearch() }),
            ("rare-1", 1.0, { home.searchScreen?.searchWord("円偏波") }),
            ("rare-2", 1.0, { home.searchScreen?.searchWord("楕円偏波") }),
            ("common", 1.0, { home.searchScreen?.searchWord("微分方程式") }),
            ("names", 1.0, { home.searchScreen?.searchWord("検索計測") }),
            ("scroll", 1.8, {
                guard let view = home.searchScreen?.view.subviews.compactMap({ $0 as? UICollectionView }).first else { return }
                var count = 0
                DisplayLinkLoop { done in
                    let most = max(view.contentSize.height - view.bounds.height, 0)
                    view.contentOffset.y = min(view.contentOffset.y + 14, most)
                    count += 1
                    done = count >= 90
                }.start()
            }),
            ("back", 1.0, { home.searchScreen?.navigationController?.popViewController(animated: true) }),
        ]
        func step(_ i: Int) {
            guard i < steps.count else {
                result["frames"] = frames
                result["searchSeconds"] = times
                if let data = try? JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys]) {
                    try? data.write(to: ciDocuments.appendingPathComponent("home-search-timing.json"))
                }
                return finishCIRun()
            }
            let (name, after, action) = steps[i]
            let recorder = FrameRecorder()
            recorder.start()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                recorder.mark()
                action()
                DispatchQueue.main.asyncAfter(deadline: .now() + after) {
                    var row = recorder.stop()
                    row["action"] = name
                    if let search = home.searchScreen, name != "open", name != "back", name != "scroll" {
                        times[name, default: []].append(search.lastSeconds)
                        row["results"] = search.results.count
                    }
                    frames.append(row)
                    step(i + 1)
                }
            }
        }
        step(0)
    }
}
