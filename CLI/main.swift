import Foundation

func fail(_ m: String) -> Never {
    FileHandle.standardError.write(Data((m + "\n").utf8))
    exit(1)
}

func readFolder(_ dir: String) throws -> [(String, Data)] {
    guard let e = FileManager.default.enumerator(atPath: dir) else { fail("Cannot open \(dir)") }
    return try e.compactMap { $0 as? String }.sorted().compactMap { p in
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: dir + "/" + p, isDirectory: &isDir), !isDir.boolValue, !GridFS.name(p).hasPrefix(".") else { return nil }
        return (p, try Data(contentsOf: URL(fileURLWithPath: dir + "/" + p)))
    }
}

func subfolders(_ dir: String) throws -> [String] {
    try FileManager.default.contentsOfDirectory(atPath: dir).sorted().map { dir + "/" + $0 }.filter { FileManager.default.fileExists(atPath: $0 + "/manifest.json") }
}

func pack(_ dir: String, _ runner: Runner) throws -> (AppPackage, Data) {
    let data = Archive.pack(try readFolder(dir)), p = try AppPackage(data)
    if let c = p.undeclared.first { fail("\(dir): the code uses \(c.title); add \"\(c.rawValue)\" to permissions in manifest.json") }
    return (p, data)
}

/// Loads preinstalled apps and kernel programs straight from their source folders.
func sourceImage(_ root: String) throws -> SystemImage {
    SystemImage(apps: try subfolders(root + "/SystemApps").map { try pack($0, .system).0 },
                kernel: Dictionary(uniqueKeysWithValues: try readFolder(root + "/Kernel").map { ($0.0, String(decoding: $0.1, as: UTF8.self)) }),
                manager: try String(contentsOfFile: root + "/Manager/manager.mlx", encoding: .utf8))
}

let args = Array(CommandLine.arguments.dropFirst())
let usage = """
mlx — the Mellorix command line tool

  mlx run <file.mlx>             Run a program (asks about sensitive access)
  mlx check <file.mlx>…          Check code without running it
  mlx fix <file.mlx>…            Fix common mistakes, such as words from other languages
  mlx test <file.mlx>…           Open programs without a screen and press everything
  mlx profile <file.json>…       Check device management profiles
  mlx pack <folder> <out.mgapp>  Build an app package
  mlx image <repo> <out>         Pack preinstalled apps and the kernel for the iOS app
  mlx store <repo>               Pack Store/Sources and write Store/index.json
  mlx docs <repo>                Write the API reference and access table
"""

