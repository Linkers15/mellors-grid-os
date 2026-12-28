import AVFoundation
import SwiftUI
import UserNotifications

/// One program's window. Holds the newest frame it drew.
final class GridWindow: ObservableObject, Identifiable {
    let process: GridProcess
    @Published private(set) var frame: Frame?
    /// Goes up with every frame, so lists that follow their end know when to scroll.
    @Published private(set) var tick = 0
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
    private var pendingApp: String?
    private var lastTouch = Date()
    private var idleTimer: Timer?

    // MARK: Starting

    func start() {
        guard !started else { return }
        started = true
        // Preview branch only: the store comes from the app itself, so GitHub's limits cannot get in the way.
        HTTP.testTransport = { r in
            guard let at = r.url.range(of: "/Store/"), let d = try? Data(contentsOf: Bundle.main.bundleURL.appendingPathComponent("System/Store/" + r.url[at.upperBound...])) else { return .init(status: 404, headers: [:], body: Data(), url: r.url) }
            return .init(status: 200, headers: [:], body: d, url: r.url)
        }
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            do {
                let root = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true).appendingPathComponent("GridFS")
                let k = try GridKernel(at: root)
                k.host = self
                let all = k.settings.all, lock = k.settings.bool("lock.enabled")
                DispatchQueue.main.sync { kernel = k; settings = all; locked = lock }
                try k.boot(try OSModel.systemImage())
                let isLocked = k.locked
                DispatchQueue.main.async { [self] in
                    locked = isLocked
                    applyDeviceSettings()
                    idleTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in self?.checkIdle() }
                    if let a = pendingApp { pendingApp = nil; k.launch(a) }
                }
            } catch {
                DispatchQueue.main.async { self.bootError = "\(error)" }
            }
        }
    }

    /// Preinstalled apps and kernel programs, packed into the IPA by `mlx image`.
    static func systemImage() throws -> SystemImage {
        guard let dir = Bundle.main.url(forResource: "System", withExtension: nil) else { throw MLXError("The app is missing its System folder", kind: "KernelError") }
        var apps: [AppPackage] = [], kernel: [String: String] = [:]
        for f in try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) {
            switch f.pathExtension {
            case "mgapp": apps.append(try AppPackage(try Data(contentsOf: f)))
            case "mlx": kernel[f.lastPathComponent] = try String(contentsOf: f, encoding: .utf8)
            default: break
            }
        }
        return SystemImage(apps: apps, kernel: kernel)
    }

    func openWhenReady(_ app: String) { if let kernel { kernel.launch(app) } else { pendingApp = app } }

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

    func touched() { lastTouch = Date() }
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
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
            animated { self.front = w; self.switcherOpen = false; self.panelOpen = false }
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
            if front?.id == p.pid { animated { self.front = nil } }
            web.closeAll(p.pid)
            device.processEnded(p.pid)
        }
    }
    func goHome() {
        DispatchQueue.main.async { [self] in
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
            animated { self.front = nil; self.switcherOpen = false }
            kernel?.setForeground(nil)
        }
    }
    func showSwitcher() { DispatchQueue.main.async { [self] in animated { self.switcherOpen = true } } }
    func close(_ w: GridWindow) { w.process.kill() }
    func setLocked(_ l: Bool) {
        DispatchQueue.main.async { [self] in
            if l { panelOpen = false; switcherOpen = false; UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil) }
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

    func scheduleNative(_ note: Note) {
        let center = UNUserNotificationCenter.current()
        center.requestAuthorization(options: [.alert, .sound, .badge]) { ok, _ in
            guard ok else { self.toast("Allow notifications for Grid OS in iOS Settings, or this alert is silent while Grid OS is closed.", from: note.appName); return }
            let c = UNMutableNotificationContent()
            c.title = note.title
            c.subtitle = note.appName
            c.body = note.body
            c.sound = note.sound ? .default : nil
            c.userInfo = ["app": note.app]
            let date = Date(timeIntervalSince1970: note.time / 1000)
            let parts: Set<Calendar.Component> = note.rule == "weekly" ? [.weekday, .hour, .minute] : note.rule == "daily" ? [.hour, .minute] : [.year, .month, .day, .hour, .minute, .second]
            guard note.rule != nil || date > Date() else { return }
            let trigger = UNCalendarNotificationTrigger(dateMatching: Calendar.current.dateComponents(parts, from: date), repeats: note.rule != nil)
            center.add(UNNotificationRequest(identifier: note.id, content: c, trigger: trigger))
        }
    }
    func cancelNative(_ id: String) { UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [id]) }

    // MARK: Hardware

    func device(_ service: String, _ args: [String: JSON], _ p: GridProcess) throws -> JSON {
        switch service {
        case "panel.close": DispatchQueue.main.async { [self] in animated { self.panelOpen = false } }; return .null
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
