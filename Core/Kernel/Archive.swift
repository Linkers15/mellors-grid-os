import Foundation

enum SHA256 {
    private static let k: [UInt32] = [
        0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5, 0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
        0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da, 0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
        0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85, 0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
        0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3, 0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2]

    static func hex(_ data: Data) -> String {
        var m = [UInt8](data)
        let bits = UInt64(m.count) * 8
        m.append(0x80)
        while m.count % 64 != 56 { m.append(0) }
        for i in (0..<8).reversed() { m.append(UInt8(truncatingIfNeeded: bits >> (UInt64(i) * 8))) }
        var h: [UInt32] = [0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a, 0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19]
        var w = [UInt32](repeating: 0, count: 64)
        func r(_ x: UInt32, _ n: UInt32) -> UInt32 { x >> n | x << (32 - n) }
        for c in stride(from: 0, to: m.count, by: 64) {
            for i in 0..<16 { w[i] = UInt32(m[c + i * 4]) << 24 | UInt32(m[c + i * 4 + 1]) << 16 | UInt32(m[c + i * 4 + 2]) << 8 | UInt32(m[c + i * 4 + 3]) }
            for i in 16..<64 {
                let a = r(w[i - 15], 7) ^ r(w[i - 15], 18) ^ w[i - 15] >> 3
                let b = r(w[i - 2], 17) ^ r(w[i - 2], 19) ^ w[i - 2] >> 10
                w[i] = w[i - 16] &+ a &+ w[i - 7] &+ b
            }
            var v = h
            for i in 0..<64 {
                let s1 = r(v[4], 6) ^ r(v[4], 11) ^ r(v[4], 25)
                let ch = v[4] & v[5] ^ ~v[4] & v[6]
                let t1 = v[7] &+ s1 &+ ch &+ k[i] &+ w[i]
                let s0 = r(v[0], 2) ^ r(v[0], 13) ^ r(v[0], 22)
                let mj = v[0] & v[1] ^ v[0] & v[2] ^ v[1] & v[2]
                v[7] = v[6]; v[6] = v[5]; v[5] = v[4]; v[4] = v[3] &+ t1
                v[3] = v[2]; v[2] = v[1]; v[1] = v[0]; v[0] = t1 &+ s0 &+ mj
            }
            for i in 0..<8 { h[i] = h[i] &+ v[i] }
        }
        return h.map { let s = String($0, radix: 16); return String(repeating: "0", count: 8 - s.count) + s }.joined()
    }
}

/// Reads ordinary zip files and writes uncompressed ones. `.mgapp` files are zips.
enum Archive {
    static let maxUnpacked = 200_000_000

    private static let crcTable: [UInt32] = (0..<256).map { i in
        (0..<8).reduce(UInt32(i)) { c, _ in c & 1 == 1 ? 0xEDB88320 ^ c >> 1 : c >> 1 }
    }
    static func crc(_ d: [UInt8]) -> UInt32 { ~d.reduce(~UInt32(0)) { crcTable[Int(($0 ^ UInt32($1)) & 0xFF)] ^ $0 >> 8 } }

    static func pack(_ files: [(String, Data)]) -> Data {
        var out: [UInt8] = [], dir: [UInt8] = []
        func u16(_ v: Int) -> [UInt8] { [UInt8(v & 255), UInt8(v >> 8 & 255)] }
        func u32(_ v: Int) -> [UInt8] { u16(v & 0xFFFF) + u16(v >> 16 & 0xFFFF) }
        for (name, data) in files {
            let n = Array(name.utf8), d = [UInt8](data), at = out.count
            // Fixed date (1 Jan 2026) so the same files always give the same package hash.
            let common: [UInt8] = [u16(20), u16(0x800), u16(0), u16(0), u16(0x5C21), u32(Int(crc(d))), u32(d.count), u32(d.count), u16(n.count), u16(0)].flatMap { $0 }
            for part in [u32(0x04034b50), common, n, d] { out += part }
            for part in [u32(0x02014b50), u16(20), common, u16(0), u16(0), u16(0), u32(0), u32(at), n] { dir += part }
        }
        let at = out.count
        for part in [dir, u32(0x06054b50), u16(0), u16(0), u16(files.count), u16(files.count), u32(dir.count), u32(at), u16(0)] { out += part }
        return Data(out)
    }

