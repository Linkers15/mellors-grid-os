import Foundation

/// Web pages on Grid OS's own disk, at addresses like `grid://files/Home/Documents/site/index.html`.
///
/// A page may load what is in its own folder and below, such as its scripts and pictures, and nothing else. Pages can
/// come from anywhere, so one that is opened must not be able to read the rest of the disk and send it away.
enum LocalPages {
    static let scheme = "grid", host = "files"

    static func url(_ path: String) -> String {
        var ok = CharacterSet.urlPathAllowed
        ok.remove(charactersIn: ";")
        return "\(scheme)://\(host)" + (GridFS.normalize(path).addingPercentEncoding(withAllowedCharacters: ok) ?? "")
    }
    static func isLocal(_ u: URL?) -> Bool { u?.scheme?.lowercased() == scheme }
    static func path(_ u: URL) -> String? {
        guard isLocal(u), u.host == host else { return nil }
        // `URL.path` has already turned %2F and %2E back into characters, so this sees the path as it will be used.
        return GridFS.normalize(u.path)
    }
    /// Why a program may not open this address, or nil if it may.
    static func blockedReason(_ u: URL, runner: Runner) -> String? {
        guard runner == .system || runner == .kernel else { return "Only the Browser can open files from the disk" }
        guard let p = path(u), GridFS.contains("/Home", p) || GridFS.contains("/tmp", p) else { return "Only files in Home can be opened as web pages" }
        return nil
    }

    struct Answer { var status = 200, headers: [String: String] = [:], body = Data() }

    /// Answers a request for `u` made by the page at `page`. They are the same when the page itself is being opened.
    static func answer(_ u: URL, page: URL?, range: String?, fs: GridFS) -> Answer {
        func no(_ status: Int, _ text: String) -> Answer {
            let safe = text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            return Answer(status: status, headers: ["Content-Type": "text/html; charset=utf-8"], body: Data("<!doctype html><meta name=viewport content='width=device-width'><body style='font:17px -apple-system;padding:40px 24px;color-scheme:light dark'><h2>\(status == 404 ? "File not found" : "Not allowed")</h2><p>\(safe)".utf8))
        }
        guard var p = path(u) else { return no(404, u.absoluteString) }
        guard blockedReason(u, runner: .system) == nil else { return no(403, "Only files in Home can be opened as web pages.") }
        if let page, page != u {
            guard let main = path(page) else { return no(403, "Web pages cannot read files.") }
            let folder = fs.stat(main)?.isDir == true ? main : GridFS.parent(main)
            guard GridFS.contains(folder, p) else { return no(403, "A page can only load files from its own folder.") }
        }
        if fs.stat(p)?.isDir == true, !u.absoluteString.hasSuffix("/") {
            // Links in the page are relative to the folder, which needs the slash at the end of its address.
            return Answer(headers: ["Content-Type": "text/html; charset=utf-8"], body: Data("<meta http-equiv=refresh content='0;url=\(url(p).replacingOccurrences(of: "'", with: "%27"))/'>".utf8))
        }
        if fs.stat(p)?.isDir == true { p = GridFS.normalize(p + "/index.html") }
        guard let d = try? fs.read(p) else { return no(404, p) }
        var a = Answer()
        a.headers["Content-Type"] = type(p, d)
        a.headers["Accept-Ranges"] = "bytes"
        a.headers["Cache-Control"] = "no-store" // Editing a file and reloading always shows the new version.
        // Video and sound are asked for in pieces.
        if let r = range?.replacingOccurrences(of: " ", with: ""), r.hasPrefix("bytes="), !d.isEmpty {
            let parts = r.dropFirst(6).split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
            var from = Int(parts.first ?? ""), to = parts.count > 1 ? Int(parts[1]) : nil
            if from == nil, let last = to { from = max(0, d.count - last); to = d.count - 1 }
            guard let first = from, first < d.count, first >= 0 else {
                a.status = 416
                a.headers["Content-Range"] = "bytes */\(d.count)"
                return a
            }
            let end = min(max(first, to ?? d.count - 1), d.count - 1)
            a.status = 206
            a.headers["Content-Range"] = "bytes \(first)-\(end)/\(d.count)"
            a.body = d.subdata(in: d.startIndex + first..<d.startIndex + end + 1)
        } else { a.body = d }
        a.headers["Content-Length"] = String(a.body.count)
        return a
    }

    static let types = [
        "html": "text/html", "htm": "text/html", "xhtml": "application/xhtml+xml", "css": "text/css", "js": "text/javascript", "mjs": "text/javascript", "json": "application/json", "map": "application/json", "xml": "text/xml",
        "txt": "text/plain", "md": "text/plain", "csv": "text/plain", "mlx": "text/plain", "log": "text/plain", "svg": "image/svg+xml", "png": "image/png", "jpg": "image/jpeg", "jpeg": "image/jpeg", "gif": "image/gif", "webp": "image/webp",
        "avif": "image/avif", "heic": "image/heic", "ico": "image/x-icon", "bmp": "image/bmp", "mp3": "audio/mpeg", "m4a": "audio/mp4", "wav": "audio/wav", "ogg": "audio/ogg", "mp4": "video/mp4", "m4v": "video/mp4", "mov": "video/quicktime",
        "webm": "video/webm", "pdf": "application/pdf", "woff": "font/woff", "woff2": "font/woff2", "ttf": "font/ttf", "otf": "font/otf", "wasm": "application/wasm", "webmanifest": "application/manifest+json",
    ]
    private static func type(_ p: String, _ d: Data) -> String {
        let t = types[GridFS.ext(p)] ?? "application/octet-stream"
        let isText = t.hasPrefix("text/") || t.contains("json") || t.contains("xml")
        // Without this, pages that do not name their encoding show accents and emoji wrongly.
        return isText && String(data: d, encoding: .utf8) != nil ? t + "; charset=utf-8" : t
    }
}
