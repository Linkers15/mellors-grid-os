import Foundation

/// The original system: files that ship inside the IPA. An instance can lay its own changes over it (see `CustomSystem`).
struct SystemImage {
    var apps: [AppPackage]
    var kernel: [String: String] // name.mlx → source
    /// The VM Manager, which runs outside every instance.
    var manager = ""
}

/// What the VM Manager gave this instance.
struct InstanceLimits { var memory = 256, disk = 2048 } // MB

final class GridKernel {
    static let version = "1.2.0"

    let fs: GridFS
    let settings: SettingsStore
    private(set) lazy var mdm = MDM(self)
    weak var host: GridHost?
    private var image = SystemImage(apps: [], kernel: [:])
    private var original = SystemImage(apps: [], kernel: [:])
    /// Which instance this is. The first one keeps the name `main`.
    var instanceID = "main", instanceName = "Mellors Grid OS"
    var limits = InstanceLimits() { didSet { applyQuota() } }
    /// Starts the original system, leaving the instance's own changes to it unused.
    var safeMode = false
    /// Set only for the VM Manager's kernel.
    var hypervisor: InstanceStore?
    /// Opened by the VM Manager to look at its disk. Nothing in it is running.
    var cold = false
    private(set) var bootTime = GridFS.now()

    private let lock = NSRecursiveLock()
    private var processes: [Int: GridProcess] = [:]
    /// Counts on across instances, so a program that is still closing cannot be mistaken for a new one.
    private static var lastPID = 0
    private static let pidLock = NSLock()
    private static func newPID() -> Int { pidLock.lock(); defer { pidLock.unlock() }; lastPID += 1; return lastPID }
    private var foreground: Int?
    private var permissions: [String: [String: Bool]] = [:]
    private var manifests: [String: Manifest] = [:]
    private var systemIDs: Set<String> = []
    private var home: [String: JSON] = [:]
    private var notes: [Note] = []
    private var scheduled: [Note] = []
    private var logs: [JSON] = []
    private var audits: [JSON] = []
    private var secure: JSON = .null
    private(set) var locked = false
    private var ticker: DispatchSourceTimer?
    private let work = DispatchQueue(label: "grid.kernel", attributes: .concurrent)

    private func sync<T>(_ body: () throws -> T) rethrows -> T { lock.lock(); defer { lock.unlock() }; return try body() }

    init(at root: URL) throws {
        fs = try GridFS(at: root)
        settings = SettingsStore(fs: fs)
        settings.onChange = { [unowned self] k in
            applyQuota()
            host?.settingsChanged(k)
            broadcast("settings", .str(k))
        }
        fs.onChange = { [unowned self] p in if !p.hasPrefix("/System") { broadcast("files", .str(p)) } }
        applyQuota()
    }
    private func applyQuota() { fs.quota = min(limits.disk, Int(settings.num("storage.quota"))) << 20 }

    private func readJSON(_ p: String) -> JSON { (try? JSON.parse(fs.readText(p))) ?? .null }

    // MARK: Boot

