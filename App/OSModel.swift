import AVFoundation
import SwiftUI
import UserNotifications

/// One program's window. Holds the newest frame it drew.
final class GridWindow: ObservableObject, Identifiable {
    let process: GridProcess
    @Published private(set) var frame: Frame?
    /// Goes up with every frame, so lists that follow their end know when to scroll.
    @Published private(set) var tick = 0
    /// What the window looked like when it was last on screen, for the list of open apps.
    @Published var picture: UIImage?
    var id: Int { process.pid }
    private let lock = NSLock()
    private var waiting: Frame?

    init(_ p: GridProcess) { process = p }

    /// Called on the program's thread. Frames that arrive faster than the display are merged.
    func show(_ f: Frame) {
        lock.lock()
        let idle = waiting == nil
        waiting = f
        lock.unlock()
        guard idle else { return }
        DispatchQueue.main.async { [self] in
            lock.lock()
            let newest = waiting
            waiting = nil
            lock.unlock()
            frame = newest
            tick += 1
        }
    }

    @discardableResult
    func send(_ n: ViewNode, _ event: String, _ args: [JSON] = []) -> Int {
        n.handlers[event].map { process.send($0, args) } ?? 0
    }
}

struct PopupItem: Identifiable {
    let id = UUID()
    let request: PopupRequest
    let answer: (JSON) -> Void
}
struct ReviewItemSheet: Identifiable {
    let id = UUID()
    let request: ReviewRequest
    let answer: ([ReviewItem]?) -> Void
}
struct ToastItem: Identifiable { let id = UUID(); let text: String, from: String }

/// Connects the kernel to the screen and hardware. Published state is only touched on the main thread.
final class OSModel: ObservableObject, GridHost {
    static let shared = OSModel()

    /// Grid OS opens in the VM Manager. After an instance starts there is no way back, except opening the app again.
    enum Phase: Equatable { case opening, manager, starting, running }
    @Published private(set) var phase = Phase.opening
    @Published private(set) var startingName = ""

    @Published private(set) var settings: [String: JSON] = [:]
    @Published private(set) var system: [String: GridWindow] = [:]    // home, lock, panel
    @Published private(set) var windows: [GridWindow] = []            // Oldest first; the last used is at the end.
    @Published private(set) var front: GridWindow?
    @Published var locked = true
    @Published var panelOpen = false
    @Published var switcherOpen = false
    @Published private(set) var popups: [PopupItem] = []
    @Published private(set) var reviews: [ReviewItemSheet] = []
    @Published private(set) var toasts: [ToastItem] = []
    @Published private(set) var banner: Note?
    @Published private(set) var bootError: String?
    @Published private(set) var appsVersion = 0

    private(set) var kernel: GridKernel?
    let device = DeviceServices()
    let web = WebHost()
    let camera = CameraHost()
    let images = ImageStore()
    private var started = false
    private var pendingApp: (instance: String, app: String)?
    private var pendingFiles: [(String, Data)] = []
    private var store: InstanceStore?
    private var image: SystemImage?
    /// Kernels that were shut down. Their programs may take a moment to end, and need them until then.
    private var retired: [GridKernel] = []
    private var lastTouch = Date()
    private var idleTimer: Timer?

    // MARK: Starting

