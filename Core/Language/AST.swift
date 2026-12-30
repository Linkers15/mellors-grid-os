import Foundation

// The syntax tree is directly executable. Names are resolved to (depth, slot) while parsing,
// so running code never looks variables up by name.

enum Flow {
    case next, brk, cont
    case ret(Value)
}

class Expr {
    let line: Int
    init(_ line: Int) { self.line = line }
    func eval(_ s: Scope, _ vm: VM) throws -> Value { .null }
}

class Stmt {
    let line: Int
    init(_ line: Int) { self.line = line }
    func exec(_ s: Scope, _ vm: VM) throws -> Flow { .next }
}

final class FnDecl {
    struct Param { let name: String; let fallback: Expr? }
    let name: String
    var params: [Param] = []
    var body: [Stmt] = []
    var expr: Expr?
    var isView = false
    var isMethod = false
    var file = ""
    init(_ name: String) { self.name = name }
}

final class TypeDecl {
    let name: String
    var parent: Expr?
    var fields: [FnDecl.Param] = []
    var methods: [String: FnDecl] = [:]
    init(_ name: String) { self.name = name }
}

// MARK: Expressions

final class ConstExpr: Expr {
    let v: Value
    init(_ v: Value, _ line: Int) { self.v = v; super.init(line) }
    override func eval(_ s: Scope, _ vm: VM) throws -> Value { v }
}

final class TextExpr: Expr {
    let parts: [Expr]
    init(_ p: [Expr], _ line: Int) { parts = p; super.init(line) }
    override func eval(_ s: Scope, _ vm: VM) throws -> Value { .str(try parts.map { try $0.eval(s, vm).display() }.joined()) }
}

final class VarExpr: Expr {
    let name: String, depth: Int, slot: Int
    init(_ name: String, _ depth: Int, _ slot: Int, _ line: Int) { self.name = name; self.depth = depth; self.slot = slot; super.init(line) }
    @inline(__always) func scope(_ s: Scope) -> Scope {
        var x = s
        for _ in 0..<depth { x = x.parent! }
        return x
    }
    override func eval(_ s: Scope, _ vm: VM) throws -> Value {
        let sc = scope(s)
        guard slot < sc.slots.count else { throw MLXError("'\(name)' is used before it is set", kind: "NameError", line: line) }
        return sc.slots[slot]
    }
}

final class ListExpr: Expr {
    let items: [Expr]
    init(_ i: [Expr], _ line: Int) { items = i; super.init(line) }
    override func eval(_ s: Scope, _ vm: VM) throws -> Value {
        var out: [Value] = []
        out.reserveCapacity(items.count)
        for i in items {
            if let sp = i as? SpreadExpr { out += try vm.iterate(try sp.inner.eval(s, vm), line) } else { out.append(try i.eval(s, vm)) }
        }
        return .list(ListObj(out))
    }
}

final class SpreadExpr: Expr {
    let inner: Expr
    init(_ e: Expr, _ line: Int) { inner = e; super.init(line) }
}

final class MapExpr: Expr {
    let pairs: [(Expr?, Expr)]
    init(_ p: [(Expr?, Expr)], _ line: Int) { pairs = p; super.init(line) }
    override func eval(_ s: Scope, _ vm: VM) throws -> Value {
        let m = MapObj()
        for (k, v) in pairs {
            if let k { m[try k.eval(s, vm).display()] = try v.eval(s, vm); continue }
            switch try v.eval(s, vm) {
            case .map(let o): for k in o.keys { m[k] = o[k] }
            case .null: break
            case let x: throw MLXError("Cannot spread a \(x.typeName) into a map", kind: "TypeError", line: line)
            }
        }
        return .map(m)
    }
}

final class FnExpr: Expr {
    let decl: FnDecl
    init(_ d: FnDecl, _ line: Int) { decl = d; super.init(line) }
    override func eval(_ s: Scope, _ vm: VM) throws -> Value { .fn(FnObj(decl, s)) }
}

