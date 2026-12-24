import Foundation

/// Puts together two versions of a note's table of contents that were changed apart (two devices
/// writing the same note), page by page, without losing anything:
///
/// - `base` is the version both started from (the one this device read or wrote last);
/// - a page whose ink one side wrote over the other's (the page's history says so) takes the
///   newer one, even when the other side's table of contents is older than `base`;
/// - a page only one side changed (its ink file, size or background) takes that side's version;
/// - of two versions one device wrote, the later one counts, even if a save is missing in its history;
/// - a page both sides changed differently keeps ours, and theirs is added right after it as a
///   page of its own (so both sets of strokes stay);
/// - a page only one side added is added (after the page it followed on that side);
/// - a page one side removed goes, unless the other side changed it (then it stays);
/// - the order: theirs if only they reordered, otherwise ours;
/// - attachments and templates: everything either side uses.
///
/// Pure (no files): the caller reads the versions and writes the result.
enum NoteMerge {
    struct Result: Equatable {
        var toc: NoteTOC
        /// Pages added to keep their version of a page both sides changed (their new ids).
        var keptBoth: [UUID] = []
        /// The result differs from theirs (so it has to be written back for them to see it).
        var differsFromTheirs: Bool
        /// Pages kept twice, and pages that took their version (for the log).
        var decisions: [Decision] = []
    }

    struct Decision: Equatable {
        enum Kind { case keptBoth, replaced }
        var kind: Kind
        var page: UUID
        /// The two versions' ink (`NotePage.inkMark`).
        var ours: String
        var theirs: String
    }

    /// In front of the ink file name of a page of ours whose ink is not saved yet (the file is
    /// the version it was written over).
    static let unsaved = "unsaved:"