    func start() {
        guard !started else { return }
        started = true
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            do {
                let root = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
                let i = try OSModel.systemImage(), s = try InstanceStore(at: root, image: i)
                let k = try GridKernel(at: root.appendingPathComponent("Manager"))
                k.hypervisor = s
                k.host = self
                let all = k.settings.all
                DispatchQueue.main.sync { image = i; store = s; kernel = k; settings = all; locked = false }
                try k.bootManager(i)
                DispatchQueue.main.async { [self] in
                    phase = .manager
                    applyDeviceSettings()
                    watchKeyboard()
                    // A tapped notification belongs to one instance, so that one opens.
                    if let p = pendingApp, (try? s.instance(p.instance)) != nil { startInstance(p.instance, safe: false) } else { pendingApp = nil }
                }
            } catch {
                DispatchQueue.main.async { self.bootError = "\(error)" }
            }
        }
    }

    func startInstance(_ id: String, safe: Bool) {
        DispatchQueue.main.async { [self] in
            guard phase == .manager, let manager = kernel, let store, let image else { return }
            startingName = (try? store.instance(id))?.name ?? "Grid OS"
            hideKeyboard()
            withAnimation(.easeInOut(duration: 0.35)) { phase = .starting }
            DispatchQueue.global(qos: .userInitiated).async { [self] in
                let began = Date()
                do {
                    manager.shutDown()
                    Thread.sleep(forTimeInterval: 0.2)
                    let k = try store.prepare(id, safe: safe, host: self)
                    let all = k.settings.all, lock = k.settings.bool("lock.enabled")
                    DispatchQueue.main.sync { retired.append(manager); kernel = k; system = [:]; windows = []; front = nil; popups = []; reviews = []; settings = all; locked = lock }
                    try k.boot(image)
                    // Long enough to see that something is starting, however quick it was.
                    Thread.sleep(forTimeInterval: max(0, 1.4 - Date().timeIntervalSince(began)))
                    let isLocked = k.locked
                    DispatchQueue.main.async { [self] in
                        locked = isLocked
                        withAnimation(.easeInOut(duration: 0.45)) { phase = .running }
                        applyDeviceSettings()
                        idleTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in self?.checkIdle() }
                        if let a = pendingApp { pendingApp = nil; k.launch(a.app) }
                        for (n, d) in pendingFiles { receive(n, d, k) }
                        pendingFiles = []
                    }
                } catch {
                    DispatchQueue.main.async { self.bootError = "\(error)" }
                }
            }
        }
    }

    /// Only for an instance that could not start.
    func backToManager() {
        guard phase != .running else { return }
        kernel?.shutDown()
        if let k = kernel { retired.append(k) }
        kernel = nil; store = nil; system = [:]; bootError = nil; pendingApp = nil; phase = .opening; started = false
        start()
    }

    /// Files opened from iOS land in Downloads, and .mgapp files offer to install. Before an instance runs they wait.
    func receive(_ name: String, _ d: Data) {
        guard phase == .running, let k = kernel else {
            pendingFiles.append((name, d))
            return toast("\(name) will be there when you start an instance", from: "Grid OS")
        }
        receive(name, d, k)
    }
    private func receive(_ name: String, _ d: Data, _ k: GridKernel) {
        DispatchQueue.global().async { [self] in
            do {
                let p = k.fs.freeName("/Home/Downloads", name)
                try k.fs.write(p, d, owner: "import")
                if GridFS.ext(p) == "mgapp" { _ = try k.install(d, expectedHash: nil, from: "iOS", trusted: false) } else { k.launch("grid.files", ["path": .str(p)]) }
            } catch { toast((error as? MLXError)?.message ?? "\(error)", from: "Grid OS") }
        }
    }

    /// Preinstalled apps and kernel programs, packed into the IPA by `mlx image`.
    static func systemImage() throws -> SystemImage {
        guard let dir = Bundle.main.url(forResource: "System", withExtension: nil) else { throw MLXError("The app is missing its System folder", kind: "KernelError") }
        var apps: [AppPackage] = [], kernel: [String: String] = [:], manager = ""
        for f in try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) {
            switch f.pathExtension {
            case "mgapp": apps.append(try AppPackage(try Data(contentsOf: f)))
            case "mlx" where f.lastPathComponent == "manager.mlx": manager = try String(contentsOf: f, encoding: .utf8)
            case "mlx": kernel[f.lastPathComponent] = try String(contentsOf: f, encoding: .utf8)
            default: break
            }
        }
        return SystemImage(apps: apps, kernel: kernel, manager: manager)
    }

    func openWhenReady(_ app: String, in instance: String) {
        if phase == .running, let k = kernel {
            if k.instanceID == instance { k.launch(app) } else { toast("That alert is from another instance", from: "Grid OS") }
            return
        }
        pendingApp = (instance, app)
        if phase == .manager { startInstance(instance, safe: false) }
    }

    // MARK: Settings

    func flag(_ k: String) -> Bool { settings[k]?.bool ?? SettingsStore.byKey[k]?.fallback.bool ?? false }
    func number(_ k: String) -> Double { settings[k]?.number ?? SettingsStore.byKey[k]?.fallback.number ?? 0 }
    func string(_ k: String) -> String { settings[k]?.string ?? SettingsStore.byKey[k]?.fallback.string ?? "" }

    func settingsChanged(_ key: String) {
        guard let all = kernel?.settings.all else { return }
        DispatchQueue.main.async { [self] in
            settings = all
            applyDeviceSettings()
        }
    }
    private func applyDeviceSettings() {
        UIApplication.shared.isIdleTimerDisabled = flag("display.awake")
        Presenter.top?.setNeedsUpdateOfSupportedInterfaceOrientations()
        web.applySettings(self)
    }

    // MARK: Idle and background

    func touched(_ p: CGPoint? = nil) { lastTouch = Date(); if let p { touchPoint = p } }
    private func checkIdle() {
        let limit = Double(string("lock.auto")) ?? 0
        if limit > 0, !locked, Date().timeIntervalSince(lastTouch) > limit { kernel?.lockScreen() }
    }
    func phaseChanged(active: Bool, background: Bool) {
        guard let kernel else { return }
        if active { touched(); kernel.setForeground(front?.id); return }
        guard background else { return }
        // Gives the open app a moment to save.
        var task = UIBackgroundTaskIdentifier.invalid
        let end = { if task != .invalid { UIApplication.shared.endBackgroundTask(task); task = .invalid } }
        task = UIApplication.shared.beginBackgroundTask { end() }
        kernel.setForeground(nil)
        let process = front?.process
        DispatchQueue.global().async {
            process?.settle(3)
            DispatchQueue.main.async { end() }
        }
        if flag("lock.onBackground") { kernel.lockScreen() }
    }

    // MARK: Windows

    private func animated(_ body: @escaping () -> Void) {
        if flag("accessibility.reduceMotion") { body() } else { withAnimation(.spring(response: 0.35, dampingFraction: 0.86), body) }
    }
    /// Opening, closing and switching apps.
    private func moving(_ body: @escaping () -> Void) {
        if string("navigation.animation") == "none" || flag("accessibility.reduceMotion") { body() } else { withAnimation(.spring(response: 0.42 / max(0.25, number("navigation.speed")), dampingFraction: 0.88), body) }
    }
    private func hideKeyboard() { UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil) }

    /// Where each icon is on the Home Screen, so apps grow out of it and shrink back into it.
    var iconFrames: [String: CGRect] = [:]
    private var origins: [Int: CGRect] = [:]
    private var touchPoint = CGPoint.zero
    func origin(_ pid: Int) -> CGRect { origins[pid] ?? CGRect(x: touchPoint.x - 30, y: touchPoint.y - 30, width: 60, height: 60) }

    private var keyboardShown = false
    private var keyboardWatchers: [NSObjectProtocol] = []
    private func watchKeyboard() {
        guard keyboardWatchers.isEmpty else { return }
        let c = NotificationCenter.default
        keyboardWatchers = [c.addObserver(forName: UIResponder.keyboardDidShowNotification, object: nil, queue: .main) { [weak self] _ in self?.keyboardShown = true },
                            c.addObserver(forName: UIResponder.keyboardWillHideNotification, object: nil, queue: .main) { [weak self] _ in self?.keyboardShown = false }]
    }

    /// Keeps a small picture of the open app before it leaves the screen.
    private func takePicture() {
        guard !locked, !panelOpen, !switcherOpen, let w = front, let screen = Presenter.window, UIApplication.shared.applicationState == .active else { return }
        let size = CGSize(width: screen.bounds.width * 0.5, height: screen.bounds.height * 0.5)
        w.picture = UIGraphicsImageRenderer(size: size).image { _ in _ = screen.drawHierarchy(in: CGRect(origin: .zero, size: size), afterScreenUpdates: false) }
    }

    func present(_ p: GridProcess) {
        DispatchQueue.main.async { [self] in
            if p.runner == .kernel {
                system[p.appID.replacingOccurrences(of: "grid.kernel.", with: "")] = window(p)
                return
            }
            guard !p.isFinished else { return }
            let w = window(p)
            windows.removeAll { $0.id == w.id }
            windows.append(w)
            hideKeyboard()
            if front?.id != w.id {
                takePicture()
                let onHome = front == nil && !switcherOpen && !panelOpen
                origins[w.id] = nil
                if onHome, let f = iconFrames[p.appID] { origins[w.id] = f } else { origins[w.id] = origin(-1) }
            }
            moving { self.front = w; self.switcherOpen = false; self.panelOpen = false }
            kernel?.setForeground(p.pid)
        }
    }
    private var known: [Int: GridWindow] = [:]
    private let knownLock = NSLock()
    private func window(_ p: GridProcess) -> GridWindow {
        knownLock.lock(); defer { knownLock.unlock() }
        if let w = known[p.pid] { return w }
        let w = GridWindow(p)
        known[p.pid] = w
        return w
    }
    func didRender(_ p: GridProcess, _ frame: Frame) { window(p).show(frame) }
    func didExit(_ p: GridProcess) {
        knownLock.lock(); known[p.pid] = nil; knownLock.unlock()
        DispatchQueue.main.async { [self] in
            windows.removeAll { $0.id == p.pid }
            system = system.filter { $0.value.id != p.pid }
            if front?.id == p.pid { moving { self.front = nil } }
            origins[p.pid] = nil
            web.closeAll(p.pid)
            device.processEnded(p.pid)
        }
    }
    func goHome() {
        DispatchQueue.main.async { [self] in
            hideKeyboard()
            // Pressed on the Home Screen itself, it closes an open folder or search.
            if front == nil, !switcherOpen { kernel?.process(app: "grid.kernel.home")?.post(.back) }
            if let w = front {
                takePicture()
                let s = UIScreen.main.bounds
                origins[w.id] = iconFrames[w.process.appID] ?? CGRect(x: s.midX - 30, y: s.maxY - 130, width: 60, height: 60)
            }
            moving { self.front = nil; self.switcherOpen = false }
            kernel?.setForeground(nil)
        }
    }
    func showSwitcher() {
        DispatchQueue.main.async { [self] in
            hideKeyboard()
            takePicture()
            animated { self.switcherOpen.toggle(); self.panelOpen = false }
        }
    }
    func goBack() {
        DispatchQueue.main.async { [self] in
            guard !locked else { return }
            if keyboardShown { hideKeyboard() } else if switcherOpen { animated { self.switcherOpen = false } } else if panelOpen { animated { self.panelOpen = false } } else { kernel?.goBack() }
        }
    }
    func closeAll() { for w in windows { w.process.kill() }; animated { self.switcherOpen = false } }
    func close(_ w: GridWindow) { w.process.kill() }
    func setLocked(_ l: Bool) {
        DispatchQueue.main.async { [self] in
            if l { panelOpen = false; switcherOpen = false; hideKeyboard() }
            if flag("sound.lock") { device.play(l ? "lock" : "tap") }
            touched()
            animated { self.locked = l }
        }
    }
    func restart() {
        DispatchQueue.main.async { [self] in
            front = nil; windows = []; system = [:]; popups = []; reviews = []; panelOpen = false; switcherOpen = false; banner = nil
            settings = kernel?.settings.all ?? [:]
            locked = flag("lock.enabled") || (kernel?.hasPasscode ?? false)
        }
    }

    // MARK: Questions

    func popup(_ r: PopupRequest, _ p: GridProcess?) -> JSON {
        var item: PopupItem?
        let v: JSON? = waitForMain(p) { done in
            let i = PopupItem(request: r) { done($0) }
            item = i
            self.popups.append(i)
        }
        DispatchQueue.main.async { self.popups.removeAll { $0.id == item?.id } }
        return v ?? .null
    }
    func review(_ r: ReviewRequest) -> [ReviewItem]? {
        var item: ReviewItemSheet?
        let v: [ReviewItem]?? = waitForMain(nil) { done in
            let i = ReviewItemSheet(request: r) { done($0) }
            item = i
            self.reviews.append(i)
        }
        DispatchQueue.main.async { self.reviews.removeAll { $0.id == item?.id } }
        return v ?? nil
    }

    func toast(_ text: String, from: String) {
        DispatchQueue.main.async { [self] in
            let t = ToastItem(text: text, from: from)
            animated { self.toasts = self.toasts.suffix(2) + [t] }
            DispatchQueue.main.asyncAfter(deadline: .now() + 3.5) { self.animated { self.toasts.removeAll { $0.id == t.id } } }
        }
    }
    func banner(_ note: Note) {
        DispatchQueue.main.async { [self] in
            if note.sound, flag("notifications.sound") { device.play("alert") }
            guard !locked else { return }
            animated { self.banner = note }
            DispatchQueue.main.asyncAfter(deadline: .now() + number("notifications.duration")) { if self.banner?.id == note.id { self.animated { self.banner = nil } } }
        }
    }
    func dismissBanner(open: Bool) {
        if open, let b = banner { kernel?.clearNotes(nil, id: b.id); kernel?.launch(b.app) }
        animated { self.banner = nil }
    }

    // MARK: iOS notifications

    /// Alerts of different instances must not replace each other.
    private func nativeID(_ id: String, _ instance: String?) -> String { instance == nil || instance == "main" ? id : "\(instance!)/\(id)" }

    func scheduleNative(_ note: Note) {
        let instance = kernel?.instanceID ?? "main"
        let center = UNUserNotificationCenter.current()
        center.requestAuthorization(options: [.alert, .sound, .badge]) { ok, _ in
            guard ok else { self.toast("Allow notifications for Grid OS in iOS Settings, or this alert is silent while Grid OS is closed.", from: note.appName); return }
            let c = UNMutableNotificationContent()
            c.title = note.title
            c.subtitle = note.appName
            c.body = note.body
            c.sound = note.sound ? .default : nil
            c.userInfo = ["app": note.app, "instance": instance]
            let date = Date(timeIntervalSince1970: note.time / 1000)
            let parts: Set<Calendar.Component> = note.rule == "weekly" ? [.weekday, .hour, .minute] : note.rule == "daily" ? [.hour, .minute] : [.year, .month, .day, .hour, .minute, .second]
            guard note.rule != nil || date > Date() else { return }
            let trigger = UNCalendarNotificationTrigger(dateMatching: Calendar.current.dateComponents(parts, from: date), repeats: note.rule != nil)
            center.add(UNNotificationRequest(identifier: self.nativeID(note.id, instance), content: c, trigger: trigger))
        }
    }
    func cancelNative(_ id: String) { UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [nativeID(id, kernel?.instanceID)]) }

    // MARK: Hardware

    func device(_ service: String, _ args: [String: JSON], _ p: GridProcess) throws -> JSON {
        switch service {
        case "panel.close": DispatchQueue.main.async { [self] in animated { self.panelOpen = false } }; return .null
        case "instance.removed":
            let id = args["id"]?.string ?? ""
            UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: (args["alerts"]?.strings ?? []).map { nativeID($0, id) })
            DispatchQueue.main.async { [self] in web.forget(id) }
            return .null
        case let s where s.hasPrefix("web."): return try web.call(s, args, p)
        case "camera.take": return try camera.take(args["path"]?.string ?? "", p, quality: string("camera.quality"), mirror: flag("camera.mirror"))
        default: return try device.call(service, args, p, self)
        }
    }
}