final class MemberExpr: Expr {
    let obj: Expr, name: String, optional: Bool
    init(_ o: Expr, _ n: String, _ opt: Bool, _ line: Int) { obj = o; name = n; optional = opt; super.init(line) }
    override func eval(_ s: Scope, _ vm: VM) throws -> Value {
        let o = try obj.eval(s, vm)
        if optional, o.isNull { return .null }
        return try vm.member(o, name, line)
    }
}

final class IndexExpr: Expr {
    let obj: Expr, index: Expr
    init(_ o: Expr, _ i: Expr, _ line: Int) { obj = o; index = i; super.init(line) }
    override func eval(_ s: Scope, _ vm: VM) throws -> Value { try vm.index(try obj.eval(s, vm), try index.eval(s, vm), line) }
}

final class CallExpr: Expr {
    let callee: Expr, args: [Expr], named: [(String, Expr)]
    let block: FnDecl?
    init(_ c: Expr, _ a: [Expr], _ n: [(String, Expr)], _ b: FnDecl?, _ line: Int) { callee = c; args = a; named = n; block = b; super.init(line) }

    override func eval(_ s: Scope, _ vm: VM) throws -> Value {
        var f: Value = .null, recv: Value = .null
        let member = callee as? MemberExpr
        if let member {
            recv = try member.obj.eval(s, vm)
            if member.optional, recv.isNull { return .null }
        } else {
            f = try callee.eval(s, vm)
        }
        var a = Args()
        a.pos.reserveCapacity(args.count)
        for e in args {
            if let sp = e as? SpreadExpr { a.pos += try vm.iterate(try sp.inner.eval(s, vm), line) } else { a.pos.append(try e.eval(s, vm)) }
        }
        for (k, e) in named { a.named[k] = try e.eval(s, vm) }
        if let block { a.block = .fn(FnObj(block, s)) }
        do {
            return try member != nil ? vm.callMethod(recv, member!.name, a, line) : vm.call(f, a)
        } catch var e as MLXError {
            if e.line == 0 { e.line = line; e.file = vm.currentFile }
            throw e
        }
    }
}

final class UnaryExpr: Expr {
    let op: String, e: Expr
    init(_ op: String, _ e: Expr, _ line: Int) { self.op = op; self.e = e; super.init(line) }
    override func eval(_ s: Scope, _ vm: VM) throws -> Value {
        let v = try e.eval(s, vm)
        if op == "!" { return .bool(!v.truthy) }
        guard case .num(let n) = v else { throw MLXError("Cannot negate a \(v.typeName)", kind: "TypeError", line: line) }
        return .num(-n)
    }
}

enum BinOp: String {
    case add = "+", sub = "-", mul = "*", div = "/", mod = "%", pow = "**"
    case eq = "==", ne = "!=", lt = "<", le = "<=", gt = ">", ge = ">="
    case isIn = "in", isA = "is"
}

final class BinaryExpr: Expr {
    let op: BinOp, l: Expr, r: Expr
    init(_ op: BinOp, _ l: Expr, _ r: Expr, _ line: Int) { self.op = op; self.l = l; self.r = r; super.init(line) }
    override func eval(_ s: Scope, _ vm: VM) throws -> Value { try BinaryExpr.apply(op, try l.eval(s, vm), try r.eval(s, vm), line) }

