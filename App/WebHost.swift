import SwiftUI
import WebKit

/// Web pages opened by programs. A page lives as long as its program keeps it, even while it is off screen.
final class WebHost {
    final class Page: NSObject, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler {
        let view: WKWebView
        weak var window: GridWindow?
        var node: ViewNode?
        var loaded: String?
        var html: String?
        private var error: String?
        private var watching: [NSKeyValueObservation] = []

        init(_ config: WKWebViewConfiguration, _ w: GridWindow) {
            view = WKWebView(frame: .zero, configuration: config)
            window = w
            super.init()
            view.navigationDelegate = self
            view.uiDelegate = self
            view.allowsBackForwardNavigationGestures = true
            // Weak, because the configuration would otherwise keep the page alive for ever.
            config.userContentController.add(WeakHandler(self), name: "mellorix")
            watching = [
                view.observe(\.title) { [weak self] _, _ in self?.report() }, view.observe(\.url) { [weak self] _, _ in self?.report() },
                view.observe(\.isLoading) { [weak self] _, _ in self?.report() }, view.observe(\.estimatedProgress) { [weak self] _, _ in self?.report() },
                view.observe(\.canGoBack) { [weak self] _, _ in self?.report() }, view.observe(\.canGoForward) { [weak self] _, _ in self?.report() },
            ]
        }

        private func report() {
            guard let node, let window else { return }
            window.send(node, "onChange", [["url": .str(view.url?.absoluteString ?? ""), "title": .str(view.title ?? ""), "loading": .bool(view.isLoading), "progress": .num(view.estimatedProgress),
                                            "canGoBack": .bool(view.canGoBack), "canGoForward": .bool(view.canGoForward), "error": error.map { .str($0) } ?? .null]])
        }

        // The async forms of these methods are used because the completion handler types differ between Xcode
        // versions, and a mismatch would silently leave the network rules out.
        func webView(_ v: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
            guard let url = action.request.url, let k = window?.process.kernel else { return .cancel }
            if ["about", "blob", "data"].contains(url.scheme ?? "") { return .allow }
            // Every page and frame obeys the same network rules as http requests.
            guard let why = HTTP.blockedReason(url, k.settings) else { return .allow }
            if action.targetFrame?.isMainFrame ?? true { error = why; report() }
            return .cancel
        }
        func webView(_ v: WKWebView, didStartProvisionalNavigation n: WKNavigation!) { error = nil }
        func webView(_ v: WKWebView, didFailProvisionalNavigation n: WKNavigation!, withError e: Error) { failed(e) }
        func webView(_ v: WKWebView, didFail n: WKNavigation!, withError e: Error) { failed(e) }
        private func failed(_ e: Error) {
            let c = (e as NSError).code
            if c == NSURLErrorCancelled || c == 102 { return } // Replaced by another page, or refused above.
            error = e.localizedDescription
            report()
        }
        func webViewWebContentProcessDidTerminate(_ v: WKWebView) { v.reload() }

        /// Links that ask for a new window become `onOpen`, or open in the same page.
        func webView(_ v: WKWebView, createWebViewWith c: WKWebViewConfiguration, for a: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
            guard let url = a.request.url else { return nil }
            if let node, let window, node.handlers["onOpen"] != nil { window.send(node, "onOpen", [.str(url.absoluteString)]) } else { v.load(a.request) }
            return nil
        }
        private func ask(_ kind: PopupRequest.Kind, _ message: String, _ value: String = "") async -> JSON {
            let process = window?.process
            let r = PopupRequest(from: process?.name ?? "Web", kind: kind, title: "\(view.url?.host ?? "This page") says", message: message, value: value)
            return await withCheckedContinuation { c in
                DispatchQueue.global().async { c.resume(returning: OSModel.shared.popup(r, process)) }
            }
        }
        func webView(_ v: WKWebView, runJavaScriptAlertPanelWithMessage m: String, initiatedByFrame f: WKFrameInfo) async { _ = await ask(.alert, m) }
        func webView(_ v: WKWebView, runJavaScriptConfirmPanelWithMessage m: String, initiatedByFrame f: WKFrameInfo) async -> Bool { await ask(.confirm, m).bool ?? false }
        func webView(_ v: WKWebView, runJavaScriptTextInputPanelWithPrompt p: String, defaultText: String?, initiatedByFrame f: WKFrameInfo) async -> String? { await ask(.prompt, p, defaultText ?? "").string }

