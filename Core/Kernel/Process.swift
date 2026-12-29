import Foundation

/// An immutable picture of an app's interface, safe to hand to the display thread.
final class ViewNode {
    let kind: String
    let props: [String: JSON]
    /// Event name → handler number, sent back with `GridProcess.send`.
    let handlers: [String: Int]
    let children: [ViewNode]
    let key: String
    /// The number of the last input event the program had dealt with when it chose these values.
    let handled: Int
    init(kind: String, props: [String: JSON], handlers: [String: Int], children: [ViewNode], key: String, handled: Int = 0) {
        self.handled = handled
        self.kind = kind; self.props = props; self.handlers = handlers; self.children = children; self.key = key
    }
    func text(_ k: String) -> String? {
        switch props[k] {
        case .str(let s)?: return s
        case .num(let n)?: return formatNumber(n)
        case .bool(let b)?: return b ? "true" : "false"
        default: return nil
        }
    }
    func num(_ k: String) -> Double? { props[k]?.number }
    func flag(_ k: String) -> Bool { props[k]?.bool ?? false }
    /// Depth-first search, used by tests and the automation tool.
    func find(_ match: (ViewNode) -> Bool) -> ViewNode? {
        if match(self) { return self }
        for c in children { if let r = c.find(match) { return r } }
        return nil
    }
}

struct Frame {
    let tree: ViewNode
    /// How many screens are stacked; more than one means Back is possible.
    let depth: Int
    let millis: Double
}

/// One running program: its own thread, event queue, timers and permissions.
final class GridProcess {
    let pid: Int
    let runner: Runner
    let appID: String
    let name: String
    let manifest: Manifest?
    let args: JSON
    let folder: String    // Where the code lives.
    let home: String      // The private folder behind the `files` API.
    let started = GridFS.now()
    unowned let kernel: GridKernel
    let vm = VM()

    /// Permissions the user agreed to. Fixed before the first line runs, updated if Settings changes them.
    private var granted: Set<Capability>
    private let lock = NSCondition()
    private var queue: [Event] = []
    private var finished = false
    private var inputs = 0
    private var isVisible = false
    private var dirty = true

    // Used only on the process thread.
    private var timers: [Int: Timer] = [:]
    private var nextTimer = 1
    private var listeners: [String: [Value]] = [:]
    private(set) var screens: [Value] = []
    private var tables: [[Int: Value]] = []
    private var nextHandler = 1
    private var building: [Int: Value] = [:]
    private var loop: (interval: Double, next: Double, last: Double, fn: Value)?

    private(set) var output: [String] = []
    var onOutput: ((String) -> Void)?
    var onExit: ((MLXError?) -> Void)?

    enum Event {
        case handler(Int, [JSON], Int)
        case named(String, JSON)
        /// The end of work announced with `beginAsync`.
        case call(Value, [JSON])
        /// A callback that may happen any number of times.
        case callback(Value, [JSON])
        case back
        case redraw
        case sync(DispatchSemaphore)
    }
    private struct Timer { var due: Double; let interval: Double?; let fn: Value }

    init(pid: Int, runner: Runner, appID: String, name: String, manifest: Manifest?, folder: String, home: String, args: JSON, granted: Set<Capability>, kernel: GridKernel) {
        self.pid = pid; self.runner = runner; self.appID = appID; self.name = name; self.manifest = manifest
        self.folder = folder; self.home = home; self.args = args; self.granted = granted; self.kernel = kernel
        vm.process = self
        vm.onMeasure = { [unowned self] in measure() }
        vm.requestMeasure()
        vm.onPrint = { [unowned self] in self.write($0) }
        vm.loadSource = { [unowned self] path in
            let full = GridFS.normalize(path, base: self.folder)
            guard GridFS.contains(self.folder, full) else { throw MLXError("Imports must stay inside the app's own folder", kind: "ImportError") }
            return (full, try self.kernel.fs.readText(full))
        }
    }

    // MARK: Permissions

