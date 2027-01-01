import UIKit

/// A quick memo asked for, until it is shown: read or made, then drawn under what is on the window.
final class QuickMemoOpening {
    /// The note it was asked for from (nil: the home screen).
    weak var over: InkNoteViewController?
    let fromHome: Bool
    let pressed = CACurrentMediaTime()
    /// Under everything on the window, once its memo is there.
    var screen: QuickMemoViewController?

    init(over editor: InkNoteViewController?) {
        over = editor
        fromHome = editor == nil
    }
}

/// The quick memo in a window: opened over whatever is on it (which stays as it is, alive, under
/// it), closed back to that, and saved.
extension RootViewController {
    private var canShowQuickMemo: Bool {
        !isDemo && !CloudStorage.viewingOnly && traitCollection.userInterfaceIdiom != .phone
    }

    // MARK: Opening

    /// What is on the window stays, and can be used, until the memo is drawn with all its bars; then
    /// one takes the other's place at once (from the home screen: with a note's fade).
    func openQuickMemo() {
        guard canShowQuickMemo, quickMemo == nil, quickMemoOpening == nil, !restoringSession, presentedViewController == nil,
              CloudStorage.shared.location != nil, !NoteLibrary.shared.policy.readOnly, showsHome || shownEditor != nil else { return }
        finishFade()
        quickMemoBand.hide()
        if showsHome { view.endEditing(true) }
        let opening = QuickMemoOpening(over: shownEditor)
        quickMemoOpening = opening
        let usual = QuickMemo.mode == .usual
        showLoading(true, after: 0.5)
        QuickMemo.begin(usual: usual, again: nil) { [weak self] result in
            self?.showLoading(false)
            guard let self, self.quickMemoOpening === opening else {
                // (Something else was chosen meanwhile.)
                if case .success(let note) = result { QuickMemo.letGo(note) }
                return
            }
            switch result {
            case .success(let note):
                self.prepareQuickMemo(note, usual: usual, opening)
            case .failure(let error):
                self.quickMemoOpening = nil
                self.showMessage("クイックメモを開けませんでした", error.localizedDescription)
            }
        }
    }

    /// The memo's whole screen under what is on the window, laid out and drawn there.
    private func prepareQuickMemo(_ note: NoteDocument, usual: Bool, _ opening: QuickMemoOpening) {
        let screen = quickMemoScreen(QuickMemo.Open(usual: usual, origin: QuickMemo.Origin(), memo: nil, began: nil))
        opening.screen = screen
        let editor = quickMemoEditor(note)
        take(note, on: screen)
        addChild(screen)
        screen.view.frame = view.bounds
        screen.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        screen.view.accessibilityElementsHidden = true
        view.insertSubview(screen.view, at: 0)
        screen.didMove(toParent: self)
        screen.show(editor)
        editor.hearsPencilTaps = false
        if let over = shownEditor { editor.takeTools(of: over) }
        UIView.performWithoutAnimation {
            view.layoutIfNeeded()
            editor.layOutBars()
        }
        editor.whenSharp(within: 1) { [weak self] in self?.switchToQuickMemo(opening) }
    }

    private func switchToQuickMemo(_ opening: QuickMemoOpening) {
        guard quickMemoOpening === opening, let screen = opening.screen, let editor = screen.editor else { return }
        let over = shownEditor
        guard opening.fromHome ? showsHome : over != nil && over === opening.over,
              presentedViewController == nil, !editor.note.isDeleted, view.window != nil else { return cancelQuickMemoOpening() }
        if let over {
            // A stroke being written, or still looked at for a scratch-out, ends first.
            let again = { [weak self] () -> Void in self?.switchToQuickMemo(opening) }
            if over.isWriting { return over.whenPenUp(again) }
            if over.hasPendingLifts { return over.whenLiftsDone(again) }
            editor.takeTools(of: over)
            UIView.performWithoutAnimation { editor.layOutBars() }
        }
        let home = over == nil && Self.fadesOnOpen ? view.snapshotView(afterScreenUpdates: false) : nil
        screen.record.origin = quickMemoOrigin()
        quickMemoOpening = nil
        quickMemo = screen
        view.endEditing(true)
        quickMemoBand.hide()
        view.bringSubviewToFront(screen.view)
        screen.view.accessibilityElementsHidden = false
        screen.view.accessibilityViewIsModal = true
        over?.isCovered = true
        editor.hearsPencilTaps = true
        editor.resumeFrameLog()
        setNeedsStatusBarAppearanceUpdate()
        placeBands()
        rememberQuickMemo()
        // (The fade starts where a note's does, its memo being drawn already.)
        if let home { fadeIn(editor, under: home, pressed: max(opening.pressed, CACurrentMediaTime() - ContentFade.times[2])) }
    }

