import Foundation

/// Device management for Grid OS itself: an organization's profile can lock settings, block apps and
/// capabilities, and control installs. It governs only what happens inside Grid OS.
final class MDM {
    static let path = "/System/Config/mdm.json"
    /// Holds on to the kernel, which has to outlive every program it started.
    private var kernel: GridKernel!
    /// For a kernel that never started anything and is no longer needed.
    func letGo() { kernel = nil }
    private let lock = NSLock()
    private var policy: JSON = .null

    init(_ k: GridKernel) { kernel = k }

    var current: JSON { lock.lock(); defer { lock.unlock() }; return policy }
    var enrolled: Bool { !current.isNull }

    func load() {
        let p = (try? JSON.parse(kernel.fs.readText(MDM.path))) ?? .null
        lock.lock(); policy = p; lock.unlock()
        kernel.settings.forced = p["settings"].object?.filter { SettingsStore.byKey[$0.key]?.accepts($0.value) ?? false } ?? [:]
    }

    static let rules: Set = ["organization", "message", "settings", "blockedCapabilities", "blockedApps", "allowedApps", "allowInstall", "allowUninstall", "allowScripts", "requirePasscode", "removalCode", "url", "erase"]

    /// Puts right what AI models get wrong in profiles, so that the result is always a profile that can be used. Everything
    /// it changes or leaves out is listed, because a missing rule matters. Returns the text unchanged if there is no
    /// profile in it at all.
    static func repair(_ text: String) -> (text: String, changes: [String]) {
        var changes: [String] = [], t = text
        func note(_ s: String) { if !changes.contains(s) { changes.append(s) } }
        if (try? JSON.parse(t)) == nil {
            guard var reader = Lenient(t), let o = reader.map(outermost: true).object, !o.isEmpty else { return (text, []) }
            t = JSON.obj(o).encoded()
            note("Removed comments and put the punctuation right")
        }
        guard var top = (try? JSON.parse(t))?.object else { return (text, []) }
        let before = top
        // Some models wrap the profile in another map.
        if top["organization"] == nil, top.count == 1, let inner = top.values.first?.object, inner.keys.contains(where: { rules.contains($0) }) { top = inner; note("Took the profile out of an extra map") }

        // Rules under another name, such as `blocked_apps` or `BlockedApps`.
        func plain(_ s: String) -> String { s.lowercased().filter { $0.isLetter || $0.isNumber } }
        let otherNames = ["org": "organization", "organisation": "organization", "company": "organization", "name": "organization", "blockcapabilities": "blockedCapabilities", "blockedfeatures": "blockedCapabilities", "capabilities": "blockedCapabilities", "blockapps": "blockedApps", "allowapps": "allowedApps", "passcode": "requirePasscode", "passcoderequired": "requirePasscode", "removecode": "removalCode", "allowinstalls": "allowInstall", "allowscript": "allowScripts", "setting": "settings"]
        func rule(_ k: String) -> String? { rules.first { plain($0) == plain(k) } ?? otherNames[plain(k)] }
        for (k, v) in top.sorted(by: { $0.key < $1.key }) where !rules.contains(k) && SettingsStore.byKey[k] == nil {
            let p = plain(k)
            if ["blockeddomains", "blockedsites", "blockedwebsites", "blockedurls", "blocklist", "domains", "websites"].contains(p), !(top["settings"]?.object?.keys.contains("network.blocklist") ?? false) {
                let sites = v.array.map { _ in v.strings.joined(separator: ", ") } ?? v.string ?? ""
                top["settings"] = .obj((top["settings"]?.object ?? [:]).merging(["network.blocklist": .str(sites)]) { a, _ in a })
                note("Changed '\(k)' to the setting 'network.blocklist'")
            } else if let r = rule(k) ?? Repair.closest(k, Array(rules)), top[r] == nil { top[r] = v; note("Changed '\(k)' to '\(r)'") } else if let s = setting(k), !(top["settings"]?.object?.keys.contains(s) ?? false) {
                top["settings"] = .obj((top["settings"]?.object ?? [:]).merging([s: v]) { a, _ in a })
                note("Moved '\(k)' into the settings as '\(s)'")
            } else { note("⚠️ Left out '\(k)': there is no such rule") }
            top[k] = nil
        }

        var settings = top["settings"]?.object ?? [:]
        for (k, v) in settings.sorted(by: { $0.key < $1.key }) where rules.contains(k) { settings[k] = nil; if top[k] == nil { top[k] = v }; note("Moved '\(k)' out of the settings") }
        for (k, v) in top.sorted(by: { $0.key < $1.key }) where SettingsStore.byKey[k] != nil { top[k] = nil; if settings[k] == nil { settings[k] = v }; note("Moved '\(k)' into the settings") }
        for (k, v) in settings.sorted(by: { $0.key < $1.key }) {
            var key = k
            if SettingsStore.byKey[k] == nil {
                settings[k] = nil
                guard let s = setting(k), settings[s] == nil else { note("⚠️ Left out the setting '\(k)': Grid OS does not have it"); continue }
                note("Changed the setting '\(k)' to '\(s)'")
                key = s
            }
            let s = SettingsStore.byKey[key]!
            if s.accepts(v) { settings[key] = v; continue }
            settings[key] = nil
            if let fit = fitting(v, s) { settings[key] = fit; note("Changed '\(key)' from \(v.encoded()) to \(fit.encoded())") } else { note("⚠️ Left out '\(key)': it cannot be \(v.encoded()). Use \(s.expected)") }
        }
        top["settings"] = settings.isEmpty ? nil : .obj(settings)

        // Each rule in the form it needs.
        for k in ["allowInstall", "allowUninstall", "allowScripts", "requirePasscode", "erase"] {
            guard let v = top[k], v.bool == nil else { continue }
            top[k] = nil
            if let b = yesNo(v) { top[k] = .bool(b); note("Wrote '\(k)' as true or false") } else if !v.isNull { note("⚠️ Left out '\(k)': it must be true or false") }
        }
        for k in ["organization", "message", "removalCode", "url"] {
            guard let v = top[k], v.string == nil else { continue }
            top[k] = v.number.map { .str(formatNumber($0)) }
            if !v.isNull { note(v.number != nil ? "Wrote '\(k)' as text" : "⚠️ Left out '\(k)': it must be text") }
        }
        if let u = top["url"]?.string, !u.hasPrefix("https://") { top["url"] = nil; if !u.isEmpty { note("⚠️ Left out 'url': it must start with https://") } }
        if let u = top["url"]?.string, ["example.", "your", "yourdomain"].contains(where: { u.lowercased().replacingOccurrences(of: "https://", with: "").hasPrefix($0) }) { top["url"] = nil; note("⚠️ Left out 'url': \(u) is only an example address") }
        if top["removalCode"]?.string == "" { top["removalCode"] = nil }
        if (top["organization"]?.string ?? "").trimmingCharacters(in: .whitespaces).isEmpty { top["organization"] = "My organization"; note("Added a name for the organization") }
        // Built-in apps always stay unless they are blocked, so a list of allowed ones means: block the rest.
        let builtIn = ["grid.browser", "grid.camera", "grid.photos", "grid.files", "grid.store", "grid.clock", "grid.notes", "grid.terminal", "grid.ide"]
        if let list = top["allowedApps"]?.array, case let kept = JSON.arr(list).strings.filter({ $0.hasPrefix("grid.") }), !kept.isEmpty {
            let blocked = JSON(builtIn.filter { !kept.contains($0) } + (top["blockedApps"]?.strings ?? []).filter { !kept.contains($0) })
            top["blockedApps"] = blocked
            top["allowedApps"] = JSON(JSON.arr(list).strings.filter { !$0.hasPrefix("grid.") })
            note("Blocked the other built-in apps, because only some were allowed")
        }
        // `grid.contacts` and the like are features, not apps.
        if let list = top["blockedApps"]?.array {
            var features: [String] = []
            let apps = JSON.arr(list).strings.filter { id in
                guard id.hasPrefix("grid."), !builtIn.contains(id), id != "grid.settings" else { return true }
                if let c = capability(String(id.dropFirst(5))) { features += c; note("Changed the app '\(id)', which does not exist, to \(c.map { "'\($0)'" }.joined(separator: " and "))") } else { note("⚠️ Left out '\(id)': there is no such app") }
                return false
            }
            top["blockedApps"] = JSON(apps)
            if !features.isEmpty { top["blockedCapabilities"] = JSON((top["blockedCapabilities"]?.strings ?? []) + features) }
        }
        for k in ["blockedCapabilities", "blockedApps", "allowedApps"] {
            guard let v = top[k] else { continue }
            var list = v.strings
            if let s = v.string { list = s.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }; note("Wrote '\(k)' as a list") } else if v.array == nil || list.count != v.array!.count { note("Kept only the names in '\(k)'") }
            if k == "blockedCapabilities" {
                list = list.flatMap { n -> [String] in
                    if Capability(rawValue: n) != nil { return [n] }
                    guard let c = capability(n) else { note("⚠️ Left out '\(n)': there is no such feature to block"); return [] }
                    note("Changed '\(n)' to \(c.map { "'\($0)'" }.joined(separator: " and "))")
                    return c
                }
            }
            var seen: Set<String> = []
            list = list.filter { !$0.isEmpty && seen.insert($0).inserted }
            // An empty list of allowed apps means something, an empty list of blocked ones does not.
            top[k] = list.isEmpty && k != "allowedApps" ? nil : JSON(list)
        }
        if top != before || !changes.isEmpty { t = JSON.obj(top).encoded(pretty: true) + "\n" }
        return (t, changes)
    }

    private static func setting(_ k: String) -> String? {
        func plain(_ s: String) -> String { s.lowercased().filter { $0.isLetter || $0.isNumber } }
        let p = plain(k), all = Array(SettingsStore.byKey.keys)
        if let same = all.first(where: { plain($0) == p }) { return same }
        // The last part alone, or the words shown in Settings, when only one setting fits.
        let ends = k.contains(".") ? [] : all.filter { plain(String($0.split(separator: ".").last ?? "")) == plain(String(k.split(separator: ".").last ?? "")) && plain(k).count > 3 }
        if ends.count == 1 { return ends[0] }
        let titled = SettingsStore.schema.filter { plain($0.title) == p }
        if titled.count == 1 { return titled[0].key }
        return Repair.closest(k, all)
    }
    private static func yesNo(_ v: JSON) -> Bool? {
        if let n = v.number { return n == 1 ? true : n == 0 ? false : nil }
        switch v.string?.lowercased().trimmingCharacters(in: .whitespaces) {
        case "true", "yes", "on", "enabled", "required": return true
        case "false", "no", "off", "disabled": return false
        default: return nil
        }
    }
    /// The nearest value a setting accepts, if it is clear which one is meant.
    private static func fitting(_ v: JSON, _ s: Setting) -> JSON? {
        switch s.kind {
        case .toggle: return yesNo(v).map { .bool($0) }
        case .text:
            if let l = v.array { return .str(l.compactMap(\.string).joined(separator: ", ")) }
            return v.number.map { .str(formatNumber($0)) }
        case .slider(let a, let b, _): return (v.number ?? v.string.flatMap { Double($0.trimmingCharacters(in: .letters.union(.whitespaces))) }).map { .num(min(b, max(a, $0))) }
        case .choice(let options):
            let said = (v.string ?? v.number.map(formatNumber) ?? (v.bool == false ? "off" : "")).lowercased()
            if let o = options.first(where: { $0.0.lowercased() == said || $0.1.lowercased() == said }) { return .str(o.0) }
            if ["never", "off", "none", "disabled"].contains(said), options.contains(where: { $0.1 == "Never" }) { return .str(options.first { $0.1 == "Never" }!.0) }
            // Times are choices written as numbers: the nearest one that is not longer than asked for.
            if let n = Double(said), n > 0 {
                let numbers = options.compactMap { Double($0.0) }.filter { $0 > 0 }.sorted()
                if numbers.count > 1 { return .str(formatNumber(numbers.last { $0 <= n } ?? numbers[0])) }
            }
            return nil
        }
    }
    private static func capability(_ n: String) -> [String]? {
        let p = n.lowercased().filter { $0.isLetter }
        let words: [String: [Capability]] = ["camera": [.camera], "microphone": [.mic], "mic": [.mic], "recording": [.mic], "audio": [.mic], "photos": [.photosRead, .photosWrite], "photo": [.photosRead, .photosWrite], "contacts": [.contactsRead, .contactsWrite], "messages": [.messages], "messaging": [.messages], "sms": [.messages], "texting": [.messages],
            "internet": [.http, .web], "network": [.http, .web], "http": [.http], "web": [.web], "webview": [.web], "browser": [.web], "browsing": [.web], "files": [.fsRead, .fsWrite], "allfiles": [.fsRead, .fsWrite], "notifications": [.notificationsPost], "clipboard": [.systemClipboard], "install": [.installerInstall], "installer": [.installerInstall], "installapps": [.installerInstall]]
        if let c = words[p] { return c.map(\.rawValue) }
        return Repair.closest(n, Capability.allCases.map(\.rawValue)).map { [$0] }
    }

    /// Reads almost-JSON: comments of any language, single or missing quotes, stray or missing commas, Python words and
    /// brackets left open. What is in quotes is kept as it is. Always ends in something valid, or nil if there is no map.
    private struct Lenient {
        private let c: [Character]
        private var i = 0
        init?(_ text: String) {
            let all = Array(text.replacingOccurrences(of: "\r\n", with: "\n").map { "\u{201C}\u{201D}".contains($0) ? "\"" : $0 })
            guard let start = all.firstIndex(of: "{") else { return nil }
            c = Array(all[start...])
        }
        private func at(_ k: Int) -> Character { k < c.count ? c[k] : "\0" }
        private mutating func skip(_ also: String = "") {
            while i < c.count {
                if c[i].isWhitespace || also.contains(c[i]) { i += 1 } else if c[i] == "#" || (c[i] == "/" && at(i + 1) == "/") || (c[i] == "-" && at(i + 1) == "-") { while i < c.count, c[i] != "\n" { i += 1 } } else if c[i] == "/", at(i + 1) == "*" {
                    i += 2
                    while i < c.count, !(c[i] == "*" && at(i + 1) == "/") { i += 1 }
                    i = min(c.count, i + 2)
                } else if c[i] == "<", at(i + 1) == "!" { while i < c.count, c[i] != ">" { i += 1 }; i = min(c.count, i + 1) } else { return }
            }
        }
        /// Text in quotes, or a bare word.
        private mutating func word() -> (text: String, quoted: Bool) {
            let q = at(i)
            var s = ""
            if "\"'`".contains(q) {
                i += 1
                while i < c.count, c[i] != q, c[i] != "\n" {
                    if c[i] == "\\", i + 1 < c.count {
                        i += 1
                        switch c[i] {
                        case "n": s.append("\n")
                        case "t": s.append("\t")
                        default: s.append(c[i])
                        }
                    } else { s.append(c[i]) }
                    i += 1
                }
                if i < c.count { i += 1 }
                return (s, true)
            }
            while i < c.count, c[i].isLetter || c[i].isNumber || "._-+@".contains(c[i]) { s.append(c[i]); i += 1 }
            if s.isEmpty { i += 1 }
            return (s, false)
        }
        mutating func map(outermost: Bool = false) -> JSON {
            i += 1
            var o: [String: JSON] = [:]
            while true {
                skip(",:;=")
                guard i < c.count else { break }
                if c[i] == "}" {
                    i += 1
                    // A bracket too many does not end the profile while more of it follows.
                    if outermost { skip(",:;"); if i < c.count, c[i] == "\"" || c[i] == "'" { continue } }
                    break
                }
                if c[i] == "{" || c[i] == "[" || c[i] == "]" { if c[i] == "]" { i += 1 } else { _ = value() }; continue }
                let k = word().text
                skip()
                // Two texts in a row are a name and its value with the colon forgotten.
                if i >= c.count || ",}]".contains(c[i]) { continue }
                skip(":=")
                if i >= c.count || ",}".contains(c[i]) { continue }
                let v = value()
                if !k.isEmpty { o[k] = v }
            }
            return .obj(o)
        }
        private mutating func value() -> JSON {
            if at(i) == "{" { return map() }
            if at(i) == "[" {
                i += 1
                var a: [JSON] = []
                while true {
                    skip(",;")
                    guard i < c.count else { break }
                    if c[i] == "]" { i += 1; break }
                    if c[i] == "}" { break }
                    let before = i, v = value()
                    skip()
                    // A name with a colon belongs to the map around a list that was never closed.
                    if at(i) == ":" { i = before; break }
                    if v != .null { a.append(v) }
                }
                return .arr(a)
            }
            if at(i) == "]" { i += 1; return .null }
            let (s, quoted) = word()
            if quoted { return .str(s) }
            switch s {
            case "true", "True", "yes", "on": return true
            case "false", "False", "no", "off": return false
            case "", "null", "None", "nil", "undefined": return .null
            default: return Double(s).flatMap { $0.isFinite ? .num($0) : nil } ?? .str(s)
            }
        }
    }

    static func validate(_ text: String) throws -> JSON {
        func bad(_ m: String) -> MLXError { MLXError("Management profile: \(m)", kind: "PolicyError") }
        let j: JSON
        do { j = try JSON.parse(text) } catch { throw bad("\(error)") }
        guard let org = j["organization"].string, !org.isEmpty else { throw bad("'organization' is missing") }
        for c in j["blockedCapabilities"].strings where Capability(rawValue: c) == nil { throw bad("unknown capability '\(c)'") }
        // A misspelled rule would otherwise do nothing, while looking as if it were in force.
        for k in (j.object ?? [:]).keys.sorted() where !rules.contains(k) { throw bad("unknown rule '\(k)'" + (Repair.closest(k, Array(rules)).map { ". Did you mean '\($0)'?" } ?? "")) }
        for k in ["allowInstall", "allowUninstall", "allowScripts", "requirePasscode"] where !j[k].isNull && j[k].bool == nil { throw bad("'\(k)' must be true or false") }
        for k in ["blockedCapabilities", "blockedApps", "allowedApps"] where !j[k].isNull && (j[k].array == nil || j[k].strings.count != j[k].array!.count) { throw bad("'\(k)' must be a list of names in quotes") }
        for k in ["message", "removalCode", "url"] where !j[k].isNull && j[k].string == nil { throw bad("'\(k)' must be text in quotes") }
        if !j["settings"].isNull, j["settings"].object == nil { throw bad("'settings' must be a map") }
        for (k, v) in j["settings"].object ?? [:] {
            guard let s = SettingsStore.byKey[k] else { throw bad("unknown setting '\(k)'" + (Repair.closest(k, Array(SettingsStore.byKey.keys)).map { ". Did you mean '\($0)'?" } ?? "")) }
            guard s.accepts(v) else { throw bad("'\(k)' cannot be \(v.encoded()). Use \(s.expected)") }
        }
        if let u = j["url"].string, !u.hasPrefix("https://") { throw bad("'url' must start with https://") }
        return j
    }

    static func summary(_ j: JSON) -> [String] {
        var out: [String] = []
        let n = j["settings"].object?.count ?? 0
        if n > 0 { out.append("Locks \(n) setting\(n == 1 ? "" : "s")") }
        let caps = j["blockedCapabilities"].strings.compactMap { Capability(rawValue: $0)?.title }
        if !caps.isEmpty { out.append("Blocks: " + caps.joined(separator: ", ")) }
        if !j["blockedApps"].strings.isEmpty { out.append("Blocks apps: " + j["blockedApps"].strings.joined(separator: ", ")) }
        if j["allowedApps"].array != nil { out.append("Allows only these installed apps: " + j["allowedApps"].strings.joined(separator: ", ")) }
        if j["allowInstall"].bool == false { out.append("Prevents installing apps") }
        if j["allowUninstall"].bool == false { out.append("Prevents removing apps") }
        if j["allowScripts"].bool == false { out.append("Prevents running .mlx files") }
        if j["requirePasscode"].bool == true { out.append("Requires a passcode") }
        if j["url"].string != nil { out.append("Can update these rules, or erase Grid OS, from \(j["url"].string!)") }
        if j["removalCode"].string != nil { out.append("Can only be removed with a code") }
        return out
    }

    func enroll(_ text: String) throws {
        guard !enrolled else { throw MLXError("Grid OS is already managed. Remove the current profile first", kind: "PolicyError") }
        try store(try MDM.validate(text))
    }
    private func store(_ j: JSON) throws {
        try kernel.fs.write(MDM.path, j.encoded(pretty: true))
        load()
        kernel.settings.onChange?("*")
        kernel.broadcast("mdm")
    }
    func unenroll(_ code: String) throws {
        let p = current
        if let want = p["removalCode"].string, want != code { throw MLXError("The removal code is wrong", kind: "PolicyError") }
        if kernel.fs.exists(MDM.path) { try kernel.fs.remove(MDM.path) }
        load()
        kernel.settings.onChange?("*")
        kernel.broadcast("mdm")
    }
    /// Fetches the newest profile from its own URL. Returns true if it changed.
    func sync() throws -> Bool {
        guard let u = current["url"].string else { throw MLXError("This profile has no update address", kind: "PolicyError") }
        let r = try HTTP.send(.init(url: u, method: "GET", headers: [:], body: nil), kernel.settings, enforcePolicy: false)
        guard r.status == 200 else { throw MLXError("The management server answered \(r.status)", kind: "HTTPError") }
        let j = try MDM.validate(String(decoding: r.body, as: UTF8.self))
        guard j["organization"] == current["organization"] else { throw MLXError("The update is for a different organization", kind: "PolicyError") }
        if j["erase"].bool == true { try kernel.erase(); return true }
        if j == current { return false }
        try store(j)
        return true
    }

    // MARK: Rules

    func blocks(_ c: Capability, runner: Runner) -> String? {
        guard runner != .kernel, current["blockedCapabilities"].strings.contains(c.rawValue) else { return nil }
        return "\(c.title) is blocked by \(current["organization"].string ?? "your organization")"
    }
    func blocksApp(_ id: String, system: Bool) -> Bool {
        let p = current
        if p["blockedApps"].strings.contains(id) { return id != "grid.settings" } // Settings stays, so a profile can always be seen and removed.
        if !system, p["allowedApps"].array != nil { return !p["allowedApps"].strings.contains(id) }
        return false
    }
    func allows(_ key: String) -> Bool { current[key].bool ?? true }
}
