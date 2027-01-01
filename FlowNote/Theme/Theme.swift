import UIKit

/// The app's icons: from a theme (a "MOD": a zip of SVG files and `theme.json`, read in from
/// Settings and kept in the app's own folder), else the system's SF Symbols.
///
/// theme.json (data only; `format` says how it is written, so a later app can still read it):
///
///     {
///       "format": 1,
///       "name": "My icons",
///       "icons": {
///         "chrome-pen":          { "file": "pen.svg", "render": "fill" },
///         "chrome-pen-selected": { "file": "pen-colour.svg", "render": "original" },
///         "pen-type": { "layers": [ { "file": "ink.svg", "render": "accent" },
///                                   { "file": "body.svg", "render": "original" } ] },
///         "page-trash": { "file": "trash.svg", "render": "fill", "scale": 1.1, "offset": [0, -0.5] },
///         "page-copy":  { "symbol": "doc.on.doc", "render": "fill", "pointSize": 16, "weight": "medium" },
///         "add-paste":  { "symbol": "doc.on.clipboard", "render": "original", "color": "#294C7F" }
///       },
///       "colors": { "home.newButton": "#117BC5", "home.selectionCircleEmpty": "#78788033" }
///     }
///
/// render: "fill" — the shape only, in the colour the app gives it (one colour);
/// "original" — the file's own colours; in layers also "accent" — the colour chosen now (the
/// pen's). Optional per icon (and per layer): "scale" (about the middle), "offset" [x, y] in
/// points, and per icon "size" [w, h] (points; else the SVG's own size). Instead of "file",
/// a part can name an SF Symbol ("symbol", with optional "pointSize" and "weight"); drawn
/// "original" it is in its "color" (#RRGGBB), else its own colours. "colors": the colours of
/// places by id (#RRGGBB or #RRGGBBAA; see `ThemeColors`); a place the theme does not colour
/// keeps the app's own colour. Unknown keys are ignored. An icon the theme does not have, or gets wrong, is
/// the SF Symbol (or the app's plain look) — never a crash.
final class Theme {
    static let shared = Theme()
    /// Posted (main thread) when a theme was read in or taken away: icons shown are set again.
    static let changed = Notification.Name("FlowNoteThemeChanged")
    /// The newest theme.json form this app reads.
    static let supportedFormat = 1

    enum Render: String {
        case fill, original, accent
    }

    struct Layer {
        let image: UIImage
        let render: Render
    }

    struct Problem: Error, LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    /// What reading a theme in found.
    struct Report {
        let name: String
        let icons: Int
        let skipped: [String]
    }

    /// What a part is drawn from: an SVG file in the theme, or an SF Symbol by name.
    private enum Source {
        case file(String)
        case symbol(String)

        var key: String {
            switch self {
            case .file(let name): return "f:\(name)"
            case .symbol(let name): return "s:\(name)"
            }
        }
    }

    private struct Part {
        let source: Source
        let render: Render
        let scale: CGFloat
        let offset: CGPoint
        /// SF Symbol only: its colour when drawn "original", its size and weight.
        var color: UIColor?
        var pointSize: CGFloat?
        var weight: UIImage.SymbolWeight?
    }

    private struct Entry {
        let parts: [Part]
        let layered: Bool
        let size: CGSize?
    }

    /// Where the theme in use is kept (it stays through app updates).
    let folder: URL
    private(set) var name: String?
    private var entries: [String: Entry] = [:]
    private var drawings: [String: SVGImage] = [:]
    private var images: [String: UIImage] = [:]
    private var colors: [String: UIColor] = [:]

    init(folder: URL? = nil) {
        self.folder = folder ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Theme", isDirectory: true)
        load()
    }

    var current: URL { folder.appendingPathComponent("current", isDirectory: true) }
    var isLoaded: Bool { name != nil }

    // MARK: Icons

    /// The icon for `id`: the theme's (one colour: a template; its own colours: as drawn), else
    /// the SF Symbol for that place (a template), else nil.
    func icon(_ id: String, size: CGSize? = nil) -> UIImage? {
        themed(id, size: size) ?? ThemeIcons.fallback(id)
    }

    /// The theme's own icon only (nil when the theme has none: the app's plain look then).
    func themed(_ id: String, size: CGSize? = nil) -> UIImage? {
        guard let entry = entries[id], !entry.layered, let part = entry.parts.first else { return nil }
        return image(part, id: id, size: size ?? entry.size).map {
            $0.withRenderingMode(part.render == .original ? .alwaysOriginal : .alwaysTemplate)
        }
    }

