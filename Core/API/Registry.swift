import Foundation

/// Every function Mellorix code can call outside the language itself. The permission check happens in one
/// place (`VM.callNative`), so a function cannot be added here without deciding who may use it.
enum APIRegistry {
    struct Entry { let fn: NativeFn; let signature: String; let doc: String }

    /// Always available, no `use` needed.
    static let coreNames = ["math", "json", "time", "random", "codec"]
    static let order: [(String, String)] = [
        ("system", "System"), ("settings", "Settings"), ("apps", "App Execution"), ("installer", "App Installation"), ("home", "Home Screen"), ("popups", "Popups"),
        ("notifications", "Notifications"), ("web", "WebViews (WebKit)"), ("http", "HTTP/HTTPS"), ("ui", "UI"), ("gfx", "Graphics"), ("mic", "Microphone"), ("camera", "Camera"),
        ("photos", "Photos"), ("files", "App Files"), ("fs", "All Files"), ("messages", "RCS/SMS/MMS"), ("contacts", "Contacts"), ("mdm", "MDM"), ("instances", "VM Manager"),
    ]
    static let names = Set(order.map(\.0))

    static let table: [String: [String: Entry]] = {
        var b = Builder()
        CoreAPI.register(&b); SystemAPI.register(&b); AppsAPI.register(&b); UIAPI.register(&b)
        GraphicsAPI.register(&b); DeviceAPI.register(&b); FilesAPI.register(&b); NetAPI.register(&b); InstancesAPI.register(&b)
        return b.table
    }()
    static let constants: [String: [String: Value]] = ["math": ["pi": .num(.pi), "e": .num(M_E), "infinity": .num(.infinity)]]

    static func lookup(_ api: String, _ name: String) -> NativeFn? { table[api]?[name]?.fn }

    struct Builder {
        var table: [String: [String: Entry]] = [:]
        /// `signature` is `name(param, optional?, …)`. Its parameter names double as named arguments.
        mutating func add(_ api: String, _ signature: String, _ cap: Capability?, _ doc: String, _ body: @escaping (VM, Args) throws -> Value) {
            let open = signature.firstIndex(of: "(")!, name = String(signature[..<open])
            let params = signature[signature.index(after: open)...].prefix { $0 != ")" }.split(separator: ",").map { $0.trimmingCharacters(in: CharacterSet(charactersIn: " ?")) }
            precondition(table[api]?[name] == nil, "\(api).\(name) is registered twice")
            table[api, default: [:]][name] = Entry(fn: NativeFn("\(api).\(name)", params, cap, body), signature: signature, doc: doc)
        }
    }

    /// The capabilities some code can use. With `certain`, APIs used in ways that cannot be followed are left out.
    static func capabilities(_ u: APIUsage, certain: Bool) -> [Capability] {
        var out: Set<Capability> = []
        for (api, members) in u.members { for m in members { if let c = lookup(api, m)?.capability { out.insert(c) } } }
        if !certain { for api in u.wildcard { for e in (table[api] ?? [:]).values { if let c = e.fn.capability { out.insert(c) } } } }
        return Capability.allCases.filter(out.contains)
    }

    static func markdown() -> String {
        func section(_ api: String, _ title: String) -> String {
            var s = "\n## \(title) — `\(api)`\n\n| Function | Needs | What it does |\n|---|---|---|\n"
            for e in table[api]!.values.sorted(by: { $0.signature < $1.signature }) { s += "| `\(api).\(e.signature)` | \(e.fn.capability.map { "`\($0.rawValue)`" } ?? "–") | \(e.doc) |\n" }
            return s
        }
        return order.map { section($0.0, $0.1) }.joined() + coreNames.map { section($0, "Built in") }.joined()
    }
}

extension VM {
    /// The running process. Every API with a capability has one, because the permission check needs it.
    var proc: GridProcess { process! }
    var kernel: GridKernel { process!.kernel }
    func device(_ service: String, _ args: [String: JSON] = [:]) throws -> Value {
        guard let h = kernel.host else { throw MLXError("The device is not available", kind: "DeviceError") }
        let r = try h.device(service, args, proc)
        // Being closed while waiting for hardware ends the program here instead of handing it a result.
        if isStopped { throw MLXError.killed }
        return Value(r)
    }
}

