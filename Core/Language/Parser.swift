import Foundation

/// Which API members a file can reach. Reported to the user before anything runs.
struct APIUsage: Equatable {
    var members: [String: Set<String>] = [:]
    /// APIs passed around as values, where the members used cannot be known in advance.
    var wildcard: Set<String> = []

    mutating func merge(_ o: APIUsage) {
        members.merge(o.members) { $0.union($1) }
        wildcard.formUnion(o.wildcard)
    }
}

struct Program {
    let file: String
    let body: [Stmt]
    let globals: [String: Int]
    let imports: [String]
    let usage: APIUsage
}

final class ImportStmt: Stmt {
    let path: String, slot: Int
    init(_ p: String, _ s: Int, _ line: Int) { path = p; slot = s; super.init(line) }
    override func exec(_ s: Scope, _ vm: VM) throws -> Flow {
        let v: Value = .map(try vm.importModule(path, line))
        while s.slots.count <= slot { s.slots.append(.null) }
        s.slots[slot] = v
        return .next
    }
}

final class Parser {
    private struct Decl { let slot: Int; let mutable: Bool }
    private final class Frame {
        var names: [String: Decl] = [:]
        var count = 0
    }

    private let file: String
    private var t: [Token]
    private var p = 0
    private var frames: [Frame] = [Frame()]
    private var uses: Set<String> = []
    private var usage = APIUsage()
    private var imports: [String] = []
    private var noBrace = false, wrapped = false, inBuilder = false, inFn = false, inLoop = false
    private var depth = 0

    private init(_ source: String, _ file: String) throws { self.file = file; t = try Lexer.lex(source, file: file) }

    static func parse(_ source: String, file: String) throws -> Program {
        let p = try Parser(source, file)
        // Functions, views and types may be used above the line that declares them.
        p.predeclare()
        var hoisted: [Stmt] = [], rest: [Stmt] = []
        while p.tok != .eof {
            if p.skipSemicolon() { continue }
            let s = try p.statement()
            if let l = s as? LetStmt, l.e is FnExpr, p.hoistable.contains(l.slot) { hoisted.append(s) } else { rest.append(s) }
        }
        return Program(file: file, body: hoisted + rest, globals: p.frames[0].names.mapValues(\.slot), imports: p.imports, usage: p.usage)
    }

    private var hoistable: Set<Int> = []
    private func predeclare() {
        var level = 0
        for i in t.indices {
            switch t[i].tok {
            case .op("{"), .op("("), .op("["): level += 1
            case .op("}"), .op(")"), .op("]"): level -= 1
            case .keyword("fn") where level == 0, .keyword("view") where level == 0, .keyword("type") where level == 0:
                if i + 1 < t.count, case .ident(let n) = t[i + 1].tok, frames[0].names[n] == nil {
                    let slot = declareHere(n, false)
                    if t[i].tok != .keyword("type") { hoistable.insert(slot) }
                }
            case .keyword("let") where level == 0, .keyword("var") where level == 0:
                if i + 1 < t.count, case .ident(let n) = t[i + 1].tok, frames[0].names[n] == nil { _ = declareHere(n, t[i].tok == .keyword("var")) }
            default: break
            }
        }
    }

    // MARK: Helpers

    private var tok: Tok { t[p].tok }
    private var line: Int { t[p].line }
    private var nl: Bool { t[p].newlineBefore }
    private func fail(_ m: String, _ l: Int? = nil) -> MLXError { MLXError(m, kind: "SyntaxError", line: l ?? line, file: file) }
    private var found: String {
        switch tok {
        case .num(let n): return formatNumber(n)
        case .str: return "a string"
        case .ident(let s), .keyword(let s), .op(let s): return "'\(s)'"
        case .eof: return "the end of the file"
        }
    }
    private func advance() { if p < t.count - 1 { p += 1 } }
    private func isOp(_ s: String) -> Bool { tok == .op(s) }
    private func isKey(_ s: String) -> Bool { tok == .keyword(s) }
    private func eat(_ s: String) -> Bool { if isOp(s) { advance(); return true }; return false }
    private func eatKey(_ s: String) -> Bool { if isKey(s) { advance(); return true }; return false }
    private func want(_ s: String) throws { if !eat(s) { throw fail("Expected '\(s)' but found \(found)") } }
    private func skipSemicolon() -> Bool { eat(";") }
    private func name(_ what: String) throws -> String {
        guard case .ident(let n) = tok else { throw fail("Expected \(what) but found \(found)") }
        advance()
        return n
    }
    /// Property names may be keywords, as in `event.type`.
    private func memberName() throws -> String {
        if case .keyword(let k) = tok { advance(); return k }
        return try name("a name")
    }

