import Foundation

/// Grid OS's own filesystem. Names, folders, owners and dates live in a journaled table; file contents
/// are numbered blobs. Nothing here maps to a path iOS or the Files app would recognise.
///
/// The table is a log of JSON lines. Opening the volume replays it, and it is rewritten when it has grown
/// well past the live size. Contents are written before the log entry that points at them, so a crash can
/// lose the last change but never leaves a damaged file.
final class GridFS {
    final class Node {
        let id: Int
        var name: String
        weak var parent: Node?
        var children: [String: Node]? // nil for files
        var blob: Int?
        var size = 0
        var created: Double
        var modified: Double
        var owner: String
        var isDir: Bool { children != nil }

        init(id: Int, name: String, dir: Bool, owner: String, now: Double) {
            self.id = id; self.name = name; children = dir ? [:] : nil; self.owner = owner; created = now; modified = now
        }
    }

    struct Info {
        let path: String, name: String, isDir: Bool, size: Int, created: Double, modified: Double, owner: String
        var json: JSON { ["path": .str(path), "name": .str(name), "dir": .bool(isDir), "size": JSON(size), "created": .num(created), "modified": .num(modified), "owner": .str(owner)] }
    }

    private let root: URL
    private let table: URL
    private let blobs: URL
    private let lock = NSRecursiveLock()
    private var nodes: [Int: Node] = [:]
    private var top: Node
    private var nextID = 1
    private var log: FileHandle?
    private var logLines = 0
    private(set) var used = 0
    var quota = Int.max
    var onChange: ((String) -> Void)?

    static func now() -> Double { (Date().timeIntervalSince1970 * 1000).rounded() }

    init(at root: URL) throws {
        self.root = root
        table = root.appendingPathComponent("table.jsonl")
        blobs = root.appendingPathComponent("blobs")
        top = Node(id: 0, name: "", dir: true, owner: "kernel", now: GridFS.now())
        nodes[0] = top
        try FileManager.default.createDirectory(at: blobs, withIntermediateDirectories: true)
        try mount()
    }

    private func mount() throws {
        var damaged = false
        if let data = try? Data(contentsOf: table) {
            for raw in data.split(separator: 10) {
                guard let j = try? JSON.parse(String(decoding: raw, as: UTF8.self)), let id = j["id"].number?.safeInt else { damaged = true; continue }
                logLines += 1
                nextID = max(nextID, id + 1, (j["b"].number?.safeInt ?? 0) + 1)
                if j["op"].string == "del" { if let n = nodes[id] { detach(n) }; continue }
                guard id != 0, let parent = nodes[j["p"].number?.safeInt ?? -1], parent.isDir, let name = j["n"].string else { continue }
                let n = nodes[id] ?? Node(id: id, name: name, dir: j["d"].bool ?? false, owner: j["o"].string ?? "", now: 0)
                if let old = n.parent { old.children?[n.name] = nil }
                if let clash = parent.children?[name], clash !== n { detach(clash) }
                used += (j["s"].number?.safeInt ?? 0) - n.size
                n.name = name; n.parent = parent; n.blob = j["b"].number?.safeInt; n.size = j["s"].number?.safeInt ?? 0
                n.created = j["c"].number ?? 0; n.modified = j["m"].number ?? 0; n.owner = j["o"].string ?? ""
                parent.children![name] = n
                nodes[id] = n
            }
        }
        // Remove contents no file refers to (left by a crash between the two writes).
        let live = Set(nodes.values.compactMap(\.blob))
        for f in (try? FileManager.default.contentsOfDirectory(atPath: blobs.path)) ?? [] where !(Int(f).map(live.contains) ?? false) {
            try? FileManager.default.removeItem(at: blobs.appendingPathComponent(f))
        }
        if damaged || logLines > nodes.count * 2 + 200 { try compact() } else { try openLog() }
    }

    private func openLog() throws {
        if !FileManager.default.fileExists(atPath: table.path) { try Data().write(to: table) }
        log = try FileHandle(forWritingTo: table)
        _ = try log!.seekToEnd()
    }

    private func line(_ n: Node) -> String {
        JSON.obj(["op": "put", "id": JSON(n.id), "p": JSON(n.parent?.id ?? 0), "n": .str(n.name), "d": .bool(n.isDir), "b": n.blob.map { JSON($0) } ?? .null,
                  "s": JSON(n.size), "c": .num(n.created), "m": .num(n.modified), "o": .str(n.owner)]).encoded() + "\n"
    }

    private func compact() throws {
        var out = ""
        func walk(_ n: Node) { for c in n.children!.values.sorted(by: { $0.id < $1.id }) { out += line(c); if c.isDir { walk(c) } } }
        walk(top)
        try? log?.close()
        try Data(out.utf8).write(to: table, options: .atomic)
        logLines = nodes.count
        try openLog()
    }