    /// Something else was chosen before the memo was there.
    func cancelQuickMemoOpening() {
        guard let opening = quickMemoOpening else { return }
        quickMemoOpening = nil
        // (Still being read or made: let go once it is there.)
        guard let screen = opening.screen else { return }
        takeOut(screen)
        if let note = screen.note { QuickMemo.letGo(note) }
    }

    private func takeOut(_ screen: QuickMemoViewController) {
        screen.willMove(toParent: nil)
        screen.view.removeFromSuperview()
        screen.removeFromParent()
        // (Drawing under it again already: the log it stopped goes on.)
        (quickMemo == nil ? shownEditor : nil)?.resumeFrameLog()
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

    private func quickMemoScreen(_ record: QuickMemo.Open) -> QuickMemoViewController {
        let screen = QuickMemoViewController(record: record)
        screen.onClose = { [weak self] in self?.closeQuickMemo(offersName: true) }
        screen.onNew = { [weak self] in self?.newQuickMemo() }
        screen.onSave = { [weak self] in self?.saveQuickMemo() }
        return screen
    }

    /// At launch: its screen at once, the memo in it when it is read (`loadQuickMemo`).
    private func showQuickMemo(_ record: QuickMemo.Open) {
        quickMemoBand.hide()
        let screen = quickMemoScreen(record)
        quickMemo = screen
        shownEditor?.isCovered = true
        addChild(screen)
        screen.view.frame = view.bounds
        screen.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        screen.view.accessibilityViewIsModal = true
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
            guard let self, let screen, self.quickMemo === screen, !screen.isLeaving else {
                // (Closed meanwhile.)
                if case .success(let note) = result { QuickMemo.letGo(note) }
                return
            }
            switch result {
            case .success(let note):
                let editor = self.quickMemoEditor(note)
                self.take(note, on: screen)
                screen.show(editor)
                self.rememberQuickMemo()
            case .failure(let error):
                self.takeQuickMemoAway(goesBack: true)
                self.showMessage("クイックメモを開けませんでした", error.localizedDescription)
            }
        }
    }

    /// The memo's editor: as a tab's, its クイックメモ button doing what × does.
    private func quickMemoEditor(_ note: NoteDocument) -> InkNoteViewController {
        let editor = InkNoteViewController(note: note, state: lastPlace(of: note.id))
        wire(editor)
        editor.onQuickMemo = { [weak self] in self?.closeQuickMemo(offersName: true) }
        return editor
    }

