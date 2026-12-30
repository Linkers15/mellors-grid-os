import Foundation

enum AppsAPI {
    static func register(_ b: inout APIRegistry.Builder) {
        let null = Value.null
        b.add("apps", "launch(id, args?)", .appsLaunch, "Opens an app, optionally passing it data.") { vm, a in
            let id = try a.str(0)
            guard vm.kernel.manifest(id) != nil else { throw MLXError("'\(id)' is not installed", kind: "AppError") }
            vm.kernel.launch(id, try a[1].json())
            return null
        }
        b.add("apps", "goHome()", .appsLaunch, "Shows the Home Screen.") { vm, _ in vm.kernel.host?.goHome(); return null }
        b.add("apps", "openWith(path)", .appsLaunch, "Opens a file in the app that handles its type. Returns false if there is none.") { vm, a in
            let p = try a.str(0), ext = GridFS.ext(p)
            let list = vm.kernel.appList()
            guard let id = list.first(where: { $0["opens"].strings.contains(ext) && $0["id"].string != vm.proc.appID })?["id"].string else { return .bool(false) }
            vm.kernel.launch(id, ["path": .str(p)])
            return .bool(true)
        }
        b.add("apps", "list()", .appsManage, "Installed apps with their manifests and sizes.") { vm, _ in Value(.arr(vm.kernel.appList())) }
        b.add("apps", "running()", .appsManage, "Running programs.") { vm, _ in
            Value(.arr(vm.kernel.running().map { ["pid": JSON($0.pid), "app": .str($0.appID), "name": .str($0.name), "runner": .str($0.runner.rawValue), "visible": .bool($0.visible), "started": .num($0.started), "memory": JSON($0.memory + GridKernel.perProgram)] }))
        }
        b.add("apps", "kill(pid)", .appsManage, "Force closes a program. Kernel programs cannot be closed.") { vm, a in
            guard let p = vm.kernel.process(try a.int(0)) else { return .bool(false) }
            guard p.runner != .kernel else { throw MLXError("Kernel programs cannot be closed", kind: "PermissionError") }
            p.kill()
            return .bool(true)
        }
        b.add("apps", "back()", .appsManage, "Does what the Back button does in the open app or on the Home Screen.") { vm, _ in vm.kernel.host?.goBack(); return null }
        b.add("apps", "switcher()", .appsManage, "Shows the app switcher.") { vm, _ in vm.kernel.host?.showSwitcher(); return null }

        func run(_ vm: VM, _ name: String, _ source: String, _ folder: String, _ args: JSON, _ out: Value, _ exit: Value) throws -> Value {
            let me = vm.proc
            let p = try vm.kernel.runScript(name: name, source: source, folder: folder, args: args,
                onOutput: { [weak me] s in if out.isCallable { me?.post(.callback(out, [.str(s)])) } },
                onExit: { [weak me] e in if exit.isCallable { me?.post(.callback(exit, [e.map { .str("\($0)") } ?? .null])) } else if let e { me?.kernel.host?.toast(e.message, from: name) } })
            return p.map { .num(Double($0.pid)) } ?? null
        }
        b.add("apps", "runFile(path, args?, onOutput?, onExit?)", .appsManage, "Runs a .mlx file as a direct program, after warning the user. Returns its process number, or null if they declined.") { vm, a in
            let p = try vm.kernel.authorize(vm.proc, try a.str(0), write: false)
            return try run(vm, GridFS.name(p), try vm.kernel.fs.readText(p), GridFS.parent(p), try a[1].json(), a[2], a[3])
        }
        b.add("apps", "runSource(source, name?, onOutput?, onExit?)", .appsManage, "Runs text as a direct program, after warning the user.") { vm, a in try run(vm, try a.optStr(1) ?? "untitled.mlx", try a.str(0), "/tmp", .null, a[2], a[3]) }
        b.add("apps", "check(source)", .systemInfo, "Checks Mellorix code without running it. Returns null, or `{message, line}`.") { _, a in
            do { _ = try Parser.parse(try a.str(0), file: "") } catch let e as MLXError { return Value(["message": .str(e.message), "line": JSON(e.line)]) }
            return null
        }
        b.add("apps", "repair(source)", .systemInfo, "Fixes common mistakes in Mellorix code, such as words from other languages. Returns `{source, changes, error}`.") { _, a in
            let r = Repair.fix(try a.str(0))
            return Value(["source": .str(r.source), "changes": JSON(r.changes), "error": r.error.map { ["message": .str($0.message), "line": JSON($0.line)] } ?? .null])
        }
        b.add("apps", "tryOut(source)", .appsManage, "Runs code out of sight for a few seconds, without internet or real files, and presses everything. Returns a list of what went wrong.") { _, a in
            Value(JSON(try ProgramTest.run(try a.str(0), name: "trial", limit: 5, patience: 4)))
        }
        b.add("apps", "extract(answer)", .systemInfo, "The code in an AI model's answer, without the talk around it.") { _, a in .str(Repair.extract(try a.str(0))) }
        b.add("apps", "uses(source)", .systemInfo, "The capabilities some code would need.") { _, a in
            Value(.arr(APIRegistry.capabilities(try Parser.parse(try a.str(0), file: "").usage, certain: false).map { ["capability": .str($0.rawValue), "title": .str($0.title), "user": .str($0.access(.user).rawValue), "script": .str($0.access(.script).rawValue)] }))
        }
        b.add("apps", "docs()", .systemInfo, "Every API function with its signature, for editors and help.") { _, _ in
            Value(.arr(APIRegistry.order.map(\.0).flatMap { api in APIRegistry.table[api]!.values.sorted { $0.signature < $1.signature }.map { ["name": .str($0.fn.name), "signature": .str("\(api).\($0.signature)"), "needs": .str($0.fn.capability?.rawValue ?? ""), "doc": .str($0.doc)] } }))
        }

        // MARK: Installation
        func folderPackage(_ vm: VM, _ dir: String) throws -> Data {
            let d = try vm.kernel.authorize(vm.proc, dir, write: false, recursive: true)
            return Archive.pack(try vm.kernel.fs.walk(d).filter { !$0.hasSuffix(".mgapp") }.map { ($0, try vm.kernel.fs.read(d + "/" + $0)) })
        }
        b.add("installer", "install(path)", .installerInstall, "Installs a .mgapp file after asking the user. Returns the app ID, or null.") { vm, a in
            let p = try vm.kernel.authorize(vm.proc, try a.str(0), write: false)
            return try vm.kernel.install(try vm.kernel.fs.read(p), expectedHash: nil, from: GridFS.name(p), trusted: false).map { .str($0.id) } ?? null
        }
        b.add("installer", "inspect(path)", .installerInstall, "Reads a .mgapp file without installing it.") { vm, a in
            let p = try AppPackage(try vm.kernel.fs.read(try vm.kernel.authorize(vm.proc, try a.str(0), write: false)))
            return Value(["manifest": p.manifest.json, "hash": .str(p.hash), "files": JSON(p.files.map(\.0)), "undeclared": JSON(p.undeclared.map(\.rawValue))])
        }
        b.add("installer", "pack(folder, output)", .installerInstall, "Builds a .mgapp file from a folder. Returns its SHA-256.") { vm, a in
            let d = try folderPackage(vm, try a.str(0)), p = try AppPackage(d)
            if let bad = p.undeclared.first { throw MLXError("The code uses \(bad.title). Add \"\(bad.rawValue)\" to permissions in manifest.json", kind: "PackageError") }
            try vm.kernel.fs.write(try vm.kernel.authorize(vm.proc, try a.str(1), write: true), d, owner: vm.proc.appID)
            return .str(p.hash)
        }
        b.add("installer", "installFolder(folder)", .installerManage, "Packs and installs a project folder. Used by the IDE.") { vm, a in
            let d = try folderPackage(vm, try a.str(0))
            return try vm.kernel.install(d, expectedHash: nil, from: "a project folder", trusted: false).map { .str($0.id) } ?? null
        }
        b.add("installer", "storeURL(path, backup?)", .installerManage, "The address of a file in the GridStore repository, or its backup address for when GitHub is busy. The backup needs the header `Accept: application/vnd.github.raw`.") { vm, a in .str(storeURL(vm.kernel, try a.str(0), backup: a[1].truthy)) }
        b.add("installer", "fromStore(path, hash, update?)", .installerManage, "Downloads an app from the GridStore repository, checks it against its SHA-256, and installs it. With `update`, an app that needs nothing new is updated without asking.") { vm, a in
            let hash = try a.str(1)
            guard hash.count == 64 else { throw MLXError("GridStore lists no valid hash for this app", kind: "PackageError") }
            func fetch(backup: Bool) throws -> HTTP.Response { try HTTP.send(.init(url: storeURL(vm.kernel, try a.str(0), backup: backup), method: "GET", headers: backup ? ["Accept": "application/vnd.github.raw"] : [:], body: nil, timeout: 120), vm.kernel.settings) }
            var r = try fetch(backup: false)
            if r.status == 429 || r.status >= 500 { r = try fetch(backup: true) }
            guard r.status == 200 else { throw MLXError("GridStore answered \(r.status) for this app", kind: "HTTPError") }
            var confirm = true
            if a[2].truthy, let new = try? AppPackage(r.body), let old = vm.kernel.manifest(new.manifest.id) { confirm = !Set(new.manifest.permissions).isSubset(of: Set(old.permissions)) || !new.undeclared.isEmpty }
            return try vm.kernel.install(r.body, expectedHash: hash, from: "GridStore (\(vm.kernel.settings.str("store.repo")))", trusted: true, confirm: confirm).map { .str($0.id) } ?? null
        }
        b.add("installer", "uninstall(id)", .installerManage, "Removes an app and its data.") { vm, a in try vm.kernel.uninstall(try a.str(0)); return null }
        b.add("installer", "clearData(id)", .installerManage, "Deletes an app's saved data.") { vm, a in try vm.kernel.clearData(try a.str(0)); return null }
        b.add("installer", "isNewer(a, b)", .systemInfo, "Whether version a is newer than version b.") { _, a in .bool(isNewer(try a.str(0), than: try a.str(1))) }
    }

    static func storeURL(_ k: GridKernel, _ path: String, backup: Bool = false) -> String {
        let ok = CharacterSet.urlPathAllowed
        func clean(_ s: String) -> String { s.addingPercentEncoding(withAllowedCharacters: ok) ?? "" }
        let file = "Store" + GridFS.normalize(path)
        if backup { return "https://api.github.com/repos/\(clean(k.settings.str("store.repo")))/contents/\(clean(file))?ref=\(clean(k.settings.str("store.branch")))" }
        let p = [k.settings.str("store.repo"), k.settings.str("store.branch"), "Store", GridFS.normalize(path).dropFirst().description].map { $0.addingPercentEncoding(withAllowedCharacters: ok) ?? "" }
        return "https://raw.githubusercontent.com/" + p.joined(separator: "/")
    }
}
