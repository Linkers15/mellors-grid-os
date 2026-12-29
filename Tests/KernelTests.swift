import XCTest
@testable import mlx

/// A booted system in a temporary folder.
final class Grid {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("grid-" + UUID().uuidString)
    let k: GridKernel, h: HeadlessHost
    var expectErrors = false
    init(boot: Bool = true) throws {
        k = try GridKernel(at: dir)
        h = HeadlessHost(k)
        try k.settings.set("lock.enabled", false, protected: true)
        if boot { try k.boot(try sourceImage(repo)) }
    }
    deinit { k.shutDown(); Thread.sleep(forTimeInterval: 0.02); try? FileManager.default.removeItem(at: dir) }

    func pkg(_ id: String, _ code: String, _ perms: [String] = [], version: String = "1.0", author: String = "Me") -> Data {
        Archive.pack([("manifest.json", Data(JSON.obj(["id": .str(id), "name": "T", "version": .str(version), "author": .str(author), "permissions": JSON(perms)]).encoded().utf8)), ("main.mlx", Data(code.utf8))])
    }
    /// Installs and runs an app, returning what it printed.
    func app(_ code: String, _ perms: [String] = [], id: String = "test.app") throws -> [String] {
        _ = try k.install(pkg(id, code, perms), expectedHash: nil, from: "test", trusted: true, confirm: false)
        guard let p = try k.launchNow(id) else { return ["refused"] }
        p.settle()
        let o = p.output
        p.kill()
        return o
    }
    func script(_ code: String) throws -> (out: [String], error: MLXError?) {
        let s = DispatchSemaphore(value: 0)
        var e: MLXError?
        guard let p = try k.runScript(name: "s.mlx", source: code, folder: "/Home/Scripts", onExit: { e = $0; s.signal() }) else { return (["refused"], nil) }
        XCTAssertEqual(s.wait(timeout: .now() + 10), .success)
        return (p.output, e)
    }
}
let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().path

final class FileSystemTests: XCTestCase {
    func testSurvivesReopenAndTornWrites() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        var fs: GridFS? = try GridFS(at: dir)
        try fs!.write("/a/b/c.txt", "one")
        try fs!.write("/a/b/c.txt", "two!")
        try fs!.write("/a/gone", "x")
        try fs!.remove("/a/gone")
        try fs!.move("/a/b", "/d")
        try fs!.copy("/d", "/e")
        XCTAssertEqual(fs!.used, 8)
        fs = nil
        // A crash in the middle of a log entry.
        let t = dir.appendingPathComponent("table.jsonl"), f = try FileHandle(forWritingTo: t)
        _ = try f.seekToEnd(); try f.write(contentsOf: Data("{\"op\":\"put\",\"id\":99".utf8)); try f.close()
        fs = try GridFS(at: dir)
        XCTAssertEqual(try fs!.readText("/d/c.txt"), "two!")
        XCTAssertEqual(try fs!.readText("/e/c.txt"), "two!")
        XCTAssertFalse(fs!.exists("/a/gone")); XCTAssertFalse(fs!.exists("/a/b"))
        try fs!.write("/after", "ok")
        fs = try GridFS(at: dir)
        XCTAssertEqual(try fs!.readText("/after"), "ok")
        XCTAssertEqual(fs!.used, 10)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path + "/blobs").count, 3)
        XCTAssertThrowsError(try fs!.move("/d", "/d/x"))
        fs!.quota = 12
        XCTAssertThrowsError(try fs!.write("/big", "too much"))
        XCTAssertEqual(GridFS.normalize("../../x/./y/../z", base: "/q"), "/x/z")
        XCTAssertEqual(fs!.freeName("/d", "c.txt"), "/d/c 2.txt")
    }
    func testCompactsLongLogs() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let fs = try GridFS(at: dir)
        for i in 0..<300 { try fs.write("/f", "\(i)") }
        let again = try GridFS(at: dir)
        XCTAssertEqual(try again.readText("/f"), "299")
        XCTAssertLessThan(try String(contentsOf: dir.appendingPathComponent("table.jsonl"), encoding: .utf8).split(separator: "\n").count, 5)
    }
}

