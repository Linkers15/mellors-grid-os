import Foundation

/// Thread-safe plain data. Everything that leaves a Mellorix process crosses as JSON.
indirect enum JSON: Equatable, Sendable {
    case null
    case bool(Bool)
    case num(Double)
    case str(String)
    case arr([JSON])
    case obj([String: JSON])

    subscript(_ key: String) -> JSON {
        if case .obj(let o) = self { return o[key] ?? .null }
        return .null
    }
    var string: String? { if case .str(let s) = self { return s }; return nil }
    var number: Double? { if case .num(let n) = self { return n }; return nil }
    var bool: Bool? { if case .bool(let b) = self { return b }; return nil }
    var array: [JSON]? { if case .arr(let a) = self { return a }; return nil }
    var object: [String: JSON]? { if case .obj(let o) = self { return o }; return nil }
    var strings: [String] { array?.compactMap(\.string) ?? [] }
    var isNull: Bool { self == .null }

    // MARK: Encoding

    func encoded(pretty: Bool = false) -> String {
        var out = ""
        write(&out, pretty ? 0 : nil)
        return out
    }

    private func write(_ out: inout String, _ indent: Int?) {
        func newline(_ level: Int) { out += "\n" + String(repeating: "  ", count: level) }
        switch self {
        case .null: out += "null"
        case .bool(let b): out += b ? "true" : "false"
        case .num(let n): out += n.isFinite ? formatNumber(n) : "null"
        case .str(let s): JSON.quote(s, &out)
        case .arr(let a):
            if a.isEmpty { out += "[]"; return }
            out += "["
            for (i, v) in a.enumerated() {
                if i > 0 { out += "," }
                if let indent { newline(indent + 1) }
                v.write(&out, indent.map { $0 + 1 })
            }
            if let indent { newline(indent) }
            out += "]"
        case .obj(let o):
            if o.isEmpty { out += "{}"; return }
            out += "{"
            for (i, k) in o.keys.sorted().enumerated() {
                if i > 0 { out += "," }
                if let indent { newline(indent + 1) }
                JSON.quote(k, &out)
                out += indent == nil ? ":" : ": "
                o[k]!.write(&out, indent.map { $0 + 1 })
            }
            if let indent { newline(indent) }
            out += "}"
        }
    }

    static func quote(_ s: String, _ out: inout String) {
        out += "\""
        for u in s.unicodeScalars {
            switch u {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            default:
                if u.value < 0x20 { out += String(format: "\\u%04x", Int(u.value)) } else { out.unicodeScalars.append(u) }
            }
        }
        out += "\""
    }

    // MARK: Decoding

    struct ParseError: Error, CustomStringConvertible { let description: String }

    static func parse(_ text: String) throws -> JSON {
        var p = Reader(bytes: Array(text.utf8))
        let v = try p.value(0)
        p.space()
        guard p.i == p.bytes.count else { throw ParseError(description: "Unexpected text after JSON value at byte \(p.i)") }
        return v
    }

    private struct Reader {
        let bytes: [UInt8]
        var i = 0

        func fail(_ m: String) -> ParseError { ParseError(description: "Invalid JSON: \(m) at byte \(i)") }
        mutating func space() { while i < bytes.count, [32, 9, 10, 13].contains(bytes[i]) { i += 1 } }
        mutating func literal(_ s: String, _ v: JSON) throws -> JSON {
            let u = Array(s.utf8)
            guard i + u.count <= bytes.count, Array(bytes[i..<i + u.count]) == u else { throw fail("unknown word") }
            i += u.count
            return v
        }

        mutating func value(_ depth: Int) throws -> JSON {
            guard depth < 200 else { throw fail("nested too deeply") }
            space()
            guard i < bytes.count else { throw fail("unexpected end") }
            switch bytes[i] {
            case UInt8(ascii: "{"):
                i += 1
                var o: [String: JSON] = [:]
                space()
                if i < bytes.count, bytes[i] == UInt8(ascii: "}") { i += 1; return .obj(o) }
                while true {
                    space()
                    guard i < bytes.count, bytes[i] == UInt8(ascii: "\"") else { throw fail("expected a key") }
                    let k = try string()
                    space()
                    guard i < bytes.count, bytes[i] == UInt8(ascii: ":") else { throw fail("expected ':'") }
                    i += 1
                    o[k] = try value(depth + 1)
                    space()
                    guard i < bytes.count else { throw fail("unexpected end") }
                    if bytes[i] == UInt8(ascii: ",") { i += 1; continue }
                    if bytes[i] == UInt8(ascii: "}") { i += 1; return .obj(o) }
                    throw fail("expected ',' or '}'")
                }
            case UInt8(ascii: "["):
                i += 1
                var a: [JSON] = []
                space()
                if i < bytes.count, bytes[i] == UInt8(ascii: "]") { i += 1; return .arr(a) }
                while true {
                    a.append(try value(depth + 1))
                    space()
                    guard i < bytes.count else { throw fail("unexpected end") }
                    if bytes[i] == UInt8(ascii: ",") { i += 1; continue }
                    if bytes[i] == UInt8(ascii: "]") { i += 1; return .arr(a) }
                    throw fail("expected ',' or ']'")
                }
            case UInt8(ascii: "\""): return .str(try string())
            case UInt8(ascii: "t"): return try literal("true", .bool(true))
            case UInt8(ascii: "f"): return try literal("false", .bool(false))
            case UInt8(ascii: "n"): return try literal("null", .null)
            default:
                let start = i
                while i < bytes.count, "+-0123456789.eE".utf8.contains(bytes[i]) { i += 1 }
                guard i > start, let n = Double(String(decoding: bytes[start..<i], as: UTF8.self)) else { throw fail("unexpected character") }
                return .num(n)
            }
        }

        mutating func hex4() throws -> UInt32 {
            guard i + 4 <= bytes.count, let v = UInt32(String(decoding: bytes[i..<i + 4], as: UTF8.self), radix: 16) else { throw fail("bad \\u escape") }
            i += 4
            return v
        }

        mutating func string() throws -> String {
            i += 1
            var out: [UInt8] = []
            while i < bytes.count {
                let c = bytes[i]
                i += 1
                if c == UInt8(ascii: "\"") { return String(decoding: out, as: UTF8.self) }
                guard c == UInt8(ascii: "\\") else { out.append(c); continue }
                guard i < bytes.count else { break }
                let e = bytes[i]
                i += 1
                switch e {
                case UInt8(ascii: "n"): out.append(10)
                case UInt8(ascii: "t"): out.append(9)
                case UInt8(ascii: "r"): out.append(13)
                case UInt8(ascii: "b"): out.append(8)
                case UInt8(ascii: "f"): out.append(12)
                case UInt8(ascii: "u"):
                    var v = try hex4()
                    if (0xD800..<0xDC00).contains(v), i + 1 < bytes.count, bytes[i] == UInt8(ascii: "\\"), bytes[i + 1] == UInt8(ascii: "u") {
                        i += 2
                        let low = try hex4()
                        v = (0xDC00..<0xE000).contains(low) ? 0x10000 + (v - 0xD800) << 10 + (low - 0xDC00) : 0xFFFD
                    }
                    out.append(contentsOf: Array(String(Character(Unicode.Scalar(v) ?? "\u{FFFD}")).utf8))
                default: out.append(e)
                }
            }
            throw fail("unterminated string")
        }
    }
}

