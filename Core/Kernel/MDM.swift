import Foundation

/// Device management for Grid OS itself: an organization's profile can lock settings, block apps and
/// capabilities, and control installs. It governs only what happens inside Grid OS.
final class MDM {
    static let path = "/System/Config/mdm.json"
    private let kernel: GridKernel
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

    static func validate(_ text: String) throws -> JSON {
        func bad(_ m: String) -> MLXError { MLXError("Management profile: \(m)", kind: "PolicyError") }
        let j: JSON
        do { j = try JSON.parse(text) } catch { throw bad("\(error)") }
        guard let org = j["organization"].string, !org.isEmpty else { throw bad("'organization' is missing") }
        for c in j["blockedCapabilities"].strings where Capability(rawValue: c) == nil { throw bad("unknown capability '\(c)'") }
        let known: Set = ["organization", "message", "settings", "blockedCapabilities", "blockedApps", "allowedApps", "allowInstall", "allowUninstall", "allowScripts", "requirePasscode", "removalCode", "url", "erase"]
        // A misspelled rule would otherwise do nothing, while looking as if it were in force.
        for k in (j.object ?? [:]).keys.sorted() where !known.contains(k) { throw bad("unknown rule '\(k)'" + (Repair.closest(k, Array(known)).map { ". Did you mean '\($0)'?" } ?? "")) }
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