    static func apply(_ op: BinOp, _ a: Value, _ b: Value, _ line: Int) throws -> Value {
        if case .num(let x) = a, case .num(let y) = b {
            switch op {
            case .add: return .num(x + y)
            case .sub: return .num(x - y)
            case .mul: return .num(x * y)
            case .div: return .num(x / y)
            case .mod: let m = x.truncatingRemainder(dividingBy: y); return .num(m != 0 && (m < 0) != (y < 0) ? m + y : m)
            case .pow: return .num(Foundation.pow(x, y))
            case .eq: return .bool(x == y)
            case .ne: return .bool(x != y)
            case .lt: return .bool(x < y)
            case .le: return .bool(x <= y)
            case .gt: return .bool(x > y)
            case .ge: return .bool(x >= y)
            default: break
            }
        }
        // What people type arrives as text, so text that is a number works in sums and comparisons with numbers.
        if [.sub, .mul, .div, .mod, .pow, .lt, .le, .gt, .ge].contains(op) {
            switch (a, b) {
            // Nothing is neither more nor less than a number.
            case (.null, .num) where [.lt, .le, .gt, .ge].contains(op), (.num, .null) where [.lt, .le, .gt, .ge].contains(op): return .bool(false)
            // An emptied number field counts as 0. Other text is neither more nor less than a number.
            case (.str(""), .num): return try apply(op, .num(0), b, line)
            case (.num, .str("")): return try apply(op, a, .num(0), line)
            case (.num, .str(let s)): if let n = Double(s) { return try apply(op, a, .num(n), line) } else if [.lt, .le, .gt, .ge].contains(op) { return .bool(false) }
            case (.str(let s), .num): if let n = Double(s) { return try apply(op, .num(n), b, line) } else if [.lt, .le, .gt, .ge].contains(op) { return .bool(false) }
            case (.str(let s), .str(let t)) where [.sub, .mul, .div, .mod, .pow].contains(op): if let n = Double(s), let m = Double(t) { return try apply(op, .num(n), .num(m), line) }
            default: break
            }
        }
        switch (op, a, b) {
        case (.eq, _, _): return .bool(a.equals(b))
        case (.ne, _, _): return .bool(!a.equals(b))
        case (.add, .str(let x), _): return .str(x + b.display())
        case (.add, _, .str(let y)): return .str(a.display() + y)
        case (.add, .list(let x), .list(let y)): return .list(ListObj(x.items + y.items))
        case (.lt, .str(let x), .str(let y)): return .bool(x < y)
        case (.le, .str(let x), .str(let y)): return .bool(x <= y)
        case (.gt, .str(let x), .str(let y)): return .bool(x > y)
        case (.ge, .str(let x), .str(let y)): return .bool(x >= y)
        case (.isIn, _, .list(let l)): return .bool(l.items.contains { $0.equals(a) })
        case (.isIn, _, .map(let m)): return .bool(m.has(a.display()))
        case (.isIn, .str(let x), .str(let y)): return .bool(y.contains(x))
        case (.isA, .map(let m), .type(let t)): return .bool(m.type?.isOrInherits(t) ?? false)
        case (.isA, _, .type): return .bool(false)
        case (.isA, _, .str(let n)): return .bool(a.typeName == n)
        default: throw MLXError("Cannot use '\(op.rawValue)' with \(a.typeName) and \(b.typeName)", kind: "TypeError", line: line)
        }
    }
}

final class LogicExpr: Expr {
    let op: String, l: Expr, r: Expr
    init(_ op: String, _ l: Expr, _ r: Expr, _ line: Int) { self.op = op; self.l = l; self.r = r; super.init(line) }
    override func eval(_ s: Scope, _ vm: VM) throws -> Value {
        let a = try l.eval(s, vm)
        switch op {
        case "&&": return a.truthy ? try r.eval(s, vm) : a
        case "||": return a.truthy ? a : try r.eval(s, vm)
        default: return a.isNull ? try r.eval(s, vm) : a
        }
    }
}

final class TernaryExpr: Expr {
    let c: Expr, a: Expr, b: Expr
    init(_ c: Expr, _ a: Expr, _ b: Expr, _ line: Int) { self.c = c; self.a = a; self.b = b; super.init(line) }
    override func eval(_ s: Scope, _ vm: VM) throws -> Value { try c.eval(s, vm).truthy ? try a.eval(s, vm) : try b.eval(s, vm) }
}