    static func unpack(_ data: Data) throws -> [(String, Data)] {
        let b = [UInt8](data)
        func bad(_ m: String) -> MLXError { MLXError("Not a valid package: \(m)", kind: "PackageError") }
        func u16(_ i: Int) throws -> Int { guard i >= 0, i + 2 <= b.count else { throw bad("it is cut short") }; return Int(b[i]) | Int(b[i + 1]) << 8 }
        func u32(_ i: Int) throws -> Int { try u16(i) | u16(i + 2) << 16 }
        guard b.count >= 22, let end = (max(0, b.count - 65557)...(b.count - 22)).reversed().first(where: { (i: Int) -> Bool in b[i] == 0x50 && b[i + 1] == 0x4b && b[i + 2] == 5 && b[i + 3] == 6 }) else { throw bad("it is not a zip file") }
        var at = try u32(end + 16), total = 0
        var out: [(String, Data)] = [], seen: Set<String> = []
        for _ in 0..<(try u16(end + 10)) {
            guard try u32(at) == 0x02014b50 else { throw bad("its file list is damaged") }
            let method = try u16(at + 10), crcWant = try u32(at + 16), packed = try u32(at + 20), size = try u32(at + 24)
            let nameLen = try u16(at + 28), extra = try u16(at + 30), comment = try u16(at + 32), local = try u32(at + 42)
            guard at + 46 + nameLen <= b.count else { throw bad("it is cut short") }
            let name = String(decoding: b[(at + 46)..<(at + 46 + nameLen)], as: UTF8.self)
            at += 46 + nameLen + extra + comment
            if name.hasSuffix("/") || name.hasPrefix("__MACOSX/") { continue }
            // Names decide where files land, so anything that could climb out of the app folder is refused.
            guard !name.hasPrefix("/"), !name.contains("\\"), !name.split(separator: "/", omittingEmptySubsequences: false).contains(where: { $0 == ".." || $0 == "." || $0.isEmpty }) else { throw bad("unsafe file name '\(name)'") }
            guard seen.insert(name).inserted else { throw bad("'\(name)' appears twice") }
            total += size
            guard total <= maxUnpacked else { throw bad("it is too large") }
            let start = try local + 30 + u16(local + 26) + u16(local + 28)
            guard try u32(local) == 0x04034b50, start + packed <= b.count else { throw bad("'\(name)' is damaged") }
            let raw = b[start..<start + packed]
            let content: [UInt8]
            switch method {
            case 0: content = Array(raw)
            case 8: content = try Inflate.run(Array(raw), limit: size)
            default: throw bad("'\(name)' uses an unsupported compression method")
            }
            guard content.count == size, Int(crc(content)) == crcWant else { throw bad("'\(name)' is damaged") }
            out.append((name, Data(content)))
        }
        return out
    }
}

/// DEFLATE decompression (RFC 1951).
struct Inflate {
    private let src: [UInt8]
    private var pos = 0, bitBuf = 0, bitCount = 0
    private var out: [UInt8] = []
    private let limit: Int

    private struct Huffman {
        var counts = [Int](repeating: 0, count: 16), symbols: [Int]
        init(_ lengths: [Int]) throws {
            for l in lengths { counts[l] += 1 }
            counts[0] = 0
            var left = 1 // More codes than bits can express would index out of bounds later.
            for i in 1..<16 { left = (left << 1) - counts[i]; if left < 0 { throw Inflate.bad } }
            var offsets = [Int](repeating: 0, count: 17)
            for i in 1..<16 { offsets[i + 1] = offsets[i] + counts[i] }
            symbols = [Int](repeating: 0, count: lengths.count)
            for (s, l) in lengths.enumerated() where l > 0 { symbols[offsets[l]] = s; offsets[l] += 1 }
        }
    }
    private static let bad = MLXError("Compressed data is damaged", kind: "PackageError")
    private static let lenBase = [3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31, 35, 43, 51, 59, 67, 83, 99, 115, 131, 163, 195, 227, 258]
    private static let lenExtra = [0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2, 3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0]
    private static let distBase = [1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129, 193, 257, 385, 513, 769, 1025, 1537, 2049, 3073, 4097, 6145, 8193, 12289, 16385, 24577]
    private static let distExtra = [0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6, 7, 7, 8, 8, 9, 9, 10, 10, 11, 11, 12, 12, 13, 13]