    private func append(_ s: String) throws {
        do { try log?.write(contentsOf: Data(s.utf8)) } catch { throw MLXError("The disk could not be written", kind: "FileError") }
        logLines += 1
        if logLines > nodes.count * 4 + 5000 { try compact() }
    }

    private func detach(_ n: Node) {
        n.parent?.children?[n.name] = nil
        nodes[n.id] = nil
        used -= n.size
        for c in n.children.map({ Array($0.values) }) ?? [] { detach(c) }
    }

    // MARK: Paths

    /// Makes an absolute path with no `.` or `..`. Relative paths start at `base` and can climb above it only to `/`.
    static func normalize(_ path: String, base: String = "/") -> String {
        var out: [Substring] = []
        for c in ((path.hasPrefix("/") ? "" : base + "/") + path).split(separator: "/") {
            if c == "." { continue }
            if c == ".." { _ = out.popLast(); continue }
            out.append(c)
        }
        return "/" + out.joined(separator: "/")
    }
    static func parent(_ p: String) -> String { normalize(p + "/..") }
    static func name(_ p: String) -> String { p.split(separator: "/").last.map(String.init) ?? "/" }
    static func ext(_ p: String) -> String { let n = name(p); return n.lastIndex(of: ".").map { n[n.index(after: $0)...].lowercased() } ?? "" }
    static func contains(_ dir: String, _ path: String) -> Bool { dir == "/" || path == dir || path.hasPrefix(dir + "/") }

    private func find(_ path: String) -> Node? {
        var n = top
        for c in GridFS.normalize(path).split(separator: "/") {
            guard let next = n.children?[String(c)] else { return nil }
            n = next
        }
        return n
    }
    private func need(_ path: String) throws -> Node {
        guard let n = find(path) else { throw MLXError("\(path) does not exist", kind: "FileError") }
        return n
    }
    private func path(_ n: Node) -> String {
        var parts: [String] = [], x: Node? = n
        while let y = x, y.id != 0 { parts.append(y.name); x = y.parent }
        return "/" + parts.reversed().joined(separator: "/")
    }
    private func info(_ n: Node) -> Info {
        Info(path: path(n), name: n.name.isEmpty ? "/" : n.name, isDir: n.isDir, size: n.isDir ? size(n) : n.size, created: n.created, modified: n.modified, owner: n.owner)
    }
    private func size(_ n: Node) -> Int { n.children.map { $0.values.reduce(0) { $0 + size($1) } } ?? n.size }
    private func locked<T>(_ body: () throws -> T) rethrows -> T { lock.lock(); defer { lock.unlock() }; return try body() }
    private func changed(_ p: String) { onChange?(p) }

    // MARK: Operations

    func stat(_ path: String) -> Info? { locked { find(path).map(info) } }
    func exists(_ path: String) -> Bool { locked { find(path) != nil } }

    func list(_ path: String) throws -> [Info] {
        try locked {
            let n = try need(path)
            guard let c = n.children else { throw MLXError("\(path) is not a folder", kind: "FileError") }
            return c.values.map(info).sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        }
    }

    /// Every file below a folder, with paths relative to it.
    func walk(_ path: String) throws -> [String] {
        try locked {
            var out: [String] = []
            func go(_ n: Node, _ prefix: String) {
                for c in n.children!.values.sorted(by: { $0.name < $1.name }) { if c.isDir { go(c, prefix + c.name + "/") } else { out.append(prefix + c.name) } }
            }
            let n = try need(path)
            guard n.isDir else { throw MLXError("\(path) is not a folder", kind: "FileError") }
            go(n, "")
            return out
        }
    }

    func read(_ path: String) throws -> Data {
        try locked {
            let n = try need(path)
            guard !n.isDir else { throw MLXError("\(path) is a folder", kind: "FileError") }
            guard let b = n.blob else { return Data() }
            guard let d = try? Data(contentsOf: blobs.appendingPathComponent(String(b)), options: .mappedIfSafe) else { throw MLXError("\(path) could not be read", kind: "FileError") }
            return d
        }
    }
    func readText(_ path: String) throws -> String {
        guard let s = String(data: try read(path), encoding: .utf8) else { throw MLXError("\(path) is not a text file", kind: "FileError") }
        return s
    }

    private func checkName(_ n: String) throws {
        guard !n.isEmpty, n != ".", n != "..", !n.contains("/"), n.utf8.count <= 255, !n.unicodeScalars.contains(where: { $0.value < 32 }) else { throw MLXError("'\(n)' is not a valid name", kind: "FileError") }
    }

