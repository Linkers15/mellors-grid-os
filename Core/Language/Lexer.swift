import Foundation

enum Tok: Equatable {
    case num(Double)
    case str([StrPart])
    case ident(String)
    case keyword(String)
    case op(String)
    case eof
}

enum StrPart: Equatable {
    case text(String)
    case code([Token])
}

struct Token: Equatable {
    let tok: Tok
    let line: Int
    let newlineBefore: Bool
}

enum Lexer {
    static let keywords: Set<String> = ["let", "var", "fn", "view", "type", "if", "else", "for", "in", "while", "match", "return", "break", "continue",
                                        "try", "catch", "finally", "throw", "use", "import", "as", "is", "true", "false", "null", "and", "or", "not"]
    static let ops3 = ["...", "..="]
    static let ops2 = ["==", "!=", "<=", ">=", "&&", "||", "??", "?.", "|>", "=>", "..", "+=", "-=", "*=", "/=", "%=", "**"]
    static let ops1 = Set("+-*/%=<>!?:;,.()[]{}")

    static func lex(_ source: String, file: String, line startLine: Int = 1) throws -> [Token] {
        let c = Array(source)
        var i = 0, line = startLine, nl = true
        var out: [Token] = []
        func err(_ m: String) -> MLXError { MLXError(m, kind: "SyntaxError", line: line, file: file) }
        func at(_ k: Int) -> Character { k < c.count ? c[k] : "\0" }
        func add(_ t: Tok, _ l: Int) { out.append(Token(tok: t, line: l, newlineBefore: nl)); nl = false }

        while i < c.count {
            let ch = c[i]
            if ch.isNewline { line += 1; nl = true; i += 1; continue }
            if ch.isWhitespace { i += 1; continue }
            if ch == "/", at(i + 1) == "/" { while i < c.count, !c[i].isNewline { i += 1 }; continue }
            // Many languages write comments with #. A color without quotes looks the same, so that is pointed out.
            if ch == "#" {
                var n = i + 1
                while at(n).isHexDigit { n += 1 }
                if !nl, [3, 6, 8].contains(n - i - 1), !at(n).isLetter { throw err("Write colors in quotes, like \"\(String(c[i..<n]))\"") }
                while i < c.count, !c[i].isNewline { i += 1 }
                continue
            }
            if ch == "/", at(i + 1) == "*" {
                i += 2
                while i < c.count, !(c[i] == "*" && at(i + 1) == "/") { if c[i].isNewline { line += 1; nl = true }; i += 1 }
                guard i < c.count else { throw err("Comment is never closed with */") }
                i += 2
                continue
            }
            let isDigit = { (x: Character) in x.isASCII && x.isNumber }
            if isDigit(ch) {
                var s = ""
                if ch == "0", at(i + 1) == "x" || at(i + 1) == "X" {
                    i += 2
                    while at(i).isHexDigit || at(i) == "_" { if c[i] != "_" { s.append(c[i]) }; i += 1 }
                    guard let v = UInt64(s, radix: 16) else { throw err("Invalid hexadecimal number") }
                    add(.num(Double(v)), line)
                    continue
                }
                while isDigit(at(i)) || at(i) == "_" { if c[i] != "_" { s.append(c[i]) }; i += 1 }
                if at(i) == ".", isDigit(at(i + 1)) {
                    s.append("."); i += 1
                    while isDigit(at(i)) || at(i) == "_" { if c[i] != "_" { s.append(c[i]) }; i += 1 }
                }
                if at(i) == "e" || at(i) == "E", isDigit(at(i + 1)) || ("+-".contains(at(i + 1)) && isDigit(at(i + 2))) {
                    s.append("e"); i += 1
                    if "+-".contains(at(i)) { s.append(c[i]); i += 1 }
                    while isDigit(at(i)) { s.append(c[i]); i += 1 }
                }
                guard let v = Double(s) else { throw err("Invalid number '\(s)'") }
                add(.num(v), line)
                continue
            }
            if ch.isLetter || ch == "_" {
                var s = ""
                while i < c.count, c[i].isLetter || c[i].isNumber || c[i] == "_" { s.append(c[i]); i += 1 }
                add(keywords.contains(s) ? .keyword(s) : .ident(s), line)
                continue
            }
            if ch == "`" {
                let start = line
                var s = ""
                i += 1
                while i < c.count, c[i] != "`" { if c[i].isNewline { line += 1 }; s.append(c[i]); i += 1 }
                guard i < c.count else { line = start; throw err("Raw string is never closed with `") }
                i += 1
                add(.str([.text(s)]), start)
                continue
            }
            if ch == "\"" {
                let start = line
                let triple = at(i + 1) == "\"" && at(i + 2) == "\""
                i += triple ? 3 : 1
                if triple, at(i).isNewline { i += 1; line += 1 }
                var parts: [StrPart] = [], s = ""
                while true {
                    guard i < c.count, triple || !c[i].isNewline else { line = start; throw err("String is never closed") }
                    if c[i] == "\"" {
                        if !triple { i += 1; break }
                        if at(i + 1) == "\"", at(i + 2) == "\"" { i += 3; break }
                    }
                    if c[i].isNewline { line += 1 }
                    if c[i] == "\\" {
                        let e = at(i + 1)
                        i += 2
                        switch e {
                        case "n": s.append("\n")
                        case "t": s.append("\t")
                        case "r": s.append("\r")
                        case "u":
                            guard at(i) == "{" else { throw err("Write unicode escapes as \\u{1F600}") }
                            var h = ""
                            i += 1
                            while i < c.count, c[i] != "}" { h.append(c[i]); i += 1 }
                            i += 1
                            guard let v = UInt32(h, radix: 16), let u = Unicode.Scalar(v) else { throw err("Invalid unicode escape") }
                            s.unicodeScalars.append(u)
                        case "\\", "\"", "$", "`": s.append(e)
                        default: throw err("Unknown escape \\\(e)")
                        }
                        continue
                    }
                    if c[i] == "$", at(i + 1) == "{" {
                        i += 2
                        let codeLine = line
                        var depth = 1, code = ""
                        // Skip over nested strings so a brace inside one does not end the expression.
                        while i < c.count {
                            if c[i] == "\"" || c[i] == "`" {
                                let q = c[i]
                                code.append(q); i += 1
                                while i < c.count, c[i] != q {
                                    if c[i] == "\\", q == "\"", i + 1 < c.count { code.append(c[i]); i += 1 }
                                    code.append(c[i]); i += 1
                                }
                                guard i < c.count else { break }
                                code.append(q); i += 1
                                continue
                            }
                            if c[i] == "{" { depth += 1 }
                            if c[i] == "}" { depth -= 1; if depth == 0 { break } }
                            if c[i].isNewline { line += 1 }
                            code.append(c[i]); i += 1
                        }
                        guard i < c.count else { throw err("${ in a string is never closed") }
                        i += 1
                        if !s.isEmpty { parts.append(.text(s)); s = "" }
                        parts.append(.code(try lex(code, file: file, line: codeLine)))
                        continue
                    }
                    s.append(c[i]); i += 1
                }
                if !s.isEmpty || parts.isEmpty { parts.append(.text(s)) }
                add(.str(parts), start)
                continue
            }
            let two = String([ch, at(i + 1)]), three = two + String(at(i + 2))
            if ops3.contains(three) { add(.op(three), line); i += 3; continue }
            if ops2.contains(two) { add(.op(two), line); i += 2; continue }
            guard ops1.contains(ch) else { throw err("Unexpected character '\(ch)'") }
            add(.op(String(ch)), line)
            i += 1
        }
        nl = true
        add(.eof, line)
        return out
    }
}