final class RangeExpr: Expr {
    let a: Expr, b: Expr, inclusive: Bool
    init(_ a: Expr, _ b: Expr, _ inc: Bool, _ line: Int) { self.a = a; self.b = b; inclusive = inc; super.init(line) }
    func bounds(_ s: Scope, _ vm: VM) throws -> (Int, Int) {
        guard case .num(let x) = try a.eval(s, vm), case .num(let y) = try b.eval(s, vm) else { throw MLXError("Range bounds must be numbers", kind: "TypeError", line: line) }
        return (x.safeInt, y.safeInt + (inclusive ? 1 : 0))
    }
    override func eval(_ s: Scope, _ vm: VM) throws -> Value {
        let (x, y) = try bounds(s, vm)
        guard y - x <= 1_000_000 else { throw MLXError("Range is too large to become a list", kind: "ValueError", line: line) }
        return .list(ListObj(x < y ? (x..<y).map { .num(Double($0)) } : []))
    }
}

final class MatchExpr: Expr {
    struct Arm { let patterns: [Expr]; let guardExpr: Expr?; let block: Block?; let expr: Expr? }
    let subject: Expr, arms: [Arm]
    init(_ s: Expr, _ a: [Arm], _ line: Int) { subject = s; arms = a; super.init(line) }

    func pick(_ s: Scope, _ vm: VM) throws -> Arm? {
        let v = try subject.eval(s, vm)
        for arm in arms {
            var hit = arm.patterns.isEmpty
            for p in arm.patterns {
                if let r = p as? RangeExpr {
                    guard case .num(let n) = v, case .num(let lo) = try r.a.eval(s, vm), case .num(let hi) = try r.b.eval(s, vm) else { continue }
                    hit = n >= lo && (r.inclusive ? n <= hi : n < hi)
                } else {
                    hit = try p.eval(s, vm).equals(v)
                }
                if hit { break }
            }
            if hit, try arm.guardExpr?.eval(s, vm).truthy ?? true { return arm }
        }
        return nil
    }
    override func eval(_ s: Scope, _ vm: VM) throws -> Value {
        guard let arm = try pick(s, vm) else { return .null }
        if let e = arm.expr { return try e.eval(s, vm) }
        if case .ret = try arm.block!.exec(s, vm) { throw MLXError("Cannot return from inside a match used as a value", line: line) }
        return .null
    }
}

// MARK: Statements

final class Block: Stmt {
    let body: [Stmt]
    init(_ b: [Stmt], _ line: Int) { body = b; super.init(line) }
    override func exec(_ s: Scope, _ vm: VM) throws -> Flow { try Block.run(body, Scope(s), vm) }
    @inline(__always) static func run(_ body: [Stmt], _ s: Scope, _ vm: VM) throws -> Flow {
        for st in body {
            let f = try st.exec(s, vm)
            if case .next = f { continue }
            return f
        }
        return .next
    }
}

final class ExprStmt: Stmt {
    let e: Expr, emits: Bool
    init(_ e: Expr, _ emits: Bool, _ line: Int) { self.e = e; self.emits = emits; super.init(line) }
    override func exec(_ s: Scope, _ vm: VM) throws -> Flow {
        if let m = e as? MatchExpr {
            guard let arm = try m.pick(s, vm) else { return .next }
            if let b = arm.block { return try b.exec(s, vm) }
            let v = try arm.expr!.eval(s, vm)
            if emits { vm.emit(v) }
            return .next
        }
        let v = try e.eval(s, vm)
        if emits { vm.emit(v) }
        return .next
    }
}

/// Declares the next slot of the current scope.
final class LetStmt: Stmt {
    let slot: Int, e: Expr?
    init(_ slot: Int, _ e: Expr?, _ line: Int) { self.slot = slot; self.e = e; super.init(line) }
    override func exec(_ s: Scope, _ vm: VM) throws -> Flow {
        let v = try e?.eval(s, vm) ?? .null
        if slot < s.slots.count { s.slots[slot] = v; return .next }
        while s.slots.count < slot { s.slots.append(.null) }
        s.slots.append(v)
        return .next
    }
}

