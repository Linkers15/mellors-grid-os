import SwiftUI
import WebKit

/// Web pages opened by programs. A page lives as long as its program keeps it, even while it is off screen.
final class WebHost {
    final class Page: NSObject, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler, WKDownloadDelegate {
        let view: WKWebView
        weak var window: GridWindow?
        var node: ViewNode?
        var loaded: String?
        var html: String?
        private var error: String?
        private var closed = false
        /// The address the program itself asked for. Only this, or a page from the disk, may open files.
        var asked: String?
        private var downloads: [ObjectIdentifier: URL] = [:]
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
                                            "canGoBack": .bool(view.canGoBack), "canGoForward": .bool(view.canGoForward), "error": error.map { .str($0) } ?? .null, "closed": .bool(closed)]])
        }

        // The async forms of these methods are used because the completion handler types differ between Xcode
        // versions, and a mismatch would silently leave the network rules out.
        func webView(_ v: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
            guard let url = action.request.url, let k = window?.process.kernel else { return .cancel }
            // Files that a page makes itself are saved too.
            if ["about", "blob", "data"].contains(url.scheme ?? "") { return action.shouldPerformDownload && window?.process.runner == .system ? .download : .allow }
            let runner = window?.process.runner ?? .user
            if LocalPages.isLocal(url), url.absoluteString != asked, !LocalPages.isLocal(v.url), action.navigationType != .backForward, action.navigationType != .reload { return .cancel }
            // Every page and frame obeys the same network rules as http requests.
            guard let why = HTTP.blockedPage(url, k.settings, runner: runner) else { return action.shouldPerformDownload && runner == .system ? .download : .allow }
            if action.targetFrame?.isMainFrame ?? true { error = why; report() }
            return .cancel
        }
        /// Files a page cannot show are saved instead.
        func webView(_ v: WKWebView, decidePolicyFor answer: WKNavigationResponse) async -> WKNavigationResponsePolicy {
            let h = (answer.response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Disposition")?.lowercased() ?? ""
            guard !answer.canShowMIMEType || h.hasPrefix("attachment") else { return .allow }
            if window?.process.runner == .system { return .download }
            error = "This app cannot show or save that file"
            report()
            return .cancel
        }
        func webView(_ v: WKWebView, navigationAction: WKNavigationAction, didBecome d: WKDownload) { d.delegate = self }
        func webView(_ v: WKWebView, navigationResponse: WKNavigationResponse, didBecome d: WKDownload) { d.delegate = self }
        func download(_ d: WKDownload, decideDestinationUsing r: URLResponse, suggestedFilename name: String) async -> URL? {
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let to = dir.appendingPathComponent(name.isEmpty ? "Download" : name.replacingOccurrences(of: "/", with: "-"))
            downloads[ObjectIdentifier(d)] = to
            OSModel.shared.toast("Downloading \(to.lastPathComponent)", from: window?.process.name ?? "Browser")
            return to
        }
        func downloadDidFinish(_ d: WKDownload) {
            guard let u = downloads.removeValue(forKey: ObjectIdentifier(d)), let p = window?.process else { return }
            DispatchQueue.global().async { [weak self] in
                defer { try? FileManager.default.removeItem(at: u.deletingLastPathComponent()) }
                var o: [String: JSON] = [:]
                do {
                    let to = p.kernel.fs.freeName("/Home/Downloads", u.lastPathComponent)
                    try p.kernel.fs.write(to, try Data(contentsOf: u, options: .mappedIfSafe), owner: p.appID)
                    o["path"] = .str(to)
                } catch { o["error"] = .str((error as? MLXError)?.message ?? error.localizedDescription) }
                DispatchQueue.main.async { self?.tell("onDownload", .obj(o)) }
            }
        }
        func download(_ d: WKDownload, didFailWithError e: Error, resumeData: Data?) {
            if let u = downloads.removeValue(forKey: ObjectIdentifier(d)) { try? FileManager.default.removeItem(at: u.deletingLastPathComponent()) }
            tell("onDownload", ["error": .str(e.localizedDescription)])
        }
        private func tell(_ event: String, _ v: JSON) { if let node, let window { window.send(node, event, [v]) } }

        /// Sites that ask for a name and password before showing anything.
        func webView(_ v: WKWebView, respondTo c: URLAuthenticationChallenge) async -> (URLSession.AuthChallengeDisposition, URLCredential?) {
            let how = c.protectionSpace.authenticationMethod
            guard how == NSURLAuthenticationMethodHTTPBasic || how == NSURLAuthenticationMethodHTTPDigest, c.previousFailureCount < 3 else { return (.performDefaultHandling, nil) }
            guard let user = await ask(.prompt, "Name for \(c.protectionSpace.host)").string, let pass = await ask(.prompt, "Password for \(user)", secure: true).string else { return (.cancelAuthenticationChallenge, nil) }
            return (.useCredential, URLCredential(user: user, password: pass, persistence: .forSession))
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

        /// Links that ask for a new window become `onOpen`, or open in the same page. The Browser gets a real window, which
        /// sign-in pages need to answer the page that opened them.
        func webView(_ v: WKWebView, createWebViewWith c: WKWebViewConfiguration, for a: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
            guard let url = a.request.url else { return nil }
            if let node, let window, window.process.runner == .system, node.handlers["onOpen"] != nil {
                let id = "window-" + UUID().uuidString, p = OSModel.shared.web.adopt(c, window, id)
                p.loaded = url.absoluteString
                if LocalPages.isLocal(v.url) { p.asked = p.loaded }
                window.send(node, "onOpen", [.str(url.absoluteString), .str(id)])
                return p.view
            }
            if let node, let window, node.handlers["onOpen"] != nil { window.send(node, "onOpen", [.str(url.absoluteString)]) } else { v.load(a.request) }
            return nil
        }
        func webViewDidClose(_ v: WKWebView) { closed = true; report() }
        private func ask(_ kind: PopupRequest.Kind, _ message: String, _ value: String = "", secure: Bool = false) async -> JSON {
            let process = window?.process
            var r = PopupRequest(from: process?.name ?? "Web", kind: kind, title: "\(view.url?.host ?? "This page") says", message: message, value: value)
            r.secure = secure
            let request = r
            return await withCheckedContinuation { c in
                DispatchQueue.global().async { c.resume(returning: OSModel.shared.popup(request, process)) }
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

    /// Serves files from Grid OS's disk to pages opened from it.
    final class Disk: NSObject, WKURLSchemeHandler {
        weak var process: GridProcess?
        private var active: Set<ObjectIdentifier> = []
        init(_ p: GridProcess) { process = p }

        func webView(_ v: WKWebView, start task: WKURLSchemeTask) {
            guard let u = task.request.url, let p = process else { return task.didFailWithError(URLError(.fileDoesNotExist)) }
            let id = ObjectIdentifier(task), range = task.request.value(forHTTPHeaderField: "Range")
            let page = task.request.mainDocumentURL ?? v.url
            active.insert(id)
            DispatchQueue.global(qos: .userInitiated).async {
                let a = LocalPages.answer(u, page: page, range: range, fs: p.kernel.fs)
                DispatchQueue.main.async { [weak self] in
                    // Answering a request the page gave up on would crash.
                    guard let self, self.active.remove(id) != nil else { return }
                    guard let r = HTTPURLResponse(url: u, statusCode: a.status, httpVersion: "HTTP/1.1", headerFields: a.headers) else { return task.didFailWithError(URLError(.badServerResponse)) }
                    task.didReceive(r)
                    task.didReceive(a.body)
                    task.didFinish()
                }
            }
        }
        func webView(_ v: WKWebView, stop task: WKURLSchemeTask) { active.remove(ObjectIdentifier(task)) }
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
        var s = WKWebsiteDataStore.nonPersistent()
        if p.runner == .system, !os.flag("web.private") {
            // Every instance has its own cookies and sign-ins.
            if p.kernel.instanceID == "main" { s = .default() } else if #available(iOS 17.0, *), let id = UUID(uuidString: p.kernel.instanceID) { s = WKWebsiteDataStore(forIdentifier: id) }
        }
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
        c.applicationNameForUserAgent = "Version/17.0 Mobile/15E148 Safari/604.1" // Some sites turn away browsers they do not know.
        if w.process.runner == .system { c.setURLSchemeHandler(Disk(w.process), forURLScheme: LocalPages.scheme) }
        c.preferences.isElementFullscreenEnabled = true
        return add(c, w, k, os)
    }
    /// Makes a page for a window another page opens. It has to use the settings WebKit hands over.
    func adopt(_ c: WKWebViewConfiguration, _ w: GridWindow, _ id: String) -> Page {
        c.userContentController = WKUserContentController()
        return add(c, w, key(w.id, id), .shared)
    }
    private func add(_ c: WKWebViewConfiguration, _ w: GridWindow, _ k: String, _ os: OSModel) -> Page {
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
    /// Deletes the website data of an instance that is gone.
    func forget(_ instance: String) {
        if instance == "main" {
            WKWebsiteDataStore.default().removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast) {}
        } else if #available(iOS 17.0, *), let id = UUID(uuidString: instance) { WKWebsiteDataStore.remove(forIdentifier: id) { _ in } }
    }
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
                if let u = URL(string: a["url"]?.string ?? "") { page.asked = u.absoluteString; v.load(URLRequest(url: u)) }
                done(.success(.null))
            case "web.zoom": v.pageZoom = CGFloat(a["size"]?.number ?? 1); done(.success(.null))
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
            p.asked = url.absoluteString
            p.view.load(URLRequest(url: url))
        }
    }
}
