import UIKit
import WebKit

/// The chat's page: one HTML text with everything in it (the script, the styles, KaTeX and its
/// fonts), made once, off the main thread. It can reach nothing outside: the page's own policy
/// forbids it, and no address is ever opened.
private enum AIChatPage {
    private static let queue = DispatchQueue(label: "flownote.ai-page", qos: .userInitiated)
    private static var made: String?

    static func get(_ done: @escaping (String) -> Void) {
        queue.async {
            let page = made ?? make()
            made = page
            DispatchQueue.main.async { done(page) }
        }
    }

    private static func file(_ name: String, _ type: String) -> Data {
        Bundle.main.url(forResource: name, withExtension: type).flatMap { try? Data(contentsOf: $0) } ?? Data()
    }

    private static func text(_ name: String, _ type: String) -> String {
        String(data: file(name, type), encoding: .utf8) ?? ""
    }

    private static func make() -> String {
        var math = text("katex.min", "css")
        // The fonts into the style sheet.
        for part in math.components(separatedBy: "url(fonts/").dropFirst() {
            guard let name = part.components(separatedBy: ".woff2)").first, name.count < 60 else { continue }
            let font = file(name, "woff2").base64EncodedString()
            math = math.replacingOccurrences(of: "url(fonts/\(name).woff2)", with: "url(data:font/woff2;base64,\(font))")
        }
        let nonce = UUID().uuidString
        let policy = "default-src 'none'; script-src 'nonce-\(nonce)'; style-src 'unsafe-inline'; font-src data:; img-src data:"
        var html = "<!DOCTYPE html><html lang=\"ja\"><head><meta charset=\"utf-8\">"
        html += "<meta http-equiv=\"Content-Security-Policy\" content=\"\(policy)\">"
        html += "<meta name=\"viewport\" content=\"width=device-width, initial-scale=1, maximum-scale=1, user-scalable=no\">"
        html += "<style>" + math + "</style><style>" + text("ai-chat", "css") + "</style></head>"
        html += "<body><div id=\"list\"></div>"
        html += "<script nonce=\"\(nonce)\">" + text("katex.min", "js") + "</script>"
        html += "<script nonce=\"\(nonce)\">" + text("ai-chat", "js") + "</script></body></html>"
        return html
    }
}

/// Shows a conversation (questions, answers with formulas and links to pages).
final class AIChatWebView: UIView, WKNavigationDelegate {
    /// A link to a page was pressed.
    var onPage: ((_ note: UUID, _ page: UUID) -> Void)?
    var onRetry: (() -> Void)?
    /// A button under an answer, or a question held down; where it is in this view.
    var onTool: ((_ tool: Tool, _ message: UUID, _ rect: CGRect) -> Void)?
    /// The end of the conversation came on screen or went off it.
    var onEnd: ((_ isAtEnd: Bool) -> Void)?
    /// The page is there (again): what is not in the messages is to be given once more.
    var onReady: (() -> Void)?

    enum Tool: String { case copy, export, redo, question }

    private let web: WKWebView
    private var isReady = false
    private var latest: [[String: Any]] = []
    private var scrolling: [NSKeyValueObservation] = []
    private var isAtEnd = true
    private var themeChanged: NSObjectProtocol?

