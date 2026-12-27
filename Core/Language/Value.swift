import Foundation

enum Value {
    case null
    case bool(Bool)
    case num(Double)
    case str(String)
    case list(ListObj)
    case map(MapObj)
    case fn(FnObj)
    case native(NativeFn)
    case node(NodeObj)
    case type(TypeObj)
    case api(String)

    var truthy: Bool {
        switch self {
        case .null: return false
        case .bool(let b): return b
        case .num(let n): return n != 0
        case .str(let s): return !s.isEmpty
        default: return true
        }
    }

    var typeName: String {
        switch self {
        case .null: return "null"
        case .bool: return "bool"
        case .num: return "number"
        case .str: return "string"
        case .list: return "list"
        case .map(let m): return m.type?.name ?? "map"
        case .fn, .native: return "function"
        case .node: return "node"
        case .type: return "type"
        case .api: return "api"
        }
    }

    var isCallable: Bool {
        switch self {
        case .fn, .native, .type: return true
        default: return false
        }
    }
    var isNull: Bool { if case .null = self { return true }; return false }
}

final class ListObj {
    var items: [Value]
    init(_ items: [Value]) { self.items = items }
}

/// Insertion-ordered map. Instances of a `type` are maps with a `type` attached.
final class MapObj {
    private(set) var keys: [String] = []
    private var dict: [String: Value] = [:]
    var type: TypeObj?

    init() {}
    init(_ pairs: [(String, Value)]) { for (k, v) in pairs { self[k] = v } }

    var count: Int { keys.count }
    func has(_ k: String) -> Bool { dict[k] != nil }
    func remove(_ k: String) {
        if dict.removeValue(forKey: k) != nil { keys.removeAll { $0 == k } }
    }
    subscript(_ k: String) -> Value? {
        get { dict[k] }
        set {
            guard let newValue else { remove(k); return }
            if dict.updateValue(newValue, forKey: k) == nil { keys.append(k) }
        }
    }
}

final class FnObj {
    let decl: FnDecl
    let closure: Scope
    let receiver: Value?
    init(_ decl: FnDecl, _ closure: Scope, _ receiver: Value? = nil) { self.decl = decl; self.closure = closure; self.receiver = receiver }
}

final class TypeObj {
    let name: String
    let parent: TypeObj?
    let decl: TypeDecl
    let scope: Scope
    init(_ decl: TypeDecl, _ parent: TypeObj?, _ scope: Scope) { name = decl.name; self.decl = decl; self.parent = parent; self.scope = scope }

    func method(_ n: String) -> FnObj? {
        if let m = decl.methods[n] { return FnObj(m, scope) }
        return parent?.method(n)
    }
    func isOrInherits(_ t: TypeObj) -> Bool { self === t || (parent?.isOrInherits(t) ?? false) }
}

/// An immutable UI element. Scripts create these through the `ui`, `gfx`, `web` and `camera` APIs.
final class NodeObj {
    let kind: String
    let props: [String: Value]
    let children: [NodeObj]
    init(_ kind: String, _ props: [String: Value], _ children: [NodeObj] = []) { self.kind = kind; self.props = props; self.children = children }
}

struct Args {
    var pos: [Value] = []
    var named: [String: Value] = [:]
    var block: Value?

    subscript(_ i: Int) -> Value { i < pos.count ? pos[i] : .null }

    private func fail(_ i: Int, _ want: String) -> MLXError { MLXError("Argument \(i + 1) should be a \(want), got \(self[i].typeName)", kind: "TypeError") }
    func str(_ i: Int) throws -> String {
        switch self[i] {
        case .str(let s): return s
        case .num(let n): return formatNumber(n)
        default: throw fail(i, "string")
        }
    }
    func num(_ i: Int) throws -> Double { if case .num(let n) = self[i] { return n }; throw fail(i, "number") }
    func int(_ i: Int) throws -> Int { try num(i).safeInt }
    func fn(_ i: Int) throws -> Value { if self[i].isCallable { return self[i] }; throw fail(i, "function") }
    func list(_ i: Int) throws -> [Value] { if case .list(let l) = self[i] { return l.items }; throw fail(i, "list") }
    func optStr(_ i: Int) throws -> String? { self[i].isNull ? nil : try str(i) }
    func optNum(_ i: Int) throws -> Double? { self[i].isNull ? nil : try num(i) }
}

