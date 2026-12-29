import Foundation

/// What is running the code. This alone decides the most a program can ever do.
enum Runner: String, CaseIterable {
    case kernel   // Boot, lock screen, home screen and panels. Shipped inside the IPA.
    case system   // Preinstalled apps. Shipped inside the IPA.
    case user     // Apps installed from GridStore or a .mgapp file.
    case script   // A .mlx file run directly.

    var title: String {
        switch self {
        case .kernel: return "Kernel"
        case .system: return "System app"
        case .user: return "User app"
        case .script: return "Direct .mlx"
        }
    }
}

enum Access: String {
    case allow   // Always available.
    case ask     // The user is warned and must agree before the program starts.
    case deny    // Never available at this level, whatever the user says.
}

enum Risk: Int { case none, low, medium, high }

enum Capability: String, CaseIterable {
    case systemInfo = "system.info", systemClipboard = "system.clipboard", systemPower = "system.power", systemAdmin = "system.admin", systemKernel = "system.kernel", instances = "instances.manage"
    case settingsRead = "settings.read", settingsWrite = "settings.write", settingsAdmin = "settings.admin"
    case appsLaunch = "apps.launch", appsManage = "apps.manage"
    case installerInstall = "installer.install", installerManage = "installer.manage"
    case homeOwn = "home.own", homeLayout = "home.layout"
    case popups = "popups.show"
    case notificationsPost = "notifications.post", notificationsManage = "notifications.manage"
    case web = "web.view"
    case http = "http.request"
    case ui = "ui.draw"
    case gfx = "gfx.draw"
    case mic = "mic.record"
    case camera = "camera.capture"
    case photosRead = "photos.read", photosWrite = "photos.write"
    case files = "files.own"
    case fsRead = "fs.read", fsWrite = "fs.write"
    case messages = "messages.compose"
    case contactsRead = "contacts.read", contactsWrite = "contacts.write"
    case mdmStatus = "mdm.status", mdmManage = "mdm.manage"

    /// Kernel, system app, user app, direct .mlx.
    private var row: (Access, Access, Access, Access) {
        switch self {
        case .systemInfo, .popups, .ui, .gfx, .files: return (.allow, .allow, .allow, .allow)
        case .systemKernel, .instances: return (.allow, .deny, .deny, .deny)
        case .systemPower, .systemAdmin, .settingsAdmin, .appsManage, .installerManage, .homeLayout, .notificationsManage, .mdmManage: return (.allow, .allow, .deny, .deny)
        case .settingsRead, .mdmStatus: return (.allow, .allow, .allow, .allow)
        case .appsLaunch: return (.allow, .allow, .allow, .ask)
        case .homeOwn: return (.allow, .allow, .allow, .deny)
        case .installerInstall, .settingsWrite, .systemClipboard, .notificationsPost, .web, .http, .mic, .camera, .photosRead, .photosWrite,
             .fsRead, .fsWrite, .messages, .contactsRead, .contactsWrite: return (.allow, .allow, .ask, .ask)
        }
    }

    func access(_ r: Runner) -> Access {
        switch r {
        case .kernel: return row.0
        case .system: return row.1
        case .user: return row.2
        case .script: return row.3
        }
    }

    var api: String { String(rawValue.split(separator: ".")[0]) }

    var title: String {
        switch self {
        case .systemInfo: return "Device information"
        case .systemClipboard: return "Clipboard"
        case .systemPower: return "Lock and restart"
        case .systemAdmin: return "Passcode, logs and erase"
        case .systemKernel: return "Kernel functions"
        case .instances: return "Virtual machines"
        case .settingsRead: return "Read settings"
        case .settingsWrite: return "Change settings"
        case .settingsAdmin: return "Change protected settings"
        case .appsLaunch: return "Open other apps"
        case .appsManage: return "Manage running apps"
        case .installerInstall: return "Install apps"
        case .installerManage: return "Remove apps"
        case .homeOwn: return "Own badge and widget"
        case .homeLayout: return "Home Screen layout"
        case .popups: return "Popups"
        case .notificationsPost: return "Notifications"
        case .notificationsManage: return "All notifications"
        case .web: return "Web pages"
        case .http: return "Internet access"
        case .ui: return "User interface"
        case .gfx: return "Graphics"
        case .mic: return "Microphone"
        case .camera: return "Camera"
        case .photosRead: return "View photos"
        case .photosWrite: return "Add and delete photos"
        case .files: return "Own files"
        case .fsRead: return "Read all files"
        case .fsWrite: return "Change all files"
        case .messages: return "Messages"
        case .contactsRead: return "Read contacts"
        case .contactsWrite: return "Add contacts"
        case .mdmStatus: return "Management status"
        case .mdmManage: return "Manage device policy"
        }
    }

    /// Shown before a program runs, so it says what could go wrong rather than what the API does.
    var warning: String {
        switch self {
        case .systemClipboard: return "Can read what you last copied, including passwords."
        case .settingsWrite: return "Can change how Grid OS looks and behaves."
        case .appsLaunch: return "Can open other apps on its own."
        case .installerInstall: return "Can ask to install more apps, which may be harmful."
        case .notificationsPost: return "Can send you alerts, even misleading ones."
        case .web: return "Can show any website, including fake sign-in pages."
        case .http: return "Can send data it has access to anywhere on the internet."
        case .mic: return "Can record what is said near your device."
        case .camera: return "Can take pictures with your camera."
        case .photosRead: return "Can see every photo in Grid OS."
        case .photosWrite: return "Can add, change or delete your photos."
        case .fsRead: return "Can read every document in your Home folder."
        case .fsWrite: return "Can change or delete every document in your Home folder."
        case .messages: return "Can prepare texts for you to send. Nothing is sent until you tap Send."
        case .contactsRead: return "Can read names, numbers and emails of people you know."
        case .contactsWrite: return "Can add people to your iPhone contacts."
        default: return ""
        }
    }

    var risk: Risk {
        switch self {
        case .http, .fsRead, .fsWrite, .contactsRead, .installerInstall, .mic, .camera: return .high
        case .photosRead, .photosWrite, .web, .systemClipboard, .messages, .contactsWrite, .settingsWrite: return .medium
        case .notificationsPost, .appsLaunch: return .low
        default: return .none
        }
    }

    /// The Privacy switch that turns this off for every app at once.
    var masterSwitch: String? {
        switch self {
        case .camera: return "privacy.camera"
        case .mic: return "privacy.microphone"
        case .photosRead, .photosWrite: return "privacy.photos"
        case .contactsRead, .contactsWrite: return "privacy.contacts"
        case .messages: return "privacy.messages"
        case .systemClipboard: return "privacy.clipboard"
        case .http, .web: return "network.enabled"
        default: return nil
        }
    }

    static func matrixMarkdown() -> String {
        func cell(_ a: Access) -> String {
            switch a {
            case .allow: return "Yes"
            case .ask: return "**Ask**"
            case .deny: return "No"
            }
        }
        return "| Capability | What it covers | Kernel | System app | User app | Direct .mlx |\n|---|---|---|---|---|---|\n"
            + allCases.map { c in "| `\(c.rawValue)` | \(c.title) | " + Runner.allCases.map { cell(c.access($0)) }.joined(separator: " | ") + " |" }.joined(separator: "\n") + "\n"
    }
}
