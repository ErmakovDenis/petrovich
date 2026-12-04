import SwiftUI
import UIKit

@MainActor
final class AppEnvironment: ObservableObject {
    let settings: AppSettings
    let fleet: FleetRepository
    let push: PushRegistration
    let notifications: NotificationStore
    let identity: AssistantIdentityStore
    let durableChat: DurableChatService
    let reportsPeriod: ReportsPeriodStore
    let telemetrySession: TelemetrySessionStore

    init() {
        let settings = AppSettings()
        self.settings = settings
        let fleet = FleetRepository(settings: settings)
        self.fleet = fleet
        let push = PushRegistration(settings: settings, fleet: fleet)
        self.push = push
        self.notifications = NotificationStore()
        let identity = AssistantIdentityStore(settings: settings)
        self.identity = identity
        fleet.attach(identity: identity)
        self.durableChat = DurableChatService(identity: identity, settings: settings)
        self.reportsPeriod = ReportsPeriodStore()
        self.telemetrySession = TelemetrySessionStore()
    }

    var colors: PetrovichColors {
        switch settings.themeMode {
        case .light: return .light
        case .dark: return .dark
        case .system:
            return UITraitCollection.current.userInterfaceStyle == .dark ? .dark : .light
        }
    }
}