    func write(_ path: String, _ data: Data, owner: String = "kernel", append adding: Bool = false) throws {
        let p = GridFS.normalize(path)
        try locked {
            let old = find(p)
            guard old == nil || !old!.isDir else { throw MLXError("\(p) is a folder", kind: "FileError") }
            let content = adding && old != nil ? try read(p) + data : data
            guard used - (old?.size ?? 0) + content.count <= quota else { throw MLXError("Grid OS storage is full", kind: "StorageError") }
            guard p != "/" else { throw MLXError("/ is a folder", kind: "FileError") }
            let dir = try makeDirs(GridFS.parent(p), owner)
            let name = GridFS.name(p)
            try checkName(name)
            let blob = nextID
            nextID += 1
            do { try content.write(to: blobs.appendingPathComponent(String(blob)), options: .atomic) } catch { throw MLXError("The disk could not be written", kind: "FileError") }
            let n = old ?? Node(id: nextID, name: name, dir: false, owner: owner, now: GridFS.now())
            if old == nil { nextID += 1; n.parent = dir; dir.children![name] = n; nodes[n.id] = n }
            let previous = n.blob
            used += content.count - n.size
            n.blob = blob; n.size = content.count; n.modified = GridFS.now()
            try append(line(n))
            if let previous { try? FileManager.default.removeItem(at: blobs.appendingPathComponent(String(previous))) }
        }
        changed(p)
    }
    func write(_ path: String, _ text: String, owner: String = "kernel") throws { try write(path, Data(text.utf8), owner: owner) }

    private func makeDirs(_ path: String, _ owner: String) throws -> Node {
        var n = top
        for c in path.split(separator: "/").map(String.init) {
            if let next = n.children![c] {
                guard next.isDir else { throw MLXError("\(self.path(next)) is not a folder", kind: "FileError") }
                n = next
                continue
            }
            try checkName(c)
            let d = Node(id: nextID, name: c, dir: true, owner: owner, now: GridFS.now())
            nextID += 1
            d.parent = n
            n.children![c] = d
            nodes[d.id] = d
            try append(line(d))
            n = d
        }
        return n
    }
    func mkdir(_ path: String, owner: String = "kernel") throws {
        let p = GridFS.normalize(path)
        _ = try locked { try makeDirs(p, owner) }
        changed(p)
    }

    func remove(_ path: String) throws {
        let p = GridFS.normalize(path)
        try locked {
            let n = try need(p)
            guard n.id != 0 else { throw MLXError("/ cannot be deleted", kind: "FileError") }
            var dead: [Int] = []
            func collect(_ x: Node) { if let b = x.blob { dead.append(b) }; x.children?.values.forEach(collect) }
            collect(n)
            detach(n)
            try append(JSON.obj(["op": "del", "id": JSON(n.id)]).encoded() + "\n")
            for b in dead { try? FileManager.default.removeItem(at: blobs.appendingPathComponent(String(b))) }
        }
        changed(p)
    }

    func move(_ from: String, _ to: String, owner: String = "kernel") throws {
        let a = GridFS.normalize(from), b = GridFS.normalize(to)
        if a == b { return }
        try locked {
            let n = try need(a)
            guard n.id != 0, !GridFS.contains(a, b) else { throw MLXError("A folder cannot be moved into itself", kind: "FileError") }
            guard find(b) == nil else { throw MLXError("\(b) already exists", kind: "FileError") }
            try checkName(GridFS.name(b))
            let dir = try makeDirs(GridFS.parent(b), owner)
            n.parent?.children?[n.name] = nil
            n.name = GridFS.name(b)
            n.parent = dir
            dir.children![n.name] = n
            try append(line(n))
        }
        changed(a)
        changed(b)
    }

    func copy(_ from: String, _ to: String, owner: String = "kernel") throws {
        let a = GridFS.normalize(from), b = GridFS.normalize(to)
        guard let i = stat(a) else { throw MLXError("\(a) does not exist", kind: "FileError") }
        guard !GridFS.contains(a, b) else { throw MLXError("A folder cannot be copied into itself", kind: "FileError") }
        guard !exists(b) else { throw MLXError("\(b) already exists", kind: "FileError") }
        if !i.isDir { return try write(b, try read(a), owner: owner) }
        try mkdir(b, owner: owner)
        for c in try list(a) { try copy(c.path, b + "/" + c.name, owner: owner) }
    }

    /// A name in `dir` that is not taken yet: `Photo.jpg`, `Photo 2.jpg`, …
    func freeName(_ dir: String, _ name: String) -> String {
        guard exists(dir + "/" + name) else { return dir + "/" + name }
        let dot = name.lastIndex(of: ".") ?? name.endIndex
        for i in 2... where !exists("\(dir)/\(name[..<dot]) \(i)\(name[dot...])") { return "\(dir)/\(name[..<dot]) \(i)\(name[dot...])" }
        return dir + "/" + name
    }
}