    private func declareHere(_ n: String, _ mutable: Bool) -> Int {
        let f = frames.last!
        let s = f.count
        f.count += 1
        f.names[n] = Decl(slot: s, mutable: mutable)
        return s
    }
    private func declare(_ n: String, _ mutable: Bool, _ l: Int) throws -> Int {
        if frames.count == 1, let d = frames[0].names[n] {
            guard !declaredGlobals.contains(n) else { throw fail("'\(n)' is already declared", l) }
            declaredGlobals.insert(n)
            return d.slot
        }
        if frames.last!.names[n] != nil { throw fail("'\(n)' is already declared here", l) }
        if frames.count == 1 { declaredGlobals.insert(n) }
        return declareHere(n, mutable)
    }
    private var declaredGlobals: Set<String> = []

    private func isolated<T>(_ body: () throws -> T) rethrows -> T {
        let old = (noBrace, wrapped)
        noBrace = false; wrapped = false
        defer { (noBrace, wrapped) = old }
        return try body()
    }
    private func inside<T>(_ body: () throws -> T) rethrows -> T {
        let old = (noBrace, wrapped)
        noBrace = false; wrapped = true
        defer { (noBrace, wrapped) = old }
        return try body()
    }
    private func header() throws -> Expr {
        let old = noBrace
        noBrace = true
        defer { noBrace = old }
        return try expression()
    }

    // MARK: Statements

    private func blockBody() throws -> [Stmt] {
        try want("{")
        return try isolated {
            var out: [Stmt] = []
            while !isOp("}") {
                if tok == .eof { throw fail("A '{' is never closed with '}'") }
                if skipSemicolon() { continue }
                out.append(try statement())
            }
            advance()
            return out
        }
    }
    private func block() throws -> Block {
        let l = line
        frames.append(Frame())
        defer { frames.removeLast() }
        return Block(try blockBody(), l)
    }
    private func loopBody() throws -> [Stmt] {
        let old = inLoop
        inLoop = true
        defer { inLoop = old }
        return try blockBody()
    }

    private func statement() throws -> Stmt {
        depth += 1
        defer { depth -= 1 }
        guard depth < 150 else { throw fail("Code is nested too deeply") }
        let s = try statementBody()
        // `ui.text("a") ui.text("b")` can only be two statements.
        if p > 0, t[p - 1].tok == .op(")") || t[p - 1].tok == .op("}") {
            switch tok {
            case .ident, .keyword: return s
            default: break
            }
        }
        guard nl || isOp("}") || isOp(";") || tok == .eof || isOp(",") else { throw fail("Expected a new line but found \(found)") }
        return s
    }

