import SwiftUI
import UserNotifications

@main
struct GridOSApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var os = OSModel.shared
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            Shell()
                .environmentObject(os)
                .onAppear { os.start() }
                .onChange(of: phase) { p in os.phaseChanged(active: p == .active, background: p == .background) }
        }
    }
}

final class AppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        return true
    }

    func application(_ application: UIApplication, supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        switch OSModel.shared.string("display.orientation") {
        case "portrait": return .portrait
        case "landscape": return .landscape
        default: return .allButUpsideDown
        }
    }

    /// While Grid OS is open it shows its own banner, so the iOS one stays quiet.
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification, withCompletionHandler done: @escaping (UNNotificationPresentationOptions) -> Void) { done([]) }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse, withCompletionHandler done: @escaping () -> Void) {
        if let app = response.notification.request.content.userInfo["app"] as? String { OSModel.shared.openWhenReady(app, in: response.notification.request.content.userInfo["instance"] as? String ?? "main") }
        done()
    }
}