        func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage) {
            if let node, let window { window.send(node, "onMessage", [WebHost.json(m.body)]) }
        }
        func close() { watching = []; view.stopLoading(); view.configuration.userContentController.removeScriptMessageHandler(forName: "mellorix"); view.removeFromSuperview() }
    }
    final class WeakHandler: NSObject, WKScriptMessageHandler {
        weak var page: Page?
        init(_ p: Page) { page = p }
        func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage) { page?.userContentController(c, didReceive: m) }
    }

    private var pages: [String: Page] = [:]
    private var stores: [Int: WKWebsiteDataStore] = [:]
    private func key(_ pid: Int, _ id: String) -> String { "\(pid)/\(id)" }

    static func json(_ v: Any?) -> JSON {
        switch v {
        case let n as NSNumber: return CFGetTypeID(n) == CFBooleanGetTypeID() ? .bool(n.boolValue) : .num(n.doubleValue)
        case let s as String: return .str(s)
        case let a as [Any]: return .arr(a.map(json))
        case let d as [String: Any]: return .obj(d.mapValues(json))
        default: return .null
        }
    }

    /// Only the built-in Browser keeps cookies. Other apps get a store of their own that ends when they close.
    private func store(_ p: GridProcess, _ os: OSModel) -> WKWebsiteDataStore {
        if let s = stores[p.pid] { return s }
        let s: WKWebsiteDataStore = p.runner == .system && !os.flag("web.private") ? .default() : .nonPersistent()
        stores[p.pid] = s
        return s
    }

    func page(_ w: GridWindow, _ n: ViewNode, _ os: OSModel) -> Page {
        let k = key(w.id, n.text("id") ?? "main")
        if let p = pages[k] { return p }
        let c = WKWebViewConfiguration()
        c.websiteDataStore = store(w.process, os)
        c.allowsInlineMediaPlayback = true
        c.mediaTypesRequiringUserActionForPlayback = os.flag("web.autoplay") ? [] : .all
        c.userContentController.addUserScript(WKUserScript(source: "window.mellorix={send:function(v){window.webkit.messageHandlers.mellorix.postMessage(v===undefined?null:v)}}", injectionTime: .atDocumentStart, forMainFrameOnly: true))
        let p = Page(c, w)
        pages[k] = p
        apply(p, os)
        return p
    }
    private func apply(_ p: Page, _ os: OSModel) {
        p.view.configuration.defaultWebpagePreferences.allowsContentJavaScript = os.flag("web.javascript")
        p.view.configuration.defaultWebpagePreferences.preferredContentMode = os.flag("web.desktop") ? .desktop : .recommended
        let agent = os.string("network.userAgent")
        p.view.customUserAgent = agent.isEmpty ? nil : agent
    }
    func applySettings(_ os: OSModel) { for p in pages.values { apply(p, os) } }
    func closeAll(_ pid: Int) {
        for (k, p) in pages where k.hasPrefix("\(pid)/") { p.close(); pages[k] = nil }
        stores[pid] = nil
    }

    func call(_ service: String, _ a: [String: JSON], _ p: GridProcess) throws -> JSON {
        let r: Result<JSON, MLXError>? = waitForMain(p) { [self] done in
            if service == "web.clear" {
                let s = store(p, .shared)
                s.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast) { done(.success(.null)) }
                return
            }
            let k = key(p.pid, a["id"]?.string ?? "main")
            guard let page = pages[k] else { return done(service == "web.close" ? .success(.null) : .failure(MLXError("There is no page '\(a["id"]?.string ?? "")' on screen", kind: "WebError"))) }
            let v = page.view
            func js(_ s: String, _ map: @escaping (Any?) -> JSON) {
                v.evaluateJavaScript(s) { value, e in done(e.map { .failure(MLXError((($0 as NSError).userInfo["WKJavaScriptExceptionMessage"] as? String) ?? $0.localizedDescription, kind: "WebError")) } ?? .success(map(value))) }
            }
            switch service {
            case "web.close": page.close(); pages[k] = nil; done(.success(.null))
            case "web.go":
                switch a["action"]?.string {
                case "back": v.goBack()
                case "forward": v.goForward()
                case "reload": if v.url == nil { page.loaded = nil } else { v.reload() }
                case "stop": v.stopLoading()
                default: return done(.failure(MLXError("web.go takes back, forward, reload or stop", kind: "ValueError")))
                }
                done(.success(.null))
            case "web.load":
                if let u = URL(string: a["url"]?.string ?? "") { v.load(URLRequest(url: u)) }
                done(.success(.null))
            case "web.eval": js(a["script"]?.string ?? "", WebHost.json)
            case "web.find":
                var quoted = ""
                JSON.quote(a["text"]?.string ?? "", &quoted)
                js("window.find(\(quoted), false, false, true)") { .bool(($0 as? Bool) ?? false) }
            default: done(.failure(MLXError("Unknown web action", kind: "WebError")))
            }
        }
        return try (r ?? .success(.null)).get()
    }
}

struct WebNodeView: UIViewRepresentable {
    let node: ViewNode
    let window: GridWindow
    @EnvironmentObject var os: OSModel

    func makeUIView(context: Context) -> UIView { UIView() }
    func updateUIView(_ box: UIView, context: Context) {
        let p = os.web.page(window, node, os)
        p.node = node
        if p.view.superview !== box {
            box.subviews.forEach { $0.removeFromSuperview() }
            p.view.frame = box.bounds
            p.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            box.addSubview(p.view)
        }
        if let h = node.text("html"), node.text("url") == nil {
            if p.html != h { p.html = h; p.view.loadHTMLString(h, baseURL: nil) }
        } else if let u = node.text("url"), p.loaded != u, let url = URL(string: u) {
            p.loaded = u
            p.view.load(URLRequest(url: url))
        }
    }
}