enum CoreAPI {
    static func formatter(_ vm: VM, _ pattern: String) -> DateFormatter {
        let zone = vm.process?.kernel.settings.str("datetime.zone") ?? "auto", key = zone + pattern
        if let f = vm.formatters[key] { return f }
        let f = DateFormatter()
        f.dateFormat = pattern
        f.timeZone = zone == "auto" ? .current : TimeZone(identifier: zone) ?? .current
        vm.formatters[key] = f
        return f
    }
    static func calendar(_ vm: VM) -> Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = formatter(vm, "H").timeZone
        return c
    }
    static func date(_ ms: Double) -> Date { Date(timeIntervalSince1970: max(-6e13, min(2.5e14, ms.isNaN ? 0 : ms)) / 1000) }

    static func register(_ b: inout APIRegistry.Builder) {
        for (n, f) in [("floor", { $0.rounded(.down) }), ("ceil", { $0.rounded(.up) }), ("round", { $0.rounded() }), ("sqrt", { $0.squareRoot() }), ("abs", { abs($0) }), ("sin", { sin($0) }), ("cos", { cos($0) }), ("tan", { tan($0) }),
                       ("asin", { asin($0) }), ("acos", { acos($0) }), ("atan", { atan($0) }), ("log", { log($0) }), ("log10", { log10($0) }), ("exp", { exp($0) }), ("sign", { $0 > 0 ? 1 : $0 < 0 ? -1 : 0 })] as [(String, (Double) -> Double)] {
            b.add("math", "\(n)(x)", nil, "The usual \(n) function.") { _, a in .num(f(try a.num(0))) }
        }
        b.add("math", "atan2(y, x)", nil, "Angle of a point, in radians.") { _, a in .num(atan2(try a.num(0), try a.num(1))) }
        b.add("math", "pow(x, y)", nil, "x to the power y.") { _, a in .num(pow(try a.num(0), try a.num(1))) }
        b.add("math", "min(a, b)", nil, "Smallest of any number of values.") { _, a in .num(try a.pos.indices.map { try a.num($0) }.min() ?? 0) }
        b.add("math", "max(a, b)", nil, "Largest of any number of values.") { _, a in .num(try a.pos.indices.map { try a.num($0) }.max() ?? 0) }
        b.add("math", "clamp(x, low, high)", nil, "Keeps x between two limits.") { _, a in .num(max(try a.num(1), min(try a.num(2), try a.num(0)))) }

        b.add("json", "parse(text)", nil, "Turns JSON text into values.") { _, a in
            do { return Value(try JSON.parse(try a.str(0))) } catch let e as JSON.ParseError { throw MLXError(e.description, kind: "ParseError") }
        }
        b.add("json", "stringify(value, pretty?)", nil, "Turns a value into JSON text.") { _, a in .str(try a[0].json().encoded(pretty: a[1].truthy)) }

        b.add("time", "now()", nil, "Milliseconds since 1970.") { _, _ in .num(GridFS.now()) }
        b.add("time", "format(ms, pattern)", nil, "Formats a time, as in `time.format(t, \"HH:mm\")`.") { vm, a in .str(formatter(vm, try a.str(1)).string(from: date(try a.num(0)))) }
        b.add("time", "clock(ms)", nil, "The time in the user's chosen 12 or 24-hour style.") { vm, a in .str(formatter(vm, vm.process?.kernel.settings.bool("datetime.hour24") ?? true ? "HH:mm" : "h:mm a").string(from: date(try a.num(0)))) }
        b.add("time", "date(ms)", nil, "The date in the user's chosen format.") { vm, a in .str(formatter(vm, vm.process?.kernel.settings.str("datetime.format") ?? "yyyy-MM-dd").string(from: date(try a.num(0)))) }
        b.add("time", "parts(ms, zone?)", nil, "Year, month, day, weekday (1 is Sunday), hour, minute, second and millisecond, optionally in another time zone.") { vm, a in
            let ms = try a.num(0)
            var cal = calendar(vm)
            if let z = try a.optStr(1) {
                guard let tz = TimeZone(identifier: z) else { throw MLXError("Unknown time zone '\(z)'", kind: "ValueError") }
                cal.timeZone = tz
            }
            let c = cal.dateComponents([.year, .month, .day, .weekday, .hour, .minute, .second], from: date(ms))
            return .map(MapObj([("year", c.year), ("month", c.month), ("day", c.day), ("weekday", c.weekday), ("hour", c.hour), ("minute", c.minute), ("second", c.second)].map { ($0.0, .num(Double($0.1 ?? 0))) } + [("ms", .num(ms.truncatingRemainder(dividingBy: 1000)))]))
        }
        b.add("time", "parse(text, pattern)", nil, "Reads a time written in a pattern, as in `time.parse(\"18:30\", \"HH:mm\")`. A time without a date is today. Returns null if the text does not fit.") { vm, a in
            let text = try a.str(0).trimmingCharacters(in: .whitespaces), pattern = try a.optStr(1) ?? "yyyy-MM-dd", f = formatter(vm, pattern)
            guard let d = f.date(from: text) else { return .null }
            guard pattern.range(of: "[yMd]", options: .regularExpression) == nil else { return .num(d.timeIntervalSince1970 * 1000) }
            // Without a date the formatter answers with a day in the year 2000.
            var c = Calendar(identifier: .gregorian)
            c.timeZone = f.timeZone
            let t = c.dateComponents([.hour, .minute, .second], from: d)
            return .num((c.date(bySettingHour: t.hour ?? 0, minute: t.minute ?? 0, second: t.second ?? 0, of: Date()) ?? d).timeIntervalSince1970 * 1000)
        }
        b.add("time", "make(year, month, day, hour?, minute?, second?)", nil, "Milliseconds for a calendar date.") { vm, a in
            func p(_ i: Int) throws -> Int { max(-100_000, min(100_000, try a.optNum(i)?.safeInt ?? 0)) }
            guard let d = calendar(vm).date(from: DateComponents(year: try p(0), month: try p(1), day: try p(2), hour: try p(3), minute: try p(4), second: try p(5))) else { throw MLXError("Not a valid date", kind: "ValueError") }
            return .num((d.timeIntervalSince1970 * 1000).rounded())
        }

        b.add("random", "float()", nil, "A number from 0 up to 1.") { _, _ in .num(Double.random(in: 0..<1)) }
        b.add("random", "int(low, high)", nil, "A whole number between two limits, both included.") { _, a in let x = try a.int(0), y = try a.int(1); return .num(Double(Int.random(in: min(x, y)...max(x, y)))) }
        b.add("random", "pick(list)", nil, "One item of a list.") { _, a in try a.list(0).randomElement() ?? .null }
        b.add("random", "shuffle(list)", nil, "Shuffles a list and returns it.") { _, a in
            guard case .list(let l) = a[0] else { return .list(ListObj(try a.list(0))) }
            l.items.shuffle()
            return a[0]
        }
        b.add("random", "id()", nil, "A unique text ID.") { _, _ in .str(UUID().uuidString.lowercased()) }

        b.add("codec", "base64(text)", nil, "Encodes text as Base64.") { _, a in .str(Data(try a.str(0).utf8).base64EncodedString()) }
        b.add("codec", "unbase64(text)", nil, "Decodes Base64 text, or returns null.") { _, a in Data(base64Encoded: try a.str(0)).flatMap { String(data: $0, encoding: .utf8) }.map { .str($0) } ?? .null }
        b.add("codec", "sha256(text)", nil, "SHA-256 as hexadecimal.") { _, a in .str(SHA256.hex(Data(try a.str(0).utf8))) }
        b.add("codec", "url(text)", nil, "Escapes text for use inside a URL.") { _, a in .str(try a.str(0).addingPercentEncoding(withAllowedCharacters: CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")) ?? "") }
        b.add("codec", "unurl(text)", nil, "Reverses codec.url.") { _, a in .str(try a.str(0).removingPercentEncoding ?? a.str(0)) }
    }
}