/// Runs something on the main thread and waits for its answer. Gives up if the waiting program is closed.
func waitForMain<T>(_ p: GridProcess?, _ start: @escaping (@escaping (T) -> Void) -> Void) -> T? {
    precondition(!Thread.isMainThread, "This would deadlock")
    let box = AnswerBox<T>()
    DispatchQueue.main.async { start { box.set($0) } }
    while box.ready.wait(timeout: .now() + 0.2) == .timedOut { if p?.vm.isStopped ?? false { return nil } }
    return box.value
}
final class AnswerBox<T> {
    let ready = DispatchSemaphore(value: 0)
    private let lock = NSLock()
    private var stored: T?
    var value: T? { lock.lock(); defer { lock.unlock() }; return stored }
    /// Only the first answer counts.
    func set(_ v: T) {
        lock.lock()
        let first = stored == nil
        if first { stored = v }
        lock.unlock()
        if first { ready.signal() }
    }
}

/// Finds the view controller that system sheets should appear on.
enum Presenter {
    static var window: UIWindow? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        return scenes.flatMap(\.windows).first { $0.isKeyWindow } ?? scenes.first?.windows.first
    }
    static var top: UIViewController? {
        var v = window?.rootViewController
        while let n = v?.presentedViewController { v = n }
        return v
    }
}
