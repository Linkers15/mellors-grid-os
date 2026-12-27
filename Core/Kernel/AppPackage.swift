import Foundation

struct Manifest: Equatable {
    var id: String, name: String, version: String, author: String, summary: String, entry: String
    var symbol: String, colors: [String], iconFile: String
    var permissions: [Capability]
    var developerOnly: Bool
    /// File extensions this app can open.
    var opens: [String]

    static let reservedPrefix = "grid."

    init(_ text: String) throws {
        func bad(_ m: String) -> MLXError { MLXError("manifest.json: \(m)", kind: "PackageError") }
        let j: JSON
        do { j = try JSON.parse(text) } catch { throw bad("\(error)") }
        guard let id = j["id"].string, id.range(of: "^[a-z][a-z0-9]*(\\.[a-z0-9]+)+$", options: .regularExpression) != nil, id.count <= 80 else { throw bad("'id' must look like com.example.app, in lower case") }
        guard let name = j["name"].string, !name.trimmingCharacters(in: .whitespaces).isEmpty, name.count <= 40 else { throw bad("'name' is missing or longer than 40 characters") }
        guard let version = j["version"].string, version.range(of: "^\\d+(\\.\\d+){0,3}$", options: .regularExpression) != nil else { throw bad("'version' must look like 1.0.0") }
        self.id = id; self.name = name; self.version = version
        author = j["author"].string ?? "Unknown"; summary = j["summary"].string ?? ""; entry = j["entry"].string ?? "main.mlx"
        symbol = j["icon"]["symbol"].string ?? "app.fill"; colors = j["icon"]["colors"].strings; iconFile = j["icon"]["file"].string ?? ""
        permissions = try j["permissions"].strings.map { p in
            guard let c = Capability(rawValue: p) else { throw bad("unknown permission '\(p)'") }
            return c
        }
        developerOnly = j["developerOnly"].bool ?? false
        opens = j["opens"].strings.map { $0.lowercased() }
    }

    var json: JSON {
        ["id": .str(id), "name": .str(name), "version": .str(version), "author": .str(author), "summary": .str(summary), "entry": .str(entry),
         "icon": ["symbol": .str(symbol), "colors": JSON(colors), "file": .str(iconFile)], "permissions": JSON(permissions.map(\.rawValue)), "developerOnly": .bool(developerOnly), "opens": JSON(opens)]
    }
}

func isNewer(_ a: String, than b: String) -> Bool {
    let x = a.split(separator: ".").map { Int($0) ?? 0 }, y = b.split(separator: ".").map { Int($0) ?? 0 }
    for i in 0..<max(x.count, y.count) {
        let p = i < x.count ? x[i] : 0, q = i < y.count ? y[i] : 0
        if p != q { return p > q }
    }
    return false
}

struct AppPackage {
    let manifest: Manifest
    let files: [(String, Data)]
    let hash: String
    /// Capabilities the code uses but the manifest does not list. These calls fail at run time.
    let undeclared: [Capability]

    init(_ data: Data) throws {
        try self.init(files: try Archive.unpack(data), hash: SHA256.hex(data))
    }

    init(files: [(String, Data)], hash: String = "") throws {
        guard let m = files.first(where: { $0.0 == "manifest.json" }) else { throw MLXError("The package has no manifest.json", kind: "PackageError") }
        let manifest = try Manifest(String(decoding: m.1, as: UTF8.self))
        self.manifest = manifest
        self.files = files
        self.hash = hash
        guard files.contains(where: { $0.0 == manifest.entry }) else { throw MLXError("The package has no \(manifest.entry)", kind: "PackageError") }
        var usage = APIUsage()
        for (n, d) in files where n.hasSuffix(".mlx") { usage.merge(try Parser.parse(String(decoding: d, as: UTF8.self), file: n).usage) }
        let declared = Set(manifest.permissions)
        undeclared = APIRegistry.capabilities(usage, certain: true).filter { $0.access(.user) == .ask && !declared.contains($0) }
    }
}