    func require(_ c: Capability, for name: String) throws {
        if let forbidden = kernel.mdm.blocks(c, runner: runner) { throw MLXError(forbidden, kind: "PolicyError") }
        if runner != .kernel, let key = c.masterSwitch, !kernel.settings.bool(key) { throw MLXError("\(c.title) is turned off in Settings", kind: "PermissionError") }
        switch c.access(runner) {
        case .allow: break
        case .deny: throw MLXError("\(name) is not available to a \(runner.title.lowercased())", kind: "PermissionError")
        case .ask:
            if runner == .user, let m = manifest, !m.permissions.contains(c) { throw MLXError("\(name) needs '\(c.rawValue)' in manifest.json", kind: "PermissionError") }
            lock.lock()
            let ok = granted.contains(c)
            lock.unlock()
            guard ok else { throw MLXError("You did not allow \(self.name) to use \(c.title)", kind: "PermissionError") }
        }
        if c.risk.rawValue >= Risk.medium.rawValue, runner != .kernel { kernel.audit(self, c) }
    }
    func setGranted(_ s: Set<Capability>) { lock.lock(); granted = s; lock.unlock() }
    func canUse(_ c: Capability) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return c.access(runner) == .allow || (c.access(runner) == .ask && granted.contains(c))
    }

    // MARK: Memory

    private var held = 0
    private var nextMeasure = 0.0
    /// Bytes this program's data took up when it was last counted.
    var memory: Int { lock.lock(); defer { lock.unlock() }; return held }
    func requestMeasure() { vm.requestMeasure() }
    private func measure() {
        let t0 = Date().timeIntervalSince1970
        guard t0 >= nextMeasure else { return }
        var from: [Value] = screens
        for t in timers.values { from.append(t.fn) }
        for l in listeners.values { from.append(contentsOf: l) }
        for t in tables { from.append(contentsOf: Array(t.values)) }
        if let l = loop { from.append(l.fn) }
        let n = vm.measure(from)
        // Counting takes at most a twentieth of the time, however much there is to count.
        let now = Date().timeIntervalSince1970
        nextMeasure = now + (now - t0) * 20
        lock.lock(); held = n; lock.unlock()
    }

    // MARK: Called from any thread

    func start(_ source: String, file: String) {
        let t = Thread { [self] in main(source, file) }
        t.stackSize = 64 << 20
        t.name = "mlx.\(appID)"
        t.start()
    }
    func post(_ e: Event) { lock.lock(); if !finished { queue.append(e) } else if case .sync(let s) = e { s.signal() }; lock.signal(); lock.unlock() }
    /// Delivers an input event and returns its number, which later elements report in `handled`.
    @discardableResult
    func send(_ handler: Int, _ args: [JSON] = []) -> Int {
        lock.lock(); inputs += 1; let n = inputs; lock.unlock()
        post(.handler(handler, args, n))
        return n
    }
    var visible: Bool {
        get { lock.lock(); defer { lock.unlock() }; return isVisible }
        set {
            lock.lock()
            let was = isVisible
            isVisible = newValue
            lock.unlock()
            if was != newValue { post(.named(newValue ? "foreground" : "background", .null)); if newValue { post(.redraw) } }
        }
    }
    var isFinished: Bool { lock.lock(); defer { lock.unlock() }; return finished }
    func kill() { vm.stop(); lock.lock(); lock.signal(); lock.unlock() }
    var wasStopped: Bool { vm.isStopped }
    /// Waits until everything queued so far has been handled.
    @discardableResult
    func settle(_ seconds: Double = 10) -> Bool {
        let s = DispatchSemaphore(value: 0)
        post(.sync(s))
        return s.wait(timeout: .now() + seconds) == .success
    }

    // MARK: Process thread

    func write(_ s: String) {
        lock.lock()
        output.append(s)
        if output.count > 2000 { output.removeFirst(500) }
        lock.unlock()
        onOutput?(s)
        kernel.log("verbose", self, s)
    }

    private func main(_ source: String, _ file: String) {
        var failure: MLXError?
        do {
            try vm.run(try Parser.parse(source, file: file))
            try drain()
            while !vm.isStopped, hasWork { try step() }
            if vm.isStopped { failure = .killed }
        } catch let e as MLXError { failure = e } catch { failure = MLXError("\(error)") }
        lock.lock()
        finished = true
        let left = queue
        queue = []
        lock.unlock()
        for case .sync(let s) in left { s.signal() }
        timers = [:]; listeners = [:]; screens = []; tables = []; loop = nil
        kernel.processEnded(self, failure?.isKill == true ? nil : failure)
        onExit?(failure?.isKill == true ? nil : failure)
    }

    /// A program with no window, timers or listeners is done once its code has run.
    private var hasWork: Bool { !screens.isEmpty || !timers.isEmpty || !listeners.isEmpty || loop != nil || pending > 0 }
    /// Background work (such as a download) that will call back.
    private var pending = 0
    func beginAsync() { pending += 1 }

    private func step() throws {
        let paused = !visible && runner == .user && !kernel.settings.bool("apps.background")
        var due = Double.infinity
        if !paused { due = timers.values.map(\.due).min() ?? .infinity }
        if let l = loop, visible { due = min(due, l.next) }
        lock.lock()
        if queue.isEmpty, !vm.isStopped {
            // Short enough for any clock, whatever delay the program asked for.
            let wait = min(5000, due - Date().timeIntervalSince1970 * 1000)
            if wait > 0 { _ = lock.wait(until: Date(timeIntervalSinceNow: wait / 1000)) }
        }
        lock.unlock()
        try drain()
        guard !vm.isStopped else { return }
        vm.measureIfAsked()
        let now = Date().timeIntervalSince1970 * 1000
        if !paused {
            for (id, t) in timers.sorted(by: { $0.value.due < $1.value.due }) where t.due <= now {
                if let i = t.interval { timers[id]?.due = max(t.due + i, now) } else { timers[id] = nil }
                try guarded { _ = try vm.call(t.fn) }
                dirty = true
            }
        }
        if var l = loop, visible, l.next <= now {
            let dt = min(0.1, (now - l.last) / 1000)
            l.last = now
            l.next = max(l.next + l.interval, now)
            loop = l
            try guarded { _ = try vm.call(l.fn, Args(pos: [.num(dt)])) }
            dirty = true
        }
        try render()
    }

    private func drain() throws {
        while !vm.isStopped {
            lock.lock()
            let e = queue.isEmpty ? nil : queue.removeFirst()
            lock.unlock()
            guard let e else { break }
            try handle(e)
        }
        try render()
    }

    private func handle(_ e: Event) throws {
        switch e {
        case .sync(let s): try render(); s.signal()
        case .redraw: dirty = true
        case .back: try guarded { try goBack() }
        case .handler(let id, let a, let n):
            handled = n
            dirty = true
            guard let f = tables.last(where: { $0[id] != nil })?[id] else { return }
            try guarded { try callTrimmed(f, a.map(Value.init)) }
            dirty = true
        case .named(let n, let j):
            for f in listeners[n] ?? [] { try guarded { try callTrimmed(f, [Value(j)]) } }
            // The clock, theme and file listings may all depend on what changed.
            dirty = true
        case .callback(let f, let a):
            try guarded { try callTrimmed(f, a.map(Value.init)) }
            dirty = true
        case .call(let f, let a):
            pending -= 1
            try guarded { try callTrimmed(f, a.map(Value.init)) }
            dirty = true
        }
    }

    /// An error in an event handler is reported, but does not take the app down.
    private func guarded(_ body: () throws -> Void) throws {
        do { try body() } catch let e as MLXError {
            if e.isKill { throw e }
            write("⚠️ \(e)")
            kernel.reportError(self, e)
        }
    }
    private func callTrimmed(_ f: Value, _ a: [Value]) throws { _ = try vm.call(f, Args(pos: a)) }

    // MARK: Used by the APIs

    func listen(_ event: String, _ f: Value) { listeners[event, default: []].append(f) }
    func addTimer(_ ms: Double, repeats: Bool, _ f: Value) -> Int {
        let id = nextTimer
        nextTimer += 1
        let wait = max(repeats ? 10 : 0, ms.isFinite ? ms : 0)
        timers[id] = Timer(due: Date().timeIntervalSince1970 * 1000 + wait, interval: repeats ? wait : nil, fn: f)
        return id
    }
    func cancelTimer(_ id: Int) { timers[id] = nil }
    func setLoop(_ fps: Double, _ f: Value?) {
        let now = Date().timeIntervalSince1970 * 1000
        loop = f.map { (1000 / max(1, min(60, fps)), now, now, $0) }
    }
    func setRoot(_ v: Value) { screens = [v]; dirty = true; kernel.host?.present(self) }
    func push(_ v: Value) throws {
        guard screens.count < 100 else { throw MLXError("Too many screens are open", kind: "UIError") }
        screens.append(v)
        dirty = true
    }
    func pop(toRoot: Bool) { while screens.count > 1 { screens.removeLast(); if !toRoot { break } }; dirty = true }
    func redrawNow() throws { dirty = true; try render() }

    func goBack() throws {
        if let f = listeners["back"]?.last, try vm.call(f).truthy { dirty = true; return }
        if screens.count > 1 { pop(toRoot: false) } else if runner != .kernel { kernel.host?.goHome() }
    }

    // MARK: Rendering

    private var rendering = false
    private var handled = 0
    private func render() throws {
        guard dirty, !rendering, !vm.isStopped, let root = screens.last, visible || runner == .kernel else { return }
        dirty = false
        rendering = true
        defer { rendering = false }
        let t0 = Date()
        building = [:]
        do {
            let kids = try vm.build(root)
            let children = try kids.enumerated().map { try snapshot($1, "\($0)", 0) }
            let tree = children.count == 1 ? children[0] : ViewNode(kind: "column", props: ["grow": true], handlers: [:], children: children, key: "0")
            tables.append(building)
            if tables.count > 64 { tables.removeFirst() }
            kernel.host?.didRender(self, Frame(tree: tree, depth: screens.count, millis: Date().timeIntervalSince(t0) * 1000))
        } catch let e as MLXError {
            if e.isKill { throw e }
            write("⚠️ \(e)")
            kernel.host?.didRender(self, Frame(tree: ViewNode(kind: "failure", props: ["text": .str("\(e)")], handlers: [:], children: [], key: "failure"), depth: screens.count, millis: 0))
        }
    }

    private func snapshot(_ n: NodeObj, _ key: String, _ depth: Int) throws -> ViewNode {
        guard depth < 60 else { throw MLXError("The interface is nested too deeply", kind: "UIError") }
        var props: [String: JSON] = [:], handlers: [String: Int] = [:]
        for (k, v) in n.props {
            if k == "draw" {
                props["commands"] = .arr(try GraphicsAPI.record(v, vm, width: n.props["width"], height: n.props["height"]))
            } else if v.isCallable {
                building[nextHandler] = v
                handlers[k] = nextHandler
                nextHandler += 1
            } else if k == "menu" || k == "actions", case .list(let l) = v {
                // Each entry is {title, symbol, action, danger}.
                props[k] = .arr(try l.items.map { item in
                    guard case .map(let m) = item else { return .null }
                    var o = try item.json().object ?? [:]
                    if let a = m["action"], a.isCallable { building[nextHandler] = a; o["handler"] = JSON(nextHandler); nextHandler += 1 }
                    return .obj(o)
                })
            } else { props[k] = try v.json() }
        }
        let id = props["key"].flatMap { $0.string ?? $0.number.map(formatNumber) } ?? key
        return ViewNode(kind: n.kind, props: props, handlers: handlers, children: try n.children.enumerated().map { try snapshot($1, "\($0)", depth + 1) }, key: id, handled: handled)
    }
}
