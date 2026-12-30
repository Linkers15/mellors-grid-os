import Foundation

/// Executes one process's code. A VM belongs to a single thread; only `stop()` may be called from others.
final class VM {
    weak var process: GridProcess?
    var currentFile = ""
    var onPrint: (String) -> Void = { print($0) }
    var loadSource: (String) throws -> (path: String, source: String) = { _ in throw MLXError("Imports are not available here", kind: "ImportError") }

    private var collector: [NodeObj] = []
    private var modules: [String: MapObj] = [:]
    private var loading: Set<String> = []
    private var callDepth = 0
    private var steps = 0
    private let lock = NSLock()
    private var stopped = false
    /// Date patterns are slow to compile, so formatters are kept per pattern.
    var formatters: [String: DateFormatter] = [:]

    /// Drawing commands collected while a canvas is being painted.
    var canvas: [JSON]?

    var heldScopes: [Scope] { roots + frames }

    static let maxDepth = 600
    static let maxString = 20_000_000

    /// Where running code keeps its variables, for counting memory.
    private var frames: [Scope] = []
    private var roots: [Scope] = []
    private var measureNow = false
    /// Counts and reports memory. Set by the process.
    var onMeasure: () -> Void = {}
    func requestMeasure() { lock.lock(); measureNow = true; lock.unlock() }
    func measureIfAsked() {
        lock.lock(); let m = measureNow; measureNow = false; lock.unlock()
        if m { onMeasure() }
    }

    func stop() { lock.lock(); stopped = true; lock.unlock() }
    var isStopped: Bool { lock.lock(); defer { lock.unlock() }; return stopped }

    @inline(__always) func tick() throws {
        steps &+= 1
        if steps & 511 == 0 {
            lock.lock(); let s = stopped, m = measureNow; lock.unlock()
            if s { throw MLXError.killed }
            if m { measureIfAsked() }
        }
    }

    // MARK: Running

    @discardableResult
    func run(_ program: Program) throws -> MapObj {
        let scope = Scope(nil), old = currentFile
        roots.append(scope)
        currentFile = program.file
        defer { currentFile = old }
        do { _ = try Block.run(program.body, scope, self) } catch var e as MLXError {
            if e.file.isEmpty { e.file = program.file }
            throw e
        }
        return MapObj(program.globals.sorted { $0.value < $1.value }.compactMap { k, i in i < scope.slots.count ? (k, scope.slots[i]) : nil })
    }

    func importModule(_ path: String, _ line: Int) throws -> MapObj {
        let (full, source) = try loadSource(path)
        if let m = modules[full] { return m }
        guard loading.insert(full).inserted else { throw MLXError("'\(path)' imports itself", kind: "ImportError", line: line) }
        defer { loading.remove(full) }
        let m = try run(try Parser.parse(source, file: full))
        modules[full] = m
        return m
    }

    // MARK: Building UI

    func emit(_ v: Value) {
        switch v {
        case .node(let n): collector.append(n)
        case .list(let l): for i in l.items { emit(i) }
        default: break
        }
    }
    /// Runs a block or view and returns the elements it created.
    func build(_ f: Value?, _ args: [Value] = []) throws -> [NodeObj] {
        guard let f, !f.isNull else { return [] }
        return VM.nodes(try call(f, Args(pos: args)))
    }
    static func nodes(_ v: Value) -> [NodeObj] {
        switch v {
        case .node(let n): return [n]
        case .list(let l): return l.items.flatMap(nodes)
        default: return []
        }
    }

    // MARK: Calls

    func call(_ f: Value, _ args: Args = Args()) throws -> Value {
        switch f {
        case .fn(let fn): return try invoke(fn, args)
        case .native(let n): return try callNative(n, args)
        case .type(let t): return try construct(t, args)
        default: throw MLXError("A \(f.typeName) cannot be called", kind: "TypeError")
        }
    }