    private func statementBody() throws -> Stmt {
        let l = line
        guard case .keyword(let k) = tok else { return try simple() }
        switch k {
        case "let", "var":
            advance()
            let n = try name("a variable name")
            let e: Expr? = eat("=") ? try expression() : nil
            if e == nil, k == "let" { throw fail("'let \(n)' needs a value", l) }
            // Declared after its value is parsed, so `let x = x` sees the outer x.
            return LetStmt(try declare(n, k == "var", l), e, l)
        case "fn", "view":
            guard case .ident(let n) = t[min(p + 1, t.count - 1)].tok else { return try simple() }
            advance(); advance()
            let slot = try declare(n, false, l)
            return LetStmt(slot, FnExpr(try function(n, view: k == "view", method: false), l), l)
        case "type": return try typeDecl()
        case "if":
            advance()
            let c = try header(), a = try block()
            var b: Stmt?
            if eatKey("else") { b = isKey("if") ? try statementBody() : try block() }
            return IfStmt(c, a, b, l)
        case "while":
            advance()
            let c = try header()
            frames.append(Frame())
            defer { frames.removeLast() }
            return WhileStmt(c, Block(try loopBody(), l), l)
        case "for":
            advance()
            let a = try name("a loop variable")
            let b: String? = eat(",") ? try name("a loop variable") : nil
            guard eatKey("in") else { throw fail("Expected 'in' but found \(found)") }
            let seq = try header()
            frames.append(Frame())
            defer { frames.removeLast() }
            _ = declareHere(a, false)
            if let b {
                if a == b { throw fail("Loop variables need different names", l) }
                _ = declareHere(b, false)
            }
            return ForStmt(b != nil, seq, try loopBody(), l)
        case "return":
            guard inFn else { throw fail("'return' only works inside a function") }
            advance()
            return ReturnStmt(nl || isOp("}") || isOp(";") || tok == .eof ? nil : try expression(), l)
        case "break", "continue":
            guard inLoop else { throw fail("'\(k)' only works inside a loop") }
            advance()
            return JumpStmt(k == "break" ? .brk : .cont, l)
        case "throw":
            advance()
            return ThrowStmt(try expression(), l)
        case "try":
            advance()
            let body = try block()
            var handler: [Stmt]?, named = false
            if eatKey("catch") {
                frames.append(Frame())
                defer { frames.removeLast() }
                if case .ident(let n) = tok { advance(); _ = declareHere(n, false); named = true }
                handler = try blockBody()
            }
            let final = eatKey("finally") ? try block() : nil
            guard handler != nil || final != nil else { throw fail("'try' needs a 'catch' or 'finally'", l) }
            return TryStmt(body, named, handler, final, l)
        case "use":
            guard frames.count == 1 else { throw fail("'use' belongs at the top of the file") }
            advance()
            repeat {
                let n = try name("an API name")
                if APIRegistry.coreNames.contains(n) { continue } // Always there; naming them does no harm.
                guard APIRegistry.names.contains(n) else { throw fail("There is no API called '\(n)'. Available: \(APIRegistry.names.sorted().joined(separator: ", "))", l) }
                uses.insert(n)
            } while eat(",")
            return Block([], l)
        case "import":
            guard frames.count == 1 else { throw fail("'import' belongs at the top of the file") }
            advance()
            guard case .str(let parts) = tok, parts.count == 1, case .text(let path) = parts[0] else { throw fail("Expected a file name in quotes after 'import'") }
            advance()
            guard eatKey("as") else { throw fail("Expected 'as' and a name after the import path") }
            let n = try name("a module name")
            imports.append(path)
            return ImportStmt(path, try declare(n, false, l), l)
        default: return try simple()
        }
    }

    private func simple() throws -> Stmt {
        let l = line
        let e = try expression()
        for (op, bin) in [("=", nil), ("+=", .add), ("-=", .sub), ("*=", .mul), ("/=", .div), ("%=", .mod)] as [(String, BinOp?)] where isOp(op) {
            if let v = e as? VarExpr {
                let f = frames[frames.count - 1 - v.depth]
                if let d = f.names[v.name], !d.mutable { throw fail("'\(v.name)' cannot change. Declare it with 'var' to allow that", l) }
            } else if !(e is MemberExpr || e is IndexExpr) || (e as? MemberExpr)?.optional == true {
                throw fail("This cannot be assigned to", l)
            }
            advance()
            return AssignStmt(e, bin, try expression(), l)
        }
        return ExprStmt(e, inBuilder, l)
    }

