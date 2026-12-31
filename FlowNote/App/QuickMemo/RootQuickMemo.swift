import UIKit

/// The quick memo in a window: opened over whatever is on it (which stays as it is, alive, under
/// it), closed back to that, and saved.
extension RootViewController {
    private var canShowQuickMemo: Bool {
        !isDemo && !CloudStorage.viewingOnly && traitCollection.userInterfaceIdiom != .phone
    }

    // MARK: Opening

    func openQuickMemo() {
        guard canShowQuickMemo, quickMemo == nil, !restoringSession, presentedViewController == nil,
              CloudStorage.shared.location != nil, !NoteLibrary.shared.policy.readOnly, showsHome || shownEditor != nil else { return }
        if let editor = shownEditor {
            // A stroke being written, or still looked at for a scratch-out, ends first.
            if editor.isWriting { return editor.whenPenUp { [weak self] in self?.openQuickMemo() } }
            if editor.hasPendingLifts { return editor.whenLiftsDone { [weak self] in self?.openQuickMemo() } }
        }
        finishFade()
        view.endEditing(true)
        showQuickMemo(QuickMemo.Open(usual: QuickMemo.mode == .usual, origin: quickMemoOrigin(), memo: nil, began: nil))
        loadQuickMemo()
    }

    private func quickMemoOrigin() -> QuickMemo.Origin {
        var origin = QuickMemo.Origin()
        if let editor = shownEditor {
            let pages = editor.note.toc.pages, index = editor.currentPageIndex
            origin.note = editor.note.id
            origin.page = pages.indices.contains(index) ? pages[index].id : nil
        } else {
            origin.home = homeScreen.page.rawValue
            origin.folder = homeScreen.openFolder
            origin.scroll = homeScreen.scrolled
            origin.chat = homeScreen.page == .ai ? AIChatViewController.last : nil
        }
        return origin
    }

    /// The app ended with the quick memo open: it is there from the first screen (its memo comes
    /// once the library's place is known: `loadQuickMemo`).
    func showRememberedQuickMemo() {
        guard canShowQuickMemo, let record = QuickMemo.remembered(window: sessionID, firstWindow: firstWindow) else { return }
        restoredOrigin = record.origin
        showQuickMemo(record)
    }

    /// The tabs of the last run are back, under the quick memo: what was on the window when it was
    /// opened, or the home screen when that is gone.
    func restoreUnderQuickMemo() {
        guard let origin = restoredOrigin else { return }
        restoredOrigin = nil
        if let note = origin.note {
            if currentNoteID != note { select(nil) }
            return
        }
        if !showsHome { select(nil) }
        guard let page = origin.home.flatMap(HomePage.init(rawValue:)) else { return }
        guard page == .ai else { return homeScreen.restore(page, folder: origin.folder ?? "", scrolled: origin.scroll ?? 0) }
        homeScreen.showAIChat(origin.chat)
        guard let chat = origin.chat else { return }
        AIChatStore.shared.load { [weak self] in
            guard AIChatStore.shared.chat(chat) == nil, let home = self?.homeScreen, home.page == .ai else { return }
            home.showAIChat(nil)
            home.select(.documents)
        }
    }

    private func showQuickMemo(_ record: QuickMemo.Open) {
        quickMemoBand.hide()
        let screen = QuickMemoViewController(record: record)
        screen.onClose = { [weak self] in self?.closeQuickMemo(offersName: true) }
        screen.onNew = { [weak self] in self?.newQuickMemo() }
        screen.onSave = { [weak self] in self?.saveQuickMemo() }
        quickMemo = screen
        shownEditor?.isCovered = true
        addChild(screen)
        screen.view.frame = view.bounds
        screen.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(screen.view)
        screen.didMove(toParent: self)
        setNeedsStatusBarAppearanceUpdate()
        placeBands()
    }

    func loadQuickMemo() {
        guard let screen = quickMemo, screen.note == nil else { return }
        showLoading(true, after: 0.5)
        QuickMemo.begin(usual: screen.record.usual, again: screen.record.memo) { [weak self, weak screen] result in
            self?.showLoading(false)
            guard let self, let screen, self.quickMemo === screen else {
                // (Closed meanwhile.)
                if case .success(let note) = result { QuickMemo.letGo(note) }
                return
            }
            switch result {
            case .success(let note):
                self.put(note, on: screen)
            case .failure(let error):
                self.takeQuickMemoAway(goesBack: true)
                self.showMessage("クイックメモを開けませんでした", error.localizedDescription)
            }
        }
    }

    private func put(_ note: NoteDocument, on screen: QuickMemoViewController) {
        var record = screen.record
        let isSame = record.memo?.id == note.id
        let kept = record.usual ? QuickMemo.usual : QuickMemo.last
        if !isSame || record.began == nil { record.began = note.toc.modified }
        let memo = QuickMemo.Memo(id: note.id, place: NoteLibrary.shared.place(of: note.url),
                                  saved: isSame && record.memo?.saved == true || kept?.id == note.id && kept?.saved == true)
        record.memo = memo
        if !isSame || kept?.id == note.id {
            if record.usual { QuickMemo.usual = memo } else { QuickMemo.last = memo }
        }
        let editor = InkNoteViewController(note: note, state: lastPlace(of: note.id))
        editor.toolBarView.showsQuickMemo = false
        wire(editor)
        screen.record = record
        screen.show(editor)
        rememberQuickMemo()
    }

