import Foundation
import Combine

@MainActor
final class AppSettings: ObservableObject {
    @Published var onboarded: Bool {
        didSet { defaults.set(onboarded, forKey: Keys.onboarded) }
    }
    @Published var demoMode: Bool {
        didSet { defaults.set(demoMode, forKey: Keys.demoMode) }
    }
    @Published var userName: String {
        didSet {
            defaults.set(userName, forKey: Keys.userName)
            if !userName.isEmpty, let pwd = password, !pwd.isEmpty {
                KeychainStore.setPassword(pwd, account: userName)
            }
        }
    }
    @Published var password: String? {
        didSet {
            guard let password, !userName.isEmpty else { return }
            KeychainStore.setPassword(password, account: userName)
        }
    }
    @Published var schemaId: String {
        didSet { defaults.set(schemaId, forKey: Keys.schemaId) }
    }
    @Published var schemaName: String {
        didSet { defaults.set(schemaName, forKey: Keys.schemaName) }
    }
    @Published var sessionToken: String {
        didSet { defaults.set(sessionToken, forKey: Keys.sessionToken) }
    }
    @Published var serverURL: String {
        didSet { defaults.set(serverURL, forKey: Keys.serverURL) }
    }
    @Published var themeMode: ThemeMode {
        didSet { defaults.set(themeMode.rawValue, forKey: Keys.themeMode) }
    }
    @Published var reportTime: String {
        didSet { defaults.set(reportTime, forKey: Keys.reportTime) }
    }
    @Published var appPushEnabled: Bool {
        didSet { defaults.set(appPushEnabled, forKey: Keys.appPushEnabled) }
    }
    @Published var telegramLinked: Bool {
        didSet { defaults.set(telegramLinked, forKey: Keys.telegramLinked) }
    }
    @Published var mutedKinds: Set<String> {
        didSet { defaults.set(Array(mutedKinds), forKey: Keys.mutedKinds) }
    }
    /// Общая сводка по всем схемам логина (дом/доклад/Telegram).
    @Published var combineSchemas: Bool {
        didSet { defaults.set(combineSchemas, forKey: Keys.combineSchemas) }
    }
    @Published var apnsDeviceToken: String {
        didSet { defaults.set(apnsDeviceToken, forKey: Keys.apnsDeviceToken) }
    }
    /// Стабильный id устройства для Telegram pair/link (как Android `deviceId`).
    @Published var deviceId: String {
        didSet { defaults.set(deviceId, forKey: Keys.deviceId) }
    }
    /// Если API Антифрод на стенде недоступен — считать пороговыми правилами (`fallbackRules` в scan).
    @Published var anomalyFallbackRules: Bool {
        didSet { defaults.set(anomalyFallbackRules, forKey: Keys.anomalyFallbackRules) }
    }
    /// Источник ленты со стенда: api | api_cache | rules | unavailable (как Android FeedSource).
    @Published var anomalyFeedSource: String {
        didSet { defaults.set(anomalyFeedSource, forKey: Keys.anomalyFeedSource) }
    }
    @Published var anomalyApiUpdatedAt: Int64 {
        didSet { defaults.set(anomalyApiUpdatedAt, forKey: Keys.anomalyApiUpdatedAt) }
    }
    @Published var quietHoursEnabled: Bool {
        didSet { defaults.set(quietHoursEnabled, forKey: Keys.quietHoursEnabled) }
    }
    @Published var quietHoursStart: String {
        didSet { defaults.set(quietHoursStart, forKey: Keys.quietHoursStart) }
    }
    @Published var quietHoursEnd: String {
        didSet { defaults.set(quietHoursEnd, forKey: Keys.quietHoursEnd) }
    }
    @Published var contacts: [StaffContact] {
        didSet {
            if let data = try? JSONEncoder().encode(contacts) {
                defaults.set(data, forKey: Keys.contacts)
            }
        }
    }
    @Published var emailsFromChat: Bool {
        didSet { defaults.set(emailsFromChat, forKey: Keys.emailsFromChat) }
    }
    /// Дни доклада: ISO weekday 1=пн … 7=вс (как Android DayOfWeek).
    @Published var reportDays: Set<Int> {
        didSet { defaults.set(Array(reportDays).sorted(), forKey: Keys.reportDays) }
    }
    /// Фоновая проверка парка на стенде (как Android `backgroundChecks`).
    @Published var backgroundChecks: Bool {
        didSet { defaults.set(backgroundChecks, forKey: Keys.backgroundChecks) }
    }
    /// Разрешить стенду хранить пароль AutoGRAPH для самостоятельного входа.
    @Published var standPasswordConsent: Bool {
        didSet { defaults.set(standPasswordConsent, forKey: Keys.standPasswordConsent) }
    }
    @Published var standAccessGranted: Bool {
        didSet { defaults.set(standAccessGranted, forKey: Keys.standAccessGranted) }
    }
    @Published var standScanIntervalMinutes: Double {
        didSet { defaults.set(standScanIntervalMinutes, forKey: Keys.standScanIntervalMinutes) }
    }
    /// SHA-256 пароля, который стенд отверг (422/403) — не повторять grant с паролем.
    @Published var standPasswordRejected: String {
        didSet { defaults.set(standPasswordRejected, forKey: Keys.standPasswordRejected) }
    }
    /// Когда устройство последний раз делало фоновый poll (epoch ms).
    @Published var lastBackgroundPollAt: Int64 {
        didSet { defaults.set(lastBackgroundPollAt, forKey: Keys.lastBackgroundPollAt) }
    }
    /// Порядок виджетов на главной: ключи `HomeWidgetKind` через запятую.
    @Published var homeWidgetLayout: String {
        didSet { defaults.set(homeWidgetLayout, forKey: Keys.homeWidgetLayout) }
    }
    /// Последняя проверка ленты на стенде (epoch millis), как Android `lastScanAt`.
    @Published var lastScanAt: Int64 {
        didSet { defaults.set(lastScanAt, forKey: Keys.lastScanAt) }
    }
    /// Автоозвучка доклада при открытии (как Android `voiceReportEnabled`).
    @Published var voiceReportEnabled: Bool {
        didSet { defaults.set(voiceReportEnabled, forKey: Keys.voiceReportEnabled) }
    }
    /// История чата на стенде при привязанной личности (как Android `serverChatHistory`).
    @Published var serverChatHistory: Bool {
        didSet { defaults.set(serverChatHistory, forKey: Keys.serverChatHistory) }
    }
    /// Дата последнего утреннего доклада `yyyy-MM-dd` (как Android `lastReportDate`).
    @Published var lastReportDate: String {
        didSet { defaults.set(lastReportDate, forKey: Keys.lastReportDate) }
    }
    @Published var pushCritical: Bool {
        didSet { defaults.set(pushCritical, forKey: Keys.pushCritical) }
    }
    @Published var pushWarning: Bool {
        didSet { defaults.set(pushWarning, forKey: Keys.pushWarning) }
    }
    /// Не больше 3 warning-пушей в день (срочные без лимита) — как Android `limitDailyPush`.
    @Published var limitDailyPush: Bool {
        didSet { defaults.set(limitDailyPush, forKey: Keys.limitDailyPush) }
    }
    @Published var pushCountDate: String {
        didSet { defaults.set(pushCountDate, forKey: Keys.pushCountDate) }
    }
    @Published var pushCountToday: Int {
        didSet { defaults.set(pushCountToday, forKey: Keys.pushCountToday) }
    }
    /// Отметка уведомлений: max `detectedAt`, о котором уже решали пушить (как Android `anomaly-notify-mark`).
    /// `nil` — ещё не было первого обновления ленты (только точка отсчёта, без пушей).
    @Published var anomalyNotifyMarkMs: Int64? {
        didSet {
            if let anomalyNotifyMarkMs {
                defaults.set(anomalyNotifyMarkMs, forKey: Keys.anomalyNotifyMarkMs)
            } else {
                defaults.removeObject(forKey: Keys.anomalyNotifyMarkMs)
            }
        }
    }