    func boot(_ given: SystemImage) throws {
        original = given
        let custom = safeMode ? CustomSystem.Result(image: given) : CustomSystem(fs: fs).apply(to: given)
        image = custom.image
        bootTime = GridFS.now()
        for d in ["/System/Config", "/System/Kernel", "/System/Apps", "/Apps", "/Data", "/tmp", "/Home/Documents", "/Home/Downloads", "/Home/Photos", "/Home/Recordings", "/Home/Scripts", "/Home/.Trash"] where !fs.exists(d) { try fs.mkdir(d) }
        // System code is always written again from the image, so nothing running in the instance can change it for good.
        for d in try fs.list("/System/Apps") where !image.apps.contains(where: { $0.manifest.id == d.name }) { try fs.remove(d.path) }
        for (n, s) in image.kernel where (try? fs.readText("/System/Kernel/" + n)) != s { try fs.write("/System/Kernel/" + n, s) }
        for p in image.apps {
            let dir = "/System/Apps/" + p.manifest.id
            let stamp = "\(p.manifest.version) \(p.hash)"
            if (try? fs.readText(dir + "/.stamp")) == stamp, !p.hash.isEmpty { continue }
            if fs.exists(dir) { try fs.remove(dir) }
            for (n, d) in p.files { try fs.write(dir + "/" + n, d) }
            try fs.write(dir + "/.stamp", stamp)
        }
        sync {
            manifests = [:]
            systemIDs = []
            for p in image.apps { manifests[p.manifest.id] = p.manifest; systemIDs.insert(p.manifest.id) }
            for d in (try? fs.list("/Apps")) ?? [] {
                if let m = try? Manifest(fs.readText(d.path + "/manifest.json")), !systemIDs.contains(m.id) { manifests[m.id] = m }
            }
            permissions = (readJSON("/System/Config/permissions.json").object ?? [:]).mapValues { ($0.object ?? [:]).compactMapValues(\.bool) }
            home = readJSON("/System/Config/home.json").object ?? [:]
            notes = (readJSON("/System/Config/notifications.json")["history"].array ?? []).map(Note.init)
            scheduled = (readJSON("/System/Config/notifications.json")["scheduled"].array ?? []).map(Note.init)
        }
        loadSecure()
        if fs.exists("/System/Staging") { try fs.remove("/System/Staging") }
        locked = settings.bool("lock.enabled") || hasPasscode
        log("normal", nil, "Grid OS \(GridKernel.version) starting")
        for p in custom.problems { log("error", nil, p) }
        startTicker()
        try startKernelProgram("boot")
        if safeMode { host?.toast("Safe mode: this instance is running the original system", from: "Grid OS") } else if let p = custom.problems.first { host?.toast(p, from: "Grid OS") }
    }
    /// The passcode and management rules, which the VM Manager also needs.
    func loadSecure() {
        let s = readJSON("/System/Config/secure.json")
        sync { secure = s }
        mdm.load()
    }
    /// Starts the VM Manager, which is this kernel's only program.
    func bootManager(_ given: SystemImage) throws {
        image = SystemImage(apps: [], kernel: ["manager.mlx": given.manager])
        for d in ["/System/Config", "/tmp"] where !fs.exists(d) { try fs.mkdir(d) }
        for f in try fs.list("/tmp") { try fs.remove(f.path) }
        try startKernelProgram("manager")
    }

    @discardableResult
    func startKernelProgram(_ name: String) throws -> GridProcess {
        if let running = process(app: "grid.kernel." + name) { return running }
        guard let s = image.kernel[name + ".mlx"] else { throw MLXError("There is no kernel program '\(name)'", kind: "KernelError") }
        let p = spawn(runner: .kernel, appID: "grid.kernel." + name, name: ["home": "Home Screen", "nav": "Navigation Bar", "manager": "VM Manager"][name] ?? name.capitalized, manifest: nil, folder: "/System/Kernel", home: "/System/Config", args: .null, granted: [])
        p.start(s, file: name + ".mlx")
        return p
    }

    private func startTicker() {
        ticker?.cancel()
        let t = DispatchSource.makeTimerSource(queue: work)
        t.schedule(deadline: .now() + 1, repeating: 1)
        t.setEventHandler { [weak self] in self?.fireScheduled(); self?.checkMemory() }
        t.resume()
        ticker = t
    }

    func restart() {
        for p in running() { p.kill() }
        sync { processes = [:]; foreground = nil }
        host?.restart()
        if cold { return }
        do { try boot(original) } catch { log("error", nil, "Restart failed: \(error)") }
    }
    func shutDown() {
        ticker?.cancel()
        for p in running() { p.kill() }
    }

    /// Removes every app, file, setting and passcode.
    func erase() throws {
        for p in running() { p.kill() }
        for n in scheduled { host?.cancelNative(n.id) }
        for d in ["/Apps", "/Data", "/Home", "/tmp", "/System/Config"] where fs.exists(d) { try fs.remove(d) }
        try settings.reset()
        restart()
    }

    // MARK: Processes

    private func spawn(runner: Runner, appID: String, name: String, manifest: Manifest?, folder: String, home: String?, args: JSON, granted: Set<Capability>) -> GridProcess {
        let p: GridProcess = sync {
            let pid = GridKernel.newPID()
            let p = GridProcess(pid: pid, runner: runner, appID: appID, name: name, manifest: manifest, folder: folder, home: home ?? "/tmp/script-\(pid)", args: args, granted: granted, kernel: self)
            processes[pid] = p
            return p
        }
        log("verbose", p, "Started")
        return p
    }
    func running() -> [GridProcess] { sync { processes.values.sorted { $0.pid < $1.pid } } }
    func process(_ pid: Int) -> GridProcess? { sync { processes[pid] } }
    func process(app: String) -> GridProcess? { sync { processes.values.first { $0.appID == app && !$0.isFinished } } }

