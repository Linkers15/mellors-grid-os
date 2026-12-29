import Foundation

/// One instance's changes to the system, laid over the original at every start. Kept on the instance's own disk in
/// /System/Custom, which nothing inside the instance can write to.
///
/// Only programs and system apps can change. The Mellorix language and its APIs are part of Grid OS itself, below
/// all of this, so apps behave the same on every custom system.
struct CustomSystem {
    static let root = "/System/Custom", info = "/System/Custom/distro.json"
    static let fileType = "mgdistro"
    let fs: GridFS

    struct Result { var image: SystemImage; var problems: [String] = [] }

    var details: JSON { (try? JSON.parse(fs.readText(CustomSystem.info))) ?? [:] }
    var removed: Set<String> { Set(details["removed"].strings) }
    func set(_ key: String, _ v: JSON) throws {
        var o = details.object ?? [:]
        o[key] = v.isNull ? nil : v
        try fs.write(CustomSystem.info, JSON.obj(o).encoded(pretty: true))
    }

    private func folders(_ p: String) -> [String] { ((try? fs.list(p)) ?? []).filter(\.isDir).map(\.name) }
    var changedApps: [String] { folders(CustomSystem.root + "/apps") }
    var changedPrograms: [String] { ((try? fs.list(CustomSystem.root + "/kernel")) ?? []).map(\.name) }
    var isCustom: Bool { !changedApps.isEmpty || !changedPrograms.isEmpty || !removed.isEmpty }

    func files(_ dir: String) throws -> [(String, Data)] { try fs.walk(dir).map { ($0, try fs.read(dir + "/" + $0)) } }

    /// Lays the changes over the original. Anything damaged is skipped, so the original of that part is used.
    func apply(to original: SystemImage) -> Result {
        var r = Result(image: original)
        for id in changedApps {
            do {
                let p = try AppPackage(files: try files(CustomSystem.root + "/apps/" + id))
                guard p.manifest.id == id else { throw MLXError("its ID was changed") }
                r.image.apps.removeAll { $0.manifest.id == id }
                r.image.apps.append(p)
            } catch { r.problems.append("The changed \(original.apps.first { $0.manifest.id == id }?.manifest.name ?? id) could not be used: \((error as? MLXError)?.message ?? "\(error)")") }
        }
        let gone = removed
        r.image.apps.removeAll { gone.contains($0.manifest.id) }
        for n in changedPrograms where original.kernel[n] != nil {
            do {
                let s = try fs.readText(CustomSystem.root + "/kernel/" + n)
                _ = try Parser.parse(s, file: n)
                r.image.kernel[n] = s
            } catch { r.problems.append("The changed \(n) could not be used: \((error as? MLXError)?.message ?? "\(error)")") }
        }
        return r
    }

    // MARK: Changing parts

    /// A part is an app ID, or a kernel program such as `home.mlx`.
    static func isProgram(_ part: String) -> Bool { part.hasSuffix(".mlx") }

    private func original(_ part: String, _ image: SystemImage) -> [(String, Data)]? {
        if CustomSystem.isProgram(part) { return image.kernel[part].map { [(part, Data($0.utf8))] } }
        return image.apps.first { $0.manifest.id == part }?.files
    }
    private func folder(_ part: String) -> String { CustomSystem.isProgram(part) ? CustomSystem.root + "/kernel" : CustomSystem.root + "/apps/" + part }
    func isChanged(_ part: String) -> Bool { CustomSystem.isProgram(part) ? fs.exists(folder(part) + "/" + part) : fs.exists(folder(part)) }

    /// The files of a part as the instance will use them.
    func contents(_ part: String, _ image: SystemImage) throws -> [(String, Data)] {
        if isChanged(part) {
            if CustomSystem.isProgram(part) { return [(part, try fs.read(folder(part) + "/" + part))] }
            return try files(folder(part))
        }
        guard let o = original(part, image) else { throw MLXError("There is no system part called '\(part)'", kind: "InstanceError") }
        return o
    }