    /// What is remembered of the screen's memo: it is `note` now.
    private func take(_ note: NoteDocument, on screen: QuickMemoViewController) {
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
        screen.record = record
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
    /// is shown). `offersName`: closed with ×. `atOnce`: without waiting for what is under it.
    func closeQuickMemo(offersName: Bool = false, atOnce: Bool = false, then: (() -> Void)? = nil) {
        guard let screen = quickMemo else {
            cancelQuickMemoOpening()
            then?()
            return
        }
        whenQuickMemoSettled(screen) { [weak self] in
            guard let self, self.quickMemo === screen else { return }
            if screen.isLeaving {
                if let then { screen.afterLeaving.append(then) }
                return
            }
            let note = screen.note
            var offered: QuickMemo.Memo?
            if let note {
                self.keepQuickMemoPlace()
                self.rememberQuickMemo()
                let record = screen.record
                let offers = offersName && !record.usual && record.memo?.saved != true && !note.isDeleted
                    && note.toc.modified > (record.began ?? .distantPast) && !QuickMemo.isBlank(note)
                if offers { offered = record.memo }
                note.save()
            }
            let gone = { [weak self] () -> Void in
                if let note { QuickMemo.letGo(note) }
                if let self, let offered {
                    self.quickMemoBand.show(in: self) { [weak self] in self?.nameClosedMemo(offered, screen.record.origin) }
                }
                then?()
                let more = screen.afterLeaving
                screen.afterLeaving = []
                more.forEach { $0() }
            }
            if then != nil || atOnce || self.view.window?.windowScene?.activationState == .background {
                self.takeQuickMemoAway(goesBack: then == nil)
                return gone()
            }
            self.leaveQuickMemo(screen, gone)
        }
    }

    /// Back to what is under it: the home screen with the fade of going home from a note, a note at
    /// once, as soon as it is drawn there. `gone`: run once, when it has left.
    private func leaveQuickMemo(_ screen: QuickMemoViewController, _ gone: @escaping () -> Void) {
        screen.isLeaving = true
        if showsHome { return fadeQuickMemoAway(screen, gone) }
        let origin = screen.record.origin.note
        guard let under = shownEditor, origin == nil || currentNoteID == origin else {
            takeQuickMemoAway(goesBack: true)
            return gone()
        }
        screen.editor?.hearsPencilTaps = false
        uncover(under, from: screen)
        under.whenSharp(within: 0.5) { [weak self] in
            if let self, self.quickMemo === screen { self.takeQuickMemoAway(goesBack: true) }
            gone()
        }
    }

    /// The note under the memo is drawn again, with the tool chosen in the memo.
    private func uncover(_ under: InkNoteViewController?, from screen: QuickMemoViewController) {
        guard let under, under.isCovered else { return }
        if let memo = screen.editor {
            under.takeTools(of: memo)
            UIView.performWithoutAnimation { under.layOutBars() }
        }
        under.isCovered = false
    }

    /// As `fadeToHome` does it for a note: the colour strip goes in the first frame; in the next, a
    /// picture of the memo's screen is laid over it and fades; then the home screen is under that.
    private func fadeQuickMemoAway(_ screen: QuickMemoViewController, _ gone: @escaping () -> Void) {
        screen.editor?.showsColourStrip = false
        screen.editor?.hidePageNumber()
        DisplayLinkLoop { [weak self] done in
            done = true
            guard let self, self.quickMemo === screen else { return gone() }
            guard self.showsHome, let picture = self.view.snapshotView(afterScreenUpdates: false) else {
                self.takeQuickMemoAway(goesBack: true)
                return gone()
            }
            self.finishFade()
            let fade = ContentFade(picture, over: self.view, from: CACurrentMediaTime() - ContentFade.times[1])
            self.fade = fade
            DisplayLinkLoop { [weak self] done in
                done = true
                guard let self, self.quickMemo === screen, self.showsHome, fade.isRunning else {
                    fade.finish()
                    if let self, self.quickMemo === screen { self.takeQuickMemoAway(goesBack: true) }
                    return gone()
                }
                self.homeScreen.holdsReload = true
                self.homeScreen.hidesItems = true
                self.takeQuickMemoAway(goesBack: true, under: fade)
                fade.whenDone(gone)
            }.start()
        }.start()
    }

    /// `fade`: its picture is over the window; the screen itself goes once that is over (taking it
    /// out holds up the screen for a moment).
    private func takeQuickMemoAway(goesBack: Bool, under fade: ContentFade? = nil) {
        guard let screen = quickMemo else { return }
        quickMemo = nil
        QuickMemo.forget(window: sessionID)
        screen.view.endEditing(true)
        if let fade {
            screen.view.accessibilityViewIsModal = false
            screen.view.accessibilityElementsHidden = true
            view.sendSubviewToBack(screen.view)
            fade.whenDone { [weak self] in self?.takeOut(screen) }
            homeComes(under: fade)
        } else {
            takeOut(screen)
        }
        // The note it was opened over is gone: the home screen, not another tab.
        if goesBack, !restoringSession, let note = screen.record.origin.note, currentNoteID != note { select(nil) }
        uncover(shownEditor, from: screen)
        if showsHome { homeScreen.reload() }
        setNeedsStatusBarAppearanceUpdate()
        placeBands()
    }

    /// The memo was deleted meanwhile (in another window, on another device, in the Files app).
    func leaveDeletedQuickMemo() {
        guard let screen = quickMemo, !screen.isLeaving, let note = screen.note, note.isDeleted else { return }
        takeQuickMemoAway(goesBack: true)
        NoteLibrary.shared.close(note)
        showMessage("クイックメモを閉じました", "開いていたメモが削除されました。")
    }

    // MARK: A new memo

    /// The blank memo is drawn under the one shown, then takes its place at once.
    private func newQuickMemo() {
        guard let screen = quickMemo, !screen.record.usual, !screen.isBusy, !screen.isLeaving, screen.note != nil else { return }
        whenQuickMemoSettled(screen) { [weak self] in
            guard let self, self.quickMemo === screen, !screen.isBusy, !screen.isLeaving, let old = screen.editor,
                  !QuickMemo.isBlank(old.note) else { return }
            old.note.save()
            screen.isBusy = true
            self.showLoading(true, after: 0.5)
            QuickMemo.create(usual: false) { [weak self] result in
                self?.showLoading(false)
                guard let self, self.quickMemo === screen, !screen.isLeaving else {
                    if case .success(let new) = result { QuickMemo.letGo(new) }
                    return
                }
                switch result {
                case .success(let new):
                    let editor = self.quickMemoEditor(new)
                    screen.prepare(editor)
                    editor.takeTools(of: old)
                    UIView.performWithoutAnimation {
                        screen.view.layoutIfNeeded()
                        editor.layOutBars()
                    }
                    editor.whenSharp(within: 1) { [weak self] in
                        if let self { return self.switchMemo(on: screen, from: old, to: editor) }
                        screen.drop(editor)
                        QuickMemo.letGo(new)
                    }
                case .failure(let error):
                    screen.isBusy = false
                    self.showMessage("新しいメモを作れませんでした", error.localizedDescription)
                }
            }
        }
    }

    private func switchMemo(on screen: QuickMemoViewController, from old: InkNoteViewController, to new: InkNoteViewController) {
        // (Closed meanwhile, or something was opened over the memo.)
        guard quickMemo === screen, !screen.isLeaving, screen.editor === old, presentedViewController == nil, !new.note.isDeleted else {
            screen.drop(new)
            screen.isBusy = false
            return QuickMemo.letGo(new.note)
        }
        let again = { [weak self] () -> Void in self?.switchMemo(on: screen, from: old, to: new) }
        if old.isWriting { return old.whenPenUp(again) }
        if old.hasPendingLifts { return old.whenLiftsDone(again) }
        new.takeTools(of: old)
        UIView.performWithoutAnimation { new.layOutBars() }
        old.finishForClosing()
        keepQuickMemoPlace()
        rememberQuickMemo()
        old.note.save()
        take(new.note, on: screen)
        screen.show(new)
        screen.isBusy = false
        rememberQuickMemo()
        QuickMemo.letGo(old.note)
    }

    // MARK: 「保存」

    private func saveQuickMemo() {
        guard let screen = quickMemo, !screen.record.usual, !screen.isBusy, !screen.isLeaving, screen.note != nil else { return }
        whenQuickMemoSettled(screen) { [weak self] in
            guard let self, self.quickMemo === screen, !screen.isLeaving, let note = screen.note else { return }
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
                    if root.quickMemo?.note?.id == id { root.closeQuickMemo(atOnce: true) }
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
