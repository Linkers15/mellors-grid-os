import Foundation

enum Builtins {
    private static let functions: [String: NativeFn] = Dictionary(uniqueKeysWithValues: [
        NativeFn("print", ["values"]) { vm, a in vm.onPrint(a.pos.map { $0.display() }.joined(separator: " ")); return .null },
        NativeFn("typeof", ["value"]) { _, a in .str(a[0].typeName) },
        NativeFn("str", ["value"]) { _, a in .str(a[0].display()) },
        NativeFn("num", ["value", "fallback"]) { _, a in
            switch a[0] {
            case .num: return a[0]
            case .bool(let b): return .num(b ? 1 : 0)
            case .str(let s): return Double(s.trimmingCharacters(in: .whitespaces)).flatMap { $0.isFinite ? .num($0) : nil } ?? (a.pos.count > 1 ? a[1] : .num(0))
            default: return a.pos.count > 1 ? a[1] : .num(0)
            }
        },
        NativeFn("len", ["value"]) { _, a in
            switch a[0] {
            case .str(let s): return .num(Double(s.count))
            case .list(let l): return .num(Double(l.items.count))
            case .map(let m): return .num(Double(m.count))
            default: return .num(0)
            }
        },
        NativeFn("error", ["message", "kind"]) { _, a in .map(MapObj([("message", .str(a[0].display())), ("kind", .str(try a.optStr(1) ?? "Error"))])) },
    ].map { ($0.name, $0) })

    static let names: [String] = functions.keys + APIRegistry.coreNames

    static func global(_ n: String) -> Value? {
        if let f = functions[n] { return .native(f) }
        return APIRegistry.coreNames.contains(n) ? .api(n) : nil
    }

    private static func n(_ i: Int) -> Value { .num(Double(i)) }
    private static func list(_ v: [Value]) -> Value { .list(ListObj(v)) }

    private static func slice(_ count: Int, _ a: Args) throws -> Range<Int> {
        func fix(_ x: Int) -> Int { max(0, min(count, x < 0 ? count + x : x)) }
        let lo = fix(try a.optNum(0)?.safeInt ?? 0), hi = fix(try a.optNum(1)?.safeInt ?? count)
        return lo..<max(lo, hi)
    }

    private static func regex(_ p: String) throws -> NSRegularExpression {
        do { return try NSRegularExpression(pattern: p) } catch { throw MLXError("Invalid pattern '\(p)'", kind: "ValueError") }
    }

    static func compare(_ x: Value, _ y: Value) throws -> Bool {
        switch (x, y) {
        case (.num(let a), .num(let b)): return a < b
        case (.null, .null): return false
        case (.null, _): return true
        case (_, .null): return false
        default: return x.display().localizedStandardCompare(y.display()) == .orderedAscending
        }
    }

    static func method(_ recv: Value, _ name: String, _ a: Args, _ vm: VM) throws -> Value? {
        if name == "toJSON", recv.typeName != "node" { return .str(try recv.json().encoded()) }
        if name == "toString" { return .str(recv.display()) }
        if name == "isEmpty" {
            switch recv {
            case .str(let s): return .bool(s.isEmpty)
            case .list(let l): return .bool(l.items.isEmpty)
            case .map(let m): return .bool(m.count == 0)
            default: break
            }
        }
        switch recv {
        case .str(let s): return try string(s, name, a, vm)
        case .list(let l): return try listMethod(l, name, a, vm)
        case .map(let m): return try mapMethod(m, name, a, vm)
        case .num(let x):
            switch name {
            case "round":
                let p = Foundation.pow(10, Double(max(0, min(15, try a.optNum(0)?.safeInt ?? 0))))
                return .num((x * p).rounded() / p)
            case "fixed": return .str(String(format: "%.\(max(0, min(20, try a.optNum(0)?.safeInt ?? 0)))f", x))
            case "floor": return .num(x.rounded(.down))
            case "ceil": return .num(x.rounded(.up))
            case "abs": return .num(abs(x))
            case "clamp": return .num(max(try a.num(0), min(try a.num(1), x)))
            default: return nil
            }
        default: return nil
        }
    }

