import XCTest
@testable import mlx

/// Runs the real Home Screen and preinstalled apps and uses them the way a person would.
final class AppTests: XCTestCase {
    var g: Grid!
    override func setUpWithError() throws { continueAfterFailure = false; g = try Grid(); g.k.log("normal", nil, "test") }
    override func tearDown() {
        // Anything that went wrong in any app fails the test.
        for e in g.k.logList() where e["level"].string == "error" { XCTFail("\(e["app"].string ?? ""): \(e["text"].string ?? "")") }
        g = nil
    }

    func open(_ id: String, _ args: JSON = .null) throws -> Screen {
        let p = try XCTUnwrap(try g.k.launchNow(id, args))
        p.settle()
        return Screen(p: p, h: g.h)
    }

    struct Screen {
        let p: GridProcess, h: HeadlessHost
        var tree: ViewNode { p.settle(); return h.frame(p)!.tree }
        var depth: Int { p.settle(); return h.frame(p)!.depth }
        func matches(_ n: ViewNode, _ t: String) -> Bool { ["title", "label", "value", "text", "placeholder", "symbol", "message"].contains { n.text($0) == t } }
        func has(_ t: String) -> Bool { tree.find { n in ["title", "label", "value", "text", "subtitle", "message", "footer"].contains { n.text($0)?.contains(t) ?? false } } != nil }
        func tap(_ t: String, line: UInt = #line) {
            if let n = tree.find({ matches($0, t) && $0.handlers["onTap"] != nil && !$0.flag("disabled") }) { p.send(n.handlers["onTap"]!); return p.settle().check(line) }
            // Something bigger that contains the text, such as a whole row.
            func around(_ n: ViewNode) -> ViewNode? {
                for c in n.children { if let r = around(c) { return r } }
                return n.handlers["onTap"] != nil && n.find { matches($0, t) } != nil ? n : nil
            }
            if let n = around(tree) { p.send(n.handlers["onTap"]!); return p.settle().check(line) }
            // Toolbar buttons and long-press menus.
            var found: Int?
            _ = tree.find { n in
                for k in ["actions", "menu"] { for a in n.props[k]?.array ?? [] where a["title"].string == t || a["symbol"].string == t { found = a["handler"].number?.safeInt } }
                return found != nil
            }
            guard let found else { return XCTFail("nothing called '\(t)' to tap", line: line) }
            p.send(found)
            p.settle().check(line)
        }
        func change(_ kind: String, _ v: JSON, near: String? = nil, line: UInt = #line) {
            // The smallest part of the screen that holds both the label and such a control.
            func smallest(_ n: ViewNode, _ t: String) -> ViewNode? {
                for c in n.children { if let r = smallest(c, t) { return r } }
                return n.find { matches($0, t) } != nil && n.find { $0.kind == kind } != nil ? n : nil
            }
            let scope = near.flatMap { smallest(tree, $0) } ?? tree
            guard let n = scope.find({ $0.kind == kind && $0.handlers["onChange"] != nil }) else { return XCTFail("no \(kind)", line: line) }
            p.send(n.handlers["onChange"]!, [v])
            p.settle()
        }
        func submit() { if let n = tree.find({ $0.handlers["onSubmit"] != nil }) { p.send(n.handlers["onSubmit"]!); p.settle() } }
        func back() { p.post(.back); p.settle() }
    }
    func kernel(_ n: String) -> Screen {
        for _ in 0..<200 { if let p = g.k.process(app: "grid.kernel." + n), g.h.frame(p) != nil { p.settle(); return Screen(p: p, h: g.h) }; Thread.sleep(forTimeInterval: 0.02) }
        fatalError("\(n) never appeared")
    }
    func wait(_ what: String, line: UInt = #line, _ f: () -> Bool) {
        for _ in 0..<500 { if f() { return }; Thread.sleep(forTimeInterval: 0.02) }
        XCTFail("timed out: \(what)", line: line)
    }