final class TypeStmt: Stmt {
    let slot: Int, decl: TypeDecl
    init(_ slot: Int, _ d: TypeDecl, _ line: Int) { self.slot = slot; decl = d; super.init(line) }
    override func exec(_ s: Scope, _ vm: VM) throws -> Flow {
        var parent: TypeObj?
        if let p = decl.parent {
            guard case .type(let t) = try p.eval(s, vm) else { throw MLXError("'\(decl.name)' can only extend a type", kind: "TypeError", line: line) }
            parent = t
        }
        while s.slots.count <= slot { s.slots.append(.null) }
        s.slots[slot] = .type(TypeObj(decl, parent, s))
        return .next
    }
}

final class AssignStmt: Stmt {
    let target: Expr, op: BinOp?, e: Expr
    init(_ t: Expr, _ op: BinOp?, _ e: Expr, _ line: Int) { target = t; self.op = op; self.e = e; super.init(line) }
    /// A number that grows by something typed is still a number: 0 + "12" would be "012" otherwise.
    private func change(_ op: BinOp, _ old: Value, _ v: Value, _ line: Int) throws -> Value {
        if op == .add, case .num(let x) = old, case .str(let s) = v {
            if s.isEmpty { return old }
            if let n = Double(s.trimmingCharacters(in: .whitespaces)) { return .num(x + n) }
        }
        return try BinaryExpr.apply(op, old, v, line)
    }
    override func exec(_ s: Scope, _ vm: VM) throws -> Flow {
        if let t = target as? VarExpr {
            var v = try e.eval(s, vm)
            if let op { v = try change(op, try t.eval(s, vm), v, line) }
            let sc = t.scope(s)
            guard t.slot < sc.slots.count else { throw MLXError("'\(t.name)' is used before it is set", kind: "NameError", line: line) }
            sc.slots[t.slot] = v
        } else if let t = target as? MemberExpr {
            let o = try t.obj.eval(s, vm)
            var v = try e.eval(s, vm)
            if let op { v = try change(op, try vm.member(o, t.name, line), v, line) }
            guard case .map(let m) = o else { throw MLXError("Cannot set '\(t.name)' on a \(o.typeName)", kind: "TypeError", line: line) }
            m[t.name] = v
        } else if let t = target as? IndexExpr {
            let o = try t.obj.eval(s, vm), i = try t.index.eval(s, vm)
            var v = try e.eval(s, vm)
            if let op { v = try change(op, try vm.index(o, i, line), v, line) }
            switch (o, i) {
            case (.map(let m), _): m[i.display()] = v
            case (.list(let l), .num(let n)):
                let k = n.safeInt < 0 ? l.items.count + n.safeInt : n.safeInt
                guard k >= 0, k < l.items.count else { throw MLXError("Index \(n.safeInt) is outside the list (length \(l.items.count))", kind: "IndexError", line: line) }
                l.items[k] = v
            default: throw MLXError("Cannot set an index on a \(o.typeName)", kind: "TypeError", line: line)
            }
        }
        return .next
    }
}

final class IfStmt: Stmt {
    let c: Expr, a: Block, b: Stmt?
    init(_ c: Expr, _ a: Block, _ b: Stmt?, _ line: Int) { self.c = c; self.a = a; self.b = b; super.init(line) }
    override func exec(_ s: Scope, _ vm: VM) throws -> Flow { try c.eval(s, vm).truthy ? try a.exec(s, vm) : try b?.exec(s, vm) ?? .next }
}

final class WhileStmt: Stmt {
    let c: Expr, body: Block
    init(_ c: Expr, _ b: Block, _ line: Int) { self.c = c; body = b; super.init(line) }
    override func exec(_ s: Scope, _ vm: VM) throws -> Flow {
        while try c.eval(s, vm).truthy {
            try vm.tick()
            switch try body.exec(s, vm) {
            case .brk: return .next
            case .ret(let v): return .ret(v)
            default: break
            }
        }
        return .next
    }
}

