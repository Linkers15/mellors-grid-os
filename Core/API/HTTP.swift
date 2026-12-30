import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Blocking HTTP used by every program. Network settings are enforced here, including on redirects.
enum HTTP {
    struct Request { var url: String, method: String, headers: [String: String], body: Data?; var timeout: Double? }
    struct Response { let status: Int, headers: [String: String], body: Data, url: String }

    /// Replaces the network in tests. Address rules still apply.
    static var testTransport: ((Request) throws -> Response)?

    /// Why a program may not open this as a web page. Adds files on the disk to what `blockedReason` allows.
    static func blockedPage(_ url: URL, _ s: SettingsStore, runner: Runner) -> String? {
        LocalPages.isLocal(url) ? LocalPages.blockedReason(url, runner: runner) : blockedReason(url, s)
    }

    static func blockedReason(_ url: URL, _ s: SettingsStore) -> String? {
        guard let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http", let host = url.host?.lowercased() else { return "Only http and https addresses work" }
        if s.offline { return "There is no internet connection" }
        if !s.bool("network.enabled") { return "Internet access is turned off in Settings" }
        if scheme == "http", s.bool("network.httpsOnly") { return "Unencrypted http is blocked. Use https, or turn off HTTPS only in Settings > Network" }
        for d in s.str("network.blocklist").split(whereSeparator: { ", \n".contains($0) }).map({ $0.lowercased() }) where host == d || host.hasSuffix("." + d) { return "\(host) is on the blocked list" }
        return nil
    }

    private final class Guard: NSObject, URLSessionTaskDelegate {
        let settings: SettingsStore
        var refused: String?
        init(_ s: SettingsStore) { settings = s }
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            if let u = request.url, let why = blockedReason(u, settings) { refused = why; completionHandler(nil) } else { completionHandler(request) }
        }
    }

    static func send(_ r: Request, _ s: SettingsStore, enforcePolicy: Bool = true) throws -> Response {
        func bad(_ m: String) -> MLXError { MLXError(m, kind: "HTTPError") }
        guard let url = URL(string: r.url) else { throw bad("'\(r.url)' is not a valid address") }
        if enforcePolicy, let why = blockedReason(url, s) { throw bad(why) }
        if let t = testTransport { return try t(r) }
        var q = URLRequest(url: url)
        q.httpMethod = r.method
        q.httpBody = r.body
        q.timeoutInterval = max(1, min(600, r.timeout ?? s.num("network.timeout")))
        q.cachePolicy = .reloadIgnoringLocalCacheData
        let agent = s.str("network.userAgent")
        q.setValue(agent.isEmpty ? "MellorsGridOS/\(GridKernel.version)" : agent, forHTTPHeaderField: "User-Agent")
        for (k, v) in r.headers { q.setValue(v, forHTTPHeaderField: k) }
        let check = Guard(s)
        let session = URLSession(configuration: .ephemeral, delegate: check, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let done = DispatchSemaphore(value: 0)
        var result: (Data?, URLResponse?, Error?)
        session.dataTask(with: q) { result = ($0, $1, $2); done.signal() }.resume()
        done.wait()
        if let why = check.refused { throw bad("The site redirected to a blocked address. " + why) }
        if let e = result.2 { throw bad(e.localizedDescription) }
        guard let h = result.1 as? HTTPURLResponse else { throw bad("No answer from \(url.host ?? r.url)") }
        var headers: [String: String] = [:]
        for (k, v) in h.allHeaderFields { headers["\(k)".lowercased()] = "\(v)" }
        return Response(status: h.statusCode, headers: headers, body: result.0 ?? Data(), url: h.url?.absoluteString ?? r.url)
    }
}
