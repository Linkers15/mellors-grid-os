import XCTest
@testable import mlx

final class StoreTests: XCTestCase {
    var g: Grid!
    var requests: [String] = []
    override func setUpWithError() throws {
        continueAfterFailure = false
        g = try Grid()
        HTTP.testTransport = { [weak self] r in
            self?.requests.append(r.url)
            let ok = { (d: Data) in HTTP.Response(status: 200, headers: [:], body: d, url: r.url) }
            let prefix = "https://raw.githubusercontent.com/Linkers15/mellors-grid-os/main/"
            if r.url.hasPrefix(prefix) {
                guard let d = FileManager.default.contents(atPath: repo + "/" + r.url.dropFirst(prefix.count)) else { return .init(status: 404, headers: [:], body: Data(), url: r.url) }
                return ok(d)
            }
            if r.url.contains("geocoding") { return ok(Data(#"{"results":[{"name":"Paris","country":"France","latitude":48.85,"longitude":2.35}]}"#.utf8)) }
            if r.url.contains("open-meteo") { return ok(Data(#"{"current":{"temperature_2m":21.4,"weather_code":2,"wind_speed_10m":9,"relative_humidity_2m":40},"daily":{"time":["2026-01-05","2026-01-06"],"weather_code":[0,61],"temperature_2m_max":[23,20],"temperature_2m_min":[12,11]}}"#.utf8)) }
            throw MLXError("offline", kind: "HTTPError")
        }
    }
    override func tearDown() {
        HTTP.testTransport = nil
        for e in g.k.logList() where e["level"].string == "error" { XCTFail("\(e["app"].string ?? ""): \(e["text"].string ?? "")") }
        g = nil
    }
    func open(_ id: String) throws -> AppTests.Screen {
        let p = try XCTUnwrap(try g.k.launchNow(id))
        p.settle()
        return .init(p: p, h: g.h)
    }
    func wait(_ what: String, line: UInt = #line, _ f: () -> Bool) {
        for _ in 0..<500 { if f() { return }; Thread.sleep(forTimeInterval: 0.02) }
        XCTFail("timed out: \(what)", line: line)
    }

    func testBrowseInstallUpdateAndTampering() throws {
        let s = try open("grid.store")
        wait("catalog") { s.has("Snake") && s.has("Calculator") }
        s.tap("Snake"); XCTAssertTrue(s.has("Nothing sensitive"))
        g.h.answer(true); s.tap("Get")
        XCTAssertEqual(g.k.manifest("mellors.snake")?.version, "1.0.0"); XCTAssertTrue(g.h.lastPopup!.message.contains("GridStore"))
        XCTAssertNotNil(s.tree.find { $0.text("label") == "Open" }); s.back()
        // An older copy is offered as an update, and keeps its data.
        _ = try g.k.install(g.pkg("mellors.paint", "print(1)", version: "0.9", author: "Mellors"), expectedHash: nil, from: "", trusted: true, confirm: false)
        try g.k.fs.write("/Data/mellors.paint/x", "keep")
        s.change("picker", "updates"); XCTAssertTrue(s.has("Paint")); s.tap("Update")
        XCTAssertEqual(g.k.manifest("mellors.paint")?.version, "1.0.0"); XCTAssertTrue(g.k.fs.exists("/Data/mellors.paint/x"))
        XCTAssertTrue(s.has("up to date"))
        // A package that is not what the catalog promised.
        let real = HTTP.testTransport!
        HTTP.testTransport = { r in r.url.hasSuffix(".mgapp") ? .init(status: 200, headers: [:], body: self.g.pkg("mellors.weather", "print(1)"), url: r.url) : try real(r) }
        s.change("picker", "browse"); s.tap("Weather"); s.tap("Get")
        XCTAssertEqual(g.h.lastPopup?.title, "Could not install Weather"); XCTAssertTrue(g.h.lastPopup!.message.contains("does not match"))
        XCTAssertNil(g.k.manifest("mellors.weather"))
    }
    func testBusyGitHubUsesTheBackupAddress() throws {
        let real = HTTP.testTransport!
        HTTP.testTransport = { r in
            guard let at = r.url.range(of: "/contents/") else { return .init(status: 429, headers: [:], body: Data(), url: r.url) }
            XCTAssertEqual(r.headers["Accept"], "application/vnd.github.raw")
            var q = r
            q.url = "https://raw.githubusercontent.com/Linkers15/mellors-grid-os/main/" + r.url[at.upperBound...].replacingOccurrences(of: "?ref=main", with: "")
            return try real(q)
        }
        let s = try open("grid.store")
        wait("catalog") { s.has("Snake") }
        s.tap("Snake"); g.h.answer(true); s.tap("Get")
        XCTAssertNotNil(g.k.manifest("mellors.snake"))
    }
    func testOfflineStoreExplainsItself() throws {
        HTTP.testTransport = { _ in throw MLXError("The Internet connection appears to be offline.", kind: "HTTPError") }
        let s = try open("grid.store")
        wait("problem") { s.has("offline") }
    }

    func testStoreAppsWork() throws {
        for dir in try subfolders(repo + "/Store/Sources") { _ = try g.k.install(try pack(dir, .user).1, expectedHash: nil, from: "", trusted: true, confirm: false) }
        let c = try open("mellors.calculator")
        func key(_ k: String) { c.p.send(c.tree.find { $0.kind == "stack" && $0.children.first?.text("value") == k }!.handlers["onTap"]!); c.p.settle() }
        for k in ["7", ".", "5", "×", "2", "+", "1", "="] { key(k) }
        XCTAssertTrue(c.has("16")); for k in ["÷", "0", "="] { key(k) }; XCTAssertTrue(c.has("Error"))
        let s = try open("mellors.snake")
        s.tap("Play"); wait("snake hits a wall") { s.has("Play again") }
        let w = try open("mellors.weather")
        g.h.answer("Paris"); w.tap("Find a city"); wait("forecast") { w.has("21°") }; XCTAssertTrue(w.has("Rain")); w.tap("°C"); XCTAssertTrue(w.has("71°"))
        XCTAssertEqual(g.k.homeValues(prefix: "widget:")["mellors.weather"]?["title"], "Paris")
        let p = try open("mellors.paint")
        let canvas = p.tree.find { $0.kind == "canvas" }!
        for (t, x) in [("down", 10.0), ("move", 50.0), ("up", 90.0)] { p.p.send(canvas.handlers["onTouch"]!, [["type": .str(t), "x": .num(x), "y": 20]]) }
        p.p.settle(); XCTAssertEqual(p.tree.find { $0.kind == "canvas" }!.props["commands"]!.array!.count, 2); p.tap("Undo"); XCTAssertEqual(p.tree.find { $0.kind == "canvas" }!.props["commands"]!.array!.count, 1)
        g.h.deviceReplies["mic.start"] = { _ in .null }; g.h.deviceReplies["mic.level"] = { _ in 0.5 }
        g.h.deviceReplies["mic.stop"] = { [g] a in try g!.k.fs.write(a["path"]!.string!, "x"); return a["path"]! }
        g.h.deviceReplies["audio.play"] = { a in XCTAssertTrue(a["path"]!.string!.hasPrefix("/Data/mellors.recorder/recordings/")); return 1 }
        let r = try open("mellors.recorder"); r.tap("Record"); r.tap("Stop"); r.tap("Recording"); XCTAssertTrue(g.h.has("device audio.play"))
        g.h.deviceReplies["contacts.list"] = { _ in [["id": "1", "name": "Ann", "phones": ["555"], "emails": []]] }
        g.h.deviceReplies["messages.compose"] = { a in XCTAssertEqual(a["to"], ["555"]); return "sent" }
        let m = try open("mellors.messenger"); g.h.answer("Hi Ann"); m.tap("Ann"); XCTAssertTrue(m.has("Hi Ann"))
    }

    /// Damaged source must produce an error, never a crash.
    func testDamagedSourceNeverCrashes() throws {
        var rng = SystemRandomNumberGenerator()
        let bits = ["{", "}", "(", ")", "\"", "${", "`", "=>", "..", "fn", "match", "?", "\n", "/*", "[", ",", "\\", "é", "0x", "1e"]
        for f in ["Kernel/home.mlx", "SystemApps/clock/main.mlx", "Store/Sources/snake/main.mlx"] {
            let src = Array(try String(contentsOfFile: repo + "/" + f, encoding: .utf8).prefix(2500))
            for _ in 0..<60 {
                var c = src
                for _ in 0..<Int.random(in: 1...4, using: &rng) {
                    let i = Int.random(in: 0..<c.count, using: &rng)
                    if Bool.random(using: &rng) { c.removeSubrange(i..<min(c.count, i + Int.random(in: 1...30, using: &rng))) } else { c.insert(contentsOf: Array(bits.randomElement(using: &rng)!), at: i) }
                    if c.isEmpty { break }
                }
                _ = try? Parser.parse(String(c), file: "fuzz")
            }
        }
    }
}