    private static func string(_ s: String, _ name: String, _ a: Args, _ vm: VM) throws -> Value? {
        switch name {
        case "upper": return .str(s.uppercased())
        case "lower": return .str(s.lowercased())
        case "trim": return .str(s.trimmingCharacters(in: .whitespacesAndNewlines))
        case "split":
            let sep = try a.optStr(0) ?? " "
            return list(sep.isEmpty ? s.map { .str(String($0)) } : s.components(separatedBy: sep).map { .str($0) })
        case "lines":
            var out: [Value] = []
            s.enumerateLines { l, _ in out.append(.str(l)) }
            return list(out)
        case "chars": return list(s.map { .str(String($0)) })
        case "contains": let x = try a.str(0); return .bool(x.isEmpty || s.contains(x))
        case "startsWith": return .bool(s.hasPrefix(try a.str(0)))
        case "endsWith": return .bool(s.hasSuffix(try a.str(0)))
        case "replace": return .str(s.replacingOccurrences(of: try a.str(0), with: try a.str(1)))
        case "slice":
            let r = try slice(s.count, a)
            return .str(String(s.dropFirst(r.lowerBound).prefix(r.count)))
        case "indexOf":
            guard let r = s.range(of: try a.str(0)) else { return n(-1) }
            return n(s.distance(from: s.startIndex, to: r.lowerBound))
        case "repeat":
            let c = max(0, try a.int(0))
            guard Double(c) * Double(s.utf8.count) < Double(VM.maxString) else { throw MLXError("The repeated string would be too large", kind: "ValueError") }
            return .str(String(repeating: s, count: c))
        case "padStart", "padEnd":
            let pad = try a.optStr(1) ?? " ", need = min(VM.maxString, try a.int(0)) - s.count
            guard need > 0, !pad.isEmpty else { return .str(s) }
            let fill = String(String(repeating: pad, count: need / pad.count + 1).prefix(need))
            return .str(name == "padStart" ? fill + s : s + fill)
        case "fixed", "round", "floor", "ceil": // Text that is a number, as in `str(total).fixed(2)`.
            guard let x = Double(s) else { return nil }
            return try method(.num(x), name, a, vm)
        case "code": return .num(Double(s.unicodeScalars.first?.value ?? 0))
        case "matches": // Every match; each is a list of the whole match followed by its groups.
            let ns = s as NSString
            return list(try regex(try a.str(0)).matches(in: s, range: NSRange(location: 0, length: ns.length)).map { m in
                list((0..<m.numberOfRanges).map { m.range(at: $0).location == NSNotFound ? .null : .str(ns.substring(with: m.range(at: $0))) })
            })
        case "test": return .bool(try regex(try a.str(0)).firstMatch(in: s, range: NSRange(location: 0, length: (s as NSString).length)) != nil)
        // Text also works as a list of its letters.
        case "map", "filter", "each", "find", "findIndex", "some", "every", "reduce", "reverse", "join", "unique": return try listMethod(ListObj(s.map { .str(String($0)) }), name, a, vm)
        default: return nil
        }
    }