final class ForStmt: Stmt {
    let two: Bool, seq: Expr, body: [Stmt]
    init(_ two: Bool, _ seq: Expr, _ body: [Stmt], _ line: Int) { self.two = two; self.seq = seq; self.body = body; super.init(line) }
    override func exec(_ s: Scope, _ vm: VM) throws -> Flow {
        func pass(_ a: Value, _ b: Value) throws -> Flow {
            try vm.tick()
            let sc = Scope(s)
            sc.slots = two ? [a, b] : [b]
            return try Block.run(body, sc, vm)
        }
        if let r = seq as? RangeExpr {
            var (i, end) = try r.bounds(s, vm)
            var n = 0
            while i < end {
                switch try pass(.num(Double(n)), .num(Double(i))) {
                case .brk: return .next
                case .ret(let v): return .ret(v)
                default: break
                }
                i += 1; n += 1
            }
            return .next
        }
        let v = try seq.eval(s, vm)
        if case .map(let m) = v {
            for k in m.keys {
                // One variable walks the keys, two walk key and value.
                switch try two ? pass(.str(k), m[k] ?? .null) : pass(.null, .str(k)) {
                case .brk: return .next
                case .ret(let v): return .ret(v)
                default: break
                }
            }
            return .next
        }
        for (i, x) in try vm.iterate(v, line).enumerated() {
            switch try pass(.num(Double(i)), x) {
            case .brk: return .next
            case .ret(let v): return .ret(v)
            default: break
            }
        }
        return .next
    }
}

final class ReturnStmt: Stmt {
    let e: Expr?
    init(_ e: Expr?, _ line: Int) { self.e = e; super.init(line) }
    override func exec(_ s: Scope, _ vm: VM) throws -> Flow { .ret(try e?.eval(s, vm) ?? .null) }
}

final class JumpStmt: Stmt {
    let flow: Flow
    init(_ f: Flow, _ line: Int) { flow = f; super.init(line) }
    override func exec(_ s: Scope, _ vm: VM) throws -> Flow { flow }
}

final class ThrowStmt: Stmt {
    let e: Expr
    init(_ e: Expr, _ line: Int) { self.e = e; super.init(line) }
    override func exec(_ s: Scope, _ vm: VM) throws -> Flow {
        let v = try e.eval(s, vm)
        if case .map(let m) = v, case .str(let msg)? = m["message"] {
            var kind = m.type?.name ?? "Error"
            if case .str(let k)? = m["kind"], k != "Killed" { kind = k }
            throw MLXError(msg, kind: kind, line: line, file: vm.currentFile, value: v)
        }
        throw MLXError(v.display(), line: line, file: vm.currentFile, value: v)
    }
}

final class TryStmt: Stmt {
    let body: Block, hasName: Bool, handler: [Stmt]?, final: Block?
    init(_ b: Block, _ n: Bool, _ h: [Stmt]?, _ f: Block?, _ line: Int) { body = b; hasName = n; handler = h; final = f; super.init(line) }
    override func exec(_ s: Scope, _ vm: VM) throws -> Flow {
        var result: Result<Flow, Error>
        do { result = .success(try body.exec(s, vm)) } catch let e as MLXError where !e.isKill && handler != nil {
            let sc = Scope(s)
            if hasName {
                sc.slots = [.map(MapObj([("message", .str(e.message)), ("kind", .str(e.kind)), ("line", .num(Double(e.line))), ("file", .str(e.file)), ("value", e.value ?? .null)]))]
            }
            do { result = .success(try Block.run(handler!, sc, vm)) } catch { result = .failure(error) }
        } catch { result = .failure(error) }
        if let final, !((result.failure as? MLXError)?.isKill ?? false) {
            let f = try final.exec(s, vm)
            if case .next = f {} else { return f }
        }
        return try result.get()
    }
}

private extension Result { var failure: Failure? { if case .failure(let e) = self { return e }; return nil } }
