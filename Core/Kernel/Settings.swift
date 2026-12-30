import Foundation

struct Setting {
    enum Kind { case toggle, choice([(String, String)]), slider(Double, Double, Double), text }
    let key: String, section: String, title: String, kind: Kind, fallback: JSON
    var note = ""
    /// Only system apps may change it. Covers anything that affects security, privacy or management.
    var protected = false

    var json: JSON {
        var o: [String: JSON] = ["key": .str(key), "section": .str(section), "title": .str(title), "default": fallback, "note": .str(note), "protected": .bool(protected)]
        switch kind {
        case .toggle: o["kind"] = "toggle"
        case .text: o["kind"] = "text"
        case .choice(let c): o["kind"] = "choice"; o["options"] = .arr(c.map { ["value": .str($0.0), "label": .str($0.1)] })
        case .slider(let a, let b, let s): o["kind"] = "slider"; o["min"] = .num(a); o["max"] = .num(b); o["step"] = .num(s)
        }
        return .obj(o)
    }

    var expected: String {
        switch kind {
        case .toggle: return "true or false"
        case .text: return "text in quotes"
        case .choice(let c): return "one of " + c.map { "\"\($0.0)\"" }.joined(separator: ", ")
        case .slider(let a, let b, _): return "a number from \(formatNumber(a)) to \(formatNumber(b))"
        }
    }

    func accepts(_ v: JSON) -> Bool {
        switch kind {
        case .toggle: return v.bool != nil
        case .text: return (v.string?.count ?? 9999) <= 2000
        case .choice(let c): return c.contains { .str($0.0) == v }
        case .slider(let a, let b, _): return v.number.map { $0 >= a && $0 <= b } ?? false
        }
    }
}

final class SettingsStore {
    static let path = "/System/Config/settings.json"
    static let defaultRepo = (Bundle.main.object(forInfoDictionaryKey: "GridStoreRepository") as? String).flatMap { $0.contains("/") ? $0 : nil } ?? "Linkers15/mellors-grid-os"

    static let sections: [(String, String, String, String)] = [ // id, title, SF Symbol, color
        ("appearance", "Appearance", "paintbrush.fill", "blue"), ("home", "Home Screen", "square.grid.3x3.fill", "indigo"), ("lock", "Lock Screen", "lock.fill", "gray"),
        ("status", "Status Bar", "menubar.rectangle", "gray"), ("navigation", "Navigation Bar", "arrowtriangle.backward.circle.fill", "indigo"), ("display", "Display", "sun.max.fill", "orange"), ("accessibility", "Accessibility", "figure", "blue"),
        ("notifications", "Notifications", "bell.badge.fill", "red"), ("sound", "Sound & Haptics", "speaker.wave.2.fill", "pink"), ("network", "Network", "network", "blue"),
        ("web", "Web", "safari.fill", "teal"), ("datetime", "Date & Time", "clock.fill", "orange"), ("camera", "Camera & Photos", "camera.fill", "gray"),
        ("apps", "Apps", "square.stack.3d.up.fill", "green"), ("store", "GridStore", "bag.fill", "blue"), ("storage", "Storage", "internaldrive.fill", "gray"),
        ("privacy", "Privacy", "hand.raised.fill", "blue"), ("security", "Security", "shield.fill", "green"), ("developer", "Developer", "hammer.fill", "purple"),
    ]

    private static func t(_ k: String, _ s: String, _ title: String, _ d: Bool, _ note: String = "", p: Bool = false) -> Setting { Setting(key: k, section: s, title: title, kind: .toggle, fallback: .bool(d), note: note, protected: p) }
    private static func c(_ k: String, _ s: String, _ title: String, _ d: String, _ o: [(String, String)], _ note: String = "", p: Bool = false) -> Setting { Setting(key: k, section: s, title: title, kind: .choice(o), fallback: .str(d), note: note, protected: p) }
    private static func s(_ k: String, _ s: String, _ title: String, _ d: Double, _ a: Double, _ b: Double, _ step: Double, _ note: String = "", p: Bool = false) -> Setting { Setting(key: k, section: s, title: title, kind: .slider(a, b, step), fallback: .num(d), note: note, protected: p) }
    private static func x(_ k: String, _ s: String, _ title: String, _ d: String, _ note: String = "", p: Bool = false) -> Setting { Setting(key: k, section: s, title: title, kind: .text, fallback: .str(d), note: note, protected: p) }

