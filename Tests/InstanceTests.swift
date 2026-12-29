import XCTest
@testable import mlx

/// The VM Manager, driven by taps, and the instances it makes, started for real.
final class InstanceTests: XCTestCase {
    var dir: URL!, store: InstanceStore!, k: GridKernel!, h: HeadlessHost!, m: AppTests.Screen!
    static let image = try! sourceImage(repo)

    override func setUpWithError() throws {
        continueAfterFailure = false
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("vm-" + UUID().uuidString)
        try startManager()
    }
    override func tearDown() { k?.shutDown(); Thread.sleep(forTimeInterval: 0.05); try? FileManager.default.removeItem(at: dir) }
    func startManager() throws {
        store = try InstanceStore(at: dir, image: Self.image)
        k = try GridKernel(at: dir.appendingPathComponent("Manager")); k.hypervisor = store
        h = HeadlessHost(k)
        try k.bootManager(Self.image)
        let p = try XCTUnwrap(k.process(app: "grid.kernel.manager"))
        wait("manager") { self.h.frame(p) != nil }
        m = .init(p: p, h: h)
        noErrors()
    }
    func noErrors(line: UInt = #line) { for e in k.logList() where e["level"].string == "error" { XCTFail(e["text"].string ?? "", line: line) } }
    func wait(_ what: String, line: UInt = #line, _ f: () -> Bool) { for _ in 0..<1000 { if f() { return }; Thread.sleep(forTimeInterval: 0.01) }; XCTFail("timed out: \(what)", line: line) }

    /// Starts an instance the way the app does.
    func boot(_ id: String, safe: Bool = false) throws -> (GridKernel, HeadlessHost) {
        var host: HeadlessHost!
        let g = try store.prepare(id, safe: safe, host: h)
        try g.settings.set("lock.enabled", false, protected: true)
        host = HeadlessHost(g)
        try g.boot(Self.image)
        wait("Home Screen") { g.process(app: "grid.kernel.home").map { host.frame($0) != nil } ?? false }
        return (g, host)
    }
    func stop(_ g: GridKernel) { g.shutDown(); Thread.sleep(forTimeInterval: 0.1) }

    func testExistingDiskBecomesTheFirstInstance() throws {
        // A disk as version 1.1 left it.
        k.shutDown()
        try FileManager.default.removeItem(at: dir)
        do { let old = try GridFS(at: dir.appendingPathComponent("GridFS")); try old.write("/Home/Documents/mine.txt", "precious") }
        try startManager()
        XCTAssertEqual(store.all.map(\.id), ["main"]); XCTAssertTrue(m.has("Mellors Grid OS"))
        m.tap("Mellors Grid OS"); m.tap("Files"); m.tap("Home"); m.tap("Documents"); m.tap("mine.txt")
        XCTAssertEqual(m.tree.find { $0.kind == "editor" }?.text("value"), "precious")
        let (g, _) = try boot("main"); XCTAssertEqual(try g.fs.readText("/Home/Documents/mine.txt"), "precious"); stop(g)
        // A damaged list never hides a disk.
        try Data("{".utf8).write(to: dir.appendingPathComponent("instances.json"))
        XCTAssertEqual(try InstanceStore(at: dir, image: Self.image).all.map(\.folder), ["GridFS"])
    }

    func testCreateChangeAndDelete() throws {
        h.answer(0, "Work"); m.tap("New instance"); XCTAssertEqual(m.tree.text("title"), "Work")
        let id = store.all[1].id
        XCTAssertTrue(m.has("Default Grid OS"))
        m.change("picker", 512, near: "Memory"); m.change("picker", 4096, near: "Disk")
        XCTAssertEqual([store.all[1].memory, store.all[1].disk], [512, 4096])
        h.answer("Office"); m.tap("Name"); XCTAssertEqual(m.tree.text("title"), "Office")
        m.tap("Icon"); m.p.send(m.tree.find { $0.key == "hammer.fill" }!.handlers["onTap"]!); m.p.settle(); m.back(); XCTAssertEqual(store.all[1].symbol, "hammer.fill")
        m.tap("Settings"); m.tap("Home Screen"); m.change("slider", 5, near: "Columns"); m.back(); m.back()
        m.tap("Files"); m.tap("System"); m.tap("Config"); XCTAssertTrue(m.has("settings.json")); m.back(); m.back(); m.back()
        // It starts with those settings, a fresh default system, and the memory and disk it was given.
        let (g, gh) = try boot(id)
        XCTAssertEqual(g.settings.num("home.columns"), 5); XCTAssertEqual(g.settings.str("system.name"), "Work")
        XCTAssertEqual(g.limits.memory, 512); XCTAssertEqual(g.fs.quota, 4096 << 20)
        XCTAssertNotNil(g.manifest("grid.settings")); XCTAssertTrue(g.fs.exists("/Home/Documents/Welcome.txt"))
        try g.fs.write("/Home/Documents/a.txt", "from inside")
        // Nothing inside can reach the manager.
        let p = try XCTUnwrap(try g.launchNow("grid.settings")); p.settle(); XCTAssertThrowsError(try p.require(.instances, for: "instances.list"))
        XCTAssertNil(g.hypervisor); _ = gh
        stop(g)
        m.p.post(.redraw)
        h.answer("Copy"); m.tap("Duplicate"); XCTAssertEqual(store.all.count, 3)
        XCTAssertEqual(try store.look(store.all[2].id).fs.readText("/Home/Documents/a.txt"), "from inside")
        XCTAssertNotEqual(store.all[2].id, id)
        h.answer(true, "wrong name"); m.tap("Delete instance"); XCTAssertEqual(store.all.count, 3)
        h.answer(true, "Office"); m.tap("Delete instance"); XCTAssertEqual(store.all.count, 2); XCTAssertEqual(m.depth, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent("Instances/" + id).path))
        XCTAssertEqual(try InstanceStore(at: dir, image: Self.image).all.map(\.name), ["Mellors Grid OS", "Copy"])
        m.tap("Start Mellors Grid OS"); XCTAssertTrue(h.has("start main"))
        noErrors()
    }

    func testCustomSystem() throws {
        m.tap("Mellors Grid OS"); m.tap("System")
        // Change the Home Screen program.
        m.tap("Home Screen"); m.tap("home.mlx")
        let code = try XCTUnwrap(m.tree.find { $0.kind == "code" }?.text("value"))
        m.change("code", .str(code + "\nlet broken = (")); m.tap("Save"); XCTAssertTrue(h.has("popup Not saved")); XCTAssertFalse(CustomSystem(fs: try store.look("main").fs).isCustom)
        m.change("code", .str(code.replacingOccurrences(of: "\"EEEE, d MMMM\"", with: "\"'My own OS'\""))); m.tap("Save"); m.back()
        XCTAssertTrue(m.has("Changed by you")); m.back()
        // Change an app through the Files page, leave one out, and add one.
        do { let (g, _) = try boot("main"); stop(g) }
        while m.depth > 1 { m.back() }
        for row in ["Mellors Grid OS", "Files", "System", "Apps", "grid.notes", "main.mlx"] { m.tap(row) }
        let notes = try XCTUnwrap(m.tree.find { $0.kind == "code" }?.text("value"))
        m.change("code", .str(notes + "\nsystem.log(\"changed notes\")")); m.tap("Save"); XCTAssertTrue(h.has("toast VM Manager: Saved"))
        while m.depth > 1 { m.back() }
        m.tap("Mellors Grid OS"); m.tap("System"); XCTAssertTrue(m.has("Custom system"))
        m.tap("Camera"); m.tap("Leave out of this instance"); XCTAssertTrue(m.has("Left out")); m.back()
        let extra = Archive.pack([("manifest.json", Data(#"{"id": "my.tool", "name": "My Tool", "version": "1.0"}"#.utf8)), ("main.mlx", Data("use ui, fs, system\nprint(fs.list(\"/Data\").length >= 0, system.info().runner)\nui.run(view() { ui.text(\"tool\") })".utf8))])
        h.deviceReplies["files.import"] = { [k] _ in try k!.fs.write("/tmp/tool.mgapp", extra); return ["/tmp/tool.mgapp"] }
        h.answer(true); m.tap("Add a system app"); XCTAssertTrue(m.has("My Tool"))
        for (row, text) in [("Name", "Mellor Mini"), ("Version", "2.0"), ("Author", "Me")] { h.answer(.str(text)); m.tap(row) }
        XCTAssertTrue(m.has("Mellor Mini"))
        h.deviceReplies["files.export"] = { [k] a in XCTAssertTrue(k!.fs.exists(a["path"]!.string!)); return true }
        m.tap("Export"); noErrors()
        let file = try k.fs.read("/tmp/Mellor Mini.mgdistro")

        func check(_ id: String, line: UInt = #line) throws {
            let (g, gh) = try boot(id)
            let home = AppTests.Screen(p: try XCTUnwrap(g.process(app: "grid.kernel.home")), h: gh)
            XCTAssertTrue(home.has("My own OS"), line: line); XCTAssertFalse(home.has("Camera"), line: line); XCTAssertTrue(home.has("My Tool"), line: line)
            XCTAssertNil(g.manifest("grid.camera"), line: line); XCTAssertFalse(g.fs.exists("/System/Apps/grid.camera"), line: line)
            try g.launchNow("grid.notes")?.settle(); XCTAssertTrue(g.logList().contains { $0["text"].string == "changed notes" }, line: line)
            let t = try XCTUnwrap(try g.launchNow("my.tool")); t.settle(); XCTAssertEqual(t.output, ["true system"], line: line)
            // Apps from GridStore work the same on it.
            try g.install(Data(contentsOf: URL(fileURLWithPath: repo + "/Store/apps/mellors.sudoku-1.0.0.mgapp")), expectedHash: nil, from: "", trusted: true, confirm: false).map { XCTAssertNotNil(try g.launchNow($0.id)) }
            XCTAssertEqual(g.logList().filter { $0["level"].string == "error" }.count, 0, "\(g.logList().first { $0["level"].string == "error" } ?? .null)", line: line)
            stop(g)
        }
        try check("main")
        // Safe mode is the original once; the changes are still there afterwards.
        let (g, gh) = try boot("main", safe: true)
        XCTAssertFalse(AppTests.Screen(p: g.process(app: "grid.kernel.home")!, h: gh).has("My own OS")); XCTAssertNotNil(g.manifest("grid.camera")); stop(g)
        try check("main")
        // Somebody else uses the distribution for a new instance.
        h.deviceReplies["files.import"] = { [k] _ in try k!.fs.write("/tmp/x.mgdistro", file); return ["/tmp/x.mgdistro"] }
        while m.depth > 1 { m.back() }
        h.answer(1, true, "Second"); m.tap("New instance"); XCTAssertTrue(m.has("Mellor Mini"))
        try check(store.all[1].id)
        // And back to the original.
        m.tap("System"); h.answer(true); m.tap("Back to the default system"); XCTAssertTrue(m.has("Default Grid OS"))
        let (o, _) = try boot(store.all[1].id); XCTAssertNotNil(o.manifest("grid.camera")); XCTAssertNil(o.manifest("my.tool")); stop(o)
    }

    /// Whatever someone writes into the system, the instance stays usable.
    func testBrokenSystemProgramsRecover() throws {
        for (part, code) in [("home.mlx", "let x = null\nx.y()"), ("home.mlx", "print(1)"), ("nav.mlx", "throw \"no\""), ("lock.mlx", "print(2)"), ("boot.mlx", "null.x()")] {
            let fs = try store.look("main").fs
            try CustomSystem(fs: fs).reset(nil); try CustomSystem(fs: fs).change(part, part, Data(code.utf8), Self.image)
            let (g, gh) = try boot("main")
            for p in ["home", "nav", "lock", "panel"] { wait("\(p) after a broken \(part)") { g.process(app: "grid.kernel." + p).map { gh.frame($0) != nil } ?? false } }
            XCTAssertTrue(gh.has("The original is used"), part)
            Thread.sleep(forTimeInterval: 0.1)
            XCTAssertEqual(g.running().filter { $0.appID == "grid.kernel.home" }.count, 1)
            stop(g)
        }
        // Damage on the disk itself, past every check.
        let fs = try store.look("main").fs
        try fs.write("/System/Custom/kernel/home.mlx", "let ("); try fs.write("/System/Custom/apps/grid.files/manifest.json", "nonsense")
        let (g, gh) = try boot("main"); XCTAssertTrue(gh.has("could not be used")); XCTAssertNotNil(g.manifest("grid.files")); stop(g)
        XCTAssertThrowsError(try CustomSystem(fs: store.look("main").fs).remove("home.mlx", Self.image))
        XCTAssertThrowsError(try CustomSystem(fs: store.look("main").fs).change("grid.files", "manifest.json", Data(#"{"id": "grid.other", "name": "X", "version": "1"}"#.utf8), Self.image))
        XCTAssertThrowsError(try CustomSystem.inspect(Data("junk".utf8)))
    }

    /// A changed system program runs as part of the system, but the passcode and the custom system stay out of its reach.
    func testChangedProgramsCannotReachTheVault() throws {
        let extra = """

        use fs
        for act in [fn() => fs.read("/System/Config/secure.json"), fn() => fs.write("/System/Config/secure.json", "{}"), fn() => fs.remove("/System/Config/secure.json"), fn() => fs.move("/System/Config", "/tmp/c"), fn() => fs.remove("/System/Config"), fn() => fs.write("/System/Custom/kernel/home.mlx", ""), fn() => fs.remove("/System/Custom"), fn() => fs.move("/System", "/x"), fn() => fs.copy("/System/Config/secure.json", "/tmp/s"), fn() => fs.copy("/System/Config", "/tmp/s")] {
            try { act(); print("reached") } catch e { print("refused") }
        }
        """
        let home = try XCTUnwrap(Self.image.kernel["home.mlx"])
        let c = CustomSystem(fs: try store.look("main").fs); try c.change("home.mlx", "home.mlx", Data(home.replacingOccurrences(of: "use system, settings", with: "use fs, system, settings").appending(extra.replacingOccurrences(of: "use fs\n", with: "")).utf8), Self.image)
        let (g, _) = try boot("main"); try g.setPasscode(old: "", new: "4321")
        let p = try XCTUnwrap(g.process(app: "grid.kernel.home")); p.settle()
        XCTAssertEqual(p.output, Array(repeating: "refused", count: 10)); stop(g)
    }
    func testPasscodeAndManagementProtectTheDisk() throws {
        let (g, _) = try boot("main"); try g.setPasscode(old: "", new: "1234"); stop(g)
        m.p.post(.redraw); h.answer("0000"); m.tap("Mellors Grid OS"); m.back()
        k.shutDown(); try startManager()
        m.tap("Mellors Grid OS")
        for row in ["Files", "System", "Settings", "Duplicate"] { h.answer("0000"); m.tap(row); XCTAssertEqual(m.depth, 2, row); XCTAssertTrue(h.lastPopup!.title.contains("Wrong passcode")) }
        XCTAssertThrowsError(try store.enter("main")); XCTAssertEqual(store.all.count, 1)
        h.answer("1234"); m.tap("Files"); XCTAssertEqual(m.depth, 3); XCTAssertTrue(m.has("Home"))
        // The passcode itself cannot be read or replaced.
        m.tap("System"); m.tap("Config"); m.tap("secure.json"); XCTAssertTrue(m.has("Private"))
        // Starting asks again next time.
        let (g2, _) = try boot("main"); try g2.mdm.enroll(#"{"organization": "School", "removalCode": "x"}"#); stop(g2)
        XCTAssertThrowsError(try store.enter("main"))
        XCTAssertTrue(try store.unlock("main", "1234")); XCTAssertNoThrow(try store.enter("main")); XCTAssertThrowsError(try store.enter("main", change: true))
    }

    func testMemoryLimit() throws {
        try store.update("main", ["memory": 32])
        let (g, gh) = try boot("main")
        func install(_ id: String, _ code: String) throws { _ = try g.install(Archive.pack([("manifest.json", Data(#"{"id": "\#(id)", "name": "\#(id)", "version": "1"}"#.utf8)), ("main.mlx", Data(code.utf8))]), expectedHash: nil, from: "", trusted: true, confirm: false) }
        // The first app holds about 10 MB, then goes to the background.
        try install("a.one", "use ui\nvar data = (0..5000).map(fn(i) => \"x\".repeat(2000) + str(i))\nui.run(view() { ui.text(\"one\") })")
        try install("a.hog", "use ui\nvar data = []\nui.run(view() { ui.button(\"go\", fn() { while true { data.push(\"y\".repeat(1000) + str(data.length)) } }) })")
        let one = try XCTUnwrap(try g.launchNow("a.one")); one.settle(30)
        wait("it is counted") { one.requestMeasure(); one.post(.redraw); one.settle(); return one.memory > 9_000_000 }
        XCTAssertLessThan(one.memory, 14_000_000); g.checkMemory(); XCTAssertFalse(one.wasStopped)
        // An app that never stops growing: the one in the background goes first, then the app itself.
        let hog = try XCTUnwrap(try g.launchNow("a.hog")); hog.settle()
        AppTests.Screen(p: hog, h: gh).p.send(gh.frame(hog)!.tree.find { $0.kind == "button" }!.handlers["onTap"]!)
        wait("both are closed") { g.checkMemory(); Thread.sleep(forTimeInterval: 0.05); return one.isFinished && hog.isFinished }
        XCTAssertTrue(gh.has("a.one was closed to free memory")); XCTAssertTrue(gh.has("a.hog was closed because it needs more memory"))
        XCTAssertNotNil(g.process(app: "grid.kernel.home"))
        XCTAssertLessThan(g.memoryUsed, 32 << 20)
        // Everything that ships with Grid OS fits in the smallest instance.
        for id in Self.image.apps.map(\.manifest.id) { _ = try? g.launchNow(id)?.settle() }
        for p in g.running() { p.requestMeasure(); p.post(.redraw); p.settle() }
        XCTAssertLessThan(g.memoryUsed, 32 << 20)
        stop(g)
    }

    func testStartsByItself() throws {
        m.tap("Mellors Grid OS"); m.change("toggle", true); XCTAssertEqual(store.options["start"], "main")
        k.shutDown(); try startManager(); XCTAssertTrue(m.has("starts in")); m.tap("Stop"); XCTAssertFalse(m.has("starts in"))
        Thread.sleep(forTimeInterval: 1.2); XCTAssertFalse(h.has("start main"))
        k.shutDown(); try startManager(); wait("it starts") { self.h.has("start main") }
    }

    func testLocalPages() throws {
        let fs = try GridFS(at: dir.appendingPathComponent("web"))
        try fs.write("/Home/Documents/site/index.html", "<h1>é</h1>"); try fs.write("/Home/Documents/site/js/a b.js", "1"); try fs.write("/Home/Documents/secret.txt", "s"); try fs.write("/Data/x/y.txt", "d"); try fs.write("/Home/Documents/site/v.mp4", Data(0..<100))
        func get(_ path: String, from: String? = nil, _ range: String? = nil) -> LocalPages.Answer { LocalPages.answer(URL(string: LocalPages.url(path))!, page: from.map { URL(string: $0.hasPrefix("/") ? LocalPages.url($0) : $0)! }, range: range, fs: fs) }
        let main = "/Home/Documents/site/index.html"
        XCTAssertEqual(get(main).status, 200); XCTAssertEqual(get(main).headers["Content-Type"], "text/html; charset=utf-8"); XCTAssertTrue(String(decoding: get("/Home/Documents/site").body, as: UTF8.self).contains("site/'")); XCTAssertEqual(LocalPages.answer(URL(string: "grid://files/Home/Documents/site/")!, page: nil, range: nil, fs: fs).body, Data("<h1>é</h1>".utf8))
        XCTAssertEqual(get("/Home/Documents/site/js/a b.js", from: main).status, 200)
        // Out of reach for a page: above its folder, other places, and any file from the web.
        for (p, from) in [("/Home/Documents/secret.txt", main), ("/Home/Documents/site/../secret.txt", main), ("/Data/x/y.txt", main), (main, "https://evil.example/")] { XCTAssertEqual(get(p, from: from).status, 403, p) }
        XCTAssertEqual(LocalPages.answer(URL(string: "grid://files/Home/Documents/site/%2E%2E%2Fsecret.txt")!, page: URL(string: LocalPages.url(main))!, range: nil, fs: fs).status == 200, false)
        XCTAssertEqual(get("/Data/x/y.txt").status, 403); XCTAssertEqual(get("/Home/none.html").status, 404)
        let v = "/Home/Documents/site/v.mp4"
        XCTAssertEqual(Array(get(v, from: main, "bytes=10-19").body), Array(10..<20)); XCTAssertEqual(get(v, from: main, "bytes=10-19").headers["Content-Range"], "bytes 10-19/100")
        XCTAssertEqual(get(v, from: main, "bytes=90-").body.count, 10); XCTAssertEqual(Array(get(v, from: main, "bytes=-5").body), Array(95..<100)); XCTAssertEqual(get(v, from: main, "bytes=500-").status, 416)
    }
}