    func processEnded(_ p: GridProcess, _ failure: MLXError?) {
        sync {
            processes[p.pid] = nil
            if foreground == p.pid { foreground = nil }
        }
        if p.runner == .script, fs.exists(p.home) { try? fs.remove(p.home) }
        if let failure {
            log("error", p, "\(failure)")
            // Scripts started from Terminal or the IDE report their own errors there.
            if p.onExit == nil { host?.toast("\(p.name) stopped: \(failure.message)", from: "Grid OS") }
        }
        host?.didExit(p)
        broadcast("processes")
        // A changed part of the system that breaks is replaced by the original, so an instance always stays usable.
        let part = p.appID.replacingOccurrences(of: "grid.kernel.", with: "") + ".mlx"
        if p.runner == .kernel, failure != nil || part != "boot.mlx", !p.wasStopped, let good = original.kernel[part], image.kernel[part] != good {
            image.kernel[part] = good
            log("error", p, "The changed \(p.name) stopped, so the original took over")
            host?.toast("The changed \(p.name) stopped working. The original is used until you restart.", from: "Grid OS")
            work.async { [self] in _ = try? startKernelProgram(String(part.dropLast(4))) }
        }
    }

    // MARK: Memory

    /// What Mellorix programs hold, in bytes. Each program also counts for a fixed amount for its code and thread.
    var memoryUsed: Int { running().reduce(0) { $0 + $1.memory + GridKernel.perProgram } }
    static let perProgram = 1 << 20

    /// Asks programs to count what they hold, and closes some if together they hold more than the instance was given.
    func checkMemory() {
        let list = running(), limit = limits.memory << 20
        for p in list { p.requestMeasure() }
        var over = memoryUsed - limit
        guard over > 0 else { return }
        // Apps nobody is looking at go first, the longest open ones before the rest.
        let apps = list.filter { $0.runner != .kernel }
        for p in apps.filter({ !$0.visible }) + apps.filter(\.visible).sorted(by: { $0.memory > $1.memory }) where over > 0 {
            over -= p.memory + GridKernel.perProgram
            log("error", p, "Closed to free memory. This instance has \(limits.memory) MB")
            host?.toast(p.visible ? "\(p.name) was closed because it needs more memory than this instance has (\(limits.memory) MB)" : "\(p.name) was closed to free memory", from: "Grid OS")
            p.kill()
        }
    }

    /// The display calls this whenever a different app (or none) fills the screen.
    func setForeground(_ pid: Int?) {
        let (old, new): (GridProcess?, GridProcess?) = sync {
            let o = foreground.flatMap { processes[$0] }
            foreground = pid
            return (o, pid.flatMap { processes[$0] })
        }
        if old !== new { old?.visible = false }
        new?.visible = true
        if old !== new { broadcast("front", new.map { .str($0.appID) } ?? .null) }
    }

    /// What the Back button does.
    func goBack() {
        let p = sync { foreground.flatMap { processes[$0] } }
        (p ?? process(app: "grid.kernel.home"))?.post(.back)
    }

    private func isSystem(_ id: String) -> Bool { sync { systemIDs.contains(id) } }

    /// Opens an app, asking about sensitive access first. Returns at once; problems are shown to the user.
    func launch(_ id: String, _ args: JSON = .null) {
        work.async { [self] in
            do { try launchNow(id, args) } catch { host?.toast((error as? MLXError)?.message ?? "\(error)", from: "Grid OS") }
        }
    }

    private var launching: Set<String> = []

