import MaggieRemote
import UIKit
import UserNotifications

/// Push notifications from the Mac: permission, the APNs device token the Mac sends to,
/// and opening a session when its notification is tapped.
@MainActor
final class PushNotifications: NSObject, ObservableObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    /// The device token, hex, once APNs gave one.
    @Published private(set) var token: String? = UserDefaults.standard.string(forKey: tokenKey)

    /// A session whose notification was tapped, for the sidebar to open.
    @Published var requestedSession: String?

    private static let tokenKey = "PushToken"

    /// Debug builds get their tokens from APNs's sandbox.
    static var environment: RegisterPush.Environment {
        #if DEBUG
        return .sandbox
        #else
        return .production
        #endif
    }

    /// Asks once, after the first pairing, and registers with APNs when allowed.
    func requestPermission() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { granted, _ in
            guard granted else { return }
            DispatchQueue.main.async { UIApplication.shared.registerForRemoteNotifications() }
        }
    }

    /// Registers again at launch, when permission was given before; tokens can change.
    func refresh() {
        UNUserNotificationCenter.current().getNotificationSettings { settings in
            guard settings.authorizationStatus == .authorized else { return }
            DispatchQueue.main.async { UIApplication.shared.registerForRemoteNotifications() }
        }
    }

    static func hex(_ token: Data) -> String {
        token.map { String(format: "%02x", $0) }.joined()
    }

    // MARK: UIApplicationDelegate

    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        refresh()
        return true
    }

    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        let hex = Self.hex(deviceToken)
        UserDefaults.standard.set(hex, forKey: Self.tokenKey)
        token = hex
    }

    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        // Without the push entitlement (a Simulator build, say) there is no token.
    }

    // MARK: UNUserNotificationCenterDelegate

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .sound, .list]
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let session = response.notification.request.content.userInfo["session"] as? String
        await MainActor.run { self.requestedSession = session }
    }
}
