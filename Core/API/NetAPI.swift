import Foundation

enum NetAPI {
    static func register(_ b: inout APIRegistry.Builder) {
        func request(_ url: String, _ o: Value, _ method: String? = nil, _ body: Value = .null) throws -> HTTP.Request {
            let j = try o.json()
            var r = HTTP.Request(url: url, method: (method ?? j["method"].string ?? "GET").uppercased(), headers: (j["headers"].object ?? [:]).compactMapValues { $0.string ?? $0.number.map(formatNumber) }, body: nil, timeout: j["timeout"].number)
            let content = body.isNull ? j["body"] : try body.json()
            switch content {
            case .null: break
            case .str(let s): r.body = Data(s.utf8)
            default:
                r.body = Data(content.encoded().utf8)
                if !r.headers.keys.contains(where: { $0.lowercased() == "content-type" }) { r.headers["Content-Type"] = "application/json" }
            }
            return r
        }
        func reply(_ r: HTTP.Response) -> JSON {
            ["status": JSON(r.status), "ok": .bool((200..<300).contains(r.status)), "headers": .obj(r.headers.mapValues { .str($0) }), "body": .str(String(decoding: r.body, as: UTF8.self)), "url": .str(r.url)]
        }
        func send(_ vm: VM, _ r: HTTP.Request) throws -> Value {
            try vm.proc.redrawNow()
            let x = try HTTP.send(r, vm.kernel.settings)
            if vm.isStopped { throw MLXError.killed }
            return Value(reply(x))
        }
        b.add("http", "get(url, options?)", .http, "Fetches an address. Returns `{status, ok, headers, body, url}`. Options are `headers` and `timeout`.") { vm, a in try send(vm, try request(try a.str(0), a[1], "GET")) }
        b.add("http", "post(url, body, options?)", .http, "Sends data. Maps and lists are sent as JSON.") { vm, a in try send(vm, try request(try a.str(0), a[2], "POST", a[1])) }
        b.add("http", "request(url, options)", .http, "Any request. Options also take `method` and `body`.") { vm, a in try send(vm, try request(try a.str(0), a[1])) }
        b.add("http", "fetch(url, options, done)", .http, "Like request, but in the background. Calls `done(response, error)`.") { vm, a in
            let r = try request(try a.str(0), a[1]), f = try a.fn(2), p = vm.proc, s = vm.kernel.settings
            p.beginAsync()
            DispatchQueue.global().async {
                do { p.post(.call(f, [reply(try HTTP.send(r, s)), .null])) } catch { p.post(.call(f, [.null, .str((error as? MLXError)?.message ?? "\(error)")])) }
            }
            return .null
        }
        b.add("http", "download(url, path)", .http, "Saves an address to one of the app's own files. Returns the status.") { vm, a in
            let path = GridFS.normalize(vm.proc.home + GridFS.normalize(try a.str(1)))
            try vm.proc.redrawNow()
            let r = try HTTP.send(.init(url: try a.str(0), method: "GET", headers: [:], body: nil, timeout: 300), vm.kernel.settings)
            if vm.isStopped { throw MLXError.killed }
            if (200..<300).contains(r.status) { try vm.kernel.fs.write(path, r.body, owner: vm.proc.appID) }
            return .num(Double(r.status))
        }

        // MARK: WebKit
        b.add("web", "view(url?, html?, id?)", .web, "A web page. Give an address or HTML. `onChange` gets `{url, title, loading, progress, canGoBack, canGoForward}`, `onMessage` gets whatever the page passes to `mellorix.send(…)`, `onOpen` gets the address and ID of a page that asked for a new window.") { vm, a in
            var p = UIAPI.props(["url", "html", "id"], a)
            if case .str(let u)? = p["url"], !u.isEmpty, u != "about:blank" {
                guard let url = URL(string: u) else { throw MLXError("'\(u)' is not a valid address", kind: "HTTPError") }
                if let why = HTTP.blockedPage(url, vm.kernel.settings, runner: vm.proc.runner) { throw MLXError(why, kind: "HTTPError") }
            }
            p["id"] = p["id"] ?? .str("main")
            return .node(NodeObj("web", p))
        }
        b.add("web", "go(id, action)", .web, "Controls a page: `back`, `forward`, `reload` or `stop`.") { vm, a in try vm.device("web.go", ["id": .str(try a.str(0)), "action": .str(try a.str(1))]) }
        b.add("web", "load(id, url)", .web, "Sends an open page to another address.") { vm, a in
            guard let u = URL(string: try a.str(1)) else { throw MLXError("Not a valid address", kind: "HTTPError") }
            if let why = HTTP.blockedPage(u, vm.kernel.settings, runner: vm.proc.runner) { throw MLXError(why, kind: "HTTPError") }
            return try vm.device("web.load", ["id": .str(try a.str(0)), "url": .str(u.absoluteString)])
        }
        b.add("web", "eval(id, script)", .web, "Runs JavaScript in a page and returns the result.") { vm, a in try vm.device("web.eval", ["id": .str(try a.str(0)), "script": .str(try a.str(1))]) }
        b.add("web", "find(id, text)", .web, "Finds text in a page. Returns whether it was there.") { vm, a in try vm.device("web.find", ["id": .str(try a.str(0)), "text": .str(try a.str(1))]) }
        b.add("web", "close(id)", .web, "Frees a page that will not be shown again.") { vm, a in try vm.device("web.close", ["id": .str(try a.str(0))]) }
        b.add("web", "clearData()", .web, "Deletes this app's cookies and site data.") { vm, _ in try vm.device("web.clear") }
        b.add("web", "file(path)", .web, "The address that shows a file from the disk as a web page. Only the Browser can open it.") { _, a in .str(LocalPages.url(try a.str(0))) }
        b.add("web", "zoom(id, size)", .web, "Makes a page larger or smaller. 1 is the normal size.") { vm, a in try vm.device("web.zoom", ["id": .str(try a.str(0)), "size": .num(min(5, max(0.25, try a.num(1))))]) }
        b.add("web", "address(text)", .web, "Turns what someone typed into an address, using the search engine from Settings when it is not one.") { vm, a in
            let t = try a.str(0).trimmingCharacters(in: .whitespacesAndNewlines)
            if t.hasPrefix("/Home/") || t.hasPrefix("/tmp/") { return .str(LocalPages.url(t)) }
            if t.lowercased().hasPrefix("grid://") { return .str(t) }
            if t.range(of: "^https?://", options: [.regularExpression, .caseInsensitive]) != nil { return .str(t) }
            if t.range(of: "^(localhost|[^\\s/?#]+\\.[a-zA-Z]{2,}|\\d+\\.\\d+\\.\\d+\\.\\d+)(:\\d+)?([/?#]\\S*)?$", options: .regularExpression) != nil { return .str("https://" + t) }
            let q = t.addingPercentEncoding(withAllowedCharacters: CharacterSet.alphanumerics) ?? ""
            switch vm.kernel.settings.str("web.search") {
            case "google": return .str("https://www.google.com/search?q=" + q)
            case "bing": return .str("https://www.bing.com/search?q=" + q)
            case "wikipedia": return .str("https://en.wikipedia.org/w/index.php?search=" + q)
            default: return .str("https://duckduckgo.com/?q=" + q)
            }
        }
    }
}