    /// (The web view keeps its handler: not this view itself.)
    private final class Handler: NSObject, WKScriptMessageHandler {
        weak var view: AIChatWebView?
        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            guard let told = message.body as? [String: Any] else { return }
            view?.told(told)
        }
    }

    override init(frame: CGRect) {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.dataDetectorTypes = []
        let handler = Handler()
        config.userContentController.add(handler, name: "chat")
        web = WKWebView(frame: .zero, configuration: config)
        super.init(frame: frame)
        handler.view = self
        web.navigationDelegate = self
        web.allowsLinkPreview = false
        web.isOpaque = false
        web.backgroundColor = .clear
        web.scrollView.backgroundColor = .clear
        web.scrollView.keyboardDismissMode = .interactive
        // Only up and down: sideways the page never moves (long formulas scroll by themselves).
        let scroll = web.scrollView
        scroll.alwaysBounceHorizontal = false
        scroll.showsHorizontalScrollIndicator = false
        scroll.isDirectionalLockEnabled = true
        scroll.contentInsetAdjustmentBehavior = .never
        if #available(iOS 17.4, *) { scroll.bouncesHorizontally = false }
        scrolling = [
            scroll.observe(\.contentOffset) { [weak self] scroll, _ in
                if scroll.contentOffset.x != 0 { scroll.contentOffset.x = 0 }
                self?.lookForEnd()
            },
            scroll.observe(\.contentSize) { [weak self] _, _ in self?.lookForEnd() },
        ]
        addSubview(web)
        themeChanged = NotificationCenter.default.addObserver(forName: Theme.changed, object: nil, queue: .main) { [weak self] _ in
            self?.showIcons()
        }
        load()
    }

    deinit {
        if let themeChanged { NotificationCenter.default.removeObserver(themeChanged) }
    }

    private func lookForEnd() {
        let scroll = web.scrollView
        let below = scroll.contentSize.height - scroll.contentOffset.y - scroll.bounds.height
        let now = below < 80
        guard now != isAtEnd else { return }
        isAtEnd = now
        onEnd?(now)
    }

    func scrollToEnd() {
        let scroll = web.scrollView
        let bottom = max(0, scroll.contentSize.height - scroll.bounds.height)
        scroll.setContentOffset(CGPoint(x: 0, y: bottom), animated: true)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func layoutSubviews() {
        super.layoutSubviews()
        web.frame = bounds
        lookForEnd()
    }

    private func load() {
        isReady = false
        AIChatPage.get { [weak self] page in _ = self?.web.loadHTMLString(page, baseURL: nil) }
    }

    /// `end`: scrolled to the last of it.
    func show(_ messages: [[String: Any]], end: Bool) {
        latest = messages
        guard isReady, let data = try? JSONSerialization.data(withJSONObject: messages),
              let json = String(data: data, encoding: .utf8) else { return }
        web.evaluateJavaScript("AIChat.show(\(json), \(end)); null", completionHandler: nil)
    }

    /// The small picture of the `index`th page an answer names.
    func show(_ picture: AIAnswerPages.Picture, at index: Int, of message: UUID) {
        let ratio = picture.size.height > 0 ? Double(picture.size.width / picture.size.height) : 0.7
        let item: [String: Any] = [
            "src": "data:image/jpeg;base64," + picture.data.base64EncodedString(), "ratio": ratio,
            "note": picture.note.uuidString, "page": picture.page.uuidString,
            "title": picture.title, "number": "p.\(picture.number)",
        ]
        guard isReady, let json = Self.json(item) else { return }
        web.evaluateJavaScript("AIChat.picture(\"\(message.uuidString)\", \(index), \(json)); null", completionHandler: nil)
    }

    /// 「場所」 under an answer (nothing in it: none).
    func show(_ places: AIPlaces, of message: UUID) {
        guard isReady, let json = places.isEmpty ? "null" : Self.json(places.json) else { return }
        web.evaluateJavaScript("AIChat.places(\"\(message.uuidString)\", \(json)); null", completionHandler: nil)
    }

    private static func json(_ object: Any) -> String? {
        (try? JSONSerialization.data(withJSONObject: object)).flatMap { String(data: $0, encoding: .utf8) }
    }

    /// The buttons' icons, as the theme has them (only their shape: the page colours them).
    private func showIcons() {
        let config = UIImage.SymbolConfiguration(pointSize: 18, weight: .medium)
        let icons: [(String, UIImage?)] = [
            ("copy", Theme.shared.icon("page-copy")), ("export", Theme.shared.icon("export-all")),
            ("folder", UIImage(systemName: "folder", withConfiguration: config)), ("note", UIImage(systemName: "doc.text", withConfiguration: config)),
            ("redo", Theme.shared.icon("history-redo")), ("done", UIImage(systemName: "checkmark", withConfiguration: config)),
        ]
        var all: [String: String] = [:]
        for (name, icon) in icons {
            guard let png = icon?.withTintColor(.black, renderingMode: .alwaysOriginal).pngData() else { continue }
            all[name] = "data:image/png;base64," + png.base64EncodedString()
        }
        guard isReady, let json = Self.json(all) else { return }
        web.evaluateJavaScript("AIChat.icons(\(json)); null", completionHandler: nil)
    }

    fileprivate func told(_ message: [String: Any]) {
        switch message["kind"] as? String {
        case "retry":
            onRetry?()
        case "page":
            guard let note = (message["note"] as? String).flatMap(UUID.init(uuidString:)),
                  let page = (message["page"] as? String).flatMap(UUID.init(uuidString:)) else { return }
            onPage?(note, page)
        default:
            guard let tool = (message["kind"] as? String).flatMap(Tool.init(rawValue:)),
                  let id = (message["id"] as? String).flatMap(UUID.init(uuidString:)) else { return }
            let place = message["rect"] as? [String: Any] ?? [:]
            func number(_ key: String) -> CGFloat { CGFloat((place[key] as? NSNumber)?.doubleValue ?? 0) }
            let rect = CGRect(x: number("x"), y: number("y"), width: number("width"), height: number("height"))
            onTool?(tool, id, rect.intersection(bounds).isNull ? CGRect(x: bounds.midX, y: bounds.midY, width: 1, height: 1) : rect.intersection(bounds))
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        isReady = true
        showIcons()
        show(latest, end: true)
        onReady?()
    }

    /// Only the page itself; no address is opened.
    @objc(webView:decidePolicyForNavigationAction:decisionHandler:)
    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        let isPage = navigationAction.navigationType == .other && navigationAction.request.url?.absoluteString == "about:blank"
        decisionHandler(isPage && !isReady ? .allow : .cancel)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { load() }
}
