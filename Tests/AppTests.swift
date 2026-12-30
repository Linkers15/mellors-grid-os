import XCTest
@testable import mlx

/// Runs the real Home Screen and preinstalled apps and uses them the way a person would.
final class AppTests: XCTestCase {
    var g: Grid!
    override func setUpWithError() throws { continueAfterFailure = false; g = try Grid(); g.k.log("normal", nil, "test") }
    override func tearDown() {
        // Anything that went wrong in any app fails the test.
        if !g.expectErrors { for e in g.k.logList() where e["level"].string == "error" { XCTFail("\(e["app"].string ?? ""): \(e["text"].string ?? "")") } }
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
    func testBrowserOpensFilesAndWindows() throws {
        try g.k.fs.write("/Home/Documents/My site/index.html", "<h1>Hi</h1>")
        let f = try open("grid.files")
        f.tap("Documents"); f.tap("My site"); g.h.answer(0); f.tap("index.html")
        wait("Browser opens") { self.g.h.front?.appID == "grid.browser" }
        let b = Screen(p: g.h.front!, h: g.h)
        XCTAssertEqual(b.tree.find { $0.kind == "web" }?.text("url"), "grid://files/Home/Documents/My%20site/index.html")
        b.change("web", ["url": "grid://files/Home/Documents/My%20site/index.html", "title": "Mine", "loading": false, "progress": 1, "canGoBack": false, "canGoForward": false])
        XCTAssertEqual(b.tree.find { $0.kind == "input" }?.text("value"), "/Home/Documents/My site/index.html")
        // Picked from inside the Browser, typed as a path, and edited.
        g.h.answer(7); b.tap("ellipsis.circle"); b.tap("Documents"); b.tap("My site"); b.tap("index.html"); XCTAssertEqual(b.depth, 1)
        XCTAssertTrue(g.h.has("device web.load"))
        g.h.answer(8); b.tap("ellipsis.circle"); wait("Files opens the editor") { self.g.h.front?.appID == "grid.files" }; XCTAssertEqual(f.tree.text("title"), "index.html")
        // A window opened by a page takes over the page iOS already made, and closes by itself.
        g.h.present(b.p)
        let web = try XCTUnwrap(b.tree.find { $0.kind == "web" })
        b.p.send(web.handlers["onOpen"]!, ["https://login.example.com/", "window-1"])
        XCTAssertEqual(b.tree.find { $0.kind == "web" }?.text("id"), "window-1")
        b.change("web", ["url": "https://login.example.com/", "title": "", "closed": true, "loading": false])
        XCTAssertNotEqual(b.tree.find { $0.kind == "web" }?.text("id"), "window-1")
        g.h.answer(1); b.p.send(b.tree.find { $0.kind == "web" }!.handlers["onDownload"]!, [["path": "/Home/Downloads/a.zip"]]); b.p.settle(); XCTAssertTrue(g.h.has("popup Downloaded a.zip"))
        // Other apps cannot use the disk as a website.
        XCTAssertTrue(try g.app("use web, ui\ntry { web.view(\"grid://files/Home/Documents/My%20site/index.html\") } catch e { print(e.message) }", ["web.view"]).last!.contains("Only the Browser"))
    }
    func testNavigationBar() throws {
        let n = kernel("nav"), h = kernel("home")
        func labels() -> [String] { n.p.settle(); var o: [String] = []; _ = n.tree.find { if let l = $0.text("label") { o.append(l) }; return false }; return o }
        XCTAssertEqual(labels(), ["Back", "Home", "Open apps"])
        try g.k.settings.set("navigation.order", "recents", protected: true); XCTAssertEqual(labels(), ["Open apps", "Home", "Back"])
        let s = try open("grid.settings"); s.tap("Appearance"); XCTAssertEqual(s.depth, 2)
        n.tap("Back"); XCTAssertEqual(s.depth, 1)
        n.tap("Back"); XCTAssertNil(g.h.front)
        _ = try open("grid.clock"); n.tap("Home"); XCTAssertNil(g.h.front)
        n.tap("Open apps"); XCTAssertTrue(g.h.has("switcher"))
        XCTAssertFalse(h.tree.kind == "failure")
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
            // The others ask first, and are refused here.
            if n < 3 { wait("\(t) opens") { g.h.front?.name == t } } else { wait("\(t) asks") { g.h.lastReview?.title == t } }
            g.h.present(i.p); i.back()
        }
        XCTAssertNotNil(g.k.manifest("me.blankapp"))
        g.h.allow = { _ in [] }
        i.tap("Blank app"); i.tap("main.mlx"); i.change("code", "let x = \n")
        wait("problem shown") { i.has("Line ") }
        g.h.answer(2); i.back(); XCTAssertEqual(i.depth, 3); g.h.answer(1); i.back(); XCTAssertEqual(i.depth, 2)
        i.back()
        i.tap("hello.mlx"); i.change("code", "print(\"from ide\")"); i.tap("Run"); wait("output") { i.has("from ide") }
    }
}
extension AppTests {
    private func openIDE() throws -> Screen {
        try g.k.settings.set("developer.enabled", true, protected: true)
        return try open("grid.ide")
    }
    func testBuildFromProject() throws {
        let i = try openIDE()
        g.h.answer(0, "Zen"); i.tap("New"); i.tap("main.mlx")
        i.change("code", "use http, ui\nlet r = http\nui.run(view() { ui.screen(\"Zen\") { ui.text(\"hi\") } })")
        // Permissions are added, the package is built and installing it asks as usual.
        g.h.answer(true, 0, true); g.h.allow = { Set($0.items.map(\.capability)) }
        i.tap("hammer.fill")
        wait("installed") { self.g.h.front?.name == "Zen" }
        XCTAssertEqual(g.k.manifest("me.zen")?.permissions, [.http])
        XCTAssertEqual(try AppPackage(try g.k.fs.read("/Home/Downloads/me.zen-1.0.0.mgapp")).undeclared, [])
        // A mistake stops the build and names the place.
        g.h.present(i.p); i.change("code", "use ui\nlet x ="); i.tap("hammer.fill")
        XCTAssertTrue(g.h.lastPopup!.message.contains("main.mlx, line 2"), g.h.lastPopup!.message)
        wait("problem shown") { i.has("Copy for AI") || i.tree.find { $0.text("label") == "Copy for AI" } != nil }; i.tap("Copy for AI"); XCTAssertTrue(g.h.has("device clipboard.set"))
    }
    func testBuildFromSingleFile() throws {
        try g.k.fs.write("/Home/Scripts/lib.mlx", "fn greet() => \"hey\"")
        try g.k.fs.write("/Home/Scripts/tool.mlx", "use ui\nimport \"lib.mlx\" as lib\nui.run(view() { ui.screen(\"T\") { ui.text(lib.greet()) } })")
        let i = try openIDE()
        i.tap("tool.mlx"); g.h.answer("Tool", 0, true); i.tap("hammer.fill")
        wait("installed") { self.g.h.front?.name == "Tool" }
        XCTAssertTrue(Screen(p: g.h.front!, h: g.h).has("hey"))
    }
    func testPasteAICode() throws {
        let i = try openIDE()
        g.h.deviceReplies["clipboard.set"] = { a in XCTAssertTrue(a["text"]!.string!.contains("Mellorix")); return .null }
        g.h.answer(0); i.tap("Copy AI prompt")
        g.h.deviceReplies["clipboard.get"] = { _ in "Sure! Here it is:\n```mellorix\nuse ui\n\nui.run(view() {\n    ui.screen(\"Dice\") { ui.text(\"6\") }\n})\n```\nEnjoy." }
        var asked: PopupRequest?
        g.h.onPopup = { r in if r.kind == .prompt { asked = r }; return "Dice" }
        i.tap("Paste AI code")
        XCTAssertTrue(g.h.has("popup It works"))
        XCTAssertEqual(try g.k.fs.readText("/Home/Projects/Dice/main.mlx"), "use ui\n\nui.run(view() {\n    ui.screen(\"Dice\") { ui.text(\"6\") }\n})\n")
        XCTAssertEqual(i.depth, 3)
        // A management profile is checked and saved for Settings instead.
        g.h.deviceReplies["clipboard.get"] = { _ in "```json\n{\"organization\": \"Hill School\", \"allowInstall\": false}\n```" }
        i.back(); i.back(); i.tap("Paste AI code")
        XCTAssertTrue(g.k.fs.exists("/Home/Documents/hill-school-profile.json")); XCTAssertTrue(g.h.lastPopup!.message.contains("Prevents installing apps"))
        g.h.deviceReplies["clipboard.get"] = { _ in "{\"organization\": \"A\", \"settings\": {\"lock.auto\": 61}}" }
        g.h.onPopup = nil; i.tap("Paste AI code"); XCTAssertTrue(g.h.lastPopup!.message.contains("Changed 'lock.auto' from 61 to \"60\""), g.h.lastPopup!.message)
        // Mistakes are repaired on the way in, and crashes can be sent back to the model.
        g.h.deviceReplies["clipboard.get"] = { _ in "const n = null\nui.run(view() { ui.screen('Bad') { ui.button('Go', fn() { popups.alert(n.x) }) } })" }
        g.h.onPopup = { r in r.kind == .prompt ? "Bad" : r.kind == .confirm ? true : .null }
        i.tap("Paste AI code")
        XCTAssertNil(i.tree.find { $0.text("label") == "Copy for AI" }); XCTAssertTrue(g.h.has("popup It opens, but something goes wrong")); XCTAssertTrue(g.h.lastPopup!.message.contains("Cannot read 'x' of null")); XCTAssertTrue(g.h.lastPopup!.message.contains("Put right"))
        i.back(); g.h.allow = { Set($0.items.map(\.capability)) }; i.tap("Install and open")
        wait("opens") { self.g.h.front?.name == "Bad" }
        Screen(p: g.h.front!, h: g.h).tap("Go")
        g.h.present(i.p); XCTAssertTrue(i.has("Cannot read 'x' of null"))
        g.h.deviceReplies["clipboard.set"] = { a in XCTAssertTrue(a["text"]!.string!.contains("Cannot read")); return .null }
        i.tap("Copy for AI"); i.tap("Hide"); XCTAssertFalse(i.has("Cannot read"))
        try g.k.settings.set("developer.logLevel", "quiet", protected: true)
        g.expectErrors = true
    }