    private static func listMethod(_ l: ListObj, _ name: String, _ a: Args, _ vm: VM) throws -> Value? {
        let items = l.items // A snapshot, so callbacks may change the list safely.
        func f(_ x: Value, _ i: Int) throws -> Value { try vm.call(try a.fn(0), Args(pos: [x, n(i)])) }
        switch name {
        case "push": l.items += a.pos; return recvList(l)
        case "pop": return l.items.popLast() ?? .null
        case "shift": return l.items.isEmpty ? .null : l.items.removeFirst()
        case "unshift": l.items.insert(contentsOf: a.pos, at: 0); return recvList(l)
        case "insert": l.items.insert(a[1], at: max(0, min(items.count, try a.int(0)))); return recvList(l)
        case "removeAt":
            let k = try a.int(0) < 0 ? items.count + a.int(0) : a.int(0)
            return k >= 0 && k < items.count ? l.items.remove(at: k) : .null
        case "remove":
            guard let k = items.firstIndex(where: { $0.equals(a[0]) }) else { return .bool(false) }
            l.items.remove(at: k)
            return .bool(true)
        case "clear": l.items = []; return recvList(l)
        case "map": return list(try items.enumerated().map { try f($1, $0) })
        case "filter": return list(try items.enumerated().filter { try f($1, $0).truthy }.map(\.element))
        case "each": for (i, x) in items.enumerated() { _ = try f(x, i) }; return .null
        case "find": for (i, x) in items.enumerated() where try f(x, i).truthy { return x }; return .null
        case "findIndex": for (i, x) in items.enumerated() where try f(x, i).truthy { return n(i) }; return n(-1)
        case "some": for (i, x) in items.enumerated() where try f(x, i).truthy { return .bool(true) }; return .bool(false)
        case "every": for (i, x) in items.enumerated() where try !f(x, i).truthy { return .bool(false) }; return .bool(true)
        case "reduce":
            var acc = a[1]
            for (i, x) in items.enumerated() { acc = try vm.call(try a.fn(0), Args(pos: [acc, x, n(i)])) }
            return acc
        case "sort": // Returns a new list. The optional function gives a sort key, or compares when it takes two values.
            guard a[0].isCallable else { return list(try items.sorted(by: compare)) }
            if case .fn(let fn) = a[0], fn.decl.params.count == 2 {
                return list(try items.sorted {
                    switch try vm.call(a[0], Args(pos: [$0, $1])) {
                    case .num(let x): return x < 0
                    case let v: return v.truthy
                    }
                })
            }
            let keyed = try items.map { (try vm.call(a[0], Args(pos: [$0])), $0) }
            return list(try keyed.sorted { try compare($0.0, $1.0) }.map(\.1))
        case "reverse": return list(items.reversed())
        case "join": return .str(items.map { $0.display() }.joined(separator: try a.optStr(0) ?? ", "))
        case "slice": return list(Array(items[try slice(items.count, a)]))
        case "indexOf": return n(items.firstIndex { $0.equals(a[0]) } ?? -1)
        case "contains": return .bool(items.contains { $0.equals(a[0]) })
        case "concat": return list(items + (try a.list(0)))
        case "copy": return list(items)
        case "flat": return list(items.flatMap { v -> [Value] in if case .list(let x) = v { return x.items }; return [v] })
        case "unique":
            var out: [Value] = []
            for x in items where !out.contains(where: { $0.equals(x) }) { out.append(x) }
            return list(out)
        case "sum": return .num(items.reduce(0) { if case .num(let x) = $1 { return $0 + x }; if case .str(let t) = $1, let x = Double(t.trimmingCharacters(in: .whitespaces)) { return $0 + x }; return $0 })
        case "min": return try items.min(by: compare) ?? .null
        case "max": return try items.max(by: compare) ?? .null
        default: return nil
        }
    }
    private static func recvList(_ l: ListObj) -> Value { .list(l) }

    private static func mapMethod(_ m: MapObj, _ name: String, _ a: Args, _ vm: VM) throws -> Value? {
        switch name {
        case "keys": return list(m.keys.map { .str($0) })
        case "values": return list(m.keys.map { m[$0]! })
        case "entries": return list(m.keys.map { list([.str($0), m[$0]!]) })
        case "size": return n(m.count)
        case "has": return .bool(m.has(try a.str(0)))
        case "get": return m[try a.str(0)] ?? a[1]
        case "set": m[try a.str(0)] = a[1]; return .map(m)
        case "delete": let k = try a.str(0), had = m.has(k); m.remove(k); return .bool(had)
        case "copy", "merge":
            let c = MapObj(m.keys.map { ($0, m[$0]!) })
            c.type = m.type
            if case .map(let o) = a[0] { for k in o.keys { c[k] = o[k] } }
            return .map(c)
        default: return nil
        }
    }
}