    /// An icon drawn in layers (bottom first): the theme's, or the SF Symbol as one accent layer.
    func layers(_ id: String, size: CGSize? = nil) -> [Layer] {
        if let entry = entries[id] {
            let drawn = entry.parts.compactMap { part -> Layer? in
                image(part, id: id, size: size ?? entry.size).map {
                    Layer(image: $0.withRenderingMode(part.render == .original ? .alwaysOriginal : .alwaysTemplate),
                          render: part.render)
                }
            }
            if drawn.count == entry.parts.count, !drawn.isEmpty { return drawn }
        }
        return ThemeIcons.fallback(id).map { [Layer(image: $0, render: .accent)] } ?? []
    }

    private func image(_ part: Part, id: String, size: CGSize?) -> UIImage? {
        let key = "\(id)|\(part.source.key)|\(size.map { "\($0.width)x\($0.height)" } ?? "-")"
        if let image = images[key] { return image }
        let made: UIImage?
        switch part.source {
        case .file(let file):
            made = drawing(file).map { $0.image(size: size, scale: part.scale, offset: part.offset) }
        case .symbol(let name):
            made = Self.symbolImage(name, part: part, place: ThemeIcons.places[id], size: size)
        }
        if let made { images[key] = made }
        return made
    }

    /// An SF Symbol drawn into a picture `size` big (its own size if nil), centred, like a file.
    /// "original": in the part's colour, else the symbol's own colours; else black (the shape).
    private static func symbolImage(_ name: String, part: Part, place: ThemeIcons.Place?, size: CGSize?,
                                    screenScale: CGFloat = UIScreen.main.scale) -> UIImage? {
        var config = UIImage.SymbolConfiguration(pointSize: part.pointSize ?? place?.pointSize ?? 19,
                                                 weight: part.weight ?? place?.weight ?? .regular)
        if part.render == .original, part.color == nil {
            config = config.applying(UIImage.SymbolConfiguration.preferringMulticolor())
        }
        guard let symbol = UIImage(systemName: name, withConfiguration: config) else { return nil }
        let drawn: UIImage
        if part.render == .original {
            drawn = part.color.map { symbol.withTintColor($0, renderingMode: .alwaysOriginal) } ?? symbol.withRenderingMode(.alwaysOriginal)
        } else {
            drawn = symbol.withTintColor(.black, renderingMode: .alwaysOriginal)
        }
        let canvas = size ?? symbol.size
        let format = UIGraphicsImageRendererFormat()
        format.scale = screenScale
        format.opaque = false
        format.preferredRange = .standard
        return UIGraphicsImageRenderer(size: canvas, format: format).image { _ in
            let w = symbol.size.width * part.scale, h = symbol.size.height * part.scale
            drawn.draw(in: CGRect(x: (canvas.width - w) / 2 + part.offset.x, y: (canvas.height - h) / 2 + part.offset.y,
                                  width: w, height: h))
        }
    }

    private func drawing(_ file: String) -> SVGImage? {
        if let drawing = drawings[file] { return drawing }
        guard let data = try? Data(contentsOf: current.appendingPathComponent(file)), let drawing = SVGImage(data: data) else {
            return nil
        }
        drawings[file] = drawing
        return drawing
    }

    // MARK: Colours

    /// The theme's colour for a place (`ThemeColors`), else nil (the app's own colour).
    func color(_ id: String) -> UIColor? { colors[id] }

    // MARK: Reading a theme in

    /// Reads `theme.json` in the kept folder (nothing there: no theme).
    private func load() {
        entries = [:]
        drawings = [:]
        images = [:]
        colors = [:]
        name = nil
        guard let data = try? Data(contentsOf: current.appendingPathComponent("theme.json")),
              let parsed = try? Self.parse(data) else { return }
        entries = parsed.entries
        colors = parsed.colors
        name = parsed.name
    }

