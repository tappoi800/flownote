import Foundation

/// 「場所」 under an answer: where the pages it links to are, as folders from the top down to the
/// notes. Made by the app from the links as the library is now; never kept in the conversation,
/// never sent. The notes are only read, off the main thread.
struct AIPlaces {
    struct Page: Equatable {
        var link: AIPageLink
        /// From 1.
        var number: Int
    }

    final class Node {
        let name: String
        /// nil: a folder.
        let note: UUID?
        var pages: [Page] = []
        var inside: [Node] = []

        init(_ name: String, note: UUID? = nil) {
            self.name = name
            self.note = note
        }

        var numbers: String { pages.map { "p.\($0.number)" }.joined(separator: "・") }
        /// As written: a note with its pages.
        var words: String { note == nil ? name : "\(name)　\(numbers)" }
    }

    static let heading = "場所"

    /// What is at the top (folders, and notes in Documents itself), in the answer's order.
    private(set) var top: [Node] = []
    private var count = 0

    var isEmpty: Bool { count == 0 }

    /// A note with the pages found in it; `folders`: from the top down to it.
    mutating func add(_ note: UUID, title: String, folders: [String], pages: [Page]) {
        guard !pages.isEmpty else { return }
        var above: Node?
        for name in folders {
            let beside = above?.inside ?? top
            if let there = beside.first(where: { $0.note == nil && $0.name == name }) {
                above = there
                continue
            }
            let folder = Node(name)
            if let above { above.inside.append(folder) } else { top.append(folder) }
            above = folder
        }
        let node = Node(title, note: note)
        node.pages = pages.sorted { $0.number < $1.number }
        if let above { above.inside.append(node) } else { top.append(node) }
        count += 1
    }

    /// One note only: a line instead of a tree, from the top folder to the note.
    private var line: [Node]? {
        guard count == 1 else { return nil }
        var nodes: [Node] = [], next = top.first
        while let node = next {
            nodes.append(node)
            next = node.inside.first
        }
        return nodes
    }

    /// To copy.
    var words: String {
        if let line { return Self.heading + "\n" + line.map(\.words).joined(separator: " › ") }
        var rows = [Self.heading]
        func write(_ nodes: [Node], _ before: String) {
            for (index, node) in nodes.enumerated() {
                let isLast = index == nodes.count - 1
                rows.append(before + (isLast ? "└ " : "├ ") + node.words)
                write(node.inside, before + (isLast ? "   " : "│  "))
            }
        }
        for node in top {
            rows.append(node.words)
            write(node.inside, "")
        }
        return rows.joined(separator: "\n")
    }

    /// For the chat's page.
    var json: [String: Any] {
        func object(_ node: Node, inside: Bool) -> [String: Any] {
            var item: [String: Any] = ["name": node.name]
            if node.note != nil {
                item["pages"] = node.pages.map { page -> [String: Any] in
                    ["note": page.link.note.uuidString, "page": page.link.page.uuidString, "number": "p.\(page.number)"]
                }
            }
            if inside, !node.inside.isEmpty { item["inside"] = node.inside.map { object($0, inside: true) } }
            return item
        }
        if let line { return ["line": line.map { object($0, inside: false) }] }
        return ["tree": top.map { object($0, inside: true) }]
    }
}