    func testHomeScreen() throws {
        let h = kernel("home")
        XCTAssertTrue(h.has("Settings")); XCTAssertFalse(h.has("Terminal"))
        try g.k.settings.set("developer.enabled", true, protected: true)
        XCTAssertTrue(h.has("Terminal"))
        h.change("input", "clo")
        XCTAssertFalse(h.has("Settings"))
        h.submit()
        wait("Clock opens") { g.k.process(app: "grid.clock") != nil }
        let id = try XCTUnwrap(g.k.install(g.pkg("x.y", "use home\nhome.badge(3)\nhome.widget(\"W\", \"42\")"), expectedHash: nil, from: "", trusted: true, confirm: false)).id
        try g.k.launchNow(id)?.settle()
        XCTAssertTrue(h.has("42"))
        // Into a new folder, open it, and remove the app.
        g.h.answer(0, "Stuff")
        let icon = h.tree.find { $0.kind == "appIcon" && $0.text("app") == "x.y" && $0.props["menu"] != nil }!
        XCTAssertEqual(icon.num("badge"), 3)
        h.p.send(icon.props["menu"]!.array!.first { $0["title"].string == "Move to folder…" }!["handler"].number!.safeInt); h.p.settle()
        XCTAssertTrue(h.has("Stuff"))
        h.p.send(h.tree.find { $0.key == "folder Stuff" }!.handlers["onTap"]!)
        XCTAssertNotNil(h.tree.find { $0.text("bg") == "dim" })
        h.back()
        try g.k.uninstall("x.y")
        XCTAssertFalse(h.has("Stuff"))
    }
    func testLockScreen() throws {
        try g.k.setPasscode(old: "", new: "1234")
        let l = kernel("lock")
        g.k.lockScreen()
        l.tap("Unlock")
        for d in ["1", "2", "3", "5"] { l.p.send(l.tree.find { $0.kind == "stack" && $0.children.first?.text("value") == d }!.handlers["onTap"]!) }
        func ok() { l.p.send(l.tree.find { $0.kind == "stack" && $0.children.first?.text("value") == "OK" }!.handlers["onTap"]!); l.p.settle() }
        ok()
        XCTAssertTrue(l.has("Wrong passcode")); XCTAssertTrue(g.k.locked)
        for d in ["1", "2", "3", "4"] { l.p.send(l.tree.find { $0.kind == "stack" && $0.children.first?.text("value") == d }!.handlers["onTap"]!) }
        ok()
        XCTAssertFalse(g.k.locked)
    }
    func testPanel() throws {
        let p = kernel("panel")
        g.k.post(Note(id: "a", app: "grid.clock", appName: "Clock", title: "Ding", body: "", time: 1))
        XCTAssertTrue(p.has("Ding"))
        p.tap("Clear all")
        XCTAssertTrue(p.has("No notifications"))
        p.change("slider", 0.4)
        XCTAssertEqual(g.k.settings["display.dim"], 0.4)
    }
    func testSettings() throws {
        let s = try open("grid.settings")
        for sec in SettingsStore.sections { s.tap(sec.1); XCTAssertEqual(s.depth, 2, sec.1); XCTAssertEqual(s.tree.text("title"), sec.1); s.back() }
        // Every setting appears on some page.
        s.tap("Home Screen"); s.change("slider", 5, near: "Columns"); XCTAssertEqual(g.k.settings["home.columns"], 5)
        s.back()
        s.tap("Developer"); s.change("toggle", true, near: "Developer Mode"); XCTAssertEqual(g.k.settings["developer.enabled"], true)
        s.tap("API reference"); XCTAssertTrue(s.has("system.access()")); s.back()
        s.tap("System log"); s.back(); s.back()
        s.tap("Security"); s.tap("What programs can access"); XCTAssertTrue(s.has("Kernel functions")); s.back(); s.back()
        g.h.answer("1234", "1234")
        s.tap("Lock Screen"); s.tap("Set a passcode"); XCTAssertTrue(g.k.hasPasscode); s.back()
        s.tap("Apps"); s.tap("Notes"); XCTAssertTrue(s.has("grid.notes")); s.back(); s.back()
        s.tap("Mellors Grid"); XCTAssertTrue(s.has(GridKernel.version)); s.back()
        try g.k.fs.write("/Home/Documents/p.json", #"{"organization":"Acme","settings":{"status.seconds":true}}"#)
        g.h.answer(0, 0, true)
        s.tap("Device management"); s.tap("Add a profile"); XCTAssertTrue(s.has("Acme")); XCTAssertTrue(g.k.mdm.enrolled); s.back()
        s.tap("Status Bar"); XCTAssertTrue(s.has("Set by your organization"))
        s.p.post(.named("open", ["app": "grid.clock"])); XCTAssertEqual(s.tree.text("title"), "Clock")
    }
    func testFiles() throws {
        let f = try open("grid.files")
        f.tap("Documents"); XCTAssertTrue(f.has("Welcome.txt"))
        f.tap("Welcome.txt"); f.change("editor", "changed"); f.tap("Save"); f.back()
        XCTAssertEqual(try g.k.fs.readText("/Home/Documents/Welcome.txt"), "changed")
        f.tap("Copy"); f.tap("Paste Welcome.txt"); XCTAssertTrue(f.has("Welcome 2.txt"))
        g.h.answer(0, "Sub"); f.tap("Add"); XCTAssertTrue(f.has("Sub"))
        f.tap("Delete"); f.back(); f.tap("Trash"); f.tap("Put back"); f.back()
        XCTAssertTrue(g.k.fs.exists("/Home/Documents/Sub"))
        f.tap("Everything"); f.tap("System"); f.tap("Config"); XCTAssertTrue(f.has("private")); f.back(); f.back(); f.back()
        f.tap("Scripts"); g.h.answer(0); f.tap("hello.mlx")
        wait("script window") { g.h.front?.runner == .script }
        XCTAssertEqual(g.h.lastReview?.title, "hello.mlx")
        let s = Screen(p: g.h.front!, h: g.h)
        s.change("input", "Bo"); s.tap("Say hello"); XCTAssertTrue(g.h.has("popup Hello, Bo!"))
    }
    func testNotes() throws {
        let n = try open("grid.notes")
        n.tap("New note"); n.change("editor", "Shopping\nmilk"); n.back()
        XCTAssertTrue(n.has("Shopping")); XCTAssertTrue(n.has("milk"))
        n.tap("Pin"); XCTAssertEqual(g.k.homeValues(prefix: "widget:")["grid.notes"]?["value"], "Shopping")
        n.tap("Shopping"); g.h.answer(2, "pw"); n.tap("Options"); n.back()
        XCTAssertFalse(n.has("milk"))
        g.h.answer("no", true); n.tap("Shopping"); XCTAssertEqual(n.depth, 1)
        g.h.answer("pw"); n.tap("Shopping"); XCTAssertEqual(n.depth, 2)
        n.p.kill()
        wait("closed") { g.k.process(app: "grid.notes") == nil }
        XCTAssertTrue(try open("grid.notes").has("Shopping"))
    }
    func testClock() throws {
        let c = try open("grid.clock")
        XCTAssertTrue(c.has("Tokyo")); XCTAssertNotNil(c.tree.find { $0.kind == "canvas" && $0.props["commands"]!.array!.count > 60 })
        c.change("tabs", "alarms"); c.tap("Add alarm"); c.tap("Mon"); c.tap("Wed"); c.tap("Save")
        XCTAssertEqual(g.k.scheduledList("grid.clock").count, 2); XCTAssertTrue(c.has("Mon Wed"))
        for n in g.k.scheduledList("grid.clock") { XCTAssertGreaterThan(n.time, GridFS.now()); XCTAssertEqual(n.rule, "weekly") }
        c.change("toggle", false); XCTAssertTrue(g.k.scheduledList("grid.clock").isEmpty)
        c.change("tabs", "stopwatch"); c.tap("Start"); Thread.sleep(forTimeInterval: 0.1); c.tap("Lap"); c.tap("Stop"); XCTAssertTrue(c.has("Lap 1")); c.tap("Reset"); XCTAssertTrue(c.has("00:00.00"))
        c.change("tabs", "timer"); c.tap("5 min"); c.tap("Start 05:00"); XCTAssertEqual(g.k.scheduledList("grid.clock").count, 1); c.tap("Pause"); c.tap("Resume"); c.tap("Cancel")
        XCTAssertTrue(g.k.scheduledList("grid.clock").isEmpty)
    }
    func testCameraAndPhotos() throws {
        let c = try open("grid.camera")
        g.h.deviceReplies["camera.take"] = { [g] a in try g!.k.fs.write(a["path"]!.string!, "jpeg"); return a["path"]! }
        let shutter = c.tree.find { $0.num("width") == 74 }!
        c.p.send(shutter.handlers["onTap"]!); c.p.settle()
        XCTAssertEqual(try g.k.fs.list("/Home/Photos").count, 1)
        XCTAssertEqual(try g.k.fs.list("/Data/grid.camera/captures").count, 0)
        let p = try open("grid.photos")
        XCTAssertTrue(p.has("Today"))
        p.p.send(p.tree.find { $0.flag("square") }!.handlers["onTap"]!)
        XCTAssertTrue(p.has("1 of 1"))
        p.tap("heart"); XCTAssertNotNil(p.tree.find { $0.text("symbol") == "heart.fill" })
        g.h.answer(2); p.tap("square.and.arrow.up"); XCTAssertEqual(g.k.settings["appearance.wallpaper"], "photo")
        p.tap("trash"); XCTAssertTrue(p.has("No photos")); p.back(); XCTAssertTrue(p.has("No photos yet"))
        XCTAssertEqual(try g.k.fs.list("/Home/.Trash").count, 1)
    }
    func testBrowser() throws {
        let b = try open("grid.browser", ["search": "cats and dogs"])
        XCTAssertEqual(b.tree.find { $0.kind == "web" }?.text("url"), "https://duckduckgo.com/?q=cats%20and%20dogs")
        b.change("web", ["url": "https://a.com/", "title": "A", "loading": false, "progress": 1, "canGoBack": true, "canGoForward": false])
        b.back(); XCTAssertTrue(g.h.has("device web.go"))
        b.tap("plus"); b.change("input", "example.com"); b.submit()
        XCTAssertEqual(b.tree.find { $0.kind == "web" }?.text("url"), "https://example.com")
        b.tap("square.on.square"); XCTAssertTrue(b.has("2 tabs")); b.tap("A"); XCTAssertEqual(b.depth, 1)
        g.h.answer(4); b.tap("ellipsis.circle"); XCTAssertTrue(b.has("https://a.com/")); b.back()
        g.h.answer(0); b.tap("ellipsis.circle")
        XCTAssertTrue(try g.k.fs.readText("/Data/grid.browser/bookmarks.json").contains("a.com"))
    }
    func testTerminal() throws {
        try g.k.settings.set("developer.enabled", true, protected: true)
        let t = try open("grid.terminal")
        func run(_ s: String) { t.change("input", .str(s)); t.submit() }
        func sees(_ s: String, line: UInt = #line) { wait(s, line: line) { t.has(s) } }
        run("cd Scripts"); run("pwd"); sees("/Home/Scripts")
        run("write a.mlx \"print(6 * 7)\""); run("run a.mlx"); sees("42")
        run("print(\"in\" + \"line\")"); sees("inline")
        run("ls -l"); sees("a.mlx"); run("cat a.mlx"); run("cp a.mlx b.mlx"); run("mv b.mlx c.mlx"); run("rm c.mlx"); run("grep 6 a.mlx"); sees("1: print")
        run("check a.mlx"); sees("No problems"); run("ps"); sees("kernel"); run("set home.columns 5"); XCTAssertEqual(g.k.settings["home.columns"], 5)
        run("df"); run("apps"); run("help"); run("info"); run("log"); run("find hello"); sees("/Home/Scripts/hello.mlx"); run("api clipboard"); run("nonsense"); sees("Unknown command")
        run("cat /System/Config/secure.json"); sees("private")
    }
    func testFramesReportHandledInput() throws {
        let n = try open("grid.notes")
        let last = n.p.send(n.tree.find { $0.handlers["onSearch"] != nil }!.handlers["onSearch"]!, ["a"])
        n.p.settle()
        XCTAssertEqual(g.h.frame(n.p)?.tree.handled, last)
        // Input for something no longer on screen still counts as dealt with.
        let gone = n.p.send(999_999); n.p.settle()
        XCTAssertEqual(g.h.frame(n.p)?.tree.handled, gone)
    }
    func testIDE() throws {
        try g.k.settings.set("developer.enabled", true, protected: true)
        let i = try open("grid.ide")
        // Every template makes a project that packs and installs.
        for (n, t) in ["Blank app", "Notes list", "Game", "Web page", "Internet data"].enumerated() {
            g.h.answer(JSON(n), .str(t)); i.tap("New"); XCTAssertTrue(i.has("main.mlx"), t)
            g.h.answer(true); g.h.allow = { _ in nil }; i.tap("Install and open")
            XCTAssertTrue(g.h.has("popup Install \(t)?"), "\(g.h.log.suffix(3))")
            // Apps with no sensitive access open straight away; go back to the IDE.
            if n < 3 { wait("\(t) opens") { g.h.front?.name == t } }
            g.h.present(i.p); i.back()
        }
        XCTAssertNotNil(g.k.manifest("me.blankapp"))
        g.h.allow = { _ in [] }
        i.tap("Blank app"); i.tap("main.mlx"); i.change("code", "let x = \n")
        wait("problem shown") { i.has("Line ") }
        g.h.answer(2); i.back(); XCTAssertEqual(i.depth, 3); g.h.answer(1); i.back(); XCTAssertEqual(i.depth, 2)
        i.tap("Export .mgapp to Downloads"); XCTAssertTrue(g.k.fs.exists("/Home/Downloads/me.blankapp-1.0.0.mgapp")); i.back()
        i.tap("hello.mlx"); i.change("code", "print(\"from ide\")"); i.tap("Run"); wait("output") { i.has("from ide") }
    }
}
private extension Bool { func check(_ line: UInt) { XCTAssertTrue(self, "the app is stuck", line: line) } }