    private static func parse(_ data: Data) throws -> (name: String, entries: [String: Entry], colors: [String: UIColor],
                                                       skipped: [String]) {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw Problem(message: "theme.json を読めません（JSONの書き方の誤り）")
        }
        guard let format = root["format"] as? Int else { throw Problem(message: "theme.json に format（形式の版番号）がありません") }
        guard format >= 1, format <= supportedFormat else {
            throw Problem(message: "このテーマは新しい形式（\(format)）です。アプリを新しくしてください")
        }
        let name = (root["name"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "テーマ"
        var entries: [String: Entry] = [:]
        var skipped: [String] = []
        for (id, value) in (root["icons"] as? [String: Any]) ?? [:] {
            guard let spec = value as? [String: Any] else { skipped.append(id); continue }
            func part(_ d: [String: Any], layered: Bool) -> Part? {
                let source: Source
                if let file = d["file"] as? String {
                    guard isSafe(file), file.lowercased().hasSuffix(".svg") else { return nil }
                    source = .file(file)
                } else if let symbol = d["symbol"] as? String, isSymbolName(symbol) {
                    source = .symbol(symbol)
                } else {
                    return nil
                }
                let raw = (d["render"] as? String) ?? "fill"
                guard let render = Render(rawValue: raw) else { return nil }
                let scale = (d["scale"] as? NSNumber).map { CGFloat(truncating: $0) } ?? 1
                let offset = (d["offset"] as? [NSNumber]).flatMap { $0.count == 2 ? CGPoint(x: CGFloat(truncating: $0[0]), y: CGFloat(truncating: $0[1])) : nil } ?? .zero
                guard scale > 0, scale < 10 else { return nil }
                var made = Part(source: source, render: layered ? render : (render == .accent ? .fill : render),
                                scale: scale, offset: offset)
                made.color = (d["color"] as? String).flatMap(hexColor)
                made.pointSize = (d["pointSize"] as? NSNumber).map { CGFloat(truncating: $0) }.flatMap { $0 > 0 && $0 < 200 ? $0 : nil }
                made.weight = (d["weight"] as? String).flatMap(weight)
                return made
            }
            let size = (spec["size"] as? [NSNumber]).flatMap { v -> CGSize? in
                guard v.count == 2 else { return nil }
                let s = CGSize(width: CGFloat(truncating: v[0]), height: CGFloat(truncating: v[1]))
                return s.width > 0 && s.height > 0 && s.width < 500 && s.height < 500 ? s : nil
            }
            if let layers = spec["layers"] as? [[String: Any]] {
                let parts = layers.compactMap { part($0, layered: true) }
                guard !parts.isEmpty, parts.count == layers.count else { skipped.append(id); continue }
                entries[id] = Entry(parts: parts, layered: true, size: size)
            } else if let single = part(spec, layered: false) {
                entries[id] = Entry(parts: [single], layered: false, size: size)
            } else {
                skipped.append(id)
            }
        }
        var colors: [String: UIColor] = [:]
        for (id, value) in (root["colors"] as? [String: Any]) ?? [:] {
            if let text = value as? String, let made = hexColor(text) { colors[id] = made }
        }
        return (name, entries, colors, skipped.sorted())
    }

    /// An SF Symbol's name ("pencil.tip"): letters, digits and dots only.
    private static func isSymbolName(_ name: String) -> Bool {
        !name.isEmpty && name.count < 100 && name.allSatisfy { ($0.isASCII && ($0.isLetter || $0.isNumber)) || $0 == "." }
    }

    /// "#RRGGBB" or "#RRGGBBAA" (the "#" may be left out).
    static func hexColor(_ text: String) -> UIColor? {
        let hex = text.hasPrefix("#") ? String(text.dropFirst()) : text
        guard hex.count == 6 || hex.count == 8, hex.allSatisfy(\.isHexDigit), let v = UInt64(hex, radix: 16) else { return nil }
        let rgb = hex.count == 8 ? v >> 8 : v
        let alpha = hex.count == 8 ? CGFloat(v & 0xFF) / 255 : 1
        return UIColor(red: CGFloat((rgb >> 16) & 0xFF) / 255, green: CGFloat((rgb >> 8) & 0xFF) / 255,
                       blue: CGFloat(rgb & 0xFF) / 255, alpha: alpha)
    }

    private static func weight(_ text: String) -> UIImage.SymbolWeight? {
        switch text.lowercased() {
        case "ultralight": return .ultraLight
        case "thin": return .thin
        case "light": return .light
        case "regular": return .regular
        case "medium": return .medium
        case "semibold": return .semibold
        case "bold": return .bold
        case "heavy": return .heavy
        case "black": return .black
        default: return nil
        }
    }

    /// A file name inside the theme (no folders going up, nothing absolute).
    private static func isSafe(_ path: String) -> Bool {
        !path.isEmpty && !path.hasPrefix("/") && !path.split(separator: "/").contains("..") && !path.contains("\\")
    }

    /// Reads a theme zip in: checks it, then keeps a copy in the app's folder (replacing the one
    /// in use) and shows it at once. Throws (nothing changed) when it is not a theme.
    @discardableResult
    func install(zip data: Data) throws -> Report {
        guard data.count < 50_000_000 else { throw Problem(message: "ファイルが大きすぎます") }
        let all: [(name: String, data: Data)]
        do { all = try Zip.entries(data) } catch { throw Problem(message: "zipファイルではないか、壊れています") }
        // theme.json at the top, or in the one folder the zip has.
        guard let manifest = all.filter({ $0.name.hasSuffix("theme.json") && $0.name.split(separator: "/").count <= 2 })
            .min(by: { $0.name.count < $1.name.count }) else {
            throw Problem(message: "theme.json が入っていません")
        }
        let prefix = String(manifest.name.dropLast("theme.json".count))
        let parsed = try Self.parse(manifest.data)
        var files: [String: Data] = [:]
        for entry in all where entry.name.hasPrefix(prefix) && entry.name.lowercased().hasSuffix(".svg") {
            files[String(entry.name.dropFirst(prefix.count))] = entry.data
        }
        // Only icons whose files are there and can be drawn count.
        var good = 0
        var skipped = parsed.skipped
        for (id, entry) in parsed.entries.sorted(by: { $0.key < $1.key }) {
            let drawable = entry.parts.allSatisfy { part -> Bool in
                switch part.source {
                case .file(let file): return files[file].flatMap(SVGImage.init(data:)) != nil
                case .symbol(let name): return UIImage(systemName: name) != nil
                }
            }
            if drawable {
                good += 1
            } else {
                skipped.append(id)
            }
        }
        guard good > 0 else { throw Problem(message: "描けるアイコンが1つもありません") }
        let fm = FileManager.default
        let incoming = folder.appendingPathComponent("incoming-\(UUID().uuidString)", isDirectory: true)
        do {
            try fm.createDirectory(at: incoming, withIntermediateDirectories: true)
            try manifest.data.write(to: incoming.appendingPathComponent("theme.json"))
            for (name, data) in files {
                let target = incoming.appendingPathComponent(name)
                try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                try data.write(to: target)
            }
            if fm.fileExists(atPath: current.path) { try fm.removeItem(at: current) }
            try fm.moveItem(at: incoming, to: current)
        } catch {
            try? fm.removeItem(at: incoming)
            throw Problem(message: "テーマを保存できません: \(error.localizedDescription)")
        }
        load()
        NotificationCenter.default.post(name: Self.changed, object: self)
        return Report(name: parsed.name, icons: good, skipped: skipped.sorted())
    }

    /// Back to the system's icons.
    func reset() {
        try? FileManager.default.removeItem(at: current)
        load()
        NotificationCenter.default.post(name: Self.changed, object: self)
    }
}

/// Every place an icon is shown (the theme's ids) and the SF Symbol used without a theme.
enum ThemeIcons {
    struct Place {
        let place: String
        let symbol: String?
        let pointSize: CGFloat
        let weight: UIImage.SymbolWeight
    }