    private let defaults = UserDefaults.standard

    private enum Keys {
        static let onboarded = "onboarded"
        static let demoMode = "demoMode"
        static let userName = "userName"
        static let schemaId = "schemaId"
        static let schemaName = "schemaName"
        static let sessionToken = "sessionToken"
        static let serverURL = "serverURL"
        static let themeMode = "themeMode"
        static let reportTime = "reportTime"
        static let appPushEnabled = "appPushEnabled"
        static let telegramLinked = "telegramLinked"
        static let mutedKinds = "mutedKinds"
        static let combineSchemas = "combineSchemas"
        static let apnsDeviceToken = "apnsDeviceToken"
        static let deviceId = "deviceId"
        static let anomalyFallbackRules = "anomalyFallbackRules"
        static let anomalyFeedSource = "anomalyFeedSource"
        static let anomalyApiUpdatedAt = "anomalyApiUpdatedAt"
        static let quietHoursEnabled = "quietHoursEnabled"
        static let quietHoursStart = "quietHoursStart"
        static let quietHoursEnd = "quietHoursEnd"
        static let contacts = "contacts"
        static let emailsFromChat = "emailsFromChat"
        static let reportDays = "reportDays"
        static let backgroundChecks = "backgroundChecks"
        static let standPasswordConsent = "standPasswordConsent"
        static let standAccessGranted = "standAccessGranted"
        static let standScanIntervalMinutes = "standScanIntervalMinutes"
        static let standPasswordRejected = "standPasswordRejected"
        static let lastBackgroundPollAt = "lastBackgroundPollAt"
        static let homeWidgetLayout = "homeWidgetLayout"
        static let lastScanAt = "lastScanAt"
        static let voiceReportEnabled = "voiceReportEnabled"
        static let serverChatHistory = "serverChatHistory"
        static let lastReportDate = "lastReportDate"
        static let pushCritical = "pushCritical"
        static let pushWarning = "pushWarning"
        static let limitDailyPush = "limitDailyPush"
        static let pushCountDate = "pushCountDate"
        static let pushCountToday = "pushCountToday"
        static let anomalyNotifyMarkMs = "anomalyNotifyMarkMs"
    }

