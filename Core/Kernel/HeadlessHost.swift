import Foundation

/// A stand-in for the iOS app: keeps the latest frame of every program and answers questions from a
/// script, so the whole system can be driven from tests and the command line.
final class HeadlessHost: GridHost {
    unowned let kernel: GridKernel
    private let lock = NSLock()
    private var frames: [Int: Frame] = [:]
    private(set) var log: [String] = []
    private var answers: [JSON] = []
    /// Capabilities to allow when asked. Nil means refuse to run the program.
    var allow: ((ReviewRequest) -> Set<Capability>?) = { Set($0.items.map(\.capability)) }
    var onPopup: ((PopupRequest) -> JSON)?
    var deviceReplies: [String: ([String: JSON]) throws -> JSON] = [:]
    var lastReview: ReviewRequest?
    var lastPopup: PopupRequest?
    var front: GridProcess?
    var locked = false

    init(_ k: GridKernel) { kernel = k; k.host = self }

    private func sync<T>(_ f: () -> T) -> T { lock.lock(); defer { lock.unlock() }; return f() }
    private func note(_ s: String) { sync { log.append(s) } }
    func has(_ s: String) -> Bool { sync { log.contains { $0.contains(s) } } }
    func answer(_ j: JSON...) { sync { answers += j } }
    func frame(_ p: GridProcess) -> Frame? { sync { frames[p.pid] } }

    func present(_ p: GridProcess) { if p.runner != .kernel { front = p; kernel.setForeground(p.pid) } }
    func didRender(_ p: GridProcess, _ f: Frame) { sync { frames[p.pid] = f } }
    func didExit(_ p: GridProcess) { sync { frames[p.pid] = nil }; note("exit \(p.name)") }
    func goHome() { front = nil; kernel.setForeground(nil); note("home") }
    func showSwitcher() { note("switcher") }
    func goBack() { note("back"); kernel.goBack() }
    func startInstance(_ id: String, safe: Bool) { note("start \(id)\(safe ? " safe" : "")") }
    func setLocked(_ l: Bool) { locked = l }
    func restart() { note("restart") }
    func settingsChanged(_ key: String) {}
    func toast(_ text: String, from: String) { note("toast \(from): \(text)") }
    func banner(_ n: Note) { note("banner \(n.title)") }
    func scheduleNative(_ n: Note) { note("native \(n.title)") }
    func cancelNative(_ id: String) {}
    func popup(_ r: PopupRequest, _ p: GridProcess?) -> JSON {
        lastPopup = r
        note("popup \(r.title)")
        if let f = onPopup { return f(r) }
        return sync { answers.isEmpty ? .null : answers.removeFirst() }
    }
    func review(_ r: ReviewRequest) -> [ReviewItem]? {
        lastReview = r
        return allow(r).map { ok in r.items.map { ReviewItem(capability: $0.capability, allowed: ok.contains($0.capability)) } }
    }
    func device(_ s: String, _ a: [String: JSON], _ p: GridProcess) throws -> JSON {
        note("device \(s)")
        if let f = deviceReplies[s] { return try f(a) }
        switch s {
        case "info": return ["model": "Headless", "battery": 0.8, "charging": false, "online": true, "width": 390, "height": 844]
        case "haptic", "sound", "clipboard.set", "panel.close", "instance.removed", "web.go", "web.zoom", "web.load", "web.close", "web.clear": return .null
        default: throw MLXError("\(s) needs a real device", kind: "DeviceError")
        }
    }
}
