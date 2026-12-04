import Foundation
import UserNotifications
import UIKit
import Combine

@MainActor
final class PushRegistration: ObservableObject {
    @Published var isAuthorized = false
    @Published var statusText = ""

    private let settings: AppSettings
    private weak var fleet: FleetRepository?
    private var tokenObserver: NSObjectProtocol?
    private var failObserver: NSObjectProtocol?

    private var remoteNotificationsEnabled: Bool {
        #if DISABLE_APNS
        return false
        #else
        return true
        #endif
    }

    init(settings: AppSettings, fleet: FleetRepository? = nil) {
        self.settings = settings
        self.fleet = fleet
        tokenObserver = NotificationCenter.default.addObserver(forName: .apnsTokenReceived, object: nil, queue: .main) { [weak self] note in
            guard let hex = note.object as? String else { return }
            Task { @MainActor in
                self?.settings.apnsDeviceToken = hex
                self?.statusText = "APNs токен получен (\(hex.prefix(12))…)"
                await self?.registerOnStand(token: hex)
            }
        }
        failObserver = NotificationCenter.default.addObserver(forName: .apnsRegistrationFailed, object: nil, queue: .main) { [weak self] note in
            Task { @MainActor in
                self?.statusText = "APNs: \(note.object as? String ?? "ошибка")"
            }
        }
        Task { await refreshAuthorization() }
    }

    func attach(fleet: FleetRepository) {
        self.fleet = fleet
    }

    deinit {
        if let tokenObserver { NotificationCenter.default.removeObserver(tokenObserver) }
        if let failObserver { NotificationCenter.default.removeObserver(failObserver) }
    }

    func requestAuthorization() async {
        do {
            let ok = try await UNUserNotificationCenter.current()
                .requestAuthorization(options: [.alert, .badge, .sound])
            isAuthorized = ok
            statusText = ok
                ? (remoteNotificationsEnabled ? "Разрешение получено — регистрируем устройство" : "Локальные уведомления разрешены")
                : "Уведомления запрещены"
            if ok && remoteNotificationsEnabled {
                UIApplication.shared.registerForRemoteNotifications()
            }
        } catch {
            statusText = error.localizedDescription
        }
    }

    func refreshAuthorization() async {
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        isAuthorized = settings.authorizationStatus == .authorized
        if isAuthorized && remoteNotificationsEnabled {
            UIApplication.shared.registerForRemoteNotifications()
        }
    }

    /// Повторная отправка сохранённого APNs-токена на стенд после логина / resume.
    func syncStoredTokenIfNeeded() async {
        guard remoteNotificationsEnabled else { return }
        let token = settings.apnsDeviceToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else { return }
        await registerOnStand(token: token)
    }

    private func registerOnStand(token: String) async {
        guard remoteNotificationsEnabled else { return }
        guard !settings.sessionToken.isEmpty else {
            statusText = "Токен сохранён локально; на стенд отправим после входа"
            return
        }
        do {
            if let fleet {
                try await fleet.registerPushToken(token)
            } else {
                let url = URL(string: settings.serverURL) ?? AppConfig.standURL
                let client = StandClient(baseURL: url, credentials: settings.standCredentials)
                struct Body: Encodable {
                    var platform: String
                    var deviceToken: String
                }
                _ = try await client.postRaw(
                    "v1/devices/push-token",
                    body: try StandJSON.encode(Body(platform: "ios", deviceToken: token))
                )
            }
            statusText = "Токен зарегистрирован на стенде"
        } catch {
            statusText = "Локально ок; стенд: \(error.localizedDescription)"
        }
    }
}