    private func typeDecl() throws -> Stmt {
        let l = line
        advance()
        let n = try name("a type name")
        let slot = try declare(n, false, l)
        let d = TypeDecl(n)
        if eat(":") { d.parent = try header() }
        try want("{")
        try isolated {
            while !eat("}") {
                if eat(",") || skipSemicolon() { continue }
                if eatKey("fn") {
                    let m = try name("a method name")
                    d.methods[m] = try function(m, view: false, method: true)
                } else if eatKey("view") {
                    let m = try name("a method name")
                    d.methods[m] = try function(m, view: true, method: true)
                } else {
                    let f = try name("a field or method")
                    d.fields.append(.init(name: f, fallback: eat("=") ? try expression() : nil))
                }
            }
        }
        return TypeStmt(slot, d, l)
    }

    /// Parses `(params) { body }` or `(params) => expression`.
    private func function(_ n: String, view: Bool, method: Bool) throws -> FnDecl {
        let d = FnDecl(n)
        d.isView = view
        d.isMethod = method
        d.file = file
        frames.append(Frame())
        let old = (inBuilder, inFn, inLoop)
        defer { frames.removeLast(); (inBuilder, inFn, inLoop) = old }
        inFn = true; inLoop = false; inBuilder = view
        if method { _ = declareHere("self", false) }
        // A view without parameters may leave out its parentheses.
        if view, isOp("{") { d.body = try blockBody(); return d }
        try want("(")
        try inside {
            while !eat(")") {
                let q = try name("a parameter name")
                if frames.last!.names[q] != nil { throw fail("Parameter '\(q)' is repeated") }
                d.params.append(.init(name: q, fallback: eat("=") ? try expression() : nil))
                _ = declareHere(q, true)
                if !isOp(")") { try want(",") }
            }
        }
        if eat("=>") { d.expr = try expression() } else { d.body = try blockBody() }
        return d
    }

    // MARK: Expressions

    private static let levels: [[String: BinOp]] = [
        ["==": .eq, "!=": .ne], ["<": .lt, "<=": .le, ">": .gt, ">=": .ge], ["+": .add, "-": .sub], ["*": .mul, "/": .div, "%": .mod],
    ]

    private func expression() throws -> Expr {
        depth += 1
        defer { depth -= 1 }
        guard depth < 150 else { throw fail("Code is nested too deeply") }
        let l = line
        var e = try pipe()
        if isOp("?") {
            advance()
            let a = try expression()
            // `a ? b` without the other half gives null when a is false.
            e = TernaryExpr(e, a, eat(":") ? try expression() : ConstExpr(.null, l), l)
        }
        return e
    }

    /// `value |> f(x)` calls `f(value, x)`.
    private func pipe() throws -> Expr {
        var e = try logic(0)
        while isOp("|>") {
            let l = line
            advance()
            let r = try logic(0)
            if let c = r as? CallExpr { e = CallExpr(c.callee, [e] + c.args, c.named, c.block, l) } else { e = CallExpr(r, [e], [], nil, l) }
        }
        return e
    }

    private func logic(_ level: Int) throws -> Expr {
        let ops = [["??"], ["||", "or"], ["&&", "and"]]
        guard level < ops.count else { return try range() }
        var e = try logic(level + 1)
        while true {
            let l = line
            switch tok {
            case .op(let o) where ops[level].contains(o): advance(); e = LogicExpr(o, e, try logic(level + 1), l)
            case .keyword(let o) where ops[level].contains(o): advance(); e = LogicExpr(o == "or" ? "||" : "&&", e, try logic(level + 1), l)
            default: return e
            }
        }
    }

    private func range() throws -> Expr {
        let l = line
        let e = try binary(0)
        if isOp("..") || isOp("..=") {
            let inc = isOp("..=")
            advance()
            // `30.. =>` matches everything from 30 up.
            if isOp("=>") || isKey("if") || isOp(",") { return RangeExpr(e, ConstExpr(.num(.infinity), l), inc, l) }
            return RangeExpr(e, try binary(0), inc, l)
        }
        return e
    }