extension JSON: ExpressibleByStringLiteral, ExpressibleByBooleanLiteral, ExpressibleByFloatLiteral, ExpressibleByIntegerLiteral, ExpressibleByArrayLiteral, ExpressibleByDictionaryLiteral {
    init(stringLiteral v: String) { self = .str(v) }
    init(booleanLiteral v: Bool) { self = .bool(v) }
    init(floatLiteral v: Double) { self = .num(v) }
    init(integerLiteral v: Int) { self = .num(Double(v)) }
    init(arrayLiteral e: JSON...) { self = .arr(e) }
    init(dictionaryLiteral e: (String, JSON)...) { self = .obj(Dictionary(e, uniquingKeysWith: { $1 })) }
    init(_ v: Int) { self = .num(Double(v)) }
    init(_ v: [String]) { self = .arr(v.map { .str($0) }) }
}

func formatNumber(_ n: Double) -> String {
    if n.isNaN { return "nan" }
    if n.isInfinite { return n < 0 ? "-inf" : "inf" }
    if n == n.rounded(), abs(n) < 1e15 { return String(Int64(n)) }
    return "\(n)"
}

extension Double {
    /// Conversion that never traps: NaN becomes 0 and out-of-range values are clamped.
    var safeInt: Int {
        if isNaN { return 0 }
        return Int(Swift.max(-9e15, Swift.min(9e15, self)))
    }
}