final class PackageTests: XCTestCase {
    func testReadsCompressedZips() throws {
        // Made by Python's zipfile with DEFLATE: hello.txt holds "hello " 200 times.
        let z = Data(base64Encoded: "UEsDBBQAAAAIAAAAIVwNcxEYEAAAALAEAAAJAAAAaGVsbG8udHh0y0jNyclXyBglRxZJAFBLAQIUAxQAAAAIAAAAIVwNcxEYEAAAALAEAAAJAAAAAAAAAAAAAACAAQAAAABoZWxsby50eHRQSwUGAAAAAAEAAQA3AAAANwAAAAAA")
        if let z, let f = try? Archive.unpack(z) { XCTAssertEqual(f[0].1.count, 1200) }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        let out = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".zip")
        p.arguments = ["python3", "-c", "import zipfile,sys;z=zipfile.ZipFile(sys.argv[1],'w',zipfile.ZIP_DEFLATED);z.writestr('a/b.txt','hello '*5000+''.join(str(i*7919%1000) for i in range(20000)));z.writestr('s','x')", out.path]
        try p.run(); p.waitUntilExit()
        try XCTSkipIf(p.terminationStatus != 0, "python3 is not installed")
        let f = try Archive.unpack(try Data(contentsOf: out))
        XCTAssertEqual(f.map(\.0), ["a/b.txt", "s"])
        XCTAssertEqual(String(decoding: f[0].1, as: UTF8.self), String(repeating: "hello ", count: 5000) + (0..<20000).map { "\($0 * 7919 % 1000)" }.joined())
    }
    func testDamageNeverCrashes() throws {
        let good = Archive.pack([("a.txt", Data("hello".utf8)), ("b/c", Data(count: 300))])
        XCTAssertEqual(try Archive.unpack(good).count, 2)
        for i in 0..<good.count { for v in [UInt8(0), 0xFF, 0x7F] { var d = good; d[i] = v; _ = try? Archive.unpack(d) } }
        for n in 0..<good.count { _ = try? Archive.unpack(good.prefix(n)) }
        var r = SystemRandomNumberGenerator()
        for _ in 0..<20000 { _ = try? Inflate.run((0..<40).map { _ in UInt8.random(in: 0...255, using: &r) }, limit: 5000) }
        XCTAssertThrowsError(try Archive.unpack(Archive.pack([("../evil", Data())])))
        XCTAssertThrowsError(try Archive.unpack(Archive.pack([("/evil", Data())])))
    }
    func testInstallRules() throws {
        let g = try Grid()
        XCTAssertThrowsError(try g.k.install(g.pkg("grid.settings", "print(1)"), expectedHash: nil, from: "t", trusted: true, confirm: false)) { XCTAssertTrue("\($0)".contains("reserved")) }
        XCTAssertThrowsError(try g.k.install(g.pkg("a.b", "print(1)"), expectedHash: String(repeating: "0", count: 64), from: "t", trusted: true, confirm: false)) { XCTAssertTrue("\($0)".contains("does not match")) }
        XCTAssertThrowsError(try g.k.install(g.pkg("a.b", "print("), expectedHash: nil, from: "t", trusted: true, confirm: false))
        // Declining the popup installs nothing.
        g.h.answer(false)
        XCTAssertNil(try g.k.install(g.pkg("a.b", "use http\nhttp.get(\"x\")"), expectedHash: nil, from: "t", trusted: false))
        XCTAssertTrue(g.h.lastPopup!.message.contains("without saying so"))
        XCTAssertNil(g.k.manifest("a.b"))
        g.h.answer(true)
        XCTAssertNotNil(try g.k.install(g.pkg("a.b", "print(1)"), expectedHash: nil, from: "t", trusted: false))
        XCTAssertThrowsError(try g.k.install(g.pkg("a.b", "print(1)", author: "Eve"), expectedHash: nil, from: "t", trusted: false)) { XCTAssertTrue("\($0)".contains("different")) }
        try g.k.uninstall("a.b")
        XCTAssertFalse(g.k.fs.exists("/Apps/a.b"))
        XCTAssertThrowsError(try g.k.uninstall("grid.settings"))
        try g.k.settings.set("security.unknownSources", false, protected: true)
        XCTAssertThrowsError(try g.k.install(g.pkg("a.b", "print(1)"), expectedHash: nil, from: "t", trusted: false))
    }
}