    private func binary(_ level: Int) throws -> Expr {
        guard level < Parser.levels.count else { return try unary() }
        var e = try binary(level + 1)
        // A line can start with any operator but `-`, which would also make sense as a new statement.
        while !nl || wrapped || !isOp("-") {
            let l = line
            if case .op(let o) = tok, let b = Parser.levels[level][o] {
                advance()
                e = BinaryExpr(b, e, try binary(level + 1), l)
            } else if level == 1, isKey("in") || isKey("is") {
                let b: BinOp = isKey("in") ? .isIn : .isA
                advance()
                e = BinaryExpr(b, e, try binary(level + 1), l)
            } else { break }
        }
        return e
    }

    private func unary() throws -> Expr {
        let l = line
        depth += 1
        defer { depth -= 1 }
        guard depth < 150 else { throw fail("Code is nested too deeply") }
        if eat("-") { return UnaryExpr("-", try unary(), l) }
        if eat("!") || eatKey("not") { return UnaryExpr("!", try unary(), l) }
        let e = try postfix()
        if isOp("**") { advance(); return BinaryExpr(.pow, e, try unary(), l) }
        return e
    }

    private func postfix() throws -> Expr {
        var e = try primary()
        while true {
            let l = line
            if isOp(".") || isOp("?.") {
                let opt = isOp("?.")
                advance()
                let n = try memberName()
                if let a = (e as? ConstExpr), case .api(let api) = a.v {
                    guard APIRegistry.lookup(api, n) != nil || APIRegistry.constants[api]?[n] != nil else { throw fail("The \(api) API has no '\(n)'", l) }
                    if uses.contains(api) { usage.members[api, default: []].insert(n) }
                }
                e = MemberExpr(e, n, opt, l)
            } else if isOp("["), !nl {
                advance()
                let i = try inside { try expression() }
                try want("]")
                e = IndexExpr(e, i, l)
            } else if isOp("("), !nl {
                advance()
                e = try arguments(e, l)
            } else if isOp("{"), !nl, !noBrace, e is CallExpr || e is MemberExpr || e is VarExpr, (e as? CallExpr)?.block == nil {
                let b = try builder(l)
                if let c = e as? CallExpr { e = CallExpr(c.callee, c.args, c.named, b, c.line) } else { e = CallExpr(e, [], [], b, l) }
            } else { return e }
        }
    }

    /// The `{ … }` after a call collects the elements it creates and passes them on as children.
    private func builder(_ l: Int) throws -> FnDecl {
        let d = FnDecl("children")
        d.isView = true
        d.file = file
        frames.append(Frame())
        let old = (inBuilder, inFn, inLoop)
        defer { frames.removeLast(); (inBuilder, inFn, inLoop) = old }
        inBuilder = true; inFn = true; inLoop = false
        d.body = try blockBody()
        return d
    }

    private func arguments(_ callee: Expr, _ l: Int) throws -> Expr {
        var pos: [Expr] = [], named: [(String, Expr)] = []
        try inside {
            while !eat(")") {
                if isOp("...") {
                    let sl = line
                    advance()
                    pos.append(SpreadExpr(try expression(), sl))
                } else if case .op(":") = t[min(p + 1, t.count - 1)].tok, let n = argName() {
                    advance(); advance()
                    named.append((n, try expression()))
                } else {
                    pos.append(try expression())
                }
                if !isOp(")") { try want(",") }
            }
        }
        return CallExpr(callee, pos, named, nil, l)
    }
    private func argName() -> String? {
        switch tok {
        case .ident(let n), .keyword(let n): return n
        default: return nil
        }
    }