    /// - `diverged`: iCloud says the two were written at the same time. `base` may then be our own
    ///   last save, which they never saw: that ours is still as in `base` does not make theirs the
    ///   newer one. Whatever neither side is known to have written over is kept.
    /// - `own`: theirs is an earlier version this device itself wrote: a page of ours that comes
    ///   after it stays, and a page we no longer have was removed here.
    static func merge(base: NoteTOC, ours: NoteTOC, theirs: NoteTOC, diverged: Bool = false, own: Bool = false) -> Result {
        // Two saves of one page by one device are in the order of their numbers. Not relied on
        // when iCloud says the versions were written apart, unless this device knows it wrote both.
        let numbered = !diverged || own
        func newer(_ page: NotePage, than other: NotePage) -> Bool {
            Self.newer(page, than: other, numbered: numbered, anySize: own)
        }
        let baseByID = Dictionary(base.pages.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let theirsByID = Dictionary(theirs.pages.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let oursByID = Dictionary(ours.pages.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })

        func changed(_ page: NotePage?, from old: NotePage?) -> Bool {
            guard let page, let old else { return page != nil || old != nil }
            return !sameContent(page, old)
        }

        // The order to start from.
        let theyReordered = !own && order(theirs.pages, among: baseByID) != order(base.pages, among: theirsByID)
        let weReordered = order(ours.pages, among: baseByID) != order(base.pages, among: oursByID)
        var sequence: [UUID] = (theyReordered && !weReordered ? theirs.pages : ours.pages).map(\.id)
        var pages: [UUID: NotePage] = [:]
        var keptBoth: [UUID] = []
        var decisions: [Decision] = []
        func take(_ other: NotePage, over mine: NotePage) {
            pages[mine.id] = other
            if mine.ink != other.ink {
                decisions.append(Decision(kind: .replaced, page: mine.id, ours: mine.inkMark, theirs: other.inkMark))
            }
        }
        let trashedHere = Dictionary(ours.trash.map { ($0.page.id, $0.page) }, uniquingKeysWith: { a, _ in a })
        let trashedThere = Dictionary(theirs.trash.map { ($0.page.id, $0.page) }, uniquingKeysWith: { a, _ in a })
        /// The page went to the trash with everything `page` has on it.
        func covers(_ trashed: NotePage?, _ page: NotePage) -> Bool {
            guard let trashed else { return false }
            return sameContent(trashed, page) || newer(trashed, than: page)
        }
        /// A page only they have comes in: not one we removed.
        func comesIn(_ other: NotePage) -> Bool {
            if own { return false }
            if diverged, covers(trashedHere[other.id], other) { return false }
            return baseByID[other.id] == nil || changed(other, from: baseByID[other.id])
        }
        /// Their version is here already, as a page of its own (kept before), or written on since.
        func isHere(_ other: NotePage) -> Bool {
            guard let ink = other.ink else { return false }
            return ours.allPages.contains { $0.id != other.id && ($0.ink == ink || ($0.history ?? []).contains(ink)) }
        }
        /// Ours comes in with theirs, as a page of its own.
        func isThere(_ mine: NotePage) -> Bool {
            guard let ink = mine.ink else { return false }
            return theirs.pages.contains { $0.id != mine.id && $0.ink == ink && (baseByID[$0.id] == nil || oursByID[$0.id] != nil) }
        }

        // Pages both have, and pages only we have.
        for id in sequence {
            let old = baseByID[id]
            switch (oursByID[id], theirsByID[id]) {
            case let (mine?, other?):
                if sameContent(mine, other) || newer(mine, than: other) {
                    pages[id] = mine
                } else if newer(other, than: mine) {
                    take(other, over: mine)
                } else if !changed(other, from: old) || isHere(other) {
                    pages[id] = mine
                } else if !changed(mine, from: old), !diverged || mine.ink == nil || mine.ink == other.ink || isThere(mine) {
                    take(other, over: mine)
                } else if diverged, other.ink == nil {
                    pages[id] = mine  // theirs has nothing on it
                } else {
                    // Both changed it: ours here, theirs as its own page right after.
                    pages[id] = mine
                    var copy = other
                    copy.id = UUID()
                    pages[copy.id] = copy
                    keptBoth.append(copy.id)
                    decisions.append(Decision(kind: .keptBoth, page: id, ours: mine.inkMark, theirs: other.inkMark))
                    if let at = sequence.firstIndex(of: id) { sequence.insert(copy.id, at: at + 1) }
                }
            case (let mine?, nil):
                // Only ours: new here (keep), or they removed it (keep only if we changed it).
                if own || old == nil || changed(mine, from: old) || (diverged && !covers(trashedThere[id], mine)) { pages[id] = mine }
            case (nil, let other?):
                // In the sequence because it is their order: we removed it.
                if comesIn(other) { pages[id] = other }
            case (nil, nil):
                break
            }
        }
        // Pages only the other list has (the one whose order was not used), not yet placed.
        let usedTheirs = theyReordered && !weReordered
        let other = usedTheirs ? ours.pages : theirs.pages
        let placed = Set(sequence)
        for (index, page) in other.enumerated() where !placed.contains(page.id) {
            let old = baseByID[page.id]
            // The side whose order was used removed it: it goes, unless this side changed it.
            if usedTheirs {
                guard old == nil || changed(page, from: old) || (diverged && !covers(trashedThere[page.id], page)) else { continue }
            } else {
                guard comesIn(page) else { continue }
            }
            pages[page.id] = page
            // After the page it followed on its side (the nearest one still here).
            var at = 0
            for previous in other[..<index].reversed() {
                if let found = sequence.firstIndex(of: previous.id) {
                    at = found + 1
                    break
                }
            }
            sequence.insert(page.id, at: at)
        }

        var toc = ours
        toc.pages = sequence.compactMap { pages[$0] }
        if toc.pages.isEmpty, let first = theirs.pages.first ?? ours.pages.first { toc.pages = [first] }
        toc.trash = mergeTrash(base: base, ours: ours, theirs: theirs, pages: Set(toc.pages.map(\.id)), keepOurs: diverged || own)
        toc.attachments = union(ours.attachments, theirs.attachments, by: \.id)
        toc.templates = union(ours.templates, theirs.templates, by: \.id)
        toc.modified = max(ours.modified, theirs.modified)
        return Result(toc: toc, keptBoth: keptBoth, differsFromTheirs: toc != theirs, decisions: decisions)
    }

    /// The trash: a page that is a page again in the result is not in it (taken back out, or
    /// changed on the other side meanwhile); one both sides have stays; one only one side has
    /// stays if that side put it there since `base`, and goes if it was there in `base` (the other
    /// side emptied the trash or took it back out; with `keepOurs` that is not known, and ours stay). Ours first, then theirs, as they went in.
    private static func mergeTrash(base: NoteTOC, ours: NoteTOC, theirs: NoteTOC, pages: Set<UUID>, keepOurs: Bool) -> [TrashedPage] {
        let inBase = Set(base.trash.map(\.page.id))
        let inOurs = Set(ours.trash.map(\.page.id)), inTheirs = Set(theirs.trash.map(\.page.id))
        var seen = Set<UUID>()
        var result: [TrashedPage] = []
        for entry in ours.trash + theirs.trash where seen.insert(entry.page.id).inserted {
            let id = entry.page.id
            guard !pages.contains(id) else { continue }
            if (inOurs.contains(id) && inTheirs.contains(id)) || !inBase.contains(id) || (keepOurs && inOurs.contains(id)) { result.append(entry) }
        }
        return result.sorted { $0.trashed < $1.trashed }
    }

    /// The same ink, size and background (the history may differ).
    private static func sameContent(_ a: NotePage, _ b: NotePage) -> Bool {
        a.ink == b.ink && a.width == b.width && a.height == b.height && a.background == b.background
    }

    /// `page`'s ink was written over `other`'s, and nothing else differs: the other side only has
    /// an older version (it read the note before this change). The page's history says so; or,
    /// with `numbered`, a file in it that the same device wrote at `other`'s number or later (a
    /// history can miss a save). Ink not saved yet is never older than anything.
    static func newer(_ page: NotePage, than other: NotePage, numbered: Bool = true, anySize: Bool = false) -> Bool {
        guard page.ink != other.ink, !other.inkMark.hasPrefix(unsaved),
              descends(page, from: other.inkMark, numbered: numbered) else { return false }
        return anySize || (page.width == other.width && page.height == other.height && page.background == other.background)
    }

    private static func descends(_ page: NotePage, from mark: String, numbered: Bool) -> Bool {
        let history = page.history ?? []
        if history.contains(mark) { return true }
        guard numbered, let old = NoteFormat.parsePageFile(mark), let device = old.device else { return false }
        return ([page.inkMark] + history).contains { file in
            guard let written = NoteFormat.parsePageFile(file) else { return false }
            return written.page == old.page && written.device == device && written.revision >= old.revision
        }
    }

    /// The ids of `pages` that are also in `others`, in order.
    private static func order(_ pages: [NotePage], among others: [UUID: NotePage]) -> [UUID] {
        pages.map(\.id).filter { others[$0] != nil }
    }

    private static func union<T: Equatable>(_ a: [T], _ b: [T], by key: KeyPath<T, UUID>) -> [T] {
        var seen = Set(a.map { $0[keyPath: key] })
        var all = a
        for item in b where seen.insert(item[keyPath: key]).inserted { all.append(item) }
        return all
    }
}
