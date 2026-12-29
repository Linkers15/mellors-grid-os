import Foundation

/// Every Grid OS instance on this device: its disk, what it was given, and its changes to the system.
/// Used by the VM Manager while no instance is running, so nothing else touches the disks.
final class InstanceStore {
    struct Instance {
        var id: String, name: String, symbol: String, color: String, memory: Int, disk: Int, created: Double, used: Double, folder: String
        var json: JSON {
            var o: [String: JSON] = ["id": .str(id), "name": .str(name), "symbol": .str(symbol), "color": .str(color), "folder": .str(folder)]
            o["memory"] = JSON(memory); o["disk"] = JSON(disk); o["created"] = .num(created); o["lastUsed"] = .num(used)
            return .obj(o)
        }
        init(id: String, name: String, folder: String) { self.id = id; self.name = name; symbol = "square.grid.3x3.fill"; color = "indigo"; memory = 256; disk = 2048; created = GridFS.now(); used = 0; self.folder = folder }
        init?(_ j: JSON) {
            guard let id = j["id"].string, let folder = j["folder"].string, !folder.contains("..") else { return nil }
            self.init(id: id, name: j["name"].string ?? id, folder: folder)
            symbol = j["symbol"].string ?? symbol; color = j["color"].string ?? color
            memory = InstanceStore.memoryRange.clamp(j["memory"].number?.safeInt ?? memory); disk = InstanceStore.diskRange.clamp(j["disk"].number?.safeInt ?? disk)
            created = j["created"].number ?? created; used = j["lastUsed"].number ?? 0
        }
    }
    static let memoryRange = 32...2048, diskRange = 64...65536

    let root: URL
    let image: SystemImage
    private let list: URL
    private let lock = NSRecursiveLock()
    private var instances: [Instance] = []
    private var open: [String: GridKernel] = [:]
    private var unlocked: Set<String> = []
    private(set) var options: [String: JSON] = [:]

    private func sync<T>(_ f: () throws -> T) rethrows -> T { lock.lock(); defer { lock.unlock() }; return try f() }
    private func fail(_ m: String) -> MLXError { MLXError(m, kind: "InstanceError") }