    private func primary() throws -> Expr {
        let l = line
        switch tok {
        case .num(let n): advance(); return ConstExpr(.num(n), l)
        case .str(let parts):
            advance()
            if parts.count == 1, case .text(let s) = parts[0] { return ConstExpr(.str(s), l) }
            return TextExpr(try parts.map { part in
                switch part {
                case .text(let s): return ConstExpr(.str(s), l)
                case .code(let tokens):
                    let saved = (t, p)
                    t = tokens; p = 0
                    defer { (t, p) = saved }
                    let e = try inside { try expression() }
                    if tok != .eof { throw fail("Unexpected \(found) inside ${ }") }
                    return e
                }
            }, l)
        case .keyword(let k):
            switch k {
            case "true": advance(); return ConstExpr(.bool(true), l)
            case "false": advance(); return ConstExpr(.bool(false), l)
            case "null": advance(); return ConstExpr(.null, l)
            case "fn", "view": advance(); return FnExpr(try function("anonymous", view: k == "view", method: false), l)
            case "match": return try matchExpr()
            default: throw fail("Unexpected '\(k)'")
            }
        case .ident(let n):
            advance()
            if n == "_" { throw fail("'_' only works as a match pattern", l) }
            return try resolve(n, l)
        case .op("("):
            advance()
            let e = try inside { try expression() }
            try want(")")
            return e is RangeExpr || e is CallExpr || e is VarExpr || e is MemberExpr ? GroupExpr(e, l) : e
        case .op("["):
            advance()
            var items: [Expr] = []
            try inside {
                while !eat("]") {
                    let il = line
                    items.append(eat("...") ? SpreadExpr(try expression(), il) : try expression())
                    if !isOp("]") { try want(",") }
                }
            }
            return ListExpr(items, l)
        case .op("{"):
            advance()
            var pairs: [(Expr?, Expr)] = []
            try inside {
                while !eat("}") {
                    if eat("...") { pairs.append((nil, try expression())) } else {
                        let kl = line
                        var key: Expr
                        switch tok {
                        case .ident(let k), .keyword(let k):
                            advance()
                            key = ConstExpr(.str(k), kl)
                            // `{name}` is short for `{name: name}`.
                            if isOp(",") || isOp("}") { pairs.append((key, try resolve(k, kl))); if !isOp("}") { try want(",") }; continue }
                        case .op("["):
                            advance()
                            key = try expression()
                            try want("]")
                        case .str, .num: key = try primary()
                        default: throw fail("Expected a map key but found \(found)")
                        }
                        try want(":")
                        pairs.append((key, try expression()))
                    }
                    if !isOp("}") { try want(",") }
                }
            }
            return MapExpr(pairs, l)
        default: throw fail("Unexpected \(found)")
        }
    }

    private func resolve(_ n: String, _ l: Int) throws -> Expr {
        for (d, f) in frames.reversed().enumerated() {
            if let x = f.names[n] { return VarExpr(n, d, x.slot, l) }
        }
        // The use line is good manners, but the meaning is clear without it. What a program can reach is always
        // worked out from the calls it makes, so nothing is hidden by leaving it out.
        if uses.contains(n) || (APIRegistry.names.contains(n) && isOp(".")) {
            uses.insert(n)
            if !isOp("."), !isOp("?.") { usage.wildcard.insert(n) }
            return ConstExpr(.api(n), l)
        }
        if let b = Builtins.global(n) { return ConstExpr(b, l) }
        if APIRegistry.names.contains(n) { throw fail("Add 'use \(n)' at the top of the file to use the \(n) API", l) }
        throw fail("Unknown name '\(n)'", l)
    }

    private func matchExpr() throws -> Expr {
        let l = line
        advance()
        let subject = try header()
        try want("{")
        var arms: [MatchExpr.Arm] = []
        try isolated {
            while !eat("}") {
                if eat(",") || skipSemicolon() { continue }
                var pats: [Expr] = []
                if tok == .ident("_") { advance() } else {
                    repeat { pats.append(try expression()) } while eat(",")
                }
                let g: Expr? = eatKey("if") ? try expression() : nil
                try want("=>")
                if isOp("{") { arms.append(.init(patterns: pats, guardExpr: g, block: try block(), expr: nil)) } else { arms.append(.init(patterns: pats, guardExpr: g, block: nil, expr: try expression())) }
            }
        }
        return MatchExpr(subject, arms, l)
    }
}

/// Parentheses. Keeps `(f) { … }` and `(a) = b` from being read as a call or an assignment.
final class GroupExpr: Expr {
    let e: Expr
    init(_ e: Expr, _ line: Int) { self.e = e; super.init(line) }
    override func eval(_ s: Scope, _ vm: VM) throws -> Value { try e.eval(s, vm) }
}
