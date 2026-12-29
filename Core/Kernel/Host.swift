import Foundation

struct ReviewItem { let capability: Capability; var allowed: Bool }

/// The warning shown before a program with sensitive access starts.
struct ReviewRequest {
    let appID: String
    let title: String
    let runner: Runner
    let source: String        // Where the program came from.
    let notes: [String]       // Extra things worth knowing, in plain words.
    let items: [ReviewItem]
}

struct PopupRequest {
    enum Kind: String { case alert, confirm, prompt, choose }
    let from: String          // Always shown, so an app cannot pose as the system.
    let kind: Kind
    let title: String
    let message: String
    var value = ""
    var placeholder = ""
    var secure = false
    var options: [String] = []
    var ok = "OK"
    var cancel = "Cancel"
    var danger = false
}

struct Note {
    var id: String, app: String, appName: String, title: String, body: String, time: Double
    var sound = true
    var rule: String?          // nil, "daily" or "weekly"
    var json: JSON { ["id": .str(id), "app": .str(app), "appName": .str(appName), "title": .str(title), "body": .str(body), "time": .num(time), "sound": .bool(sound), "repeat": rule.map { .str($0) } ?? .null] }
    init(id: String, app: String, appName: String, title: String, body: String, time: Double, sound: Bool = true, rule: String? = nil) {
        self.id = id; self.app = app; self.appName = appName; self.title = title; self.body = body; self.time = time; self.sound = sound; self.rule = rule
    }
    init(_ j: JSON) {
        self.init(id: j["id"].string ?? "", app: j["app"].string ?? "", appName: j["appName"].string ?? "", title: j["title"].string ?? "", body: j["body"].string ?? "", time: j["time"].number ?? 0, sound: j["sound"].bool ?? true, rule: j["repeat"].string)
    }
}

/// What the kernel needs from the device it runs on. Implemented by the iOS app, and by a scripted
/// stand-in for tests and the command line. Methods may be called from any thread.
protocol GridHost: AnyObject {
    func present(_ p: GridProcess)
    func didRender(_ p: GridProcess, _ frame: Frame)
    func didExit(_ p: GridProcess)
    func goHome()
    func showSwitcher()
    /// The Back button of the navigation bar.
    func goBack()
    /// Leaves the VM Manager and starts an instance. There is no way back except opening the app again.
    func startInstance(_ id: String, safe: Bool)
    func setLocked(_ locked: Bool)
    func restart()
    func settingsChanged(_ key: String)
    func toast(_ text: String, from: String)
    func banner(_ note: Note)
    func scheduleNative(_ note: Note)
    func cancelNative(_ id: String)
    /// Blocks until the user answers. Returns null when dismissed.
    func popup(_ r: PopupRequest, _ p: GridProcess?) -> JSON
    /// Blocks until the user decides. Returns nil when they choose not to run the program.
    func review(_ r: ReviewRequest) -> [ReviewItem]?
    /// Camera, microphone, contacts and other hardware. Blocks until finished.
    func device(_ service: String, _ args: [String: JSON], _ p: GridProcess) throws -> JSON
}
