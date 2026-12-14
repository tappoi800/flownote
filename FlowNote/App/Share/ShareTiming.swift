import UIKit

// MARK: - CI: frame drops of the share screens

extension RootViewController {
    /// CI (`-FlowNoteShareTiming small|large`): the frames that came late while the share
    /// screens move, three rounds of: the sheet opening, 「場所を選択」 coming in, Documents
    /// opening, the list scrolling, Documents closing, going back, the sheet closing.
    /// `large`: with 200 notes and 30 folders in the library. Written to share-timing-<mode>.json.
    func runShareTiming(_ mode: String) {
        let library = NoteLibrary.shared
        if mode == "large", (try? library.existingDirectory("棚01")) == nil {
            for f in 1...30 { _ = try? library.createFolder(named: String(format: "棚%02d", f)) }
            for n in 1...200 {
                let folder = n % 2 == 0 ? "" : String(format: "棚%02d", n % 30 + 1)
                _ = try? library.createBlank(title: "計測\(n)", pages: 1, in: folder)
            }
        }
        library.refreshList { [weak self] _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { self?.measureShareRound(mode, round: 0, results: []) }
        }
    }

    private func measureShareRound(_ mode: String, round: Int, results: [[String: Any]]) {
        guard round < 3 else {
            if let data = try? JSONSerialization.data(withJSONObject: results, options: [.prettyPrinted]) {
                try? data.write(to: ciDocuments.appendingPathComponent("share-timing-\(mode).json"))
            }
            return finishCIRun()
        }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ci-timing-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let pdfURL = folder.appendingPathComponent("計測資料.pdf")
        let pdf = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 595, height: 842)).pdfData { context in
            for page in 1...20 {
                context.beginPage()
                ("計測 \(page)" as NSString).draw(at: CGPoint(x: 60, y: 80), withAttributes: [.font: UIFont.boldSystemFont(ofSize: 36)])
            }
        }
        try? pdf.write(to: pdfURL)
        guard let received = try? SharedFiles.receive([pdfURL]) else { return finishCIRun() }

        var picker: PlacePickerViewController? {
            ciShareSheet?.navigationController?.topViewController as? PlacePickerViewController
        }
        let steps: [(String, () -> Void)] = [
            ("open", { [weak self] in self?.showShareSheet(received.files) }),
            ("place", { [weak self] in self?.ciShareSheet?.choosePlace() }),
            ("expand", { if let picker, let documents = picker.rows.first { picker.toggle(documents) } }),
            ("scroll", {
                guard let table = picker?.table else { return }
                var frames = 0
                DisplayLinkLoop { done in
                    let most = max(table.contentSize.height - table.bounds.height, 0)
                    table.contentOffset.y = min(table.contentOffset.y + 10, most)
                    frames += 1
                    done = frames >= 90
                }.start()
            }),
            ("collapse", {
                guard let picker, let documents = picker.rows.first else { return }
                picker.table.setContentOffset(.zero, animated: false)
                picker.toggle(documents)
            }),
            ("back", { picker?.navigationController?.popViewController(animated: true) }),
            ("close", { [weak self] in self?.ciShareSheet?.navigationController?.dismiss(animated: true) }),
        ]
        var rows = results
        func step(_ i: Int) {
            guard i < steps.count else {
                return DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                    self?.measureShareRound(mode, round: round + 1, results: rows)
                }
            }
            // At 60 Hz as the other measurements here (the simulator gives 60; a mix of rates
            // between the two display links counted frames as late that were not).
            let recorder = FrameRecorder()
            recorder.start()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                recorder.mark()
                steps[i].1()
                DispatchQueue.main.asyncAfter(deadline: .now() + (steps[i].0 == "scroll" ? 1.2 : 0.9)) {
                    var row = recorder.stop()
                    row["action"] = steps[i].0
                    row["round"] = round
                    row["mode"] = mode
                    row["libraryNotes"] = NoteLibrary.shared.entries.count
                    row["libraryFolders"] = NoteLibrary.shared.folders.count
                    rows.append(row)
                    step(i + 1)
                }
            }
        }
        step(0)
    }
}

