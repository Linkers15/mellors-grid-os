import XCTest
@testable import mlx

/// What AI models write, and what has to come out of it.
final class RepairTests: XCTestCase {
    func fixed(_ code: String, line: UInt = #line) -> Repair.Result {
        let r = Repair.fix(Repair.extract(code))
        XCTAssertNil(r.error, "\(r.error.map { "\($0)" } ?? "")\n\(r.source)", line: line)
        XCTAssertNoThrow(try Parser.parse(r.source, file: "t"), line: line)
        return r
    }
    let show = "\nui.run(view() { ui.screen(\"A\") { ui.text(\"${n}\") } })\n"

    func testCommentsOfEveryLanguage() throws {
        for c in ["# note", "-- note", "/* note", "<!-- note -->", "<!-- two\nlines -->", "/* two\nlines */", "// it's fine", "# it's \"half", "*/", "..."] {
            XCTAssertEqual(try ProgramTest.run(fixed("use ui\nvar n = 1\n\(c)\nn += 1\(show)").source, name: "c"), [], c)
        }
        XCTAssertEqual(try ProgramTest.run(fixed("use ui\nvar n = 1 # one\nui.run(view() {\n ui.screen(\"A\") {\n  {/* a note */}\n  ui.text(\"#5 is no comment // here\", color: #FF8800)\n }\n})").source, name: "c"), [])
        XCTAssertTrue(fixed("use ui\nvar n = \"#1\"\(show)").source.contains("\"#1\""))
        // # is a comment in the language itself too.
        XCTAssertNoThrow(try Parser.parse("# note\nlet a = 1 # one\n", file: "t")); XCTAssertThrowsError(try Parser.parse("f(#FF8800)", file: "t"))
    }
    func testNamesThatWereNeverDeclared() throws {
        // Working out a first value from how the name is used.
        for (use, value) in [("n.push(1)", "[]"), ("n += 1", "0"), ("n = \"a\"", "\"a\""), ("print(n.trim())", "\"\""), ("if n { print(1) }", "false"), ("for x in n { print(x) }", "[]")] {
            XCTAssertTrue(fixed("use ui\nfn go() { \(use) }\nui.run(view() { ui.button(\"Go\", go) })").source.contains("var n = \(value)\n"), use)
        }
        // Declared in one function, used in another.
        let r = fixed("use ui\nfn go() {\n    var total = 5\n    total += 1\n}\nui.run(view() {\n    ui.button(\"Go\", go)\n    ui.text(\"${total}\")\n})")
        XCTAssertTrue(r.source.contains("var total = 5\n")); XCTAssertEqual(try ProgramTest.run(r.source, name: "t"), [])
        XCTAssertEqual(fixed("let a = str(5) as text\nprint(a)").source, "let a = str(5)\nprint(a)\n")
        XCTAssertTrue(fixed("ui.run(view() { ui.button(\"Go\", fn() { alert(\"Hi\") }) })").source.contains("popups.alert(\"Hi\")"))
        let missing = fixed("use ui\nui.run(view() { ui.button(\"Go\", fn() { launchRocket() }) })")
        XCTAssertTrue(missing.changes.contains { $0.contains("never wrote it") }); XCTAssertEqual(try ProgramTest.run(missing.source, name: "t"), [])
        XCTAssertTrue(fixed("use ui\nui.run(view() { ui.text(\"a\", color: red) })").source.contains("color: \"red\""))
        // Leaving an API out of the use line is no mistake any more.
        XCTAssertNoThrow(try Parser.parse("popups.alert(\"a\")", file: "t"))
        XCTAssertEqual(APIRegistry.capabilities(try Parser.parse("http.get(\"https://a.b\")", file: "t").usage, certain: true), [.http], "what it reaches is still known")
    }
    func testThinkingAloudIsNotCode() {
        for a in ["<|channel>thought\n1. **Plan**\n    * use a list ```x```\n<channel|>```mellorix\nprint(1)\n```\nDone.", "<think>hm</think>\n```\nprint(1)\n```"] { XCTAssertEqual(Repair.extract(a), "print(1)\n") }
    }
    func testButtonsKnowWhatTheyAreFor() throws {
        let r = fixed("""
        use ui
        var items = ["a", "b", "c"]
        fn remove(index) { items.removeAt(index) }
        fn mark(item) { print("marked " + item) }
        view Row(entry, i) { ui.button("X", remove) }
        ui.run(view() {
            ui.screen("A") {
                for i, item in items {
                    ui.text(item)
                    ui.button("Delete", remove, symbol: "trash")
                    ui.button("Mark", mark)
                }
                Row("z", 0)
            }
        })
        """)
        XCTAssertTrue(r.source.contains("fn() { remove(i) }, symbol")); XCTAssertTrue(r.source.contains("fn() { mark(item) }")); XCTAssertTrue(r.source.contains("ui.button(\"X\", fn() { remove(i) })"))
    }
    func testTypedNumbersAreNumbers() throws {
        XCTAssertEqual(try ProgramTest.run("use ui\nvar t = 0\nvar i = \"12\"\nt += i\nt += \"\"\nlet l = [{n: \"3\"}, {n: 4}]\nif t != 12 || l.map(fn(x) => x.n).sum() != 7 || l.last().n != 4 || l.count != 2 { throw \"wrong \" + t }\nvar s = \"a\"\ns += 1\nif s != \"a1\" { throw s }\nui.run(view() { ui.text(\"a\") })", name: "n"), [])
        XCTAssertTrue(fixed("use ui\nvar x = 0\nfn ask() {\n    var t = ui.input(\"Miles\", placeholder: \"0\")\n    x += num(t, 0)\n}\nui.run(view() { ui.button(\"Ask\", ask) })").source.contains("var t = popups.prompt("))
    }
    func testSavedThingsAreLoaded() throws {
        let r = fixed("use ui, files\nvar log = []\nfn add() {\n    log.push(1)\n    files.write(\"log.json\", json.stringify(log))\n}\nui.run(view() { ui.button(\"Add\", add) })")
        XCTAssertTrue(r.source.contains("var log = files.exists(\"log.json\") ? json.parse(files.read(\"log.json\")) : []")); XCTAssertEqual(try ProgramTest.run(r.source, name: "s"), [])
    }
    func testScreensInPlainFunctions() throws {
        let r = fixed("use ui\nfn chart() {\n    ui.screen(\"Chores\") {\n        ui.text(\"Hi\")\n    }\n}\nui.run(view() {\n    chart()\n})")
        XCTAssertTrue(r.source.contains("view chart()")); XCTAssertEqual(try ProgramTest.run(r.source, name: "t"), [])
        // An input in a function that needs the answer, a screen a button should open, a name without (), and drawing on nothing.
        let ask = fixed("use ui\nvar list = []\nfn add() {\n    var title = \"\"\n    ui.input(title, fn(v) { title = v }, placeholder: \"Title\")\n    if title == \"\" { return }\n    list.push(title)\n}\nfn details() {\n    ui.screen(\"Details\") {\n        ui.text(\"d\")\n    }\n}\nview Rows {\n    ui.text(\"${list.length} rows\")\n}\nui.run(view() {\n    ui.screen(\"Main\") {\n        Rows\n        ui.button(\"Add\", add)\n        ui.button(\"Details\", details)\n    }\n})")
        XCTAssertTrue(ask.source.contains("popups.prompt(\"Title\")")); XCTAssertTrue(ask.source.contains("ui.push(view() {\n        ui.screen(\"Details\")")); XCTAssertTrue(ask.source.contains("Rows()"))
        let g = try Grid(); g.h.answer("Bread")
        let p = try XCTUnwrap(try g.k.runScript(name: "a", source: ask.source, folder: "/Home/Scripts")), scr = AppTests.Screen(p: p, h: g.h)
        scr.tap("Add"); XCTAssertTrue(scr.has("1 rows")); scr.tap("Details"); XCTAssertEqual(scr.depth, 2); scr.back(); XCTAssertEqual(scr.depth, 1); p.kill()
        let own = fixed("use ui\nvar l = [5, 6]\nfn cut(index) { l.remove(index) }\nfn scores() {\n    ui.push(view() {\n        ui.screen(\"Scores\") { ui.text(\"s\") }\n    })\n}\nui.run(view() {\n    ui.screen(\"Main\") {\n        ui.button(\"Go\", fn() {\n            scores()\n        })\n        scores()\n    }\n})")
        XCTAssertTrue(own.source.contains("l.removeAt(index)")); XCTAssertEqual(own.source.components(separatedBy: "ui.button(\"Scores\", scores)").count, 2); XCTAssertEqual(try ProgramTest.run(own.source, name: "own"), [])
        let shut = fixed("use ui\nvar n = 0\nfn go() {\n    for i in 0..3 {\n        if n < 5 {\n            n += i\n        })\n    }\n})\nui.run(view() {\n    ui.screen(\"A\") {\n        ui.button(\"Go\", fn() {\n            go()\n        }\n        ui.text(\"${n}\")\n    }\n})")
        XCTAssertEqual(shut.changes, ["Put right brackets that did not match"]); XCTAssertEqual(try ProgramTest.run(shut.source, name: "shut"), [])
        XCTAssertTrue(fixed("use ui\nlet l = [1, 2].map(fn(n) { str(n) })\nui.run(view() { ui.text(l.join(\",\")) })").source.contains("map(fn(n) => str(n))"))
        let loop = fixed("use ui, gfx\nvar s = 1\ngfx.loop(60, fn(dt) {\n    let t = s * 2\n    s += 1\n    gfx.clear(\"black\")\n    gfx.text(\"${t}\", 5, 5, \"white\")\n})\nui.run(view() {\n    ui.screen(\"A\") {\n        ui.text(\"b\")\n    }\n})")
        XCTAssertTrue(loop.source.contains("gfx.canvas(340")); XCTAssertEqual(try ProgramTest.run(loop.source, name: "loop"), [])
        XCTAssertEqual(try ProgramTest.run("use ui\nlet t = time.parse(\"18:30\", \"HH:mm\")\nif time.parts(t).hour != 18 || time.parts(t).day != time.parts(time.now()).day || time.parse(\"x\", \"HH:mm\") != null || time.parts(time.parse(\"2026-03-04\", \"yyyy-MM-dd\")).month != 3 { throw \"wrong\" }\nui.run(view() { ui.text(\"a\") })", name: "t"), [])
        let first = fixed("use ui, files\nvar best = json.parse(files.read(\"best.json\"))\nfn load() {\n    let d = files.read(\"d.txt\")\n    if d != null { best.push(d) }\n}\nload()\nui.run(view() { ui.text(\"${best.length}\") })")
        XCTAssertTrue(first.source.contains("var best = files.exists(\"best.json\") ? json.parse(files.read(\"best.json\")) : []")); XCTAssertEqual(try ProgramTest.run(first.source, name: "first"), [])
        let art = fixed("use ui, gfx\nvar x = 1\nfn paint() {\n    gfx.clear(\"black\")\n    gfx.circle(x, 5, 5, \"red\")\n}\ngfx.loop(30, fn(dt) {\n    x += dt\n    paint()\n})\nui.run(view() {\n    ui.screen(\"Art\") {\n        ui.text(\"a\")\n    }\n})")
        XCTAssertTrue(art.source.contains("gfx.canvas")); XCTAssertEqual(try ProgramTest.run(art.source, name: "art"), [])
        let two = fixed("use ui\nfn more() {\n    ui.run(view() {\n        ui.screen(\"More\") { ui.text(\"m\") }\n    })\n}\nui.run(view() {\n    ui.screen(\"Main\") { ui.button(\"More\", more) }\n})")
        XCTAssertTrue(two.source.contains("ui.push(view() {\n        ui.screen(\"More\")")); XCTAssertEqual(two.source.components(separatedBy: "ui.run(").count, 2)
        // Half a program is not passed off as a whole one.
        XCTAssertNotNil(Repair.fix("use ui\nvar n = 1\nfn go() {\n    n += 1\n    if (n > 5 {\n").error)
    }
    /// Takes real programs, breaks them the way models do, and expects a program that compiles every time.
    func testBrokenProgramsAlwaysCompile() throws {
        let prompt = try String(contentsOfFile: repo + "/SystemApps/ide/ai-prompt.txt", encoding: .utf8)
        let programs = prompt.components(separatedBy: "```").filter { $0.hasPrefix("mellorix\n") }.map { String($0.dropFirst(9)) }
        var seed: UInt64 = 42
        func pick(_ n: Int) -> Int { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Int((seed >> 33) % UInt64(max(1, n))) }
        let junk = ["# add the item", "/* unfinished", "-- note", "<!-- x -->", "// don't", "...", "console.log(\"x\")", "count++;", "const extra = 5;", "let unused;", "total = total + 1", "Here is the next part of the program:", "* a point", "if (count > 3) { count = 0 }", "}", "undefinedThing.push(1)", "resetEverything()", "'use strict';", "let x: number = 5", "@State var y = 3", "return"]
        var failed: [String] = []
        for round in 0..<400 {
            let source = programs[round % programs.count]
            var lines = source.components(separatedBy: "\n")
            for _ in 0...pick(2) {
                let at = pick(lines.count)
                switch pick(6) {
                case 0, 1, 2: lines.insert(junk[pick(junk.count)], at: at)
                case 3: if let v = lines.firstIndex(where: { $0.hasPrefix("var ") }) { lines.remove(at: v) }
                case 4: lines[at] = lines[at].replacingOccurrences(of: "\"", with: "'")
                default: lines[at] += [";", " # note", " // it's", " /* a */"][pick(4)]
                }
            }
            let r = Repair.fix(lines.joined(separator: "\n"))
            if let e = r.error { failed.append("\(e)\n" + lines.joined(separator: "\n")) } else { XCTAssertNoThrow(try Parser.parse(r.source, file: "t")) }
        }
        XCTAssertEqual(failed.count, 0, "\(failed.count) of 400. First: \(failed.first?.prefix(3000) ?? "")")
    }