    @discardableResult
    func launchNow(_ id: String, _ args: JSON = .null) throws -> GridProcess? {
        guard let m = manifest(id) else { throw MLXError("'\(id)' is not installed", kind: "AppError") }
        let system = isSystem(id)
        guard !mdm.blocksApp(id, system: system) else { throw MLXError("\(m.name) is blocked by your organization", kind: "PolicyError") }
        guard !m.developerOnly || settings.bool("developer.enabled") else { throw MLXError("Turn on Developer Mode in Settings to use \(m.name)", kind: "PermissionError") }
        if let p = process(app: id) {
            if !args.isNull { p.post(.named("open", args)) }
            host?.present(p)
            return p
        }
        // Tapping an icon twice must not ask twice or start two copies.
        guard sync({ launching.insert(id).inserted }) else { return nil }
        defer { sync { _ = launching.remove(id) } }
        var granted: Set<Capability> = []
        if !system {
            let ask = m.permissions.filter { $0.access(.user) == .ask && mdm.blocks($0, runner: .user) == nil }
            var known = sync { permissions[id] ?? [:] }
            if ask.contains(where: { known[$0.rawValue] == nil }) {
                let items = ask.map { ReviewItem(capability: $0, allowed: known[$0.rawValue] ?? true) }
                guard let answer = host?.review(ReviewRequest(appID: id, title: m.name, runner: .user, source: "By \(m.author), version \(m.version)", notes: [], items: items)) else { return nil }
                for i in answer { known[i.capability.rawValue] = i.allowed }
                try setPermissions(id, known)
            }
            granted = Set(ask.filter { known[$0.rawValue] == true })
        }
        let limit = Int(settings.num("apps.maxRunning"))
        let open = running().filter { $0.runner == .user || $0.runner == .system }
        if open.count >= limit { open.filter { !$0.visible }.prefix(open.count - limit + 1).forEach { $0.kill() } }
        let dir = (system ? "/System/Apps/" : "/Apps/") + id
        let source = try fs.readText(dir + "/" + m.entry)
        if !fs.exists("/Data/" + id) { try fs.mkdir("/Data/" + id, owner: id) }
        let p = spawn(runner: system ? .system : .user, appID: id, name: m.name, manifest: m, folder: dir, home: "/Data/" + id, args: args, granted: granted)
        p.start(source, file: m.entry)
        broadcast("processes")
        return p
    }

    /// Runs a .mlx file on its own. Nothing the user agrees to here is remembered.
    @discardableResult
    func runScript(name: String, source: String, folder: String, args: JSON = .null, onOutput: ((String) -> Void)? = nil, onExit: ((MLXError?) -> Void)? = nil) throws -> GridProcess? {
        guard settings.bool("security.scripts") else { throw MLXError("Running .mlx files is turned off in Settings > Security", kind: "PermissionError") }
        guard mdm.allows("allowScripts") else { throw MLXError("Your organization does not allow .mlx files", kind: "PolicyError") }
        var usage = APIUsage(), seen: Set<String> = []
        func scan(_ src: String, _ file: String) throws {
            let p = try Parser.parse(src, file: file)
            usage.merge(p.usage)
            for i in p.imports {
                let full = GridFS.normalize(i, base: folder)
                if GridFS.contains(folder, full), seen.insert(full).inserted { try scan(try fs.readText(full), full) }
            }
        }
        try scan(source, name)
        let caps = APIRegistry.capabilities(usage, certain: false)
        let ask = caps.filter { $0.access(.script) == .ask && mdm.blocks($0, runner: .script) == nil }
        var notes: [String] = []
        let never = caps.filter { $0.access(.script) == .deny }
        if !never.isEmpty { notes.append("It also tries to use \(never.map(\.title).joined(separator: ", ")). A .mlx file can never do that, so those parts will fail.") }
        if !usage.wildcard.isEmpty { notes.append("It hides exactly how it uses: \(usage.wildcard.sorted().joined(separator: ", ")).") }
        if ask.contains(.http), ask.contains(where: { [.fsRead, .photosRead, .contactsRead, .mic, .camera, .systemClipboard].contains($0) }) { notes.append("It can read private data and also reach the internet, so it could send that data away.") }
        var granted: Set<Capability> = []
        if !ask.isEmpty || settings.bool("security.warnScripts") {
            // Sensitive access starts switched off for the riskiest items, so running quickly is the safe choice.
            let items = ask.map { ReviewItem(capability: $0, allowed: $0.risk != .high) }
            guard let answer = host?.review(ReviewRequest(appID: "", title: name, runner: .script, source: folder, notes: notes, items: items)) else { return nil }
            granted = Set(answer.filter(\.allowed).map(\.capability))
        }
        let p = spawn(runner: .script, appID: "script.\(GridFS.name(name))", name: name, manifest: nil, folder: folder, home: nil, args: args, granted: granted)
        p.onOutput = onOutput
        p.onExit = onExit
        try fs.mkdir(p.home, owner: p.appID)
        p.start(source, file: name)
        broadcast("processes")
        return p
    }

    func broadcast(_ event: String, _ data: JSON = .null) { for p in running() { p.post(.named(event, data)) } }

    // MARK: Installed apps

    func manifest(_ id: String) -> Manifest? { sync { manifests[id] } }