do {
    switch args.first {
    case "check" where args.count > 1:
        for f in args.dropFirst() {
            _ = try Parser.parse(String(contentsOfFile: f, encoding: .utf8), file: f)
            print("\(f): OK")
        }
    case "fix" where args.count > 1:
        for f in args.dropFirst() {
            let r = Repair.fix(Repair.extract(try String(contentsOfFile: f, encoding: .utf8)), file: f)
            try r.source.write(toFile: f, atomically: true, encoding: .utf8)
            print("\(f): " + (r.changes.isEmpty ? "nothing to fix" : r.changes.joined(separator: "; ")) + (r.error.map { "\n  still wrong: \($0)" } ?? ""))
        }
    case "profile" where args.count > 1:
        var bad = false
        for f in args.dropFirst() {
            do {
                let r = MDM.repair(Repair.extract(try String(contentsOfFile: f, encoding: .utf8)))
                print("\(f): OK\n  " + (r.changes.map { "Fixed: " + $0 } + MDM.summary(try MDM.validate(r.text))).joined(separator: "\n  "))
            } catch { print("\(f): \(error)"); bad = true }
        }
        if bad { exit(1) }
    case "test" where args.count > 1:
        var bad = false
        for f in args.dropFirst() {
            let problems = try ProgramTest.run(String(contentsOfFile: f, encoding: .utf8), name: GridFS.name(f))
            print("\(f): \(problems.isEmpty ? "OK" : problems.joined(separator: "\n  "))")
            if !problems.isEmpty { bad = true }
        }
        if bad { exit(1) }
    case "pack" where args.count == 3:
        let (p, d) = try pack(args[1], .user)
        try d.write(to: URL(fileURLWithPath: args[2]))
        print("\(p.manifest.name) \(p.manifest.version)  \(p.hash)")
    case "image" where args.count == 3:
        let out = URL(fileURLWithPath: args[2])
        try? FileManager.default.removeItem(at: out)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        for dir in try subfolders(args[1] + "/SystemApps") {
            let (p, d) = try pack(dir, .system)
            try d.write(to: out.appendingPathComponent(p.manifest.id + ".mgapp"))
            print("\(p.manifest.id) \(p.manifest.version)")
        }
        for (n, d) in try readFolder(args[1] + "/Kernel") {
            _ = try Parser.parse(String(decoding: d, as: UTF8.self), file: n)
            try d.write(to: out.appendingPathComponent(n))
            print("kernel \(n)")
        }
        let manager = try String(contentsOfFile: args[1] + "/Manager/manager.mlx", encoding: .utf8)
        _ = try Parser.parse(manager, file: "manager.mlx")
        try manager.write(to: out.appendingPathComponent("manager.mlx"), atomically: true, encoding: .utf8)
    case "store" where args.count == 2:
        let root = args[1] + "/Store"
        try? FileManager.default.removeItem(atPath: root + "/apps")
        try FileManager.default.createDirectory(atPath: root + "/apps", withIntermediateDirectories: true)
        var list: [JSON] = []
        for dir in try subfolders(root + "/Sources") {
            let (p, d) = try pack(dir, .user), path = "apps/\(p.manifest.id)-\(p.manifest.version).mgapp"
            try d.write(to: URL(fileURLWithPath: root + "/" + path))
            var o = p.manifest.json.object!
            let extra = try JSON.parse(String(contentsOfFile: dir + "/manifest.json", encoding: .utf8))
            o["path"] = .str(path); o["sha256"] = .str(p.hash); o["size"] = JSON(d.count)
            o["category"] = extra["category"].string.map { .str($0) } ?? "Other"
            o["description"] = extra["description"].string.map { .str($0) } ?? .str(p.manifest.summary)
            list.append(.obj(o))
            print("\(p.manifest.id) \(p.manifest.version)")
        }
        try (JSON.obj(["format": 1, "apps": .arr(list)]).encoded(pretty: true) + "\n").write(toFile: root + "/index.json", atomically: true, encoding: .utf8)
    case "docs" where args.count == 2:
        let note = "<!-- Generated by `mlx docs`. Do not edit. -->\n"
        try (note + "# Mellorix API reference\n" + APIRegistry.markdown()).write(toFile: args[1] + "/docs/API.md", atomically: true, encoding: .utf8)
        let path = args[1] + "/docs/ACCESS.md", start = "<!-- table -->\n", end = "<!-- /table -->"
        let old = try String(contentsOfFile: path, encoding: .utf8)
        guard let a = old.range(of: start), let z = old.range(of: end) else { fail("docs/ACCESS.md has lost its table markers") }
        try old.replacingCharacters(in: a.upperBound..<z.lowerBound, with: Capability.matrixMarkdown()).write(toFile: path, atomically: true, encoding: .utf8)
    case "run" where args.count > 1:
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("mlx-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let k = try GridKernel(at: dir), host = HeadlessHost(k)
        host.allow = { r in
            for n in r.notes { print("! " + n) }
            var ok: Set<Capability> = []
            for i in r.items { print("Allow \(i.capability.title)? \(i.capability.warning) [y/N] ", terminator: ""); if readLine()?.lowercased() == "y" { ok.insert(i.capability) } }
            return ok
        }
        host.onPopup = { r in
            print("\(r.title)\(r.message.isEmpty ? "" : "\n" + r.message)")
            switch r.kind {
            case .alert: return true
            case .confirm: print("[y/N] ", terminator: ""); return .bool(readLine()?.lowercased() == "y")
            case .prompt: print("> ", terminator: ""); return readLine().map { .str($0) } ?? .null
            case .choose:
                for (i, o) in r.options.enumerated() { print("  \(i + 1). \(o)") }
                return readLine().flatMap { Int($0) }.flatMap { $0 > 0 && $0 <= r.options.count ? JSON($0 - 1) : nil } ?? .null
            }
        }
        let done = DispatchSemaphore(value: 0)
        var failure: MLXError?
        let source = try String(contentsOfFile: args[1], encoding: .utf8)
        let p = try k.runScript(name: GridFS.name(args[1]), source: source, folder: "/Home/Scripts", args: JSON(Array(args.dropFirst(2))), onOutput: { print($0) }, onExit: { failure = $0; done.signal() })
        if p != nil { done.wait() }
        if let failure { fail("\(failure)") }
    default: print(usage)
    }
} catch { fail("\(error)") }