final class NativeFn {
    let name: String
    let params: [String]
    let capability: Capability?
    let body: (VM, Args) throws -> Value
    init(_ name: String, _ params: [String], _ capability: Capability? = nil, _ body: @escaping (VM, Args) throws -> Value) {
        self.name = name; self.params = params; self.capability = capability; self.body = body
    }
}

final class Scope {
    var slots: [Value] = []
    let parent: Scope?
    init(_ parent: Scope?) { self.parent = parent }
}

struct MLXError: Error, CustomStringConvertible {
    var message: String
    var kind: String
    var line: Int
    var file: String
    var value: Value?

    init(_ message: String, kind: String = "Error", line: Int = 0, file: String = "", value: Value? = nil) {
        self.message = message; self.kind = kind; self.line = line; self.file = file; self.value = value
    }
    static let killed = MLXError("Process was stopped", kind: "Killed")
    var isKill: Bool { kind == "Killed" }
    var description: String {
        let place = line > 0 ? " (\(file.isEmpty ? "line " : file + ":")\(line))" : ""
        return "\(kind): \(message)\(place)"
    }
}

// MARK: Conversion

extension Value {
    init(_ j: JSON) {
        switch j {
        case .null: self = .null
        case .bool(let b): self = .bool(b)
        case .num(let n): self = .num(n)
        case .str(let s): self = .str(s)
        case .arr(let a): self = .list(ListObj(a.map(Value.init)))
        case .obj(let o): self = .map(MapObj(o.keys.sorted().map { ($0, Value(o[$0]!)) }))
        }
    }

    func json(_ depth: Int = 0) throws -> JSON {
        guard depth < 100 else { throw MLXError("Value is nested too deeply (does it contain itself?)", kind: "ValueError") }
        switch self {
        case .null, .fn, .native, .node, .type, .api: return .null
        case .bool(let b): return .bool(b)
        case .num(let n): return .num(n)
        case .str(let s): return .str(s)
        case .list(let l): return .arr(try l.items.map { try $0.json(depth + 1) })
        case .map(let m):
            var o: [String: JSON] = [:]
            for k in m.keys where !m[k]!.isCallable { o[k] = try m[k]!.json(depth + 1) }
            return .obj(o)
        }
    }

    /// Text used by print, string interpolation and `+`.
    func display(_ depth: Int = 0) -> String {
        switch self {
        case .null: return "null"
        case .bool(let b): return b ? "true" : "false"
        case .num(let n): return formatNumber(n)
        case .str(let s):
            if depth == 0 { return s }
            var q = ""
            JSON.quote(s, &q)
            return q
        case .list(let l): return depth > 6 ? "[…]" : "[" + l.items.map { $0.display(depth + 1) }.joined(separator: ", ") + "]"
        case .map(let m):
            let prefix = m.type.map { $0.name + " " } ?? ""
            return depth > 6 ? "{…}" : prefix + "{" + m.keys.map { "\($0): \(m[$0]!.display(depth + 1))" }.joined(separator: ", ") + "}"
        case .fn(let f): return "<fn \(f.decl.name)>"
        case .native(let f): return "<fn \(f.name)>"
        case .node(let n): return "<ui.\(n.kind)>"
        case .type(let t): return "<type \(t.name)>"
        case .api(let a): return "<api \(a)>"
        }
    }

    func equals(_ o: Value, _ depth: Int = 0) -> Bool {
        switch (self, o) {
        case (.null, .null): return true
        case (.bool(let a), .bool(let b)): return a == b
        case (.num(let a), .num(let b)): return a == b
        case (.str(let a), .str(let b)): return a == b
        case (.list(let a), .list(let b)):
            if a === b { return true }
            guard depth < 50, a.items.count == b.items.count else { return false }
            return zip(a.items, b.items).allSatisfy { $0.equals($1, depth + 1) }
        case (.map(let a), .map(let b)):
            if a === b { return true }
            guard depth < 50, a.count == b.count, a.type === b.type else { return false }
            return a.keys.allSatisfy { k in b[k].map { a[k]!.equals($0, depth + 1) } ?? false }
        case (.fn(let a), .fn(let b)): return a === b
        case (.native(let a), .native(let b)): return a === b
        case (.node(let a), .node(let b)): return a === b
        case (.type(let a), .type(let b)): return a === b
        case (.api(let a), .api(let b)): return a == b
        default: return false
        }
    }
}