    /// The window's quick memo, for the next run (and the memo's place, which may be another now).
    func rememberQuickMemo() {
        guard let screen = quickMemo, let note = screen.note, !note.isDeleted else { return }
        if let place = NoteLibrary.shared.place(of: note.url) {
            screen.record.memo?.place = place
            if QuickMemo.last?.id == note.id { QuickMemo.last?.place = place }
            if QuickMemo.usual?.id == note.id { QuickMemo.usual?.place = place }
        }
        QuickMemo.remember(screen.record, window: sessionID)
        // In the lists (search, the other windows) once something is in it.
        if NoteLibrary.shared.entry(note.id) == nil, !QuickMemo.isBlank(note) { NoteLibrary.shared.changed(at: [note.url]) }
    }

    /// Where the memo is looked at now.
    func keepQuickMemoPlace() {
        guard let editor = quickMemo?.editor else { return }
        NotePlaces.shared.set(editor.currentViewState(), of: editor.note.id, seen: Date())
        NotePlaces.shared.save()
    }

    // MARK: Closing

    /// Runs `action` once nothing is being written in the memo, with all of it in the note.
    private func whenQuickMemoSettled(_ screen: QuickMemoViewController, _ action: @escaping () -> Void) {
        guard let editor = screen.editor else { return action() }
        let again = { [weak self, weak screen] () -> Void in
            if let self, let screen, self.quickMemo === screen { self.whenQuickMemoSettled(screen, action) }
        }
        if editor.isWriting { return editor.whenPenUp(again) }
        if editor.hasPendingLifts { return editor.whenLiftsDone(again) }
        editor.finishForClosing()
        action()
    }

    /// The memo is saved and its screen goes: back to what is under it, or `then` (something else
    /// is shown). `offersName`: closed with ×.
    func closeQuickMemo(offersName: Bool = false, then: (() -> Void)? = nil) {
        guard let screen = quickMemo else {
            then?()
            return
        }
        whenQuickMemoSettled(screen) { [weak self] in
            guard let self, self.quickMemo === screen else { return }
            guard let note = screen.note else {
                self.takeQuickMemoAway(goesBack: then == nil)
                then?()
                return
            }
            self.keepQuickMemoPlace()
            self.rememberQuickMemo()
            let record = screen.record
            let offers = offersName && !record.usual && record.memo?.saved != true && !note.isDeleted
                && note.toc.modified > (record.began ?? .distantPast) && !QuickMemo.isBlank(note)
            note.save()
            self.takeQuickMemoAway(goesBack: then == nil)
            QuickMemo.letGo(note)
            if offers, let memo = record.memo {
                self.quickMemoBand.show(in: self) { [weak self] in self?.nameClosedMemo(memo, record.origin) }
            }
            then?()
        }
    }

    private func takeQuickMemoAway(goesBack: Bool) {
        guard let screen = quickMemo else { return }
        quickMemo = nil
        QuickMemo.forget(window: sessionID)
        screen.view.endEditing(true)
        screen.willMove(toParent: nil)
        screen.view.removeFromSuperview()
        screen.removeFromParent()
        // The note it was opened over is gone: the home screen, not another tab.
        if goesBack, !restoringSession, let note = screen.record.origin.note, currentNoteID != note { select(nil) }
        shownEditor?.isCovered = false
        if showsHome { homeScreen.reload() }
        setNeedsStatusBarAppearanceUpdate()
        placeBands()
    }

    /// The memo was deleted meanwhile (in another window, on another device, in the Files app).
    func leaveDeletedQuickMemo() {
        guard let note = quickMemo?.note, note.isDeleted else { return }
        takeQuickMemoAway(goesBack: true)
        NoteLibrary.shared.close(note)
        showMessage("クイックメモを閉じました", "開いていたメモが削除されました。")
    }

    // MARK: A new memo

    private func newQuickMemo() {
        guard let screen = quickMemo, !screen.record.usual, !screen.isBusy, screen.note != nil else { return }
        whenQuickMemoSettled(screen) { [weak self] in
            guard let self, self.quickMemo === screen, !screen.isBusy, let note = screen.note, !QuickMemo.isBlank(note) else { return }
            self.keepQuickMemoPlace()
            note.save()
            screen.isBusy = true
            self.showLoading(true, after: 0.5)
            QuickMemo.create(usual: false) { [weak self] result in
                self?.showLoading(false)
                guard let self, self.quickMemo === screen else {
                    if case .success(let new) = result { QuickMemo.letGo(new) }
                    return
                }
                switch result {
                case .success(let new):
                    self.put(new, on: screen)
                    QuickMemo.letGo(note)
                case .failure(let error):
                    self.showMessage("新しいメモを作れませんでした", error.localizedDescription)
                }
                screen.isBusy = false
            }
        }
    }