    private func invoke(_ fn: FnObj, _ args: Args) throws -> Value {
        try tick()
        callDepth += 1
        defer { callDepth -= 1 }
        guard callDepth < VM.maxDepth else { throw MLXError("Too many nested calls (endless recursion?)", kind: "StackOverflow") }
        let d = fn.decl, s = Scope(fn.closure)
        s.slots.reserveCapacity(d.params.count + 2)
        if d.isMethod { s.slots.append(fn.receiver ?? .null) }
        var used = 0
        for (i, p) in d.params.enumerated() {
            if i < args.pos.count { s.slots.append(args.pos[i]) } else if let v = args.named[p.name] { s.slots.append(v); used += 1 } else if let b = args.block, p.name == "children" { s.slots.append(b) } else { s.slots.append(try p.fallback?.eval(s, self) ?? .null) }
        }
        if used < args.named.count, let bad = args.named.keys.first(where: { n in !d.params.contains { $0.name == n } }) {
            throw MLXError("'\(d.name)' has no parameter called '\(bad)'", kind: "TypeError")
        }
        let oldFile = currentFile
        currentFile = d.file
        frames.append(s)
        defer { currentFile = oldFile; frames.removeLast() }
        do {
            if d.isView {
                let outer = collector
                collector = []
                defer { collector = outer }
                if let e = d.expr { emit(try e.eval(s, self)) } else if case .ret(let v) = try Block.run(d.body, s, self) { emit(v) }
                return .list(ListObj(collector.map { .node($0) }))
            }
            if let e = d.expr { return try e.eval(s, self) }
            if case .ret(let v) = try Block.run(d.body, s, self) { return v }
            return .null
        } catch var e as MLXError {
            if e.line > 0, e.file.isEmpty { e.file = d.file }
            throw e
        }
    }

    func callNative(_ n: NativeFn, _ args: Args) throws -> Value {
        if let c = n.capability {
            guard let process else { throw MLXError("\(n.name) needs the Grid OS kernel", kind: "PermissionError") }
            try process.require(c, for: n.name)
        }
        var a = args
        if !a.named.isEmpty {
            for (i, p) in n.params.enumerated() {
                guard let v = a.named[p] else { continue }
                while a.pos.count <= i { a.pos.append(.null) }
                a.pos[i] = v
            }
        }
        return try n.body(self, a)
    }

    private func construct(_ t: TypeObj, _ args: Args) throws -> Value {
        let m = MapObj()
        m.type = t
        var chain = [t]
        while let p = chain.last!.parent { chain.append(p) }
        let fields = chain.reversed().flatMap { t in t.decl.fields.map { ($0, t.scope) } }
        let initializer = t.method("init")
        for (i, (f, scope)) in fields.enumerated() {
            if initializer == nil, i < args.pos.count { m[f.name] = args.pos[i] } else if initializer == nil, let v = args.named[f.name] { m[f.name] = v } else { m[f.name] = try f.fallback?.eval(scope, self) ?? .null }
        }
        if let initializer { _ = try invoke(FnObj(initializer.decl, initializer.closure, .map(m)), args) } else if let bad = args.named.keys.first(where: { n in !fields.contains { $0.0.name == n } }) {
            throw MLXError("\(t.name) has no field called '\(bad)'", kind: "TypeError")
        }
        return .map(m)
    }

    func callMethod(_ recv: Value, _ name: String, _ args: Args, _ line: Int) throws -> Value {
        switch recv {
        case .api(let a):
            guard let f = APIRegistry.lookup(a, name) else { throw MLXError("The \(a) API has no '\(name)'", kind: "NameError", line: line) }
            return try callNative(f, args)
        case .map(let m):
            // Data that happens to share a method's name does not hide the method.
            if let f = m[name], f.isCallable { return try call(f, args) }
            if let f = m.type?.method(name) { return try invoke(FnObj(f.decl, f.closure, recv), args) }
        case .null: throw MLXError("Cannot call '\(name)' on null", kind: "NullError", line: line)
        default: break
        }
        if let v = try Builtins.method(recv, name, args, self) { return v }
        // `list.last()` for `list.last`.
        if args.pos.isEmpty, args.named.isEmpty, args.block == nil, ["first", "last", "length", "count", "size"].contains(name), case .list = recv { return try member(recv, name, line) }
        throw MLXError("A \(recv.typeName) has no method '\(name)'", kind: "NameError", line: line)
    }

