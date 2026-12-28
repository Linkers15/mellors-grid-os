import XCTest
@testable import mlx

/// Checks that GridStore apps give right answers, not only that they run.
final class NewStoreAppTests: XCTestCase {
    var g: Grid!
    override func setUpWithError() throws { continueAfterFailure = false; g = try Grid() }
    override func tearDown() {
        HTTP.testTransport = nil
        for e in g.k.logList() where e["level"].string == "error" { XCTFail("\(e["app"].string ?? ""): \(e["text"].string ?? "")") }
        g = nil
    }
    func open(_ dir: String) throws -> AppTests.Screen {
        let m = try XCTUnwrap(try g.k.install(try pack(repo + "/Store/Sources/" + dir, .user).1, expectedHash: nil, from: "", trusted: true, confirm: false))
        let p = try XCTUnwrap(try g.k.launchNow(m.id))
        p.settle()
        return .init(p: p, h: g.h)
    }
    /// Runs lines inside an app's own code, to look at its functions directly.
    func inside(_ dir: String, _ code: String) throws -> [String] {
        let src = try String(contentsOfFile: repo + "/Store/Sources/\(dir)/main.mlx", encoding: .utf8)
        let p = try XCTUnwrap(try g.k.runScript(name: dir, source: src + "\n" + code, folder: "/Home/Scripts"))
        XCTAssertTrue(p.settle())
        defer { p.kill() }
        return p.output
    }

