import XCTest
@testable import mlx

final class AppBuilderTests: XCTestCase {
    static let folder = repo + "/Store/Sources/appbuilder"

    /// Generates programs with App Builder's own writer.
    func programs(_ count: Int) throws -> [String] {
        let g = try Grid()
        for f in ["catalog.mlx", "writer.mlx"] { try g.k.fs.write("/Home/Scripts/" + f, try String(contentsOfFile: Self.folder + "/" + f, encoding: .utf8)) }
        let maker = try String(contentsOfFile: repo + "/Tests/Fuzz/random.mlx", encoding: .utf8)
        let p = try XCTUnwrap(try g.k.runScript(name: "fuzz.mlx", source: maker + "\nfor n in 0..\(count) { let q = makeOne(); try { let r = w.write(q); print(json.stringify({code: r.code, left: r.left, own: w.ownCode(q).length, permissions: w.permissions(r.code)})) } catch e { print(json.stringify({failed: str(e), project: json.stringify(q)})) } }", folder: "/Home/Scripts", onExit: { if let e = $0 { XCTFail("\(e)") } }))
        for _ in 0..<6000 where !p.isFinished { Thread.sleep(forTimeInterval: 0.02) }
        XCTAssertTrue(p.isFinished, "the writer hangs")
        XCTAssertEqual(p.output.count, count)
        return p.output.map { l in
            let j = try! JSON.parse(l)
            if let e = j["failed"].string { try? j["project"].string!.write(toFile: "/tmp/failed-project.json", atomically: true, encoding: .utf8); XCTFail("the writer failed: \(e)"); return "" }
            for c in j["permissions"].strings { XCTAssertNotNil(Capability(rawValue: c)) }
            // An action may wait for a minute. Two seconds here, so the tests also reach the end of endless waiting.
            return j["code"].string!.replacingOccurrences(of: "waited > 60", with: "waited > 2").replacingOccurrences(of: "num(seconds, 0), 0, 60)", with: "num(seconds, 0), 0, 1)")
        }
    }
    /// FUZZ_DUMP=folder writes programs out, to be tried one at a time with `mlx test`.
    func testDump() throws {
        guard let dir = ProcessInfo.processInfo.environment["FUZZ_DUMP"] else { throw XCTSkip("only on request") }
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        for (i, c) in try programs(45).enumerated() { try c.write(toFile: "\(dir)/\(i).mlx", atomically: true, encoding: .utf8) }
    }
    func testRandomProjectsAlwaysCompileAndRun() throws {
        let all = try programs(Int(ProcessInfo.processInfo.environment["FUZZ"] ?? "") ?? 60)
        for (i, code) in all.enumerated() {
            do { _ = try Parser.parse(code, file: "p\(i)") } catch { try? code.write(toFile: "/tmp/bad.mlx", atomically: true, encoding: .utf8); XCTFail("\(error)\n\(code.prefix(6000))"); return }
        }
        // Compiling is not enough: open each one and press everything.
        let lock = NSLock()
        var bad: [String] = []
        DispatchQueue.concurrentPerform(iterations: all.count) { i in
            let r = (try? ProgramTest.run(all[i], name: "p\(i)", patience: 30)) ?? ["did not run"]
            // Random blocks can add up to a blank screen; that is not an error.
            let real = r.filter { !$0.contains("screen is empty") }
            if !real.isEmpty { lock.lock(); bad.append(real.joined(separator: " | ") + "\n" + all[i]); lock.unlock() }
        }
        if let b = bad.first { try? bad.joined(separator: "\n=====\n").write(toFile: "/tmp/bad.mlx", atomically: true, encoding: .utf8); XCTFail("\(bad.count) of \(all.count): \(b.prefix(400))") }
    }