    // MARK: 「保存」

    private func saveQuickMemo() {
        guard let screen = quickMemo, !screen.record.usual, !screen.isBusy, screen.note != nil else { return }
        whenQuickMemoSettled(screen) { [weak self] in
            guard let self, self.quickMemo === screen, let note = screen.note else { return }
            note.save()
            self.showSavePanel(note, screen.record.origin, finished: {})
        }
    }

    /// 「名前をつける」 on the band: the closed memo's panel over what is on the window.
    private func nameClosedMemo(_ memo: QuickMemo.Memo, _ origin: QuickMemo.Origin) {
        guard presentedViewController == nil, quickMemo == nil else { return }
        QuickMemo.reopen(memo) { [weak self] note in
            guard let self, let note else {
                self?.showMessage("メモが見つかりません", "削除されたか、ほかの場所に移されています。")
                return
            }
            guard self.presentedViewController == nil, self.quickMemo == nil else { return NoteLibrary.shared.close(note) }
            self.showSavePanel(note, origin, finished: { NoteLibrary.shared.close(note) })
        }
    }

    /// `finished`: run once, when the panel is gone and the note no longer needed for it.
    private func showSavePanel(_ note: NoteDocument, _ origin: QuickMemo.Origin, finished: @escaping () -> Void) {
        guard presentedViewController == nil else { return finished() }
        let current = origin.note.flatMap { $0 == note.id ? nil : NoteLibrary.shared.url(of: $0) }
        let panel = QuickMemoSavePanel(note: note, hasCurrent: current != nil && origin.page != nil)
        panel.onClosed = finished
        panel.onSave = { [weak self] choice in
            guard let self else { return finished() }
            switch choice {
            case .folder(let path, let name):
                QuickMemo.store(note, in: path, name: name) { [weak self] result in
                    if case .success = result { self?.quickMemoSaved(note) }
                    self?.dismiss(animated: true) {
                        finished()
                        if case .failure(let error) = result {
                            self?.rememberQuickMemo()
                            self?.showMessage("保存できませんでした", error.localizedDescription + "\nメモはそのまま残っています。")
                        }
                    }
                }
            case .note(let url):
                self.insertQuickMemo(note, into: url, .end, of: nil, finished: finished)
            case .current(let place):
                // (Where it is now.)
                guard let url = origin.note.flatMap(NoteLibrary.shared.url(of:)) else {
                    return self.insertFailed(NoteFileError.io("入れ先のノートが見つかりません"), finished: finished)
                }
                self.insertQuickMemo(note, into: url, place, of: origin.page, finished: finished)
            }
        }
        present(panel.inSheet(), animated: true)
    }

    private func quickMemoSaved(_ note: NoteDocument) {
        QuickMemo.keep(note.id)
        if QuickMemo.last?.id == note.id { QuickMemo.last?.saved = true }
        if let screen = quickMemo, screen.note === note {
            screen.record.memo?.saved = true
            rememberQuickMemo()
        }
    }

    private func insertFailed(_ error: Error, finished: @escaping () -> Void) {
        dismiss(animated: true) { [weak self] in
            finished()
            self?.showMessage("ノートに入れられませんでした", error.localizedDescription + "\nメモはそのまま残っています。")
        }
    }

    private func insertQuickMemo(_ note: NoteDocument, into url: URL, _ place: QuickMemo.Place, of page: UUID?, finished: @escaping () -> Void) {
        QuickMemo.insert(note, into: url, place, of: page) { [weak self] result in
            guard let self else { return finished() }
            switch result {
            case .failure(let error):
                self.insertFailed(error, finished: finished)
            case .success(let put):
                self.dismiss(animated: true) { [weak self] in
                    finished()
                    self?.quickMemoWentIn(note, put.url, page: put.page)
                }
            }
        }
    }

    /// All of the memo is in the note at `url`: the memo goes to the trash, and that note is shown
    /// at the first page put in.
    private func quickMemoWentIn(_ note: NoteDocument, _ url: URL, page: Int) {
        let id = note.id
        QuickMemo.keep(id)
        if QuickMemo.last?.id == id { QuickMemo.last = nil }
        let goOn = { [weak self] () -> Void in
            // Wherever else it is open, it closes first.
            for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
                for case let root as RootViewController in scene.windows.map(\.rootViewController) {
                    if root.quickMemo?.note?.id == id { root.closeQuickMemo() }
                    root.closeTabs(of: id)
                }
            }
            NoteLibrary.shared.delete(note.url) { result in
                if case .failure(let error) = result {
                    self?.showMessage("メモをゴミ箱に入れられませんでした", "ノートには入っています。\n" + error.localizedDescription)
                }
            }
            self?.openNote(at: url, page: page)
        }
        if quickMemo?.note === note { closeQuickMemo(then: goOn) } else { goOn() }
    }
}
