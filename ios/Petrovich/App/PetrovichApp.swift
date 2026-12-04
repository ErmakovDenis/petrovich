import SwiftUI
import UserNotifications

@main
struct PetrovichApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var env = AppEnvironment()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(env)
                .environmentObject(env.settings)
                .environmentObject(env.fleet)
                .environmentObject(env.push)
                .environmentObject(env.notifications)
                .environmentObject(env.identity)
                .environmentObject(env.durableChat)
                .environmentObject(env.reportsPeriod)
                .environmentObject(env.telemetrySession)
                .environment(\.petrovichColors, env.colors)
                .preferredColorScheme(preferredScheme)
                .onAppear {
                    UNUserNotificationCenter.current().delegate = appDelegate
                    AppDelegate.sharedEnvironment = env
                    BackgroundAnomalyRefresh.schedule()
                    Task { _ = await env.identity.cleanupIfNeeded() }
                }
        }
    }

    private var preferredScheme: ColorScheme? {
        switch env.settings.themeMode {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }
}

final class AppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    /// Для BGAppRefreshTask — выставляется из `PetrovichApp.onAppear`.
    static weak var sharedEnvironment: AppEnvironment?

    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        BackgroundAnomalyRefresh.register()
        if let remote = launchOptions?[.remoteNotification] as? [AnyHashable: Any] {
            Self.postOpenFromNotification(userInfo: remote)
        }
        return true
    }

    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        let hex = deviceToken.map { String(format: "%02x", $0) }.joined()
        NotificationCenter.default.post(name: .apnsTokenReceived, object: hex)
    }

    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        NotificationCenter.default.post(name: .apnsRegistrationFailed, object: error.localizedDescription)
    }

    func applicationDidEnterBackground(_ application: UIApplication) {
        BackgroundAnomalyRefresh.schedule()
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .sound, .badge])
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        Self.postOpenFromNotification(userInfo: response.notification.request.content.userInfo)
        completionHandler()
    }

    private static func postOpenFromNotification(userInfo: [AnyHashable: Any]) {
        let kind = userInfo["kind"] as? String
            ?? userInfo["categoryIdentifier"] as? String
        let tab = (userInfo["tab"] as? String)?.lowercased()
        let anomalyId = userInfo["anomalyId"] as? String
        let vehicleId = userInfo["vehicleId"] as? String
        let startVoice = (userInfo["startVoice"] as? Bool)
            ?? (userInfo["startVoice"] as? String).map { $0 == "1" || $0.lowercased() == "true" }
            ?? false

        if kind == LocalNotifier.dailyReportCategory || tab == "home" || tab == "report" {
            NotificationCenter.default.post(name: .openHomeTab, object: nil)
            return
        }
        if tab == "chat" || kind == "chat" {
            var info: [AnyHashable: Any] = [:]
            if let anomalyId, !anomalyId.isEmpty { info["anomalyId"] = anomalyId }
            if let vehicleId, !vehicleId.isEmpty { info["vehicleId"] = vehicleId }
            if startVoice { info["startVoice"] = true }
            NotificationCenter.default.post(name: .openChatTab, object: nil, userInfo: info.isEmpty ? nil : info)
            return
        }
        if tab == "park" || kind == "park" {
            var info: [AnyHashable: Any] = [:]
            if let filter = userInfo["filter"] as? String, !filter.isEmpty {
                info["filter"] = filter
            } else if let vehicleId, !vehicleId.isEmpty {
                info["filter"] = vehicleId
            }
            NotificationCenter.default.post(name: .openParkTab, object: nil, userInfo: info.isEmpty ? nil : info)
            return
        }

        var info: [AnyHashable: Any] = ["problemsTab": ProblemsTab.new.rawValue]
        if let raw = userInfo["problemsTab"] as? String, !raw.isEmpty {
            info["problemsTab"] = raw
        }
        if let anomalyId, !anomalyId.isEmpty {
            info["anomalyId"] = anomalyId
        }
        NotificationCenter.default.post(name: .openProblemsTab, object: nil, userInfo: info)
    }
}

extension Notification.Name {
    static let apnsTokenReceived = Notification.Name("apnsTokenReceived")
    static let apnsRegistrationFailed = Notification.Name("apnsRegistrationFailed")
    static let openProblemsTab = Notification.Name("openProblemsTab")
    static let openHomeTab = Notification.Name("openHomeTab")
    static let openChatTab = Notification.Name("openChatTab")
    static let openParkTab = Notification.Name("openParkTab")
}
