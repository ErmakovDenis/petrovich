import Foundation
import UserNotifications

/// Локальные OS-уведомления: новые аномалии после скана и плановый доклад.
@MainActor
enum LocalNotifier {
    static let anomalyCategory = "anomaly"
    static let dailyReportCategory = "daily_report"
    private static let notifiedKey = "osNotifiedAnomalyIds"
    private static let dailyPrefix = "daily-report-"

    static func notifyNewAnomalies(_ anomalies: [Anomaly], settings: AppSettings) async {
        guard settings.phonePushActive else { return }
        let quiet = settings.isQuietAt()
        let overLimit = settings.limitDailyPush && settings.warningPushBudgetRemaining() == 0
        // Как Android AnomalyScanner: в тихие часы и при лимите — только срочные.
        let allowCritical = settings.pushCritical
        let allowWarning = settings.pushWarning && !quiet && !overLimit

        let center = UNUserNotificationCenter.current()
        let auth = await center.notificationSettings()
        guard auth.authorizationStatus == .authorized || auth.authorizationStatus == .provisional else { return }

        var notified = Set(UserDefaults.standard.stringArray(forKey: notifiedKey) ?? [])
        let wanted = anomalies.filter { a in
            guard a.isNew, !settings.mutedKinds.contains(a.kind) else { return false }
            guard !notified.contains(a.id) else { return false }
            switch a.severity {
            case .critical: return allowCritical
            case .warning: return allowWarning
            case .info: return false
            }
        }
        .sorted { $0.severity.sortRank < $1.severity.sortRank }

        guard !wanted.isEmpty else { return }

        var warningSent = 0
        for a in wanted.prefix(5) {
            let who = VehiclePlate.shortName(from: a.vehicleName)
            let content = UNMutableNotificationContent()
            content.title = "\(a.severity.label) · \(who): \(a.title)"
            content.body = a.description.isEmpty ? a.headline : a.description
            content.sound = .default
            content.categoryIdentifier = anomalyCategory
            content.userInfo = ["kind": anomalyCategory, "anomalyId": a.id]
            content.threadIdentifier = "anomalies"
            let req = UNNotificationRequest(
                identifier: "anom-\(a.id)",
                content: content,
                trigger: nil
            )
            try? await center.add(req)
            notified.insert(a.id)
            if a.severity == .warning { warningSent += 1 }
        }

        if wanted.count > 1 {
            let content = UNMutableNotificationContent()
            content.title = "Выявлено аномалий: \(wanted.count)"
            content.body = wanted.map { VehiclePlate.shortName(from: $0.vehicleName) }.uniqued().joined(separator: ", ")
            content.sound = .default
            content.categoryIdentifier = anomalyCategory
            content.userInfo = ["kind": anomalyCategory]
            content.threadIdentifier = "anomalies"
            let req = UNNotificationRequest(identifier: "anom-summary", content: content, trigger: nil)
            try? await center.add(req)
        }

        for a in wanted { notified.insert(a.id) }
        UserDefaults.standard.set(Array(notified), forKey: notifiedKey)
        settings.recordWarningPushes(warningSent)
    }

    /// Пометить текущие id без пуша — чтобы первый импорт ленты не засыпал экран.
    static func seedNotified(from anomalies: [Anomaly]) {
        var notified = Set(UserDefaults.standard.stringArray(forKey: notifiedKey) ?? [])
        if notified.isEmpty {
            notified.formUnion(anomalies.map(\.id))
            UserDefaults.standard.set(Array(notified), forKey: notifiedKey)
        }
    }

    static func scheduleDailyReport(settings: AppSettings) async {
        let center = UNUserNotificationCenter.current()
        let pending = await center.pendingNotificationRequests()
        for req in pending where req.identifier.hasPrefix(dailyPrefix) {
            center.removePendingNotificationRequests(withIdentifiers: [req.identifier])
        }

        guard settings.phonePushActive else { return }
        guard let slot = parseHourMinute(settings.reportTime) else { return }

        for day in settings.reportDays {
            var comps = DateComponents()
            // UNCalendarNotificationTrigger weekday: 1=вс … 7=сб
            comps.weekday = day == 7 ? 1 : day + 1
            comps.hour = slot.hour
            comps.minute = slot.minute
            let content = UNMutableNotificationContent()
            content.title = "Петрович · утренний доклад"
            content.body = "Откройте приложение, чтобы посмотреть сводку парка"
            content.sound = .default
            content.categoryIdentifier = dailyReportCategory
            content.userInfo = ["kind": dailyReportCategory]
            let trigger = UNCalendarNotificationTrigger(dateMatching: comps, repeats: true)
            let req = UNNotificationRequest(
                identifier: "\(dailyPrefix)\(day)",
                content: content,
                trigger: trigger
            )
            try? await center.add(req)
        }
    }

    static func deliverDailyReportIfDue(anomalies: [Anomaly], settings: AppSettings) async {
        guard settings.shouldDeliverDailyReport() else { return }
        guard settings.phonePushActive else {
            settings.lastReportDate = AppSettings.todayString()
            return
        }

        let pending = DailyBrief.pending(anomalies, muted: settings.mutedKinds)
        let content = UNMutableNotificationContent()
        content.title = "Петрович · \(DailyBrief.verdict(pending: pending))"
        content.body = DailyBrief.body(pending: pending)
        content.sound = .default
        content.categoryIdentifier = dailyReportCategory
        content.userInfo = ["kind": dailyReportCategory]
        let req = UNNotificationRequest(
            identifier: "daily-report-now-\(AppSettings.todayString())",
            content: content,
            trigger: nil
        )
        try? await UNUserNotificationCenter.current().add(req)
        settings.lastReportDate = AppSettings.todayString()
    }

    private static func parseHourMinute(_ text: String) -> (hour: Int, minute: Int)? {
        let parts = text.split(separator: ":")
        guard parts.count >= 2, let h = Int(parts[0]), let m = Int(parts[1]) else { return nil }
        return (h, m)
    }
}

private extension Array where Element: Hashable {
    func uniqued() -> [Element] {
        var seen = Set<Element>()
        return filter { seen.insert($0).inserted }
    }
}