// MARK: - CI: windows

/// CI only: how many windows FlowNote has, written to Documents/ci-windows.txt every half
/// second once a CI build is asked to watch (`-FlowNoteWindowWatch YES`, or a `flownote-ci:`
/// link, a URL type that only CI builds have): connected scenes, open sessions, the window that
/// took the last shared file in and the window used last.
enum CIWindows {
    static var receivedIn = ""
    static var lastActive = ""
    /// Where the last share sheet started (its 「読み込み先」).
    static var shareStart: ShareDestination?
    /// What `-FlowNoteCIOpenFolders` did in this run ("-", "waiting", "opened <path>").
    static var folderState = "-"
    /// The remembered tabs read back so far ("-": none to read, "3/5", "done").
    static var restoreState = "-"
    /// Where a CI window scenario is (`runWindowScenario`): the UI test acts on `minimize-…`.
    static var step = "-"
    /// A CI window scenario's report (JSON), on a label of its own for the UI test to print.
    static var result = ""
    private static var timer: Timer?

    static func watch() {
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { _ in write() }
        write()
    }

    static func write() {
        let app = UIApplication.shared
        // Where a sheet shown now in the window used last would start, and where the last one did.
        let lastRoot = app.connectedScenes.first { $0.session.persistentIdentifier == lastActive }
            .flatMap { ($0 as? UIWindowScene)?.windows.first?.rootViewController as? RootViewController }
        let line = "connected=\(app.connectedScenes.count) sessions=\(app.openSessions.count) received=\(receivedIn) lastActive=\(lastActive)"
            + " start=\(name(shareStart)) lastActiveStart=\(name(lastRoot?.shareStart)) ciFolder=\(folderState.replacingOccurrences(of: " ", with: "_")) restore=\(restoreState) step=\(step)"
        let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("ci-windows.txt")
        try? Data(line.utf8).write(to: url, options: .atomic)
        // The UI test reads it here (it cannot read the app's files): a tiny label on each window.
        for case let scene as UIWindowScene in app.connectedScenes {
            for window in scene.windows where window.rootViewController != nil {
                let label = (window.viewWithTag(Self.labelTag) as? UILabel) ?? {
                    let made = UILabel(frame: CGRect(x: 0, y: 0, width: 2, height: 2))
                    made.tag = Self.labelTag
                    made.alpha = 0.05
                    made.isAccessibilityElement = true
                    made.accessibilityIdentifier = "ci-windows"
                    window.addSubview(made)
                    return made
                }()
                label.accessibilityLabel = line
                window.bringSubviewToFront(label)
                if !result.isEmpty {
                    let report = (window.viewWithTag(Self.labelTag + 1) as? UILabel) ?? {
                        let made = UILabel(frame: CGRect(x: 2, y: 0, width: 2, height: 2))
                        made.tag = Self.labelTag + 1
                        made.alpha = 0.05
                        made.isAccessibilityElement = true
                        made.accessibilityIdentifier = "ci-window-result"
                        window.addSubview(made)
                        return made
                    }()
                    report.accessibilityLabel = result
                }
            }
        }
    }

    private static let labelTag = 0xC1_0E

    private static func name(_ destination: ShareDestination?) -> String {
        switch destination {
        case .folder(let path)?: return path.isEmpty ? "Documents" : path
        case .note?: return "note"
        case nil: return "-"
        }
    }

    /// The file a `flownote-ci://share?path=<path>` link stands for (nil: not such a link).
    static func sharedFile(_ url: URL) -> URL? {
        guard url.scheme == "flownote-ci", let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems else { return nil }
        // A file in this app's Documents by its name (its container's path changes when the UI
        // test installs the app again), or a full path.
        if let name = items.first(where: { $0.name == "name" })?.value {
            return FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent(name)
        }
        guard let path = items.first(where: { $0.name == "path" })?.value else { return nil }
        return URL(fileURLWithPath: path)
    }
}