    init(at root: URL, image: SystemImage) throws {
        self.root = root; self.image = image
        list = root.appendingPathComponent("instances.json")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        if let d = try? Data(contentsOf: list) {
            // An unreadable list must not be replaced by an empty one, which would hide every disk.
            guard let j = try? JSON.parse(String(decoding: d, as: UTF8.self)) else { try recover(); return }
            instances = (j["instances"].array ?? []).compactMap(Instance.init)
            options = j["options"].object ?? [:]
        } else {
            // The first start, or the first since Grid OS had a VM Manager. The disk used until then becomes the first instance.
            instances = [Instance(id: "main", name: "Mellors Grid OS", folder: "GridFS")]
            try save()
        }
    }
    private func recover() throws {
        try? FileManager.default.moveItem(at: list, to: root.appendingPathComponent("instances-damaged-\(Int(GridFS.now())).json"))
        if FileManager.default.fileExists(atPath: root.appendingPathComponent("GridFS").path) { instances = [Instance(id: "main", name: "Mellors Grid OS", folder: "GridFS")] }
        let dir = root.appendingPathComponent("Instances")
        for f in ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).sorted() { instances.append(Instance(id: f, name: "Recovered instance \(instances.count + 1)", folder: "Instances/" + f)) }
        try save()
    }
    private func save() throws {
        let j: JSON = ["format": 1, "instances": .arr(instances.map(\.json)), "options": .obj(options)]
        do { try Data(j.encoded(pretty: true).utf8).write(to: list, options: .atomic) } catch { throw fail("The list of instances could not be saved") }
    }
    func setOption(_ k: String, _ v: JSON) throws { try sync { options[k] = v.isNull ? nil : v; try save() } }

    func url(_ i: Instance) -> URL { root.appendingPathComponent(i.folder) }
    var all: [Instance] { sync { instances } }
    func instance(_ id: String) throws -> Instance {
        guard let i = sync({ instances.first { $0.id == id } }) else { throw fail("This instance does not exist") }
        return i
    }

    // MARK: Looking inside

    /// The instance's disk and settings, without starting it.
    func look(_ id: String) throws -> GridKernel {
        try sync {
            if let k = open[id] { return k }
            let i = try instance(id), k = try GridKernel(at: url(i))
            k.cold = true
            k.limits = InstanceLimits(memory: i.memory, disk: i.disk)
            k.loadSecure()
            open[id] = k
            return k
        }
    }
    /// Like `look`, for anything private. An instance with a passcode shows nothing until it is entered.
    func enter(_ id: String, change: Bool = false) throws -> GridKernel {
        let k = try look(id)
        guard !k.hasPasscode || sync({ unlocked.contains(id) }) else { throw MLXError("Enter the passcode of this instance first", kind: "PasscodeError") }
        if change, k.mdm.enrolled { throw MLXError("This instance is managed by \(k.mdm.current["organization"].string ?? "an organization"), so it can only be changed from inside. Remove the management profile there first", kind: "PolicyError") }
        return k
    }
    func unlock(_ id: String, _ code: String) throws -> Bool {
        guard try look(id).checkPasscode(code) else { return false }
        sync { _ = unlocked.insert(id) }
        return true
    }
    func describe(_ i: Instance) -> JSON {
        var o = i.json.object!
        do {
            let k = try look(i.id), custom = CustomSystem(fs: k.fs)
            o["diskUsed"] = JSON(k.fs.used)
            o["passcode"] = .bool(k.hasPasscode)
            o["locked"] = .bool(k.hasPasscode && !sync { unlocked.contains(i.id) })
            o["managed"] = k.mdm.enrolled ? .str(k.mdm.current["organization"].string ?? "") : .null
            o["custom"] = .bool(custom.isCustom)
            o["distro"] = custom.details["name"].string.map { .str($0) } ?? .null
            o["started"] = .bool(k.fs.exists("/System/Config/first-boot"))
        } catch { o["problem"] = .str((error as? MLXError)?.message ?? "\(error)") }
        return .obj(o)
    }

    // MARK: Changing

    func freeName(_ n: String) -> String {
        let names = Set(all.map(\.name))
        return names.contains(n) ? (2...).lazy.map { "\(n) \($0)" }.first { !names.contains($0) }! : n
    }
    private func clean(_ n: String) throws -> String {
        let t = n.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, t.count <= 40 else { throw fail("Use a name of 1 to 40 characters") }
        return t
    }
    /// A new instance has the original system and the default settings, exactly like the first one had.
    @discardableResult
    func create(_ name: String) throws -> Instance {
        try sync {
            let id = UUID().uuidString.lowercased()
            let i = Instance(id: id, name: try clean(name), folder: "Instances/" + id)
            instances.append(i)
            do {
                let k = try look(id)
                try k.settings.set("system.name", .str(i.name), protected: true)
                try save()
            } catch { instances.removeAll { $0.id == id }; open.removeValue(forKey: id)?.mdm.letGo(); try? FileManager.default.removeItem(at: url(i)); throw error }
            return i
        }
    }
    func duplicate(_ id: String, _ name: String) throws -> Instance {
        try sync {
            _ = try enter(id)
            let old = try instance(id), new = UUID().uuidString.lowercased()
            var i = Instance(id: new, name: try clean(name), folder: "Instances/" + new)
            (i.symbol, i.color, i.memory, i.disk) = (old.symbol, old.color, old.memory, old.disk)
            try FileManager.default.createDirectory(at: root.appendingPathComponent("Instances"), withIntermediateDirectories: true)
            do { try FileManager.default.copyItem(at: url(old), to: url(i)) } catch { try? FileManager.default.removeItem(at: url(i)); throw fail("There is not enough space on this device for a copy") }
            instances.append(i)
            try save()
            return i
        }
    }
    func update(_ id: String, _ c: [String: JSON]) throws {
        try sync {
            guard let n = instances.firstIndex(where: { $0.id == id }) else { throw fail("This instance does not exist") }
            var i = instances[n]
            if let v = c["name"]?.string { i.name = try clean(v) }
            if let v = c["symbol"]?.string { i.symbol = v }
            if let v = c["color"]?.string { i.color = v }
            if let v = c["memory"]?.number?.safeInt { i.memory = InstanceStore.memoryRange.clamp(v) }
            if let v = c["disk"]?.number?.safeInt {
                let used = try look(id).fs.used
                guard v << 20 >= used else { throw fail("This instance already uses \((used + 1 << 20 - 1) >> 20) MB, so its disk cannot be smaller than that") }
                i.disk = InstanceStore.diskRange.clamp(v)
            }
            instances[n] = i
            open[id]?.limits = InstanceLimits(memory: i.memory, disk: i.disk)
            try save()
        }
    }
    func move(_ id: String, _ by: Int) throws {
        try sync {
            guard let n = instances.firstIndex(where: { $0.id == id }), instances.indices.contains(n + by) else { return }
            instances.swapAt(n, n + by)
            try save()
        }
    }
    /// Alerts this instance left with iOS, which have to go when it does.
    func alerts(_ id: String) -> [String] {
        ((try? JSON.parse(look(id).fs.readText("/System/Config/notifications.json")))?["scheduled"].array ?? []).compactMap { $0["id"].string }
    }
    func remove(_ id: String) throws {
        try sync {
            let i = try instance(id)
            open.removeValue(forKey: id)?.mdm.letGo()
            instances.removeAll { $0.id == id }
            try save()
            if FileManager.default.fileExists(atPath: url(i).path) { try FileManager.default.removeItem(at: url(i)) }
        }
    }
    /// Empties the disk. Changes to the system stay unless `system` is set.
    func erase(_ id: String, system: Bool) throws {
        let k = try enter(id, change: true)
        for d in ["/Apps", "/Data", "/Home", "/tmp", "/System/Config"] where k.fs.exists(d) { try k.fs.remove(d) }
        if system { try CustomSystem(fs: k.fs).reset(nil) }
        try k.settings.reset()
        try k.settings.set("system.name", .str(try instance(id).name), protected: true)
        k.loadSecure()
    }

    // MARK: Starting

    /// Gets an instance ready to start. The caller then calls `boot`.
    func prepare(_ id: String, safe: Bool, host: GridHost) throws -> GridKernel {
        try sync {
            let n = try instance(id)
            // A disk must only be open once, so everything the manager was looking at is closed.
            for k in open.values { k.mdm.letGo() }
            open = [:]
            unlocked = []
            let k = try GridKernel(at: url(n))
            k.instanceID = n.id
            k.instanceName = n.name
            k.limits = InstanceLimits(memory: n.memory, disk: n.disk)
            k.safeMode = safe
            k.host = host
            if let i = instances.firstIndex(where: { $0.id == id }) { instances[i].used = GridFS.now(); try? save() }
            return k
        }
    }
}

extension ClosedRange where Bound == Int {
    func clamp(_ v: Int) -> Int { Swift.min(upperBound, Swift.max(lowerBound, v)) }
}