    /// Each block as the only one in a project, so nothing it needs can come from another block by luck.
    func testEveryBlockAlone() throws {
        let g = try Grid()
        for f in ["catalog.mlx", "writer.mlx"] { try g.k.fs.write("/Home/Scripts/" + f, try String(contentsOfFile: Self.folder + "/" + f, encoding: .utf8)) }
        let p = try XCTUnwrap(try g.k.runScript(name: "alone.mlx", source: #"""
        import "catalog.mlx" as c
        import "writer.mlx" as w
        var n = 0
        fn attempt(what, fill) {
            for keep in [false, true] {
                let p = c.newProject("One")
                let v = c.newVariable("thing", "number")
                v.keep = keep
                p.vars.push(v)
                p.actions.push({id: "act", name: "Act", params: [], steps: []})
                p.pieces.push({id: "piece", name: "Piece", params: [], parts: []})
                fill(p, v)
                n += 1
                let e = w.mistake(p)
                if e != null { print("${what}: ${e.message}") }
            }
        }
        fn ready(x, spec, p, v) {
            for f in spec[4] { if f[2] == "var" { x.f[f[0]] = v.id }; if f[2] == "screen" { x.f[f[0]] = p.screens[0].id }; if f[2] == "action" { x.f[f[0]] = {t: "run", id: "act", args: {}} }; if f[2] == "piece" { x.f[f[0]] = {id: "piece", args: {}} } }
            return x
        }
        fn tapped(p, step) { let b = c.newPart("button"); b.on.tap = [step]; p.screens[0].parts = [b] }
        fn setTo(p, v, x) { let s = c.newStep("set"); s.f.var = v.id; s.f.to = x; tapped(p, s) }
        for k, spec in c.steps {
            attempt("empty step " + k, fn(p, v) { tapped(p, c.newStep(k)) })
            attempt("step " + k, fn(p, v) {
                let s = ready(c.newStep(k), spec, p, v)
                for b in spec.slice(5) { s[b[0]] = [c.newStep("haptic"), c.newStep("toast")] }
                tapped(p, s)
            })
            attempt("step in an action " + k, fn(p, v) { p.actions[0].steps = [ready(c.newStep(k), spec, p, v)] })
        }
        for k, spec in c.drawSteps { attempt("drawing " + k, fn(p, v) { let q = c.newPart("canvas"); q.on.draw = [c.newDraw(k)]; p.screens[0].parts = [q] }) }
        for k, spec in c.parts {
            attempt("empty part " + k, fn(p, v) { p.screens[0].parts = [c.newPart(k)] })
            attempt("part " + k, fn(p, v) {
                let q = ready(c.newPart(k), spec, p, v)
                for e in q.on.keys() { q.on[e] = [c.newStep("haptic")] }
                if q.parts != null { q.parts = [c.newPart("text")] }
                p.screens[0].parts = [q]
            })
        }
        for s in c.styles { attempt("style " + s[0], fn(p, v) { let q = c.newPart("text"); q.style[s[0]] = s[2] == "value" ? c.start(s[3]) : s[3]; p.screens[0].parts = [q] }) }
        for k in c.tools.keys() {
            attempt("tool " + k, fn(p, v) { setTo(p, v, c.newTool(k)) })
            attempt("tool on a screen " + k, fn(p, v) { p.screens[0].title = c.newTool(k) })
        }
        for k in c.sums.keys() { attempt("sum " + k, fn(p, v) { setTo(p, v, c.sum(k, c.number(1), c.number(2))) }) }
        for k in c.checks.keys() { attempt("check " + k, fn(p, v) { setTo(p, v, c.check(k, c.number(1), c.number(2))) }) }
        for k, f in w.functions {
            attempt("function " + k, fn(p, v) { setTo(p, v, c.call(k)) })
            attempt("function with values " + k, fn(p, v) {
                let args = {}
                for q in f.params { args[q.name] = c.callbacks.has(q.name) ? {t: "do", id: random.id(), steps: [c.newStep("haptic")]} : c.text("x") }
                setTo(p, v, c.call(k, args))
            })
            attempt("function on a screen " + k, fn(p, v) { p.screens[0].title = c.call(k) })
        }
        for k in c.events.keys() { attempt("event " + k, fn(p, v) { p.events.push({id: "e", kind: k, value: c.number(1), steps: [c.newStep("haptic")]}) }) }
        print("tried ${n}")
        """#, folder: "/Home/Scripts", onExit: { if let e = $0 { XCTFail("\(e)") } }))
        for _ in 0..<6000 where !p.isFinished { Thread.sleep(forTimeInterval: 0.02) }
        XCTAssertEqual(p.output.dropLast(), []); XCTAssertTrue(p.output.last?.hasPrefix("tried ") == true)
        print(p.output.last ?? "")
    }
    /// Loops people really make by mistake. Each must end by itself, and the app must still answer afterwards.
    func testEndlessLoopsAlwaysEnd() throws {
        let bodies = ["": "", "popup": "c.newStep(\"alert\")", "redraw": "c.newStep(\"redraw\")", "wait": "c.newStep(\"wait\")", "bad address": "c.newStep(\"fetch\")"]
        for (name, body) in bodies {
            let code = try written("""
            let p = c.newProject("Loop")
            let v = c.newVariable("count", "number")
            p.vars.push(v)
            let forever = c.newStep("while")
            forever.f.test = c.yes(true)
            forever.body = [\(body)]
            let up = c.newStep("change")
            up.f.var = v.id
            let button = c.newPart("button")
            button.f.label = c.text("Loop")
            button.on.tap = [forever]
            let other = c.newPart("button")
            other.f.label = c.text("Up")
            other.on.tap = [up]
            let show = c.newPart("text")
            show.f.value = c.variable(v.id)
            p.screens[0].parts = [button, other, show]
            """).replacingOccurrences(of: "waited > 60", with: "waited > 2")
            let g = try Grid()
            g.h.onPopup = { _ in true }
            let p = try XCTUnwrap(try g.k.runScript(name: "loop.mlx", source: code, folder: "/Home/Scripts"))
            let s = AppTests.Screen(p: p, h: g.h)
            p.settle(); s.tap("Loop")
            XCTAssertTrue(p.settle(20), "\(name) never ends"); s.tap("Up")
            XCTAssertTrue(s.has("1"), "\(name): the app still works")
            p.kill()
        }
    }
    /// Searching a long list must not use up the room for showing it.
    func testLongListsAreShownWhole() throws {
        let code = try written("""
        let p = c.newProject("Long")
        let v = c.newVariable("things", "list")
        v.start = c.listOf((0..1500).map(fn(i) => c.number(i)))
        p.vars.push(v)
        let sorted = c.newTool("sorted")
        sorted.args[0] = c.variable(v.id)
        let each = c.newPart("each")
        each.f.list = sorted
        let line = c.newPart("text")
        line.f.value = c.local(each.id)
        each.parts = [line]
        p.screens[0].parts = [each]
        """)
        let g = try Grid()
        let p = try XCTUnwrap(try g.k.runScript(name: "long.mlx", source: code, folder: "/Home/Scripts")); p.settle(60)
        let s = AppTests.Screen(p: p, h: g.h)
        XCTAssertTrue(s.has("1499"), "\(p.output.suffix(3)) \(s.tree.kind) \(s.tree.text("text") ?? "") \(code.suffix(400))")
        // Drawing it again and again shows just as much.
        for _ in 0..<4 { p.post(.redraw); p.settle(60) }
        XCTAssertTrue(s.has("1499")); p.kill()
    }
    /// The code for a project that is put together by `making`, which leaves it in `p`.
    private func written(_ making: String) throws -> String {
        let g = try Grid()
        for f in ["catalog.mlx", "writer.mlx"] { try g.k.fs.write("/Home/Scripts/" + f, try String(contentsOfFile: Self.folder + "/" + f, encoding: .utf8)) }
        let p = try XCTUnwrap(try g.k.runScript(name: "make.mlx", source: "import \"catalog.mlx\" as c\nimport \"writer.mlx\" as w\n" + making + "\nprint(json.stringify(w.write(p)))", folder: "/Home/Scripts", onExit: { if let e = $0 { XCTFail("\(e)") } }))
        for _ in 0..<1000 where !p.isFinished { Thread.sleep(forTimeInterval: 0.02) }
        return try XCTUnwrap(try JSON.parse(try XCTUnwrap(p.output.last))["code"].string)
    }

    // MARK: The editor

    var g: Grid!
    private func start() throws -> AppTests.Screen {
        g = try Grid()
        for (d, id) in [("appbuilder", "mellors.appbuilder")] { _ = try g.k.install(try pack(repo + "/Store/Sources/" + d, .user).1, expectedHash: nil, from: "", trusted: true, confirm: false); _ = id }
        let p = try XCTUnwrap(try g.k.launchNow("mellors.appbuilder"))
        p.settle()
        return .init(p: p, h: g.h)
    }
    private func finish() {
        for e in g.k.logList() where e["level"].string == "error" { XCTFail("\(e["app"].string ?? ""): \(e["text"].string ?? "")") }
        g = nil
    }
    private func wait(_ what: String, line: UInt = #line, _ f: () -> Bool) { for _ in 0..<500 { if f() { return }; Thread.sleep(forTimeInterval: 0.02) }; XCTFail("timed out: \(what)", line: line) }

    func testBuildAnAppByHand() throws {
        let b = try start()
        // Empty app: a variable, a text that shows it, and a button that changes it.
        g.h.answer(0, "Lamp"); b.tap("New app"); XCTAssertTrue(b.has("Lamp"))
        g.h.answer("lit", 2); b.tap("Add variable"); XCTAssertTrue(b.has("Keep after closing")); b.change("toggle", true); b.back()
        b.tap("Lamp screen".isEmpty ? "" : "First"); b.tap("Add part"); b.tap("Text"); b.tap("Text"); b.tap("Tool"); b.tap("This or that"); b.back(); b.back()
        XCTAssertTrue(b.has("This or that"))
        b.tap("Add part"); b.tap("Button"); b.tap("When tapped"); b.tap("Add step"); b.tap("Switch yes and no"); g.h.answer(0); b.tap("Variable"); XCTAssertTrue(b.has("lit"))
        b.back(); b.back()
        // Point the text at the variable.
        b.tap("Text"); b.tap("Text"); b.tap("If"); b.tap("lit"); b.back(); b.tap("Then"); b.change("editor", "It is on"); b.back(); b.tap("Otherwise"); b.change("editor", "It is off"); b.back(); b.back(); b.back(); b.back()
        g.h.onPopup = { r in r.kind == .choose ? 0 : true }
        b.tap("Run"); wait("Lamp opens") { self.g.h.front?.name == "Lamp" }
        let a = AppTests.Screen(p: g.h.front!, h: g.h)
        XCTAssertTrue(a.has("It is off")); a.tap("Tap me"); XCTAssertTrue(a.has("It is on"))
        a.p.kill(); wait("closed") { a.p.isFinished }
        let again = AppTests.Screen(p: try XCTUnwrap(try g.k.launchNow(a.p.appID)), h: g.h); XCTAssertTrue(again.has("It is on"), "kept after closing")
        // Both kinds of file.
        g.h.present(b.p); g.h.onPopup = { _ in .null }
        b.tap("Make .mgapp file"); b.tap("Make .mlx file")
        XCTAssertEqual(try AppPackage(try g.k.fs.read("/Home/Downloads/Lamp.mgapp")).undeclared, [])
        XCTAssertEqual(try ProgramTest.run(try g.k.fs.readText("/Home/Scripts/Lamp.mlx"), name: "Lamp"), [])
        // A variable that is in use cannot be deleted, and Undo brings back the last version.
        b.tap("lit"); b.tap("Delete variable"); XCTAssertTrue(g.h.lastPopup!.title.contains("still used")); b.back()
        g.h.onPopup = { r in r.kind == .prompt ? "Torch" : true }; b.tap("Rename"); XCTAssertEqual(b.tree.text("title"), "Torch"); b.tap("Undo"); XCTAssertEqual(b.tree.text("title"), "Lamp")
        g.h.onPopup = nil
        finish()
    }
    func testEveryExampleWorks() throws {
        let b = try start()
        let names = ["Counter", "Shopping list", "Tip calculator", "Quiz", "Weather", "Catching game"]
        HTTP.testTransport = { r in .init(status: 200, headers: [:], body: Data(#"{"current":{"temperature_2m":21,"wind_speed_10m":9}}"#.utf8), url: r.url) }
        defer { HTTP.testTransport = nil }
        for (i, n) in names.enumerated() {
            g.h.answer(JSON(i + 1), .str(n)); b.tap(i == 0 ? "New app" : "New app"); XCTAssertEqual(b.tree.text("title"), n)
            g.h.onPopup = { r in r.kind == .choose ? 0 : true }
            b.tap("Run"); wait(n) { self.g.h.front?.name == n }
            let a = AppTests.Screen(p: g.h.front!, h: g.h)
            switch n {
            case "Counter": a.tap("One more"); a.tap("One more"); XCTAssertTrue(a.has("2")); a.tap("One less"); XCTAssertTrue(a.has("1"))
            case "Shopping list":
                a.change("input", "Milk"); a.submit(); XCTAssertTrue(a.has("1 things")); a.change("input", ""); a.tap("Add"); XCTAssertTrue(a.has("1 things"))
                a.tap("Milk"); XCTAssertTrue(a.has("Got it")); a.tap("Delete"); XCTAssertTrue(a.has("0 things"))
            case "Tip calculator": a.change("input", "100"); XCTAssertTrue(a.has("$115.00")); XCTAssertTrue(a.has("$57.50"))
            case "Quiz": a.tap("Jupiter"); a.tap("6"); a.tap("Tokyo"); XCTAssertTrue(a.has("You got 2 right")); a.tap("Play again"); XCTAssertTrue(a.has("largest"))
            case "Weather": wait("weather") { a.has("21°C") }
            default: a.tap("Play"); wait("game ends") { a.has("Play") || a.tree.find { $0.text("label") == "Play" } != nil }
            }
            a.p.kill(); g.h.onPopup = nil; g.h.present(b.p); b.back()
            wait("closed") { a.p.isFinished }
        }
        finish()
    }
    /// Opens every kind of step, part, tool and function in the editor, so none has a broken screen.
    func testEveryBlockCanBeEdited() throws {
        let b = try start()
        g.h.answer(0, "All"); b.tap("New app"); g.h.answer("Do it"); b.tap("Add action")
        g.h.onPopup = { r in r.kind == .choose ? .null : r.kind == .prompt ? "x" : true }
        func rows() -> [(String, Int)] { var o: [(String, Int)] = []; _ = b.tree.find { n in if n.kind == "item", let t = n.handlers["onTap"] { o.append((n.text("title") ?? "", t)) }; return false }; return o }
        b.tap("Add step"); let steps = rows().map(\.0); XCTAssertGreaterThan(steps.count, 45); b.back()
        for s in steps { b.tap("Add step"); b.tap(s); XCTAssertNotEqual(b.tree.kind, "failure", s) }
        b.back()
        b.tap("First"); b.tap("Add part"); let parts = rows().map(\.0); XCTAssertGreaterThan(parts.count, 30); b.back()
        for s in parts { b.tap("Add part"); b.tap(s); XCTAssertNotEqual(b.tree.kind, "failure", s); if b.depth > 3 { b.back() } }
        XCTAssertEqual(b.depth, 3)
        b.back(); g.h.onPopup = nil
        b.tap("Show the code"); let code = try XCTUnwrap(b.tree.find { $0.kind == "code" }?.text("value"))
        XCTAssertNoThrow(try Parser.parse(code, file: "all"))
        XCTAssertEqual(try ProgramTest.run(code, name: "all", patience: 20).filter { !$0.contains("empty") }, [])
        finish()
    }
}