    func member(_ o: Value, _ name: String, _ line: Int) throws -> Value {
        switch o {
        case .map(let m):
            if let v = m[name] { return v }
            if let f = m.type?.method(name) { return .fn(FnObj(f.decl, f.closure, o)) }
            return .null
        case .api(let a):
            if let c = APIRegistry.constants[a]?[name] { return c }
            if let f = APIRegistry.lookup(a, name) { return .native(f) }
        case .str(let s): if name == "length" { return .num(Double(s.count)) }
        case .list(let l):
            switch name {
            case "length", "count", "size": return .num(Double(l.items.count))
            case "first": return l.items.first ?? .null
            case "last": return l.items.last ?? .null
            default: break
            }
        case .null: throw MLXError("Cannot read '\(name)' of null", kind: "NullError", line: line)
        default: break
        }
        throw MLXError("A \(o.typeName) has no property '\(name)'", kind: "NameError", line: line)
    }

    func index(_ o: Value, _ i: Value, _ line: Int) throws -> Value {
        switch (o, i) {
        case (.list(let l), .num(let n)):
            let k = n.safeInt < 0 ? l.items.count + n.safeInt : n.safeInt
            return k >= 0 && k < l.items.count ? l.items[k] : .null
        case (.map(let m), _): return m[i.display()] ?? .null
        case (.str(let s), .num(let n)):
            let k = n.safeInt < 0 ? s.count + n.safeInt : n.safeInt
            guard k >= 0, k < s.count else { return .null }
            return .str(String(s[s.index(s.startIndex, offsetBy: k)]))
        case (.null, _): throw MLXError("Cannot index null", kind: "NullError", line: line)
        default: throw MLXError("Cannot index a \(o.typeName) with a \(i.typeName)", kind: "TypeError", line: line)
        }
    }

    func iterate(_ v: Value, _ line: Int) throws -> [Value] {
        switch v {
        case .list(let l): return l.items
        case .str(let s): return s.map { .str(String($0)) }
        case .map(let m): return m.keys.map { .str($0) }
        case .null: return []
        default: throw MLXError("Cannot loop over a \(v.typeName)", kind: "TypeError", line: line)
        }
    }
}

// MARK: Memory

extension VM {
    /// Roughly how many bytes everything these values can reach takes up. Shared values count once.
    func measure(_ extra: [Value]) -> Int {
        var seen: Set<ObjectIdentifier> = [], total = 0, todo = extra, scopes = heldScopes
        func text(_ s: String) { let n = s.utf8.count; if n > 15 { total += n + 32 } }
        while true {
            if let v = todo.popLast() {
                switch v {
                case .null, .bool, .num, .native, .type, .api: break
                case .str(let s): text(s)
                case .list(let l) where seen.insert(ObjectIdentifier(l)).inserted:
                    total += 64 + l.items.count * 24
                    todo += l.items
                case .map(let m) where seen.insert(ObjectIdentifier(m)).inserted:
                    total += 128 + m.count * 80
                    for k in m.keys { text(k); todo.append(m[k]!) }
                case .fn(let f) where seen.insert(ObjectIdentifier(f)).inserted:
                    total += 64
                    scopes.append(f.closure)
                    if let r = f.receiver { todo.append(r) }
                case .node(let n) where seen.insert(ObjectIdentifier(n)).inserted:
                    total += 96 + n.props.count * 64
                    todo += n.props.values
                    todo += n.children.map { .node($0) }
                default: break
                }
            } else if let s = scopes.popLast() {
                guard seen.insert(ObjectIdentifier(s)).inserted else { continue }
                total += 48 + s.slots.count * 24
                todo += s.slots
                if let p = s.parent { scopes.append(p) }
            } else { return total }
        }
    }
}