    /// Push с приложения: пока нет Telegram — всегда; иначе по флагу.
    var phonePushActive: Bool {
        telegramLinked ? appPushEnabled : true
    }

    var chatHistoryOnServer: Bool {
        serverChatHistory && !demoMode
    }

    static let defaultReportDays: Set<Int> = [1, 2, 3, 4, 5]
    /// Как Android `DefaultLayout`: fuel, overconsumers, idle, refuels, offline.
    static let defaultHomeWidgetLayout = "fuel,overconsumers,idle,refuels,offline"
    /// Прежний дефолт без «Заправок» — подменяем на актуальный (Android `LegacyDefaultLayout`).
    private static let legacyHomeWidgetLayout = "fuel,overconsumers,idle,offline"
    /// Старый iOS-дефолт до выравнивания с Android.
    private static let legacyIosHomeWidgetLayout = "fuel,idle,mileage,refuels,standing,alarms"

    var backgroundOnServer: Bool {
        !serverURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && backgroundChecks && !demoMode
    }

    var homeWidgets: [HomeWidgetKind] {
        let keys = homeWidgetLayout.split(separator: ",").map(String.init)
        let parsed = keys.compactMap { HomeWidgetKind(rawValue: $0) }
        return parsed.isEmpty
            ? Self.defaultHomeWidgetLayout.split(separator: ",").compactMap { HomeWidgetKind(rawValue: String($0)) }
            : parsed
    }

    func isHomeWidgetVisible(_ kind: HomeWidgetKind) -> Bool {
        homeWidgets.contains(kind)
    }

    func setHomeWidgetVisible(_ kind: HomeWidgetKind, enabled: Bool) {
        var list = homeWidgets
        if enabled {
            if !list.contains(kind) { list.append(kind) }
        } else {
            list.removeAll { $0 == kind }
            if list.isEmpty { list = [.alarms] }
        }
        homeWidgetLayout = list.map(\.rawValue).joined(separator: ",")
    }