    func testConverter() throws {
        XCTAssertEqual(try inside("converter", """
        kind = "Temperature"
        print(show(convert(100, "Celsius", "Fahrenheit")), show(convert(32, "Fahrenheit", "Kelvin")), show(convert(-40, "Fahrenheit", "Celsius")))
        kind = "Length"
        print(show(convert(1, "Miles", "Kilometres")), show(convert(12, "Inches", "Feet")), show(convert(1, "Millimetres", "Miles")))
        kind = "Weight"
        print(show(convert(1, "Stone", "Pounds")))
        kind = "Data"
        print(show(convert(1, "Gibibytes", "Gigabytes")))
        from = "Bytes"
        """), ["212 273.15 -40", "1.6093 1 6.214 × 10^-7", "14", "1.0737"])
    }
    func testEncoder() throws {
        XCTAssertEqual(try inside("encoder", """
        fn both(m, t) { mode = m; back = false; text = t; let e = result(); back = true; text = e; return e + " > " + result() }
        print(both("Hex", "Hé"), both("Binary", "A"), both("Base64", "a b"), both("Web address", "a/b é"))
        mode = "Hex"
        text = "zz"
        print(result())
        """), ["48 c3 a9 > Hé 01000001 > A YSBi > a b a%2Fb%20%C3%A9 > a/b é", "null"])
    }
    func testColorLab() throws {
        let o = try inside("colorlab", "use1(\"#FF8000\")\nprint(hex(), r, g, b, hsl()[0].round(), contrast(\"#000000\", \"#FFFFFF\").round())\nlet q = hsl()\nprint(gfx.hsl(q[0], q[1], q[2]))")
        XCTAssertEqual(o[0], "#FF8000 255 128 0 30 21")
        XCTAssertTrue(["#FF8000", "#FF7F00"].contains(o[1]), o[1])
    }
    func testPasswords() throws {
        XCTAssertEqual(try inside("passwords", """
        var good = true
        for n in 0..50 { size = 12; make(); good = good && made.length == 12 && made.test("[A-Z]") && made.test("[0-9]") && made.test("[^A-Za-z0-9]") && !made.test("[Il1O0o]") }
        phrase = true
        count = 6
        make()
        print(good, made.split("-").length)
        """), ["true 7"])
    }
    func test2048Rules() throws {
        XCTAssertEqual(try inside("tiles", """
        print(squeeze([2, 2, 2, 2]).out, squeeze([2, 0, 2, 4]).out, squeeze([4, 4, 8, 0]).gained)
        board = [2, 4, 2, 4, 4, 2, 4, 2, 2, 4, 2, 4, 4, 2, 4, 2]
        print(stuck())
        let still = board.copy()
        move("left")
        print(board == still)
        board = [0, 0, 0, 2, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 2]
        move("down")
        print(board[15], board.filter(fn(v) => v > 0).length)
        """), ["[4, 4, 0, 0] [4, 4, 0, 0] 8", "true", "true", "4 2"])
    }
    func testMinesweeperRules() throws {
        XCTAssertEqual(try inside("minesweeper", """
        lay(0)
        print(cells.filter(fn(c) => c.mine).length, cells[0].mine, cells[0].near, around(0).length, around(9).length)
        for c in cells { c.mine = false; c.near = 0 }
        cells[79].mine = true
        for i in 0..80 { cells[i].near = around(i).filter(fn(n) => cells[n].mine).length }
        open(0)
        print(cells.filter(fn(c) => c.open).length)
        """), ["10 false 0 3 8", "79"])
    }
    func testBlocksClearsRows() throws {
        XCTAssertEqual(try inside("blocks", """
        start()
        wall[17] = (0..10).map(fn(i) => i < 4 ? null : "red")
        piece = {color: "blue", box: 4, cells: [[0, 1], [1, 1], [2, 1], [3, 1]], x: 0, y: 0}
        drop()
        print(cleared, score > 100, wall[17].every(fn(c) => c == null))
        piece = {color: "blue", box: 4, cells: [[0, 1], [1, 1], [2, 1], [3, 1]], x: 6, y: 5}
        turn()
        print(piece.cells.every(fn(c) => c[0] + piece.x < 10), fits(piece.cells, piece.x, piece.y))
        """), ["1 true true", "true true"])
    }
    func testHardTicTacToeNeverLoses() throws {
        // Plays random games against the hard computer, taking turns to start.
        XCTAssertEqual(try inside("tictactoe", """
        mode = "Hard"
        var lost = 0
        for game in 0..12 {
            board = ["", "", "", "", "", "", "", "", ""]
            var who = game % 2 == 0 ? "X" : "O"
            while !over() {
                board[who == "X" ? random.pick(free(board)) : choose()] = who
                who = who == "X" ? "O" : "X"
            }
            let w = line(board)
            if w != null && board[w[0]] == "X" { lost += 1 }
        }
        print(lost)
        """), ["0"])
    }
    func testRegexAndJSON() throws {
        let r = try open("regex"); XCTAssertTrue(r.has("2 matches")); XCTAssertTrue(r.has("1: 2026"))
        r.change("input", "(["); XCTAssertTrue(r.has("not complete"))
        let j = try open("jsontool")
        j.change("code", #"{"a":[1,{"b":"deep"}]}"#); j.tap("Format"); XCTAssertTrue(j.tree.find { $0.kind == "code" }!.text("value")!.contains("\n"))
        j.tap("Browse"); j.tap("a"); j.tap("1"); j.tap("b"); XCTAssertTrue(j.has("$.a[1].b")); XCTAssertTrue(j.has("deep"))
        for _ in 0..<4 { j.back() }
        j.change("code", "{"); XCTAssertTrue(j.has("Invalid JSON"))
    }
    func testAPIClient() throws {
        HTTP.testTransport = { r in
            XCTAssertEqual(r.method, "POST"); XCTAssertEqual(r.headers["Accept"], "application/json"); XCTAssertEqual(r.body.map { String(decoding: $0, as: UTF8.self) }, "{}")
            return .init(status: 201, headers: ["x": "y"], body: Data(#"{"ok":true}"#.utf8), url: r.url)
        }
        let a = try open("apiclient")
        a.change("picker", "POST"); a.change("code", "{}"); g.h.answer(0); a.tap("Add header"); a.tap("Send")
        for _ in 0..<100 where !a.has("201") { Thread.sleep(forTimeInterval: 0.02) }
        XCTAssertTrue(a.tree.find { $0.kind == "code" }!.text("value")!.contains("\"ok\": true"))
    }
    func testTasksHabitsExpenses() throws {
        let t = try open("tasks")
        t.change("input", "Buy milk"); t.submit(); t.tap("Buy milk"); t.tap("Tomorrow"); t.change("toggle", true)
        XCTAssertEqual(g.k.scheduledList("mellors.tasks").count, 1); t.back(); XCTAssertTrue(t.has("Tomorrow"))
        t.p.send(t.tree.find { $0.text("name") == "circle" }!.handlers["onTap"]!); XCTAssertTrue(t.has("All clear")); XCTAssertEqual(g.k.scheduledList("mellors.tasks").count, 0)
        let h = try open("habits")
        g.h.answer(1); h.tap("New habit"); XCTAssertTrue(h.has("Exercise")); h.tap("Today"); XCTAssertEqual(g.k.homeValues(prefix: "widget:")["mellors.habits"]?["value"], "All done today")
        h.tap("Exercise"); XCTAssertTrue(h.has("1 days"))
        let e = try open("expenses")
        e.tap("Add expense"); for k in ["1", "2", ".", "5", "0", "9"] { e.tap(k) }; e.tap("Food"); XCTAssertTrue(e.has("$12.50")); XCTAssertEqual(e.depth, 1)
    }
    func testFlashcardsAndIntervals() throws {
        let f = try open("flashcards")
        f.tap("Spanish basics"); f.tap("Study 10 cards")
        for _ in 0..<10 { f.tap("Show answer"); f.tap("I knew it") }
        XCTAssertTrue(f.has("Done for now")); f.tap("Back to the deck"); XCTAssertTrue(f.has("Nothing is due"))
        XCTAssertEqual(try inside("intervals", "plan = [10, 5, 3]\nprint(length())\nstart()\nprint(stages.map(fn(s) => s.name).join(\",\"))\nends = time.now() - 11000\ntick()\nprint(stages[at].name)"), ["40", "Get ready,Work,Rest,Work,Rest,Work", "Rest"])
    }

    func testBeginnersGuide() throws {
        let guide = try String(contentsOfFile: repo + "/Store/Sources/learn/guide.md", encoding: .utf8)
        let programs = guide.components(separatedBy: "```").enumerated().filter { $0.offset % 2 == 1 }.map { String($0.element.dropFirst("mellorix\n".count)) }
        XCTAssertEqual(programs.count, 10)
        for (i, p) in programs.enumerated() {
            XCTAssertEqual(try ProgramTest.run(p, name: "lesson program \(i + 1)"), [])
            // Lessons are pasted with the IDE button, which must not change working code.
            XCTAssertEqual(Repair.fix(Repair.extract(p)).changes, [])
        }
        let l = try open("learn")
        XCTAssertTrue(l.has("0 of 12"))
        l.tap("Your first app"); XCTAssertTrue(l.has("use ui")); g.h.deviceReplies["clipboard.set"] = { a in XCTAssertEqual(a["text"], .str(programs[0].trimmingCharacters(in: .whitespacesAndNewlines))); return .null }
        l.tap("Copy program"); l.tap("Done, next lesson"); XCTAssertEqual(l.tree.text("title"), "Remember things"); XCTAssertEqual(l.depth, 2)
        l.back(); XCTAssertTrue(l.has("1 of 12"))
    }

    func testProfileMakerFromTapsToAppliedProfile() throws {
        let m = try open("profilemaker")
        func toggle(_ t: String, _ on: Bool = true, line: UInt = #line) { m.change("toggle", .bool(on), near: t, line: line) }
        // Nobody types anything: every popup here is a choice.
        g.h.onPopup = { r in XCTAssertNotEqual(r.kind, .prompt, r.title); return r.kind == .choose ? .num(Double(r.options.firstIndex { ["My School", "This device is managed."].contains($0) } ?? 0)) : true }
        m.tap("Name"); m.tap("Message"); toggle("Prevent adding apps"); toggle("Require a passcode")
        m.tap("Removal code"); for k in ["2", "4", "6", "8"] { m.tap(k) }; m.tap("Use this code"); XCTAssertEqual(m.depth, 1)
        m.tap("Features"); toggle("Camera"); toggle("Microphone"); toggle("Microphone", false); m.back()
        m.tap("Apps"); m.tap("Block all games"); toggle("Browser"); m.back()
        m.tap("Websites"); toggle("youtube.com"); toggle("tiktok.com"); m.back()
        m.tap("Settings"); m.tap("Home Screen"); toggle("Columns"); m.change("slider", 5); m.back(); m.tap("Appearance"); toggle("Theme"); m.back(); m.back()
        m.tap("Review and export"); XCTAssertTrue(m.has("Blocks: Camera")); m.tap("Save JSON file")
        let file = try XCTUnwrap(try g.k.fs.list("/Home/Documents").first { $0.name.hasPrefix("my-school-profile-") })
        let j = try MDM.validate(try g.k.fs.readText(file.path))
        XCTAssertEqual(j["blockedCapabilities"], ["camera.capture"]); XCTAssertEqual(j["removalCode"], "2468"); XCTAssertEqual(j["allowInstall"], false); XCTAssertEqual(j["requirePasscode"], true)
        XCTAssertEqual(j["settings"]["network.blocklist"], "youtube.com, tiktok.com"); XCTAssertEqual(j["settings"]["home.columns"], 5); XCTAssertEqual(j["settings"]["appearance.theme"], "dark")
        XCTAssertTrue(j["blockedApps"].strings.contains("grid.browser")); XCTAssertTrue(j["blockedApps"].strings.contains("mellors.snake"))
        // The real Settings app accepts the file and the rules take hold.
        let s = AppTests.Screen(p: try XCTUnwrap(try g.k.launchNow("grid.settings")), h: g.h)
        g.h.onPopup = { r in r.kind == .choose ? .num(Double(r.options.firstIndex(of: file.name) ?? 0)) : true }
        s.tap("Device management"); s.tap("Add a profile")
        XCTAssertTrue(g.k.mdm.enrolled); XCTAssertEqual(g.k.settings["home.columns"], 5); XCTAssertTrue(g.k.mdm.blocksApp("mellors.snake", system: false))
        g.h.onPopup = nil
    }
    func testEveryPresetIsValidAndTheAppListIsComplete() throws {
        let o = try inside("profilemaker", """
        for name, preset in presets { let c = mdm.check(json.stringify(preset)); print(name, c.ok, c.changes.length) }
        for id in store.values() { print("id " + id) }
        // Locking every single setting still gives a valid profile.
        for s in schema.settings { p.settings[s.key] = settings.get(s.key) }
        print(mdm.check(text()).error)
        """)
        for l in o.prefix(5) { XCTAssertTrue(l.hasSuffix("true 0"), l) }
        XCTAssertEqual(o.last, "null")
        let ids = Set(o.filter { $0.hasPrefix("id ") }.map { String($0.dropFirst(3)) })
        XCTAssertEqual(ids, Set(try subfolders(repo + "/Store/Sources").map { try pack($0, .user).0.manifest.id }))
    }
}