    static let schema: [Setting] = [
        c("appearance.theme", "appearance", "Theme", "dark", [("auto", "Automatic"), ("light", "Light"), ("dark", "Dark")]),
        c("appearance.accent", "appearance", "Accent color", "blue", ["blue", "indigo", "purple", "pink", "red", "orange", "yellow", "green", "teal", "gray"].map { ($0, $0.capitalized) }),
        c("appearance.wallpaper", "appearance", "Wallpaper", "grid", [("grid", "Grid"), ("aurora", "Aurora"), ("sunset", "Sunset"), ("ocean", "Ocean"), ("forest", "Forest"), ("graphite", "Graphite"), ("photo", "Photo")], "Choose Photo to use a picture set from the Photos app."),
        x("appearance.wallpaperPhoto", "appearance", "Wallpaper photo", ""),
        s("appearance.wallpaperBlur", "appearance", "Wallpaper blur", 0, 0, 30, 1),
        s("appearance.radius", "appearance", "Corner roundness", 14, 0, 28, 1),

        s("home.columns", "home", "Columns", 4, 3, 6, 1), s("home.iconSize", "home", "Icon size", 60, 44, 76, 2),
        c("home.iconShape", "home", "Icon shape", "rounded", [("rounded", "Rounded"), ("circle", "Circle"), ("square", "Square")]),
        t("home.labels", "home", "Show app names", true), t("home.badges", "home", "Show badges", true), t("home.dock", "home", "Show Dock", true), t("home.search", "home", "Show search", true),
        t("home.clock", "home", "Show clock", true), t("home.widgets", "home", "Show app widgets", true),
        c("home.sort", "home", "Arrange apps", "manual", [("manual", "By hand"), ("name", "By name"), ("recent", "Recently installed first")]),

        t("lock.enabled", "lock", "Show Lock Screen", true, "Without it Grid OS opens straight to the Home Screen unless a passcode is set.", p: true),
        c("lock.auto", "lock", "Auto-lock", "300", [("30", "30 seconds"), ("60", "1 minute"), ("300", "5 minutes"), ("900", "15 minutes"), ("0", "Never")], p: true),
        t("lock.onBackground", "lock", "Lock when leaving Grid OS", false, p: true), t("lock.showNotifications", "lock", "Show notifications", true, p: true), t("lock.showDate", "lock", "Show date", true), x("lock.message", "lock", "Message", "", "Shown under the clock."),

        t("status.visible", "status", "Show status bar", true), t("status.seconds", "status", "Show seconds", false), t("status.battery", "status", "Show battery percentage", true),
        t("status.network", "status", "Show network status", true), t("status.app", "status", "Show current app name", false),

        c("navigation.style", "navigation", "Style", "buttons", [("buttons", "Three buttons"), ("swipe", "Swipe bar")], "Buttons for Back, Home and open apps, or a bar to swipe up."),
        c("navigation.order", "navigation", "Button order", "back", [("back", "Back on the left"), ("recents", "Back on the right")]),
        c("navigation.animation", "navigation", "Opening apps", "zoom", [("zoom", "Grow from the icon"), ("slide", "Slide up"), ("fade", "Fade"), ("none", "No animation")]),
        s("navigation.speed", "navigation", "Animation speed", 1, 0.5, 2, 0.25), t("navigation.haptics", "navigation", "Haptics on the buttons", true),

        s("display.dim", "display", "Extra dimming", 0, 0, 0.8, 0.05), s("display.warmth", "display", "Night warmth", 0, 0, 1, 0.05), t("display.awake", "display", "Keep screen on", false),
        c("display.orientation", "display", "Rotation", "auto", [("auto", "Automatic"), ("portrait", "Portrait only"), ("landscape", "Landscape only")]),

        s("accessibility.textScale", "accessibility", "Text size", 1, 0.8, 1.6, 0.05), t("accessibility.bold", "accessibility", "Bold text", false), t("accessibility.reduceMotion", "accessibility", "Reduce motion", false),
        t("accessibility.contrast", "accessibility", "Increase contrast", false), t("accessibility.buttonShapes", "accessibility", "Button outlines", false),

        t("notifications.enabled", "notifications", "Allow notifications", true, p: true), t("notifications.dnd", "notifications", "Do Not Disturb", false, "Notifications arrive silently in Notification Center."), t("notifications.banners", "notifications", "Show banners", true),
        s("notifications.duration", "notifications", "Banner time (seconds)", 4, 2, 10, 1), t("notifications.sound", "notifications", "Play sound", true),
        t("notifications.forward", "notifications", "Also send to iOS", true, "Lets alarms and scheduled alerts arrive while Grid OS is closed.", p: true), s("notifications.keep", "notifications", "Keep in history", 50, 10, 200, 10),

        t("sound.haptics", "sound", "Haptics", true), t("sound.ui", "sound", "Interface sounds", false), t("sound.lock", "sound", "Lock sound", false),

        t("network.enabled", "network", "Internet access", true, "Turning this off cuts every app off from the network.", p: true), t("network.httpsOnly", "network", "HTTPS only", true, "Blocks connections that are not encrypted.", p: true),
        s("network.timeout", "network", "Request timeout (seconds)", 30, 5, 120, 5), x("network.userAgent", "network", "User agent", "", "Leave empty for the default."), x("network.blocklist", "network", "Blocked sites", "", "Domains separated by commas. Applies to apps and web pages.", p: true),

        t("web.javascript", "web", "JavaScript", true), t("web.private", "web", "Private browsing", false, "Cookies and site data are forgotten when a page closes."),
        c("web.search", "web", "Search engine", "duckduckgo", [("duckduckgo", "DuckDuckGo"), ("google", "Google"), ("bing", "Bing"), ("wikipedia", "Wikipedia")]), x("web.home", "web", "Home page", "", "Leave empty for the start page."),
        t("web.autoplay", "web", "Allow autoplay", false), t("web.desktop", "web", "Request desktop sites", false),

        t("datetime.hour24", "datetime", "24-hour time", false), c("datetime.zone", "datetime", "Time zone", "auto", [("auto", "Automatic"), ("UTC", "UTC"), ("America/New_York", "New York"), ("America/Chicago", "Chicago"), ("America/Denver", "Denver"), ("America/Los_Angeles", "Los Angeles"), ("Europe/London", "London"), ("Europe/Paris", "Paris"), ("Asia/Kolkata", "Mumbai"), ("Asia/Tokyo", "Tokyo"), ("Australia/Sydney", "Sydney")]),
        c("datetime.format", "datetime", "Date format", "d MMM yyyy", [("d MMM yyyy", "27 Dec 2026"), ("MMM d, yyyy", "Dec 27, 2026"), ("yyyy-MM-dd", "2026-12-27"), ("dd/MM/yyyy", "27/12/2026"), ("MM/dd/yyyy", "12/27/2026")]),
        c("datetime.weekStart", "datetime", "Week starts on", "monday", [("monday", "Monday"), ("sunday", "Sunday")]),

        c("camera.quality", "camera", "Photo quality", "high", [("low", "Low"), ("medium", "Medium"), ("high", "High")]), t("camera.grid", "camera", "Viewfinder grid", false), t("camera.mirror", "camera", "Mirror front camera", true),
        t("camera.exportCopy", "camera", "Also save to iOS Photos", false), s("photos.columns", "camera", "Photos per row", 3, 2, 6, 1),

        t("apps.background", "apps", "Run apps in the background", true, "Apps you leave stay open and keep their timers going."), s("apps.maxRunning", "apps", "Apps kept open", 8, 1, 20, 1), t("apps.confirmClose", "apps", "Ask before force closing", false),

        x("store.repo", "store", "Repository", defaultRepo, "GitHub owner/name that GridStore pulls apps from.", p: true), x("store.branch", "store", "Branch", "main", p: true), t("store.autoUpdate", "store", "Update apps automatically", false, "Checks when GridStore opens."),

        s("storage.quota", "storage", "Use at most (MB)", 16384, 256, 16384, 256, "The disk itself gets its size from the VM Manager.", p: true), t("storage.trash", "storage", "Use Trash", true, "Deleted files go to Trash first."), c("storage.trashDays", "storage", "Empty Trash after", "30", [("1", "1 day"), ("7", "7 days"), ("30", "30 days"), ("0", "Never")]), t("storage.clearTemp", "storage", "Clear temporary files at start", true),

        t("privacy.camera", "privacy", "Camera", true, p: true), t("privacy.microphone", "privacy", "Microphone", true, p: true), t("privacy.photos", "privacy", "Photos", true, p: true), t("privacy.contacts", "privacy", "Contacts", true, p: true),
        t("privacy.messages", "privacy", "Messages", true, p: true), t("privacy.clipboard", "privacy", "Clipboard", true, p: true), t("privacy.audit", "privacy", "Keep an access log", true, "Records each time an app uses a sensitive API.", p: true),

        t("security.unknownSources", "security", "Install apps from files", true, "Allows .mgapp files that did not come from GridStore.", p: true), t("security.scripts", "security", "Run .mlx files", true, p: true), t("security.warnScripts", "security", "Always warn before .mlx files", true, "Shows a warning even when a script uses no sensitive API.", p: true),
        t("security.wipe", "security", "Erase after 10 wrong passcodes", false, p: true),

        t("developer.enabled", "developer", "Developer Mode", false, "Adds Terminal and the Mellorix IDE to the Home Screen.", p: true), t("developer.bounds", "developer", "Show layout bounds", false), t("developer.fps", "developer", "Show render time", false),
        c("developer.logLevel", "developer", "Log detail", "normal", [("quiet", "Errors only"), ("normal", "Normal"), ("verbose", "Everything")]), s("developer.fontSize", "developer", "Code text size", 13, 9, 22, 1), s("developer.tabWidth", "developer", "Tab width", 4, 2, 8, 2), t("developer.lineNumbers", "developer", "Line numbers", true),
        c("developer.terminalColor", "developer", "Terminal color", "green", [("green", "Green"), ("amber", "Amber"), ("white", "White"), ("blue", "Blue")]),

        x("system.name", "about", "Device name", "Mellors Grid"),
    ]
    static let byKey = Dictionary(uniqueKeysWithValues: schema.map { ($0.key, $0) })