    /// Everything the AI prompt teaches must be true: its programs run, and every function it names exists.
    func testAIPromptIsCorrect() throws {
        let prompt = try String(contentsOfFile: repo + "/SystemApps/ide/ai-prompt.txt", encoding: .utf8)
        let programs = prompt.components(separatedBy: "```").enumerated().filter { $0.offset % 2 == 1 }.map { $0.element }.filter { $0.hasPrefix("mellorix\n") }.map { String($0.dropFirst(9)) }
        // The profile part: its example is valid, and every name it lists is real.
        for block in prompt.components(separatedBy: "```") where block.hasPrefix("json\n") { _ = try MDM.validate(String(block.dropFirst(5))) }
        let part = prompt.components(separatedBy: "KEYS (only")[1].components(separatedBy: "EXAMPLE:")[0]
        let names = part.components(separatedBy: "\"").enumerated().filter { $0.offset % 2 == 1 }.map(\.element)
        for n in names where n.contains(".") && !n.hasPrefix("grid.") && !n.hasPrefix("mellors.") { XCTAssertTrue(SettingsStore.byKey[n] != nil || Capability(rawValue: n) != nil, n) }
        for n in names where n.hasPrefix("grid.") { XCTAssertNotNil(g.k.manifest(n), n) }
        XCTAssertGreaterThan(programs.count, 3)
        XCTAssertEqual(prompt.components(separatedBy: "===== PROFILES =====").count, 2)
        // Every example starts with the line the rules demand.
        let first = prompt.components(separatedBy: "always exactly this one, whatever the program does: `")[1].components(separatedBy: "`")[0]
        for p in programs { XCTAssertTrue(p.hasPrefix(first + "\n")); XCTAssertFalse(p.contains("//") && !p.contains("https://")); XCTAssertEqual(Repair.fix(p).changes, []) }
        g.h.deviceReplies["mic.level"] = { _ in 0 }
        for (n, code) in programs.enumerated() {
            let p = try XCTUnwrap(try g.k.runScript(name: "example \(n)", source: code, folder: "/Home/Scripts", onExit: { if let e = $0 { XCTFail("example \(n): \(e)") } }))
            wait("example \(n)") { p.isFinished || self.g.h.frame(p) != nil }
            if let f = g.h.frame(p) {
                XCTAssertNotEqual(f.tree.kind, "failure", f.tree.text("text") ?? "")
                // Press everything once.
                _ = f.tree.find { if let h = $0.handlers["onTap"] { p.send(h) }; return false }
                p.settle()
            }
            XCTAssertFalse(p.output.contains { $0.contains("⚠️") }, "example \(n): \(p.output)")
            p.kill()
        }
        let calls = try NSRegularExpression(pattern: "\\b(\\w+)\\.(\\w+)\\(")
        for m in calls.matches(in: prompt, range: NSRange(prompt.startIndex..., in: prompt)) {
            let api = String(prompt[Range(m.range(at: 1), in: prompt)!]), f = String(prompt[Range(m.range(at: 2), in: prompt)!])
            if APIRegistry.names.contains(api) || APIRegistry.coreNames.contains(api) { XCTAssertNotNil(APIRegistry.lookup(api, f), "\(api).\(f)") }
        }
    }
}
private extension Bool { func check(_ line: UInt) { XCTAssertTrue(self, "the app is stuck", line: line) } }