    static func run(_ src: [UInt8], limit: Int) throws -> [UInt8] {
        var s = Inflate(src: src, limit: limit)
        return try s.inflate()
    }
    private init(src: [UInt8], limit: Int) { self.src = src; self.limit = limit }

    private mutating func bits(_ n: Int) throws -> Int {
        while bitCount < n {
            guard pos < src.count else { throw Inflate.bad }
            bitBuf |= Int(src[pos]) << bitCount
            pos += 1; bitCount += 8
        }
        defer { bitBuf >>= n; bitCount -= n }
        return bitBuf & (1 << n - 1)
    }
    private mutating func decode(_ h: Huffman) throws -> Int {
        var code = 0, first = 0, index = 0
        for len in 1..<16 {
            code |= try bits(1)
            let c = h.counts[len]
            if code - c < first { return h.symbols[index + code - first] }
            index += c
            first = (first + c) << 1
            code <<= 1
        }
        throw Inflate.bad
    }
    private mutating func inflate() throws -> [UInt8] {
        var last = false
        while !last {
            last = try bits(1) == 1
            switch try bits(2) {
            case 0:
                bitBuf = 0; bitCount = 0
                guard pos + 4 <= src.count else { throw Inflate.bad }
                let n = Int(src[pos]) | Int(src[pos + 1]) << 8
                pos += 4
                guard pos + n <= src.count, out.count + n <= limit else { throw Inflate.bad }
                out += src[pos..<pos + n]
                pos += n
            case 1:
                try codes(try Huffman((0..<288).map { $0 < 144 ? 8 : $0 < 256 ? 9 : $0 < 280 ? 7 : 8 }), try Huffman([Int](repeating: 5, count: 30)))
            case 2:
                let nl = try bits(5) + 257, nd = try bits(5) + 1, nc = try bits(4) + 4
                guard nl <= 286, nd <= 30 else { throw Inflate.bad }
                var l = [Int](repeating: 0, count: 19)
                for i in 0..<nc { l[[16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15][i]] = try bits(3) }
                let h = try Huffman(l)
                var all: [Int] = []
                while all.count < nl + nd {
                    let s = try decode(h)
                    switch s {
                    case 0..<16: all.append(s)
                    case 16:
                        guard let p = all.last else { throw Inflate.bad }
                        all += [Int](repeating: p, count: 3 + (try bits(2)))
                    case 17: all += [Int](repeating: 0, count: 3 + (try bits(3)))
                    default: all += [Int](repeating: 0, count: 11 + (try bits(7)))
                    }
                }
                guard all.count == nl + nd else { throw Inflate.bad }
                try codes(try Huffman(Array(all[..<nl])), try Huffman(Array(all[nl...])))
            default: throw Inflate.bad
            }
        }
        return out
    }
    private mutating func codes(_ lit: Huffman, _ dist: Huffman) throws {
        while true {
            let s = try decode(lit)
            if s == 256 { return }
            if s < 256 {
                guard out.count < limit else { throw Inflate.bad }
                out.append(UInt8(s))
                continue
            }
            guard s - 257 < 29 else { throw Inflate.bad }
            let len = Inflate.lenBase[s - 257] + (try bits(Inflate.lenExtra[s - 257]))
            let d = try decode(dist)
            guard d < 30 else { throw Inflate.bad }
            let back = Inflate.distBase[d] + (try bits(Inflate.distExtra[d]))
            guard back <= out.count, out.count + len <= limit else { throw Inflate.bad }
            for _ in 0..<len { out.append(out[out.count - back]) }
        }
    }
}