    private let fs: GridFS
    private let lock = NSLock()
    private var values: [String: JSON]
    /// Values fixed by device management. These win over the user's choices.
    var forced: [String: JSON] = [:]
    var onChange: ((String) -> Void)?
    /// Behaves as if there were no signal. Used when a program is tried out.
    var offline = false

    init(fs: GridFS) {
        self.fs = fs
        values = (try? JSON.parse(fs.readText(SettingsStore.path)))?.object ?? [:]
    }

    subscript(_ key: String) -> JSON {
        lock.lock(); defer { lock.unlock() }
        return forced[key] ?? values[key] ?? SettingsStore.byKey[key]?.fallback ?? .null
    }
    func bool(_ k: String) -> Bool { self[k].bool ?? false }
    func num(_ k: String) -> Double { self[k].number ?? 0 }
    func str(_ k: String) -> String { self[k].string ?? "" }
    var all: [String: JSON] { Dictionary(uniqueKeysWithValues: SettingsStore.schema.map { ($0.key, self[$0.key]) }) }

    func set(_ key: String, _ v: JSON, protected: Bool) throws {
        guard let s = SettingsStore.byKey[key] else { throw MLXError("There is no setting called '\(key)'", kind: "SettingsError") }
        guard protected || !s.protected else { throw MLXError("'\(s.title)' can only be changed in the Settings app", kind: "PermissionError") }
        guard s.accepts(v) else { throw MLXError("\(v.encoded()) is not a valid value for '\(s.title)'", kind: "SettingsError") }
        lock.lock()
        if forced[key] != nil { lock.unlock(); throw MLXError("'\(s.title)' is managed by your organization", kind: "PolicyError") }
        values[key] = v
        let text = JSON.obj(values).encoded(pretty: true)
        lock.unlock()
        try fs.write(SettingsStore.path, text)
        onChange?(key)
    }
    func reset() throws {
        lock.lock(); values = [:]; lock.unlock()
        try fs.write(SettingsStore.path, "{}")
        onChange?("*")
    }
}
