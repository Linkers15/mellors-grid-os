import Foundation

/// Everything the VM Manager can do. Only it can: these functions need a kernel that owns the instances, and no
/// instance has one.
enum InstancesAPI {
    static func register(_ b: inout APIRegistry.Builder) {
        func store(_ vm: VM) throws -> InstanceStore {
            guard let s = vm.kernel.hypervisor else { throw MLXError("Only the VM Manager can do this", kind: "PermissionError") }
            return s
        }
        func custom(_ vm: VM, _ a: Args, change: Bool = false) throws -> (CustomSystem, SystemImage) {
            let s = try store(vm)
            return (CustomSystem(fs: try s.enter(try a.str(0), change: change).fs), s.image)
        }
        func add(_ sig: String, _ doc: String, _ f: @escaping (VM, Args) throws -> Value) { b.add("instances", sig, .instances, doc, f) }
        let null = Value.null

        add("list()", "Every instance with its memory, disk, passcode state and distribution.") { vm, _ in let s = try store(vm); return Value(.arr(s.all.map(s.describe))) }
        add("limits()", "The smallest and largest memory and disk in MB, and the free space on this device in bytes.") { vm, _ in
            let free = (try? FileManager.default.attributesOfFileSystem(forPath: try store(vm).root.path))?[.systemFreeSize] as? NSNumber
            var o: [String: JSON] = [:]
            o["minMemory"] = JSON(InstanceStore.memoryRange.lowerBound)
            o["maxMemory"] = JSON(InstanceStore.memoryRange.upperBound)
            o["minDisk"] = JSON(InstanceStore.diskRange.lowerBound)
            o["maxDisk"] = JSON(InstanceStore.diskRange.upperBound)
            o["free"] = .num(free?.doubleValue ?? 0)
            return Value(.obj(o))
        }
        add("start(id, safe?)", "Leaves the VM Manager and starts an instance. In safe mode it uses the original system.") { vm, a in
            let s = try store(vm), id = try a.str(0)
            _ = try s.instance(id)
            vm.kernel.host?.startInstance(id, safe: a[1].truthy)
            return null
        }
        add("create(name)", "Makes an instance with the original system and default settings. Returns its ID.") { vm, a in let s = try store(vm); return .str(try s.create(s.freeName(try a.str(0))).id) }
        add("duplicate(id, name)", "Copies an instance with everything in it. Returns the new ID.") { vm, a in .str(try store(vm).duplicate(try a.str(0), try a.str(1)).id) }
        add("set(id, changes)", "Changes `name`, `symbol`, `color`, `memory` or `disk`.") { vm, a in try store(vm).update(try a.str(0), try a[1].json().object ?? [:]); return null }
        add("move(id, by)", "Moves an instance up or down in the list.") { vm, a in try store(vm).move(try a.str(0), try a.int(1)); return null }
        add("remove(id)", "Deletes an instance and its disk.") { vm, a in
            let s = try store(vm), id = try a.str(0), alerts = s.alerts(id)
            try s.remove(id)
            _ = try? vm.device("instance.removed", ["id": .str(id), "alerts": JSON(alerts)])
            return null
        }
        add("erase(id, system?)", "Deletes the apps, files and settings of an instance, and with `system` its changes to the system too.") { vm, a in
            let s = try store(vm), id = try a.str(0), alerts = s.alerts(id)
            try s.erase(id, system: a[1].truthy)
            _ = try? vm.device("instance.removed", ["id": .str(id), "alerts": JSON(alerts)])
            return null
        }
        add("unlock(id, passcode)", "Enters an instance's passcode, which its files and system need. Returns `{ok, wait}`.") { vm, a in
            let s = try store(vm), id = try a.str(0), ok = try s.unlock(id, try a.str(1))
            return Value(["ok": .bool(ok), "wait": JSON(try s.look(id).lockoutSeconds)])
        }
        add("option(key, value?)", "Reads or saves a choice of the VM Manager itself.") { vm, a in
            let s = try store(vm), k = try a.str(0)
            if a.pos.count > 1 { try s.setOption(k, try a[1].json()) }
            return Value(s.options[k] ?? .null)
        }

        // MARK: Settings
        add("settings(id)", "The settings of an instance with their values.") { vm, a in
            let k = try store(vm).enter(try a.str(0))
            let sections: [JSON] = SettingsStore.sections.map { s in ["id": .str(s.0), "title": .str(s.1), "symbol": .str(s.2), "color": .str(s.3)] }
            let list: [JSON] = SettingsStore.schema.map { s in
                var o = s.json.object ?? [:]
                o["value"] = k.settings[s.key]
                return .obj(o)
            }
            return Value(["sections": .arr(sections), "settings": .arr(list)])
        }
        add("setSetting(id, key, value)", "Changes a setting of an instance.") { vm, a in try store(vm).enter(try a.str(0), change: true).settings.set(try a.str(1), try a[2].json(), protected: true); return null }

        // MARK: Disk
        /// Programs and system apps are written again at every start, so changes to them go where they last.
        func systemPart(_ p: String) -> (String, String)? {
            let c = p.split(separator: "/").map(String.init)
            if c.count == 3, c[0] == "System", c[1] == "Kernel" { return (c[2], c[2]) }
            if c.count >= 4, c[0] == "System", c[1] == "Apps" { return (c[2], c[3...].joined(separator: "/")) }
            return nil
        }
        func writable(_ p: String) throws {
            for d in ["/System/Kernel", "/System/Apps", CustomSystem.root] where GridFS.contains(d, p) { throw MLXError("Change this from the System page of the instance", kind: "InstanceError") }
            if ["/", "/System", "/System/Config", "/Home", "/Apps", "/Data", "/tmp", "/System/Config/secure.json"].contains(p) { throw MLXError("Grid OS needs this", kind: "InstanceError") }
        }
        add("files(id, path)", "What is in a folder on an instance's disk.") { vm, a in
            let fs = try store(vm).enter(try a.str(0)).fs
            return Value(.arr(try fs.list(GridFS.normalize(try a.str(1))).map(\.json)))
        }
        add("read(id, path)", "The text of a file on an instance's disk.") { vm, a in .str(try store(vm).enter(try a.str(0)).fs.readText(GridFS.normalize(try a.str(1)))) }
        add("write(id, path, text)", "Saves a text file on an instance's disk. A system file becomes a change to the system, and is checked first.") { vm, a in
            let s = try store(vm), fs = try s.enter(try a.str(0), change: true).fs, p = GridFS.normalize(try a.str(1)), d = Data(try a.str(2).utf8)
            if let (part, file) = systemPart(p) { try CustomSystem(fs: fs).change(part, file, d, s.image) } else { try writable(p); try fs.write(p, d) }
            return null
        }
        add("mkdir(id, path)", "Makes a folder on an instance's disk.") { vm, a in let p = GridFS.normalize(try a.str(1)); try writable(p); try store(vm).enter(try a.str(0), change: true).fs.mkdir(p); return null }
        add("delete(id, path)", "Deletes a file or folder from an instance's disk.") { vm, a in let p = GridFS.normalize(try a.str(1)); try writable(p); try store(vm).enter(try a.str(0), change: true).fs.remove(p); return null }
        add("rename(id, from, to)", "Moves or renames a file on an instance's disk.") { vm, a in
            let x = GridFS.normalize(try a.str(1)), y = GridFS.normalize(try a.str(2))
            try writable(x); try writable(y)
            try store(vm).enter(try a.str(0), change: true).fs.move(x, y)
            return null
        }
        add("copyIn(id, from, folder)", "Copies a file of the VM Manager, such as one picked from iOS, onto an instance's disk. Returns its path.") { vm, a in
            let fs = try store(vm).enter(try a.str(0), change: true).fs, dir = GridFS.normalize(try a.str(2)), from = GridFS.normalize(try a.str(1))
            try writable(dir + "/x")
            let to = fs.freeName(dir, GridFS.name(from))
            try fs.write(to, try vm.kernel.fs.read(from))
            return .str(to)
        }
        add("copyOut(id, path)", "Copies a file from an instance's disk to the VM Manager, which can then send it to iOS. Returns its path there.") { vm, a in
            let p = GridFS.normalize(try a.str(1)), to = "/tmp/" + GridFS.name(p)
            try vm.kernel.fs.write(to, try store(vm).enter(try a.str(0)).fs.read(p))
            return .str(to)
        }

        // MARK: System
        add("system(id)", "The programs and system apps of an instance: `{id, name, program, changed, removed, added, version, symbol, colors, files}`.") { vm, a in
            let (c, image) = try custom(vm, a), used = c.apply(to: image).image, gone = c.removed
            let names = ["boot.mlx": "Startup", "home.mlx": "Home Screen", "lock.mlx": "Lock Screen", "panel.mlx": "Notifications and controls", "nav.mlx": "Navigation bar"]
            let symbols = ["boot.mlx": "power", "home.mlx": "square.grid.3x3.fill", "lock.mlx": "lock.fill", "panel.mlx": "switch.2", "nav.mlx": "arrowtriangle.backward.circle.fill"]
            var out: [JSON] = []
            func part(_ id: String, _ name: String, _ symbol: String, _ colors: [String], _ version: String, _ files: [String], program: Bool, added: Bool) {
                var o: [String: JSON] = [:]
                o["id"] = .str(id); o["name"] = .str(name); o["symbol"] = .str(symbol); o["colors"] = JSON(colors); o["version"] = .str(version); o["files"] = JSON(files)
                o["program"] = .bool(program); o["added"] = .bool(added)
                o["changed"] = .bool(!added && c.isChanged(id)); o["removed"] = .bool(gone.contains(id))
                out.append(.obj(o))
            }
            for n in image.kernel.keys.sorted() { part(n, names[n] ?? n, symbols[n] ?? "gearshape.fill", [], "", [n], program: true, added: false) }
            var apps = Dictionary(uniqueKeysWithValues: image.apps.map { ($0.manifest.id, $0) })
            for p in used.apps { apps[p.manifest.id] = p }
            for p in apps.values.sorted(by: { $0.manifest.name < $1.manifest.name }) {
                let m = p.manifest, original = image.apps.contains { $0.manifest.id == m.id }
                part(m.id, m.name, m.symbol, m.colors, m.version, p.files.map(\.0).sorted(), program: false, added: !original)
            }
            return Value(.arr(out))
        }
        add("source(id, part, file)", "The text of one file of a program or system app, as the instance uses it.") { vm, a in
            let (c, image) = try custom(vm, a), f = try a.str(2)
            guard let d = try c.contents(try a.str(1), image).first(where: { $0.0 == f })?.1 else { throw MLXError("There is no file called '\(f)'", kind: "InstanceError") }
            guard let t = String(data: d, encoding: .utf8) else { throw MLXError("\(f) is not text", kind: "InstanceError") }
            return .str(t)
        }
        add("setSource(id, part, file, text)", "Changes one file. Code with a mistake is refused. Null text deletes the file.") { vm, a in
            let (c, image) = try custom(vm, a, change: true)
            try c.change(try a.str(1), try a.str(2), a[3].isNull ? nil : Data(try a.str(3).utf8), image)
            return null
        }
        add("addApp(id, path)", "Makes a .mgapp file of the VM Manager a system app of the instance, with full access. Returns its name.") { vm, a in
            let (c, _) = try custom(vm, a, change: true)
            return .str(try c.add(try vm.kernel.fs.read(try a.str(1))).name)
        }
        add("removeApp(id, part)", "Leaves a system app out.") { vm, a in let (c, image) = try custom(vm, a, change: true); try c.remove(try a.str(1), image); return null }
        add("reset(id, part?)", "Goes back to the original of one part, or of the whole system.") { vm, a in try custom(vm, a, change: true).0.reset(try a.optStr(1)); return null }
        add("distro(id, changes?)", "The name, version, author and notes of an instance's distribution. Changes them if given.") { vm, a in
            if !a[1].isNull {
                let c = try custom(vm, a, change: true).0
                for (k, v) in try a[1].json().object ?? [:] where ["name", "version", "author", "notes"].contains(k) { try c.set(k, v) }
            }
            return Value(try custom(vm, a).0.details)
        }
        add("exportDistro(id)", "Packs the changed system and settings into a distribution file others can use. Returns its path.") { vm, a in
            let k = try store(vm).enter(try a.str(0)), c = CustomSystem(fs: k.fs)
            let name = (c.details["name"].string ?? "Custom Grid OS").replacingOccurrences(of: "/", with: "-").prefix(60)
            let to = "/tmp/\(name).\(CustomSystem.fileType)"
            try vm.kernel.fs.write(to, try c.export(settings: k.settings))
            return .str(to)
        }
        add("inspectDistro(path)", "What a distribution file holds: `{name, version, author, notes, apps, programs, removed}`.") { vm, a in
            _ = try store(vm)
            let (i, files) = try CustomSystem.inspect(try vm.kernel.fs.read(try a.str(0)))
            var o = i.object ?? [:]
            o["apps"] = JSON(Set(files.filter { $0.0.hasPrefix("apps/") }.compactMap { $0.0.split(separator: "/").dropFirst().first.map(String.init) }).sorted())
            o["programs"] = JSON(files.filter { $0.0.hasPrefix("kernel/") }.map { GridFS.name($0.0) })
            return Value(.obj(o))
        }
        add("useDistro(id, path)", "Replaces the system of an instance with a distribution. Apps and files stay.") { vm, a in
            let k = try store(vm).enter(try a.str(0), change: true)
            try CustomSystem(fs: k.fs).use(try vm.kernel.fs.read(try a.str(1)), settings: k.settings)
            return null
        }
    }
}