final class SecurityTests: XCTestCase {
    func testUserAppLimits() throws {
        let g = try Grid()
        func run(_ use: String, _ call: String, _ perms: [String] = []) throws -> String { try g.app("use \(use)\ntry { print(\(call)) } catch e { print(e.kind) }", perms).joined() }
        XCTAssertEqual(try run("mdm", "mdm.unenroll()", ["mdm.manage"]), "PermissionError")
        XCTAssertEqual(try run("system", "system.unlock(\"\")", ["system.kernel"]), "PermissionError")
        XCTAssertEqual(try run("installer", "installer.uninstall(\"x\")", ["installer.manage"]), "PermissionError")
        XCTAssertEqual(try run("fs", "fs.list(\"/Home\").length"), "PermissionError", "undeclared")
        XCTAssertEqual(try run("settings", "settings.get(\"appearance.theme\")"), "dark")
        // Declared and allowed.
        try g.k.uninstall("test.app")
        XCTAssertEqual(try run("fs", "fs.exists(\"/Home/Documents\")", ["fs.read"]), "true")
        // Declared, but the user says no.
        try g.k.uninstall("test.app")
        g.h.allow = { _ in [] }
        XCTAssertEqual(try run("fs", "fs.exists(\"/Home/Documents\")", ["fs.read"]), "PermissionError")
        // The user closes the warning: nothing runs.
        try g.k.uninstall("test.app")
        g.h.allow = { _ in nil }
        XCTAssertEqual(try run("fs", "1", ["fs.read"]), "refused")
    }
    func testAskedOnceAndPrivacySwitches() throws {
        let g = try Grid()
        var asked = 0
        g.h.allow = { r in asked += 1; return Set(r.items.map(\.capability)) }
        let code = "use contacts\ntry { contacts.list(); print(\"ok\") } catch e { print(e.message) }"
        g.h.deviceReplies["contacts.list"] = { _ in [] }
        XCTAssertEqual(try g.app(code, ["contacts.read"]), ["ok"])
        XCTAssertEqual(try g.app(code, ["contacts.read"]), ["ok"])
        XCTAssertEqual(asked, 1)
        XCTAssertEqual(g.k.auditLog().first?["capability"], "contacts.read")
        try g.k.settings.set("privacy.contacts", false, protected: true)
        XCTAssertTrue(try g.app(code, ["contacts.read"])[0].contains("turned off"))
        try g.k.settings.set("privacy.contacts", true, protected: true)
        try g.k.setPermission("test.app", "contacts.read", false)
        XCTAssertTrue(try g.app(code, ["contacts.read"])[0].contains("did not allow"))
    }
    func testFileWalls() throws {
        let g = try Grid()
        try g.k.fs.write("/Data/other.app/secret", "s")
        try g.k.fs.write("/Home/Photos/p.jpg", "p")
        try g.k.fs.write("/Home/Documents/d.txt", "doc")
        let all = ["fs.read", "fs.write"]
        func t(_ c: String) throws -> String { try g.app("use fs, files, ui\ntry { print(\(c)) } catch e { print(e.kind) }", all).joined() }
        for bad in ["fs.read(\"/Data/other.app/secret\")", "fs.read(\"/Home/../Data/other.app/secret\")", "fs.list(\"/Data\")", "fs.read(\"/System/Config/settings.json\")", "fs.list(\"/System\")",
                    "fs.write(\"/System/x\", 1)", "fs.write(\"/Apps/x\", 1)", "fs.copy(\"/Data\", \"/tmp/x\")", "fs.copy(\"/\", \"/tmp/x\")", "fs.copy(\"/Home\", \"/tmp/x\")", "fs.remove(\"/Home\")", "fs.move(\"/Data/other.app\", \"/Home/x\")",
                    "fs.read(\"/Home/Photos/p.jpg\")", "fs.copy(\"/Home/Photos\", \"/tmp/x\")", "ui.image(\"/Data/other.app/secret\")", "ui.image(\"https://x.com/leak\")"] {
            XCTAssertEqual(try t(bad), "PermissionError", bad)
        }
        XCTAssertEqual(try t("fs.read(\"Documents/d.txt\")"), "doc")
        XCTAssertEqual(try t("files.read(\"../other.app/secret\")"), "FileError")
        XCTAssertEqual(try g.app("use files\nfiles.write(\"../../a.txt\", \"hi\")\nprint(files.list().map(fn(f) => f.path), files.read(\"/a.txt\"), files.path(\"a.txt\"))"), ["[\"/a.txt\"] hi /Data/test.app/a.txt"])
        XCTAssertTrue(g.k.fs.exists("/Data/test.app/a.txt"))
    }
    func testDirectScripts() throws {
        let g = try Grid()
        XCTAssertEqual(try g.script("print(1)").out, ["1"])
        XCTAssertNotNil(g.h.lastReview, "scripts always warn")
        // Hiding an API behind a variable still reports all of it.
        _ = try g.script("use http, fs\nlet h = http\nlet f = fs\nprint(1)")
        XCTAssertEqual(Set(g.h.lastReview!.items.map(\.capability)), [.http, .fsRead, .fsWrite])
        XCTAssertEqual(g.h.lastReview!.notes.count, 2)
        let r = try g.script("use mdm\nmdm.unenroll()")
        XCTAssertEqual(r.error?.kind, "PermissionError")
        XCTAssertTrue(g.h.lastReview!.notes[0].contains("never"))
        g.h.allow = { _ in [] }
        XCTAssertEqual(try g.script("use http\nhttp.get(\"https://x.y\")").error?.kind, "PermissionError")
        // Imports are scanned too, and cannot leave their folder.
        try g.k.fs.write("/Home/Scripts/lib.mlx", "use contacts\nfn go() => contacts.list()\nlet v = 5")
        XCTAssertEqual(try g.script("import \"lib.mlx\" as lib\nprint(lib.v)").out, ["5"])
        XCTAssertEqual(g.h.lastReview!.items.map(\.capability), [.contactsRead])
        XCTAssertNotNil(try g.script("import \"../../System/Kernel/home.mlx\" as h").error)
        try g.k.settings.set("security.scripts", false, protected: true)
        XCTAssertThrowsError(try g.script("print(1)"))
    }
    func testProtectedSettings() throws {
        let g = try Grid()
        let p = ["settings.write"]
        XCTAssertEqual(try g.app("use settings\nsettings.set(\"appearance.theme\", \"light\")\nprint(settings.get(\"appearance.theme\"))", p), ["light"])
        for bad in ["\"security.scripts\", true", "\"developer.enabled\", true", "\"network.blocklist\", \"\"", "\"home.columns\", 99", "\"appearance.theme\", \"pink\"", "\"nope\", 1"] {
            XCTAssertTrue(try g.app("use settings\ntry { settings.set(\(bad)); print(\"set\") } catch e { print(e.kind) }", p)[0].hasSuffix("Error"), bad)
        }
    }
    func testNetworkRules() throws {
        let g = try Grid(boot: false), s = g.k.settings
        func why(_ u: String) -> String? { HTTP.blockedReason(URL(string: u)!, s) }
        XCTAssertNil(why("https://example.com")); XCTAssertNotNil(why("http://example.com")); XCTAssertNotNil(why("file:///etc/passwd"))
        try s.set("network.blocklist", "bad.com, x.org", protected: true)
        XCTAssertNotNil(why("https://a.bad.com/q")); XCTAssertNil(why("https://notbad.com"))
        try s.set("network.enabled", false, protected: true)
        XCTAssertNotNil(why("https://example.com"))
    }
    func testManagement() throws {
        let g = try Grid()
        let profile = #"{"organization":"Acme","settings":{"home.columns":5},"blockedCapabilities":["camera.capture"],"allowedApps":["ok.app"],"allowScripts":false,"requirePasscode":true,"removalCode":"99"}"#
        try g.k.mdm.enroll(profile)
        XCTAssertEqual(g.k.settings["home.columns"], 5)
        XCTAssertThrowsError(try g.k.settings.set("home.columns", 4, protected: true))
        XCTAssertThrowsError(try g.k.install(g.pkg("no.app", "print(1)"), expectedHash: nil, from: "", trusted: true, confirm: false))
        XCTAssertThrowsError(try g.script("print(1)"))
        XCTAssertTrue(g.k.mustSetPasscode)
        XCTAssertEqual(try g.app("use camera\ntry { camera.take() } catch e { print(e.kind) }", ["camera.capture"], id: "ok.app"), ["PolicyError"])
        XCTAssertThrowsError(try g.k.mdm.unenroll("1"))
        try g.k.mdm.unenroll("99")
        XCTAssertEqual(g.k.settings["home.columns"], 4)
        XCTAssertThrowsError(try g.k.mdm.enroll(#"{"organization":"A","settings":{"home.columns":50}}"#))
        let fixed = MDM.repair(#"{"organization":"A","home.columns":"5","settings":{"allowInstall":false,"lock.auto":60,},}"#)
        XCTAssertEqual(try MDM.validate(fixed.text), ["organization": "A", "allowInstall": false, "settings": ["home.columns": 5, "lock.auto": "60"]]); XCTAssertEqual(fixed.changes.count, 5)
        XCTAssertEqual(MDM.repair(profile).text, profile)
        for bad in [#"{"organization":"A","blockCamera":true}"#, #"{"organization":"A","allowInstall":"no"}"#, #"{"organization":"A","blockedApps":"x"}"#] { XCTAssertThrowsError(try MDM.validate(bad), bad) }
        XCTAssertThrowsError(try MDM.validate(#"{"organization":"A","blockedApp":[]}"#)) { XCTAssertTrue("\($0)".contains("Did you mean 'blockedApps'")) }
    }
    func testPasscode() throws {
        let g = try Grid()
        try g.k.setPasscode(old: "", new: "1234")
        XCTAssertFalse(try g.k.fs.readText("/System/Config/secure.json").contains("1234"))
        g.k.lockScreen()
        XCTAssertTrue(g.k.locked)
        XCTAssertFalse(try g.k.unlock("0000")); XCTAssertTrue(try g.k.unlock("1234")); XCTAssertFalse(g.k.locked)
        XCTAssertThrowsError(try g.k.setPasscode(old: "1", new: ""))
        for _ in 0..<4 { XCTAssertFalse(try g.k.unlock("0000")) }
        XCTAssertGreaterThan(g.k.lockoutSeconds, 50)
        XCTAssertFalse(try g.k.unlock("1234"), "locked out")
    }
    func testNotifications() throws {
        let g = try Grid()
        _ = try g.app("use notifications\nnotifications.post(\"Hi\")\nnotifications.schedule(\"Later\", \"\", \(GridFS.now() + 3_600_000), id: \"a\", repeats: \"daily\")", ["notifications.post"])
        XCTAssertTrue(g.h.has("banner Hi")); XCTAssertTrue(g.h.has("native Later"))
        let at = g.k.scheduledList(nil)[0].time
        g.k.fireScheduled(at + 10)
        XCTAssertTrue(g.h.has("banner Later"))
        XCTAssertGreaterThan(g.k.scheduledList(nil)[0].time, at + 80_000_000)
        try g.k.uninstall("test.app")
        XCTAssertTrue(g.k.scheduledList(nil).isEmpty)
    }
    func testDocsMatchTheCode() throws {
        XCTAssertTrue(try String(contentsOfFile: repo + "/docs/ACCESS.md", encoding: .utf8).contains(Capability.matrixMarkdown()), "run: swift run mlx docs .")
        XCTAssertTrue(try String(contentsOfFile: repo + "/docs/API.md", encoding: .utf8).contains(APIRegistry.markdown()), "run: swift run mlx docs .")
        XCTAssertEqual(APIRegistry.order.count, 20)
        for (api, _) in APIRegistry.order { for e in APIRegistry.table[api]!.values { XCTAssertEqual(e.fn.capability?.api == api || e.fn.capability == .systemInfo || (["installer", "apps"].contains(api)), true, e.fn.name) } }
    }
}