    func appList() -> [JSON] {
        let dev = settings.bool("developer.enabled")
        return sync { manifests.values.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending } }.compactMap { m in
            if m.developerOnly && !dev { return nil }
            let sys = isSystem(m.id)
            var o = m.json.object!
            o["system"] = .bool(sys)
            o["blocked"] = .bool(mdm.blocksApp(m.id, system: sys))
            o["installed"] = .num(sys ? 0 : fs.stat("/Apps/" + m.id)?.created ?? 0)
            o["size"] = JSON(fs.stat((sys ? "/System/Apps/" : "/Apps/") + m.id)?.size ?? 0)
            o["dataSize"] = JSON(fs.stat("/Data/" + m.id)?.size ?? 0)
            return .obj(o)
        }
    }

    /// Checks and installs a package. Always confirms with the user unless a trusted caller already has.
    func install(_ data: Data, expectedHash: String?, from: String, trusted: Bool, confirm: Bool = true) throws -> Manifest? {
        guard mdm.allows("allowInstall") else { throw MLXError("Your organization does not allow installing apps", kind: "PolicyError") }
        guard trusted || settings.bool("security.unknownSources") else { throw MLXError("Installing from files is turned off in Settings > Security", kind: "PermissionError") }
        let p = try AppPackage(data), m = p.manifest
        if let h = expectedHash, h.lowercased() != p.hash { throw MLXError("\(m.name) does not match the version listed in GridStore. It was not installed", kind: "PackageError") }
        guard !m.id.hasPrefix(Manifest.reservedPrefix) else { throw MLXError("App IDs starting with 'grid.' are reserved for Grid OS", kind: "PackageError") }
        guard !mdm.blocksApp(m.id, system: false) else { throw MLXError("\(m.name) is blocked by your organization", kind: "PolicyError") }
        let old = manifest(m.id)
        if let old, old.author != m.author, trusted == false { throw MLXError("A different '\(old.name)' with this ID is already installed. Remove it first", kind: "PackageError") }
        if confirm {
            var lines = ["By \(m.author), version \(m.version)" + (old.map { " (you have \($0.version))" } ?? ""), "From \(from)"]
            let ask = m.permissions.filter { $0.access(.user) == .ask }
            lines.append(ask.isEmpty ? "Uses no sensitive features." : "Will ask for: " + ask.map(\.title).joined(separator: ", "))
            if !p.undeclared.isEmpty { lines.append("⚠️ Its code also uses \(p.undeclared.map(\.title).joined(separator: ", ")) without saying so. Those parts will be blocked.") }
            if !trusted { lines.append("⚠️ This file did not come from GridStore. Only install apps from people you trust.") }
            guard host?.popup(PopupRequest(from: "Grid OS", kind: .confirm, title: old == nil ? "Install \(m.name)?" : "Update \(m.name)?", message: lines.joined(separator: "\n"), ok: old == nil ? "Install" : "Update", danger: !trusted), nil) == .bool(true) else { return nil }
        }
        process(app: m.id)?.kill()
        // Unpack beside the old version, then swap, so a full disk leaves the old app working.
        // Not in /tmp, which the boot program may be emptying at this moment.
        let staging = "/System/Staging/" + m.id, dir = "/Apps/" + m.id
        if fs.exists(staging) { try fs.remove(staging) }
        do { for (n, d) in p.files { try fs.write(staging + "/" + n, d, owner: m.id) } } catch {
            if fs.exists(staging) { try? fs.remove(staging) }
            throw error
        }
        if fs.exists(dir) { try fs.remove(dir) }
        try fs.move(staging, dir)
        sync { manifests[m.id] = m }
        log("normal", nil, "Installed \(m.name) \(m.version)")
        broadcast("apps")
        return m
    }

    func uninstall(_ id: String) throws {
        guard let m = manifest(id) else { throw MLXError("'\(id)' is not installed", kind: "AppError") }
        guard !isSystem(id) else { throw MLXError("\(m.name) is part of Grid OS and cannot be removed", kind: "AppError") }
        guard mdm.allows("allowUninstall") else { throw MLXError("Your organization does not allow removing apps", kind: "PolicyError") }
        process(app: id)?.kill()
        sync { manifests[id] = nil; permissions[id] = nil; home["widget:" + id] = nil; home["badge:" + id] = nil; notes.removeAll { $0.app == id } }
        for n in sync({ scheduled.filter { $0.app == id } }) { cancelNote(n.id) }
        for d in ["/Apps/", "/Data/"] where fs.exists(d + id) { try fs.remove(d + id) }
        try savePermissions()
        try saveHome()
        log("normal", nil, "Removed \(m.name)")
        broadcast("apps")
    }
    func clearData(_ id: String) throws {
        guard manifest(id) != nil else { throw MLXError("'\(id)' is not installed", kind: "AppError") }
        process(app: id)?.kill()
        if fs.exists("/Data/" + id) { try fs.remove("/Data/" + id) }
    }

    // MARK: Permissions

    func permissionsFor(_ id: String) -> [JSON] {
        guard let m = manifest(id) else { return [] }
        let sys = isSystem(id), known = sync { permissions[id] ?? [:] }
        return m.permissions.filter { $0.risk != .none }.map { c in
            ["capability": .str(c.rawValue), "title": .str(c.title), "warning": .str(c.warning), "risk": JSON(c.risk.rawValue),
             "state": .str(sys ? "system" : known[c.rawValue].map { $0 ? "allow" : "deny" } ?? "ask")]
        }
    }
    func setPermission(_ id: String, _ cap: String, _ allowed: Bool?) throws {
        guard let c = Capability(rawValue: cap), manifest(id)?.permissions.contains(c) ?? false else { throw MLXError("This app does not use '\(cap)'", kind: "AppError") }
        var known = sync { permissions[id] ?? [:] }
        known[cap] = allowed
        try setPermissions(id, known)
        process(app: id)?.setGranted(Set(known.filter(\.value).keys.compactMap(Capability.init(rawValue:))))
        broadcast("permissions")
    }
    private func setPermissions(_ id: String, _ k: [String: Bool]) throws { sync { permissions[id] = k }; try savePermissions() }
    private func savePermissions() throws {
        try fs.write("/System/Config/permissions.json", JSON.obj(sync { permissions }.mapValues { .obj($0.mapValues { .bool($0) }) }).encoded())
    }

    func audit(_ p: GridProcess, _ c: Capability) {
        guard settings.bool("privacy.audit") else { return }
        sync {
            // Repeated use within a minute is one entry.
            if let last = audits.last(where: { $0["app"].string == p.appID && $0["capability"].string == c.rawValue }), GridFS.now() - (last["time"].number ?? 0) < 60000 { return }
            audits.append(["time": .num(GridFS.now()), "app": .str(p.appID), "name": .str(p.name), "capability": .str(c.rawValue), "title": .str(c.title)])
            if audits.count > 500 { audits.removeFirst(100) }
        }
    }
    func auditLog() -> [JSON] { sync { audits.reversed() } }

    // MARK: Log

    func log(_ level: String, _ p: GridProcess?, _ s: String) {
        let want = settings.str("developer.logLevel")
        guard level == "error" || want == "verbose" || (level == "normal" && want == "normal") else { return }
        sync {
            logs.append(["time": .num(GridFS.now()), "app": .str(p?.name ?? "Kernel"), "level": .str(level), "text": .str(String(s.prefix(2000)))])
            if logs.count > 1000 { logs.removeFirst(200) }
        }
    }
    func logList() -> [JSON] { sync { logs.reversed() } }
    func reportError(_ p: GridProcess, _ e: MLXError) {
        log("error", p, "\(e)")
        host?.toast(e.message, from: p.name)
    }

    // MARK: Home Screen

    func homeValue(_ k: String) -> JSON { sync { home[k] ?? .null } }
    func setHomeValue(_ k: String, _ v: JSON) throws { sync { home[k] = v.isNull ? nil : v }; try saveHome(); broadcast("home") }
    func homeValues(prefix: String) -> [String: JSON] {
        sync { Dictionary(uniqueKeysWithValues: home.filter { $0.key.hasPrefix(prefix) }.map { (String($0.key.dropFirst(prefix.count)), $0.value) }) }
    }
    private func saveHome() throws { try fs.write("/System/Config/home.json", JSON.obj(sync { home }).encoded()) }

    // MARK: Notifications

    private func saveNotes() {
        let j: JSON = sync { ["history": .arr(notes.map(\.json)), "scheduled": .arr(scheduled.map(\.json))] }
        try? fs.write("/System/Config/notifications.json", j.encoded())
    }
    func muted(_ app: String) -> Bool { homeValue("mute:" + app).bool ?? false }

    func post(_ n: Note, quiet: Bool = false) {
        guard settings.bool("notifications.enabled"), !muted(n.app) else { return }
        sync {
            notes.removeAll { $0.id == n.id }
            notes.append(n)
            let keep = Int(settings.num("notifications.keep"))
            if notes.count > keep { notes.removeFirst(notes.count - keep) }
        }
        saveNotes()
        if !quiet, !settings.bool("notifications.dnd"), settings.bool("notifications.banners") { host?.banner(n) }
        broadcast("notifications")
    }
    func schedule(_ n: Note) {
        sync { scheduled.removeAll { $0.id == n.id }; scheduled.append(n) }
        saveNotes()
        if settings.bool("notifications.forward"), settings.bool("notifications.enabled"), !muted(n.app) { host?.scheduleNative(n) }
        broadcast("notifications")
    }
    func cancelNote(_ id: String) {
        sync { scheduled.removeAll { $0.id == id } }
        host?.cancelNative(id)
        saveNotes()
        broadcast("notifications")
    }
    func noteList(_ app: String?) -> [Note] { sync { notes.reversed().filter { app == nil || $0.app == app } } }
    func scheduledList(_ app: String?) -> [Note] { sync { scheduled.filter { app == nil || $0.app == app }.sorted { $0.time < $1.time } } }
    func clearNotes(_ app: String?, id: String? = nil) {
        sync { notes.removeAll { (app == nil || $0.app == app) && (id == nil || $0.id == id) } }
        saveNotes()
        broadcast("notifications")
    }

    func fireScheduled(_ now: Double = GridFS.now()) {
        let due: [Note] = sync {
            let d = scheduled.filter { $0.time <= now }
            scheduled.removeAll { $0.time <= now }
            for n in d where n.rule != nil {
                var next = n
                let days = n.rule == "weekly" ? 7 : 1
                // Calendar days rather than 24-hour steps, so a 7:00 alarm stays at 7:00 across clock changes.
                while next.time <= now { next.time = (Calendar.current.date(byAdding: .day, value: days, to: Date(timeIntervalSince1970: next.time / 1000)) ?? .distantFuture).timeIntervalSince1970 * 1000 }
                scheduled.append(next)
            }
            return d
        }
        guard !due.isEmpty else { return }
        for var n in due {
            // Alerts that came due while Grid OS was closed were already shown by iOS.
            let late = now - n.time > 5000
            if n.rule != nil { n.id += "@\(Int(n.time))" }
            post(n, quiet: late)
        }
        saveNotes()
    }

    // MARK: Passcode

    var hasPasscode: Bool { secure["hash"].string != nil }
    var mustSetPasscode: Bool { mdm.current["requirePasscode"].bool == true && !hasPasscode }

    private func hash(_ code: String, _ salt: String) -> String { (0..<1000).reduce(salt + code) { h, _ in SHA256.hex(Data((salt + h).utf8)) } }
    private func saveSecure(_ j: JSON) throws { sync { secure = j }; try fs.write("/System/Config/secure.json", j.encoded()) }

    /// Returns seconds to wait before another try is allowed, or 0.
    var lockoutSeconds: Int { max(0, Int(((secure["until"].number ?? 0) - GridFS.now()) / 1000)) }

    func checkPasscode(_ code: String) throws -> Bool {
        guard hasPasscode, let salt = secure["salt"].string else { return true }
        guard lockoutSeconds == 0 else { return false }
        if hash(code, salt) == secure["hash"].string {
            if secure["fails"].number != 0 { try saveSecure(["salt": .str(salt), "hash": secure["hash"], "fails": 0]) }
            return true
        }
        let fails = Int(secure["fails"].number ?? 0) + 1
        if fails >= 10, settings.bool("security.wipe") { try erase(); return false }
        let wait = fails < 5 ? 0 : min(3600, 60 * (1 << (fails - 5)))
        try saveSecure(["salt": .str(salt), "hash": secure["hash"], "fails": JSON(fails), "until": .num(GridFS.now() + Double(wait) * 1000)])
        return false
    }
    func setPasscode(old: String, new: String) throws {
        guard try checkPasscode(old) else { throw MLXError(lockoutSeconds > 0 ? "Too many tries. Wait \(lockoutSeconds) seconds" : "The current passcode is wrong", kind: "PasscodeError") }
        if new.isEmpty {
            guard mdm.current["requirePasscode"].bool != true else { throw MLXError("Your organization requires a passcode", kind: "PolicyError") }
            return try saveSecure([:])
        }
        guard new.range(of: "^\\d{4,12}$", options: .regularExpression) != nil else { throw MLXError("Use 4 to 12 digits", kind: "PasscodeError") }
        let salt = UUID().uuidString
        try saveSecure(["salt": .str(salt), "hash": .str(hash(new, salt)), "fails": 0])
    }
    func lockScreen() {
        guard hypervisor == nil, settings.bool("lock.enabled") || hasPasscode else { return }
        sync { locked = true }
        host?.setLocked(true)
        broadcast("lock")
    }
    func unlock(_ code: String) throws -> Bool {
        guard try checkPasscode(code) else { return false }
        sync { locked = false }
        host?.setLocked(false)
        broadcast("unlock")
        return true
    }

    // MARK: Trash

    private static let trashIndex = "/System/Config/trash.json"
    func trash(_ path: String) throws {
        let p = GridFS.normalize(path)
        guard settings.bool("storage.trash"), !p.hasPrefix("/Home/.Trash"), p.hasPrefix("/Home/") else { return try fs.remove(p) }
        let to = fs.freeName("/Home/.Trash", GridFS.name(p))
        try fs.move(p, to)
        var idx = readJSON(GridKernel.trashIndex).object ?? [:]
        idx[to] = ["from": .str(p), "time": .num(GridFS.now())]
        try fs.write(GridKernel.trashIndex, JSON.obj(idx).encoded())
    }
    func restore(_ path: String) throws -> String {
        var idx = readJSON(GridKernel.trashIndex).object ?? [:]
        let from = idx[path]?["from"].string ?? "/Home/" + GridFS.name(path)
        let to = fs.freeName(GridFS.parent(from), GridFS.name(from))
        try fs.move(path, to)
        idx[path] = nil
        try fs.write(GridKernel.trashIndex, JSON.obj(idx).encoded())
        return to
    }
    func cleanTrash(all: Bool) throws {
        let days = Double(settings.str("storage.trashDays")) ?? 0
        let idx = readJSON(GridKernel.trashIndex).object ?? [:]
        for i in try fs.list("/Home/.Trash") where all || (days > 0 && GridFS.now() - (idx[i.path]?["time"].number ?? i.modified) > days * 86_400_000) { try fs.remove(i.path) }
        try fs.write(GridKernel.trashIndex, JSON.obj(idx.filter { fs.exists($0.key) }).encoded())
    }

    // MARK: File access rules

    /// Decides whether a program may touch a path through the `fs` API, and returns the cleaned path.
    /// `recursive` marks operations that reach everything below the path, so a parent folder cannot be used to get at a protected one.
    func authorize(_ p: GridProcess, _ path: String, write: Bool, recursive: Bool = false) throws -> String {
        let q = GridFS.normalize(path, base: "/Home")
        func no(_ m: String) -> MLXError { MLXError("\(q): \(m)", kind: "PermissionError") }
        // Even system programs stay out of these. An instance can have its own, written by anyone.
        let vault = "/System/Config/secure.json"
        if GridFS.contains(vault, q) || (write && GridFS.contains(CustomSystem.root, q)) || (recursive && ["/", "/System", "/System/Config"].contains(q)) { throw no("private to Grid OS itself") }
        if p.runner == .kernel { return q }
        if recursive, ["/", "/Home", "/tmp", "/Data", "/System"].contains(q) { throw no("choose the items inside this folder instead") }
        if GridFS.contains("/System", q) {
            if write { throw no("system files cannot be changed") }
            if p.runner != .system || GridFS.contains("/System/Config", q) { throw no("system files are private") }
            return q
        }
        if GridFS.contains("/Apps", q) {
            if write { throw no("apps can only be changed by the installer") }
            return q
        }
        if GridFS.contains("/Data", q), p.runner != .system, !GridFS.contains(p.home, q) { throw no("this belongs to another app") }
        if GridFS.contains("/tmp", q), p.runner != .system, q.hasPrefix("/tmp/"), !GridFS.contains(p.home, q), q.hasPrefix("/tmp/script-") { throw no("this belongs to another program") }
        if write, !["/Home/", "/tmp/", "/Data/"].contains(where: { q.hasPrefix($0) }) { throw no("this folder cannot be changed") }
        // Photos have their own permission, which All Files must not get around.
        if GridFS.contains("/Home/Photos", q) || (write && q == "/Home"), p.runner != .system { try p.require(write ? .photosWrite : .photosRead, for: "fs") }
        return q
    }
}