    init() {
        onboarded = defaults.bool(forKey: Keys.onboarded)
        demoMode = defaults.bool(forKey: Keys.demoMode)
        let savedUserName = defaults.string(forKey: Keys.userName) ?? ""
        userName = savedUserName
        password = savedUserName.isEmpty ? nil : KeychainStore.password(account: savedUserName)
        schemaId = defaults.string(forKey: Keys.schemaId) ?? ""
        schemaName = defaults.string(forKey: Keys.schemaName) ?? ""
        sessionToken = defaults.string(forKey: Keys.sessionToken) ?? ""
        serverURL = defaults.string(forKey: Keys.serverURL) ?? AppConfig.standURL.absoluteString
        themeMode = ThemeMode(rawValue: defaults.string(forKey: Keys.themeMode) ?? "") ?? .system
        reportTime = defaults.string(forKey: Keys.reportTime) ?? "08:00"
        appPushEnabled = defaults.object(forKey: Keys.appPushEnabled) as? Bool ?? true
        telegramLinked = defaults.bool(forKey: Keys.telegramLinked)
        mutedKinds = Set(defaults.stringArray(forKey: Keys.mutedKinds) ?? [])
        combineSchemas = defaults.object(forKey: Keys.combineSchemas) as? Bool ?? false
        apnsDeviceToken = defaults.string(forKey: Keys.apnsDeviceToken) ?? ""
        if let existing = defaults.string(forKey: Keys.deviceId), !existing.isEmpty {
            deviceId = existing
        } else {
            let id = UUID().uuidString
            deviceId = id
            defaults.set(id, forKey: Keys.deviceId)
        }
        anomalyFallbackRules = defaults.object(forKey: Keys.anomalyFallbackRules) as? Bool ?? false
        anomalyFeedSource = defaults.string(forKey: Keys.anomalyFeedSource) ?? ""
        anomalyApiUpdatedAt = Int64(defaults.object(forKey: Keys.anomalyApiUpdatedAt) as? Int ?? 0)
        quietHoursEnabled = defaults.bool(forKey: Keys.quietHoursEnabled)
        quietHoursStart = defaults.string(forKey: Keys.quietHoursStart) ?? "22:00"
        quietHoursEnd = defaults.string(forKey: Keys.quietHoursEnd) ?? "07:00"
        if let data = defaults.data(forKey: Keys.contacts),
           let list = try? JSONDecoder().decode([StaffContact].self, from: data) {
            contacts = list
        } else {
            contacts = []
        }
        emailsFromChat = defaults.object(forKey: Keys.emailsFromChat) as? Bool ?? false
        if let days = defaults.array(forKey: Keys.reportDays) as? [Int], !days.isEmpty {
            reportDays = Set(days)
        } else {
            reportDays = Self.defaultReportDays
        }
        backgroundChecks = defaults.object(forKey: Keys.backgroundChecks) as? Bool ?? true
        standPasswordConsent = defaults.bool(forKey: Keys.standPasswordConsent)
        standAccessGranted = defaults.bool(forKey: Keys.standAccessGranted)
        standScanIntervalMinutes = defaults.object(forKey: Keys.standScanIntervalMinutes) as? Double ?? 15
        standPasswordRejected = defaults.string(forKey: Keys.standPasswordRejected) ?? ""
        lastBackgroundPollAt = Int64(defaults.object(forKey: Keys.lastBackgroundPollAt) as? Int ?? 0)
        let rawLayout = defaults.string(forKey: Keys.homeWidgetLayout) ?? ""
        if rawLayout.isEmpty
            || rawLayout == Self.legacyHomeWidgetLayout
            || rawLayout == Self.legacyIosHomeWidgetLayout {
            homeWidgetLayout = Self.defaultHomeWidgetLayout
        } else {
            homeWidgetLayout = rawLayout
        }
        lastScanAt = Int64(defaults.object(forKey: Keys.lastScanAt) as? Int ?? 0)
        voiceReportEnabled = defaults.object(forKey: Keys.voiceReportEnabled) as? Bool ?? true
        serverChatHistory = defaults.object(forKey: Keys.serverChatHistory) as? Bool ?? true
        lastReportDate = defaults.string(forKey: Keys.lastReportDate) ?? ""
        pushCritical = defaults.object(forKey: Keys.pushCritical) as? Bool ?? true
        pushWarning = defaults.object(forKey: Keys.pushWarning) as? Bool ?? true
        limitDailyPush = defaults.object(forKey: Keys.limitDailyPush) as? Bool ?? true
        pushCountDate = defaults.string(forKey: Keys.pushCountDate) ?? ""
        pushCountToday = defaults.object(forKey: Keys.pushCountToday) as? Int ?? 0
        if let num = defaults.object(forKey: Keys.anomalyNotifyMarkMs) as? NSNumber {
            anomalyNotifyMarkMs = num.int64Value
        } else {
            anomalyNotifyMarkMs = nil
        }
    }