    /// Replaces one file, or deletes it when `data` is nil. The whole part is checked first, so a mistake is never saved.
    func change(_ part: String, _ file: String, _ data: Data?, _ image: SystemImage) throws {
        var all = try contents(part, image)
        let name = GridFS.normalize(file).dropFirst().description
        guard !name.isEmpty else { throw MLXError("The file needs a name", kind: "InstanceError") }
        all.removeAll { $0.0 == name }
        if let data { all.append((name, data)) }
        if CustomSystem.isProgram(part) {
            guard name == part, let data else { throw MLXError("A system program is a single file", kind: "InstanceError") }
            _ = try Parser.parse(String(decoding: data, as: UTF8.self), file: part)
            return try fs.write(folder(part) + "/" + part, data)
        }
        try replace(part, with: all)
    }
    private func replace(_ part: String, with all: [(String, Data)]) throws {
        let p = try AppPackage(files: all)
        guard p.manifest.id == part else { throw MLXError("The ID of a system app cannot change. It must stay '\(part)'", kind: "InstanceError") }
        let dir = folder(part), staging = "/System/Staging/" + part
        if fs.exists(staging) { try fs.remove(staging) }
        for (n, d) in all { try fs.write(staging + "/" + n, d) }
        if fs.exists(dir) { try fs.remove(dir) }
        try fs.move(staging, dir)
    }
    /// Adds a package as a system app, or replaces the system app with the same ID.
    @discardableResult
    func add(_ package: Data) throws -> Manifest {
        let p = try AppPackage(package)
        try replace(p.manifest.id, with: p.files)
        try setRemoved(p.manifest.id, false)
        return p.manifest
    }
    func setRemoved(_ id: String, _ gone: Bool) throws {
        var r = removed
        if gone { r.insert(id) } else if r.remove(id) == nil { return }
        try set("removed", r.isEmpty ? .null : JSON(r.sorted()))
    }
    func remove(_ part: String, _ image: SystemImage) throws {
        guard !CustomSystem.isProgram(part) else { throw MLXError("Grid OS needs this program. You can change it, but not remove it", kind: "InstanceError") }
        if image.apps.contains(where: { $0.manifest.id == part }) { try setRemoved(part, true) } else { try reset(part) }
    }
    /// Goes back to the original of one part, or of everything.
    func reset(_ part: String?) throws {
        guard let part else { if fs.exists(CustomSystem.root) { try fs.remove(CustomSystem.root) }; return }
        let p = CustomSystem.isProgram(part) ? folder(part) + "/" + part : folder(part)
        if fs.exists(p) { try fs.remove(p) }
        try setRemoved(part, false)
    }

    // MARK: Sharing

    /// Everything that makes this system different, with the settings chosen in it.
    func export(settings: SettingsStore) throws -> Data {
        var o = details.object ?? [:]
        // Settings that guard privacy and security belong to a person, not to a distribution.
        var chosen: [String: JSON] = [:]
        for s in SettingsStore.schema where !s.protected && s.section != "about" && settings[s.key] != s.fallback && settings.forced[s.key] == nil && s.key != "appearance.wallpaperPhoto" { chosen[s.key] = settings[s.key] }
        if chosen["appearance.wallpaper"] == "photo" { chosen["appearance.wallpaper"] = nil }
        o["settings"] = .obj(chosen)
        o["format"] = 1
        o["name"] = o["name"] ?? "Custom Grid OS"
        o["gridOS"] = .str(GridKernel.version)
        let all = fs.exists(CustomSystem.root) ? try files(CustomSystem.root).filter { $0.0 != "distro.json" } : []
        return Archive.pack([("distro.json", Data(JSON.obj(o).encoded(pretty: true).utf8))] + all)
    }
    /// What a distribution file holds, checked but not used.
    static func inspect(_ data: Data) throws -> (info: JSON, files: [(String, Data)]) {
        let files = try Archive.unpack(data)
        guard let i = files.first(where: { $0.0 == "distro.json" }), let j = try? JSON.parse(String(decoding: i.1, as: UTF8.self)), j["format"].number == 1 else { throw MLXError("This is not a Grid OS distribution", kind: "InstanceError") }
        for (n, d) in files where n.hasPrefix("kernel/") { _ = try Parser.parse(String(decoding: d, as: UTF8.self), file: n) }
        let apps = Dictionary(grouping: files.filter { $0.0.hasPrefix("apps/") }) { $0.0.split(separator: "/").dropFirst().first.map(String.init) ?? "" }
        for (id, list) in apps {
            let p = try AppPackage(files: list.map { (String($0.0.dropFirst("apps/\(id)/".count)), $0.1) })
            guard p.manifest.id == id else { throw MLXError("The app \(id) in this distribution has the wrong ID", kind: "InstanceError") }
        }
        return (j, files)
    }
    func use(_ data: Data, settings: SettingsStore) throws {
        let (info, files) = try CustomSystem.inspect(data)
        try reset(nil)
        for (n, d) in files where n.hasPrefix("kernel/") || n.hasPrefix("apps/") { try fs.write(GridFS.normalize(CustomSystem.root + "/" + n), d) }
        var o = info.object ?? [:]
        o["settings"] = nil
        try fs.write(CustomSystem.info, JSON.obj(o).encoded(pretty: true))
        for (k, v) in info["settings"].object ?? [:] { try? settings.set(k, v, protected: false) }
    }
}