    static let places: [String: Place] = {
        var p: [String: Place] = [:]
        func add(_ id: String, _ place: String, _ symbol: String?, _ size: CGFloat = 19, _ weight: UIImage.SymbolWeight = .regular) {
            p[id] = Place(place: place, symbol: symbol, pointSize: size, weight: weight)
        }
        // Tab strip and tool bar (one colour: white, or the tool bar's blue when selected).
        add("chrome-home", "タブの帯：ライブラリ（家）", "house")
        add("tab-chevron", "タブの帯：開いているタブのシェブロン", "chevron.down", 9, .semibold)
        add("open-window", "タブのメニュー：別ウィンドウで開く", "rectangle.split.2x1", 16)
        add("history-undo", "サブバー：元に戻す", "arrow.uturn.backward", 18)
        add("history-redo", "サブバー：やり直し", "arrow.uturn.forward", 18)
        add("chrome-pagelist", "ツールバー：ページ一覧", "square.grid.2x2")
        add("chrome-search", "ツールバー：検索", "magnifyingglass")
        add("chrome-readonly", "ツールバー：読む専用モード", "book")
        add("chrome-lasso", "ツールバー：投げ縄", "lasso")
        add("chrome-pen", "ツールバー：ペン", "pencil.tip")
        add("chrome-eraser", "ツールバー：消しゴム", "eraser")
        add("chrome-textbox", "ツールバー：テキストボックス", "textformat")
        add("chrome-image", "ツールバー：画像", "photo")
        add("chrome-laser", "ツールバー：レーザーポインター", "cursorarrow.rays")
        add("chrome-sticker", "ツールバー：シール", "face.smiling")
        add("chrome-ruler", "ツールバー：定規", "ruler")
        add("chrome-quickmemo", "ツールバー・ホーム：クイックメモ", "note.text")
        add("home-tabs", "ホーム：ノートに戻る", "rectangle.stack")
        add("chrome-quickclose", "クイックメモ：閉じる", "xmark", 17, .medium)
        add("chrome-quicknew", "クイックメモ：新しいメモ", "square.and.pencil")
        add("chrome-addpage", "ツールバー：ページを追加", "doc.badge.plus")
        add("chrome-export", "ツールバー：書き出し", "square.and.arrow.up")
        add("chrome-more", "ツールバー：その他", "ellipsis.circle")
        // Selected writing tools: their coloured icon (theme only; else the line icon in blue).
        for tool in ["lasso", "pen", "eraser", "textbox", "image", "laser", "sticker"] {
            add("chrome-\(tool)-selected", "ツールバー：選んだときの色付きアイコン（\(tool)）", nil)
        }
        // The pen's sub bar.
        add("pen-type", "ペンのサブバー：ペンの種類（層：選んでいる色＋元の色）", "pencil.tip", 18)
        add("chevron-bar", "サブバー：下向きのシェブロン", "chevron.down", 8, .semibold)
        add("chevron-dot", "サブバー：選んだ色の丸の中のシェブロン", "chevron.down", 5, .bold)
        // Page list, menus, add page, export.
        add("chevron-page", "ページ一覧：ページのメニューのシェブロン", "chevron.down", 10, .semibold)
        add("check-mark", "ページ一覧：選んだページの丸の中のチェック", "checkmark", 12, .bold)
        add("page-select", "ページ一覧：選択", "checkmark.circle", 18)
        add("page-copy", "ページのメニュー：コピー", "doc.on.doc", 16)
        add("page-duplicate", "ページのメニュー：複製", "plus.square.on.square", 16)
        add("page-move", "ページのメニュー：移動先", "arrow.right.doc.on.clipboard", 16)
        add("page-export", "ページのメニュー：書き出す／このページを書き出す", "square.and.arrow.up", 16)
        add("page-trash", "ページのメニュー：ゴミ箱に入れる", "trash", 16)
        add("detail-ai-make", "詳細：AIメモを作る", "sparkles", 16)
        add("detail-ai-show", "詳細：AIメモを見る", "list.bullet.rectangle", 16)
        // The lasso's button bar (its copy, duplicate and delete are the page menu's icons).
        add("lasso-transform", "投げ縄の帯：変形", "selection.pin.in.out", 18)
        add("lasso-cut", "投げ縄の帯：カット", "scissors", 18)
        add("lasso-element", "投げ縄の帯：エレメントを作成", "seal", 18)
        add("text-link", "テキストボックスの帯：リンク", "link", 17)
        add("add-template", "ページを追加：テンプレートから", "doc.text", 16)
        add("add-paste", "ページを追加：ページをペースト", "doc.on.clipboard", 16)
        add("add-image", "ページを追加：イメージ", "photo", 16)
        add("add-import", "ページを追加：読み込む", "square.and.arrow.down", 16)
        add("export-all", "書き出し：すべてを書き出す", "square.and.arrow.up.on.square", 16)
        add("export-pdf", "書き出し画面：PDF", "doc.richtext", 21)
        add("export-image", "書き出し画面：イメージ", "photo", 21)
        add("export-flownote", "書き出し画面：FlowNote", "scribble", 21)
        // The home screen (the list of notes).
        add("home-documents", "ホーム：書類", "folder", 20)
        add("home-documents-selected", "ホーム：書類（選んだとき、色付き）", nil)
        add("home-favorites", "ホーム：よく使う項目", "star.square.on.square", 18)
        add("home-favorites-selected", "ホーム：よく使う項目（選んだとき、色付き）", nil)
        add("home-ai", "ホーム：AIに聞く", "sparkles", 18)
        add("home-ai-selected", "ホーム：AIに聞く（選んだとき、色付き）", nil)
        add("home-settings", "ホーム：設定", "gearshape")
        add("home-filter", "ホーム：絞り込み", "line.3.horizontal.decrease", 18)
        add("home-plus", "ホーム：「新規」の＋", "plus", 17, .medium)
        add("home-view-list", "ホーム：リスト", "list.bullet", 18)
        add("home-view-grid", "ホーム：グリッド", "square.grid.2x2", 18)
        add("home-star", "ホーム：よく使う項目の星（線）", "star", 19)
        add("home-star-filled", "ホーム：よく使う項目の星（塗り）", "star.fill", 19)
        add("home-grid-star-on", "ホーム：グリッドの星（あり、色付き）", nil)
        add("home-grid-star-off", "ホーム：グリッドの星（なし、色付き）", nil)
        add("home-chevron-down", "ホーム：リストのシェブロン", "chevron.down", 15, .medium)
        add("home-chevron-small", "ホーム：グリッドの小さいシェブロン", "chevron.down", 8, .semibold)
        add("home-chevron-right", "ホーム：フォルダの >", "chevron.right", 14, .medium)
        add("home-sort-up", "ホーム：並べ替え（昇順）", "chevron.up", 12, .medium)
        add("home-sort-down", "ホーム：並べ替え（降順）", "chevron.down", 12, .medium)
        add("home-menu-check", "ホーム：吹き出しの ✓", "checkmark", 13, .semibold)
        add("home-menu-select", "ホーム：項目を選択", "checkmark.circle", 18)
        add("home-export", "ホーム選択：書き出す", "square.and.arrow.up", 19)
        add("home-duplicate", "ホーム選択：複製", "plus.square.on.square", 19)
        add("home-move", "ホーム選択：移動", "rectangle.portrait.and.arrow.right", 19)
        add("home-trash", "ホーム選択：ゴミ箱", "trash", 19)
        add("home-select-on", "ホーム：選んだ丸（色付き）", nil)
        add("home-select-off", "ホーム：選んでいない丸（色付き）", nil)
        add("home-folder", "ホーム：フォルダの絵（色付き）", nil)
        add("folder-back", "フォルダの中：戻る", "chevron.backward", 17, .semibold)
        add("item-move", "ホームの吹き出し：移動", "arrow.right.square", 17)
        add("item-export", "ホームの吹き出し：書き出す", "square.and.arrow.up", 17)
        // ＋新規's bubble: the four blocks (a theme's icon is drawn in the box `NewItemBubble` gives it).
        add("new-note", "＋新規：ノート", "book.closed", 22)
        add("new-folder", "＋新規：フォルダ", "folder", 22)
        add("new-import", "＋新規：読み込む", "square.and.arrow.down", 22)
        add("new-image", "＋新規：イメージ", "photo", 22)
        // Files shared to FlowNote (the sheet 「FlowNoteに読み込む」 and 「場所を選択」). The filter,
        // the list, the ✓, the stars and Documents' folder are the home screen's own icons.
        add("share-folder-add", "場所を選択：フォルダの追加", "folder.badge.plus", 17)
        add("share-search", "場所を選択：検索欄の虫めがね", "magnifyingglass", 15)
        add("share-chevron-right", "場所を選択：フォルダのシェブロン（開くと下へ回る）", "chevron.right", 13, .semibold)
        add("share-chevron-field", "読み込み先の欄の >", "chevron.right", 12, .semibold)
        add("share-updown", "読み込む場所の ⌃⌄", "chevron.up.chevron.down", 12, .medium)
        add("share-folder", "読み込み先・場所を選択：フォルダの絵（色付き）", nil)
        return p
    }()

    /// The SF Symbol for the place (a template), or nil (no symbol for it: the plain look).
    static func fallback(_ id: String) -> UIImage? {
        guard let place = places[id] else { return UIImage(systemName: id)?.withRenderingMode(.alwaysTemplate) }
        guard let symbol = place.symbol else { return nil }
        let config = UIImage.SymbolConfiguration(pointSize: place.pointSize, weight: place.weight)
        return (UIImage(systemName: symbol, withConfiguration: config) ?? UIImage(systemName: "questionmark.square", withConfiguration: config))?
            .withRenderingMode(.alwaysTemplate)
    }
}