    func testProfilesAlwaysComeOutUsable() throws {
        func fix(_ s: String, line: UInt = #line) -> (JSON, [String]) {
            let r = MDM.repair(Repair.extract(s))
            do { return (try MDM.validate(r.text), r.changes) } catch { XCTFail("\(error)\n\(r.text)", line: line); return (.null, []) }
        }
        let (a, _) = fix("""
        Here is your profile:
        ```json
        {
          // the school
          'organization': 'Hill School', # name
          "message": "See https://a.b/c // now",   /* a note */
          blockedCapabilities: ["camera", "microphone", "warp drive"]
          "settings": { "lock.auto": 90, "home.columns": "9", "theme": "Dark", "flux.capacitor": true, "network.blocklist": ["a.com", "b.com"], "web.javascript": "off", },
          "requirePasscode": True,
          "allow_install": "no",
          "removalCode": 2468,
          "url": "http://a.b",
        }
        ```
        """)
        XCTAssertEqual(a["organization"].string, "Hill School"); XCTAssertEqual(a["message"].string, "See https://a.b/c // now"); XCTAssertEqual(a["blockedCapabilities"].strings, ["camera.capture", "mic.record"])
        let s = a["settings"]
        XCTAssertEqual(s["lock.auto"].string, "60"); XCTAssertEqual(s["home.columns"].number, 6); XCTAssertEqual(s["appearance.theme"].string, "dark"); XCTAssertEqual(s["network.blocklist"].string, "a.com, b.com"); XCTAssertEqual(s["web.javascript"].bool, false)
        XCTAssertEqual(a["requirePasscode"].bool, true); XCTAssertEqual(a["allowInstall"].bool, false); XCTAssertEqual(a["removalCode"].string, "2468")
        let kiosk = fix(#"{"organization": "K", "allowedApps": ["grid.browser", "mellors.weather"], "blockedApps": ["grid.contacts"], "url": "https://example.com/rules"}"#).0
        XCTAssertEqual(kiosk["allowedApps"].strings, ["mellors.weather"]); XCTAssertFalse(kiosk["blockedApps"].strings.contains("grid.browser")); XCTAssertTrue(kiosk["blockedApps"].strings.contains("grid.camera")); XCTAssertEqual(kiosk["blockedCapabilities"].strings, ["contacts.read", "contacts.write"]); XCTAssertNil(kiosk["url"].string)
        XCTAssertEqual(fix(#"{"organization": "S", "blockedDomains": ["a.com", "b.com"]}"#).0["settings"]["network.blocklist"].string, "a.com, b.com")
        // Nothing disappears without a word.
        let c = MDM.repair(#"{"organization": "A", "flux": 1, "settings": {"warp.speed": 9}, "blockedCapabilities": ["warp drive"], "url": "http://x.y"}"#).changes
        for w in ["flux", "warp.speed", "warp drive", "url"] { XCTAssertTrue(c.contains { $0.hasPrefix("⚠️ Left out") && $0.contains(w) }, "\(w): \(c)") }
        XCTAssertEqual(MDM.repair("no profile here").text, "no profile here")
        // Cut off, wrapped, and broken at random.
        XCTAssertEqual(fix(#"{"profile": {"organization": "B", "allowInstall": false}}"#).0["allowInstall"].bool, false)
        XCTAssertEqual(fix(#"{"organization": "C", "settings": {"lock.auto": "60""#).0["settings"]["lock.auto"].string, "60")
        let good = #"{"organization": "Hill \"School\"", "message": "It's 5 // ok", "blockedCapabilities": ["camera.capture", "mic.record"], "settings": {"lock.auto": "60", "home.columns": 4, "web.private": true}, "allowInstall": false}"#
        var seed: UInt64 = 7
        func pick(_ n: Int) -> Int { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Int((seed >> 33) % UInt64(n)) }
        for _ in 0..<2000 {
            var t = Array(good)
            for _ in 0...pick(3) { let i = 1 + pick(t.count - 1); if pick(2) == 0 { t.remove(at: i) } else { t.insert(contentsOf: ["\n// it's \"x\"\n", "\n# note\n", "/* a */", ",", "'", "}", "\n", "["][pick(8)], at: i) } }
            let text = String(t), r = MDM.repair(text)
            XCTAssertNoThrow(try MDM.validate(r.text), text)
        }
    }

    /// The programs and words the model file is made from.
    func testTheLibraryIsRight() throws {
        let dir = repo + "/scripts/ai-examples", words = try XCTUnwrap(try JSON.parse(String(contentsOfFile: dir + ".json", encoding: .utf8)).object)
        XCTAssertEqual(Set(words.keys), Set(try FileManager.default.contentsOfDirectory(atPath: dir).map { String($0.dropLast(4)) }))
        for n in words.keys.sorted() {
            let code = try String(contentsOfFile: "\(dir)/\(n).mlx", encoding: .utf8)
            XCTAssertTrue(code.hasPrefix("use ui, popups, system, files, http, gfx, notifications\n"), n)
            XCTAssertEqual(Repair.fix(code).changes, [], n); XCTAssertEqual(try ProgramTest.run(code, name: n, limit: 4), [], n)
        }
        // Every key a hint gives is real. Placeholders stand for what the person said.
        for h in try JSON.parse(String(contentsOfFile: repo + "/scripts/ai-profile-hints.json", encoding: .utf8)).array ?? [] {
            let text = try XCTUnwrap(h.array?.last?.string)
            for m in text.components(separatedBy: "\"").enumerated().filter({ $0.offset % 2 == 1 }).map(\.element) where m.contains(".") && !m.contains(" ") && Double(m) == nil {
                XCTAssertTrue(SettingsStore.byKey[m] != nil || Capability(rawValue: m) != nil || m.hasPrefix("grid."), "\(m) in: \(text)")
            }
        }
        // The games really work.
        let g = try Grid()
        func run(_ n: String) throws -> AppTests.Screen { .init(p: try XCTUnwrap(try g.k.runScript(name: n, source: String(contentsOfFile: "\(dir)/\(n).mlx", encoding: .utf8), folder: "/Home/Scripts")), h: g.h) }
        let four = try run("board")
        for c in [0, 1, 0, 1, 0, 1, 0] { four.p.send(four.tree.find { $0.key == "0-\(c)" }!.handlers["onTap"]!); four.p.settle() }
        XCTAssertTrue(four.has("red wins!")); four.p.kill()
        let morse = try run("translate"); morse.change("editor", "SOS me"); XCTAssertTrue(morse.has("... --- ... / -- .")); morse.p.kill()
    }
}
