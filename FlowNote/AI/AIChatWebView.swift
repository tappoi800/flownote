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
        html += "<meta name=\"viewport\" content=\"width=device-width, initial-scale=1\">"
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

    private let web: WKWebView
    private var isReady = false
    private var latest: [[String: Any]] = []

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
        addSubview(web)
        load()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func layoutSubviews() {
        super.layoutSubviews()
        web.frame = bounds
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

    fileprivate func told(_ message: [String: Any]) {
        switch message["kind"] as? String {
        case "retry":
            onRetry?()
        case "page":
            guard let note = (message["note"] as? String).flatMap(UUID.init(uuidString:)),
                  let page = (message["page"] as? String).flatMap(UUID.init(uuidString:)) else { return }
            onPage?(note, page)
        default:
            break
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        isReady = true
        show(latest, end: true)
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