    func warningPushBudgetRemaining(now: Date = Date()) -> Int {
        let today = Self.todayString(now)
        if pushCountDate != today { return 3 }
        return max(0, 3 - pushCountToday)
    }

    func recordWarningPushes(_ count: Int, now: Date = Date()) {
        guard count > 0 else { return }
        let today = Self.todayString(now)
        if pushCountDate != today {
            pushCountDate = today
            pushCountToday = count
        } else {
            pushCountToday += count
        }
    }

    /// Тихие часы сейчас — как Android `isQuietAt`.
    func isQuietAt(_ date: Date = Date()) -> Bool {
        guard quietHoursEnabled else { return false }
        guard let start = Self.parseClock(quietHoursStart), let end = Self.parseClock(quietHoursEnd) else { return false }
        let cal = Calendar.current
        let now = cal.dateComponents([.hour, .minute], from: date)
        let mins = (now.hour ?? 0) * 60 + (now.minute ?? 0)
        if start == end { return false }
        if start < end { return mins >= start && mins < end }
        return mins >= start || mins < end
    }

    /// Окно утреннего доклада (reportTime … +lateHours) и не тихие часы — как Android `isDailyReportDueAt`.
    func isDailyReportDueAt(_ date: Date = Date(), lateHours: Int = 3) -> Bool {
        guard let slot = Self.parseClock(reportTime) else { return false }
        let cal = Calendar.current
        let now = cal.dateComponents([.hour, .minute], from: date)
        let mins = (now.hour ?? 0) * 60 + (now.minute ?? 0)
        let deadline = (slot + lateHours * 60) % (24 * 60)
        let inWindow: Bool
        if deadline > slot {
            inWindow = mins >= slot && mins < deadline
        } else {
            inWindow = mins >= slot || mins < deadline
        }
        return inWindow && !isQuietAt(date)
    }

    /// Можно ли сейчас отправить плановый доклад (день недели + окно + ещё не отправляли сегодня).
    func shouldDeliverDailyReport(now: Date = Date()) -> Bool {
        let iso = Calendar.current.component(.weekday, from: now)
        // Calendar: 1=вс … 7=сб → ISO 1=пн … 7=вс
        let isoWeekday = iso == 1 ? 7 : iso - 1
        guard reportDays.contains(isoWeekday) else { return false }
        guard isDailyReportDueAt(now) else { return false }
        return lastReportDate != Self.todayString(now)
    }

    static func todayString(_ date: Date = Date()) -> String {
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.timeZone = .current
        df.dateFormat = "yyyy-MM-dd"
        return df.string(from: date)
    }

    private static func parseClock(_ text: String) -> Int? {
        let parts = text.split(separator: ":")
        guard parts.count >= 2, let h = Int(parts[0]), let m = Int(parts[1]) else { return nil }
        return h * 60 + m
    }

    func toggleReportDay(_ isoWeekday: Int) {
        if reportDays.contains(isoWeekday) {
            if reportDays.count > 1 { reportDays.remove(isoWeekday) }
        } else {
            reportDays.insert(isoWeekday)
        }
    }

    func isKindEnabled(_ kind: String) -> Bool {
        !mutedKinds.contains(kind)
    }

    func setKindEnabled(_ kind: String, enabled: Bool) {
        if enabled {
            mutedKinds.remove(kind)
        } else {
            mutedKinds.insert(kind)
        }
    }

    var standCredentials: StandCredentials {
        StandCredentials(token: sessionToken, schemaId: schemaId, userName: userName)
    }

    func completeOnboarding(demo: Bool) {
        demoMode = demo
        onboarded = true
    }

    func signOut() {
        if !userName.isEmpty { KeychainStore.deletePassword(account: userName) }
        userName = ""
        password = nil
        schemaId = ""
        schemaName = ""
        sessionToken = ""
        demoMode = false
        onboarded = false
    }
}
