import BackgroundTasks
import Foundation

/// Периодический фон: poll ленты + тик утреннего доклада — как Android `AnomalyWorker`.
enum BackgroundAnomalyRefresh {
    static let taskId = "ru.petrovich.telemetry.refresh"

    /// Вызывать из `application(_:didFinishLaunchingWithOptions:)` до возврата.
    static func register() {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: taskId, using: nil) { task in
            guard let refresh = task as? BGAppRefreshTask else {
                task.setTaskCompleted(success: false)
                return
            }
            handle(refresh)
        }
    }

    static func schedule(after seconds: TimeInterval = 15 * 60) {
        let request = BGAppRefreshTaskRequest(identifier: taskId)
        request.earliestBeginDate = Date(timeIntervalSinceNow: seconds)
        do {
            try BGTaskScheduler.shared.submit(request)
        } catch {
            // Система может отклонить дубликат / лимит — не критично.
        }
    }

    private static func handle(_ task: BGAppRefreshTask) {
        schedule()
        let work = Task { @MainActor in
            defer { task.setTaskCompleted(success: true) }
            guard let env = AppDelegate.sharedEnvironment else { return }
            let settings = env.settings
            guard settings.onboarded, !settings.demoMode, !settings.sessionToken.isEmpty else { return }
            // pollAnomaliesOnResume сам делает scan-fallback, если фон на стенде выключен.
            _ = await env.fleet.pollAnomaliesOnResume()
            env.notifications.syncFromAnomalies(env.fleet.anomalies, settings: settings)
            await LocalNotifier.deliverDailyReportIfDue(
                anomalies: env.fleet.anomalies,
                settings: settings
            )
        }
        task.expirationHandler = { work.cancel() }
    }
}
