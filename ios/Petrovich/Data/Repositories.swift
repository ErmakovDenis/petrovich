import Foundation
import Combine
import CryptoKit

@MainActor
final class FleetRepository: ObservableObject {
    @Published private(set) var vehicles: [Vehicle] = []
    @Published private(set) var anomalies: [Anomaly] = []
    @Published private(set) var widgetItems: [DailyVehicleStats] = []
    @Published private(set) var fleetActivity = FleetActivitySummary(inPark: 0, onLine: 0, standing: 0, offline: 0, problems: 0, known: false)
    /// Живые статусы из телеметрии за сегодня — как Android `FleetCache`.
    @Published private(set) var liveStatsById: [String: VehicleLiveStats] = [:]
    @Published private(set) var fleetSnapshotLoading = false
    @Published private(set) var backgroundStatus: BackgroundAccessStatus?
    @Published private(set) var backgroundError: String?
    @Published private(set) var lastImportReport: ImportReport?
    @Published var lastError: String?

    private let settings: AppSettings
    private let autoGraph = AutoGraphClient()
    private var stand: StandClient
    private weak var identity: AssistantIdentityStore?
    /// Итог разбора стенд не хранит — оставляем на устройстве (как Android AnomalyStore).
    private var localOutcomes: [String: (detail: String, actions: [String])] = [:]
    /// Кэш суточных статов по пресету периода — как Android `WidgetPeriodCache` (~5 мин).
    private var widgetPeriodCache: [WidgetPeriod: (items: [DailyVehicleStats], at: Date)] = [:]
    private let widgetCacheTTL: TimeInterval = 5 * 60
    private var fleetSnapshotAt: Date?
    private let fleetSnapshotTTL: TimeInterval = 5 * 60

    init(settings: AppSettings) {
        self.settings = settings
        let url = URL(string: settings.serverURL) ?? AppConfig.standURL
        self.stand = StandClient(baseURL: url, credentials: settings.standCredentials)
        if !settings.demoMode {
            anomalies = AnomalyDiskStore.load()
        }
        if let data = UserDefaults.standard.data(forKey: "anomalyImportReport"),
           let report = try? JSONDecoder().decode(ImportReport.self, from: data) {
            lastImportReport = report
        }
        Task { await self.wireRefresh() }
    }

    func attach(identity: AssistantIdentityStore) {
        self.identity = identity
    }

    private func persistAnomalies() {
        guard !settings.demoMode else { return }
        AnomalyDiskStore.save(anomalies)
    }

    func refreshSessionBindings() {
        let url = URL(string: settings.serverURL) ?? AppConfig.standURL
        let creds = settings.standCredentials
        Task {
            await stand.update(baseURL: url, credentials: creds)
            await wireRefresh()
        }
    }

    private func wireRefresh() async {
        await stand.setRefresh { [weak self] in
            guard let self else { throw AutoGraphError.emptySession }
            return try await self.reloginCredentials()
        }
    }

    func loadVehicles() async {
        lastError = nil
        if settings.demoMode {
            vehicles = Self.demoVehicles
            refreshFleetActivity()
            return
        }
        do {
            try await ensureSession()
            do {
                // Android: List<Vehicle> напрямую с GET v1/vehicles
                vehicles = try await stand.get("v1/vehicles", as: [Vehicle].self)
                if !vehicles.isEmpty {
                    refreshFleetActivity()
                    return
                }
            } catch {
                // fallback AutoGRAPH EnumDevices
            }
            let list = try await autoGraph.devices(sessionToken: settings.sessionToken, schemaId: settings.schemaId)
            vehicles = list
            refreshFleetActivity()
        } catch {
            lastError = error.localizedDescription
            vehicles = []
            refreshFleetActivity()
        }
    }

    func loadAnomalies(limit: Int = 200) async {
        lastError = nil
        if settings.demoMode {
            anomalies = Self.demoAnomalies
            refreshFleetActivity()
            return
        }
        // Как Android AnomalySync.refresh: сначала перенос локальной истории, потом список.
        _ = await importLocalAnomalyHistory(reloadAfter: false)
        do {
            try await ensureSession()
            let query = [
                "utcOffsetMinutes": "\(AppConfig.utcOffsetMinutes)",
                "limit": "\(limit)",
            ]
            let resp: AnomalyListResponse = try await stand.get(
                "v1/anomalies",
                query: query,
                as: AnomalyListResponse.self
            )
            var incoming = resp.items.map(mergeOutcome)
            // Общая сводка: ленты остальных схем с префиксом имени схемы (как Android AnomalySync).
            if settings.combineSchemas {
                let names = await schemaNamesForCombine()
                var merged: [String: Anomaly] = [:]
                for a in incoming { merged[a.id] = a }
                for (sid, sname) in names where sid != settings.schemaId {
                    guard let extra: AnomalyListResponse = try? await stand.get(
                        "v1/anomalies",
                        query: query,
                        as: AnomalyListResponse.self,
                        schemaId: sid
                    ) else { continue }
                    for raw in extra.items {
                        var a = mergeOutcome(raw)
                        if merged[a.id] == nil {
                            a.vehicleName = "\(sname) · \(a.vehicleName)"
                            merged[a.id] = a
                        }
                    }
                }
                if names.count > 1 {
                    let active = names[settings.schemaId]
                        ?? (settings.schemaName.isEmpty ? nil : settings.schemaName)
                    if let active, !active.isEmpty {
                        for (id, a) in merged where !a.vehicleName.contains(" · ") {
                            var labeled = a
                            labeled.vehicleName = "\(active) · \(a.vehicleName)"
                            merged[id] = labeled
                        }
                    }
                }
                incoming = merged.values.sorted { AnomalyOrder.compare($0, $1) }
            }
            let incomingIds = Set(incoming.map(\.id))
            // Локальные (!isStandId) сохраняем, пока не перенесены импортом — как Android AnomalySync.
            let localKeep = anomalies.filter { !$0.isStandId && !incomingIds.contains($0.id) }
            anomalies = incoming + localKeep
            persistAnomalies()
            if let source = resp.feedSource {
                settings.anomalyFeedSource = source
            }
            if let apiAt = resp.apiUpdatedAt {
                settings.anomalyApiUpdatedAt = apiAt
            }
            if let scanAt = resp.lastScanAt {
                settings.lastScanAt = scanAt
            }
            refreshFleetActivity()
        } catch {
            lastError = error.localizedDescription
            // Без сети — оставляем дисковый/памятный кэш (не обнуляем).
            if anomalies.isEmpty {
                anomalies = AnomalyDiskStore.load()
            }
            refreshFleetActivity()
        }
    }

    /// Имена схем логина для общей сводки: id → name.
    private func schemaNamesForCombine() async -> [String: String] {
        guard !settings.sessionToken.isEmpty else { return [:] }
        do {
            let list = try await autoGraph.schemas(sessionToken: settings.sessionToken)
            return Dictionary(uniqueKeysWithValues: list.map { ($0.id, $0.name.isEmpty ? $0.id : $0.name) })
        } catch {
            return [:]
        }
    }

    /// Проверка с сохранением на стенде (`POST /v1/anomalies/scan`), с учётом fallbackRules.
    struct ScanOutcome {
        var checkedVehicles: Int
        var newCount: Int
        var feedHint: String?
        var error: String?
    }

    @discardableResult
    func scanAnomalies(vehicleIds: [String]? = nil) async -> ScanOutcome {
        lastError = nil
        if settings.demoMode {
            let before = Set(anomalies.filter(\.isNew).map(\.id))
            anomalies = Self.demoAnomalies
            let after = Set(anomalies.filter(\.isNew).map(\.id))
            return ScanOutcome(
                checkedVehicles: vehicles.count,
                newCount: after.subtracting(before).count,
                feedHint: "демо",
                error: nil
            )
        }
        do {
            try await ensureSession()
            let ids = vehicleIds ?? vehicles.map(\.id)
            guard !ids.isEmpty else {
                lastError = "Нет машин для проверки"
                return ScanOutcome(checkedVehicles: 0, newCount: 0, feedHint: nil, error: lastError)
            }
            let before = Set(anomalies.filter(\.isNew).map(\.id))
            let to = Date()
            let from = Calendar.current.date(byAdding: .day, value: -1, to: to) ?? to
            let df = DateFormatter()
            df.locale = Locale(identifier: "en_US_POSIX")
            df.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
            df.timeZone = .current
            let body = AnomalyScanRequest(
                vehicleIds: ids,
                from: df.string(from: from),
                to: df.string(from: to),
                utcOffsetMinutes: AppConfig.utcOffsetMinutes,
                fallbackRules: settings.anomalyFallbackRules
            )
            struct ScanResponse: Decodable {
                var feedSource: String?
                var apiUpdatedAt: Int64?
                var lastScanAt: Int64?
            }
            let resp: ScanResponse = try await stand.postJSON(
                "v1/anomalies/scan",
                body: body,
                as: ScanResponse.self,
                readTimeoutSeconds: StandClient.longTimeoutSeconds
            )
            if let source = resp.feedSource {
                settings.anomalyFeedSource = source
            }
            if let apiAt = resp.apiUpdatedAt {
                settings.anomalyApiUpdatedAt = apiAt
            }
            if let scanAt = resp.lastScanAt {
                settings.lastScanAt = scanAt
            } else {
                settings.lastScanAt = Int64(Date().timeIntervalSince1970 * 1000)
            }
            await loadAnomalies()
            invalidateWidgetPeriodCache()
            let after = Set(anomalies.filter(\.isNew).map(\.id))
            let hint: String? = {
                switch resp.feedSource?.lowercased() {
                case "api": return "лента API"
                case "rules", "fallback": return "правила на стенде"
                default: return resp.feedSource
                }
            }()
            return ScanOutcome(
                checkedVehicles: ids.count,
                newCount: after.subtracting(before).count,
                feedHint: hint,
                error: nil
            )
        } catch {
            lastError = error.localizedDescription
            // Стенд недоступен — локальные пороговые правила (как Android LocalVehicleChecker).
            return await scanAnomaliesLocally(
                vehicleIds: vehicleIds ?? vehicles.map(\.id),
                lookbackHours: 24,
                standError: lastError
            )
        }
    }

    /// Новые локальные аномалии (id без `Z`) — как Android `AnomalyStore.addAll`.
    @discardableResult
    func addLocalAnomalies(_ found: [Anomaly]) -> [Anomaly] {
        let existing = Set(anomalies.map(\.id))
        let fresh = found.filter { !existing.contains($0.id) }
        guard !fresh.isEmpty else { return [] }
        anomalies = (fresh + anomalies)
        if anomalies.count > 500 {
            anomalies = Array(anomalies.prefix(500))
        }
        persistAnomalies()
        refreshFleetActivity()
        return fresh
    }

    /// Проверка на устройстве: телеметрия → `BaselineAnomalyDetector`.
    func scanAnomaliesLocally(
        vehicleIds: [String]? = nil,
        lookbackHours: Int = 24,
        standError: String? = nil
    ) async -> ScanOutcome {
        if vehicles.isEmpty {
            await loadVehicles()
        }
        let ids = vehicleIds ?? vehicles.map(\.id)
        let list = vehicles.filter { ids.contains($0.id) }
        guard !list.isEmpty else {
            return ScanOutcome(checkedVehicles: 0, newCount: 0, feedHint: nil, error: "Нет машин для проверки")
        }
        let to = Date()
        let from = Calendar.current.date(byAdding: .hour, value: -lookbackHours, to: to) ?? to
        var found: [Anomaly] = []
        var errors: [String] = []
        let chunk = 2
        var i = 0
        while i < list.count {
            let slice = Array(list[i..<min(i + chunk, list.count)])
            await withTaskGroup(of: (String, [Anomaly], String?).self) { group in
                for v in slice {
                    group.addTask { @MainActor in
                        do {
                            let tel = try await self.loadTelemetry(vehicle: v, from: from, to: to)
                            return (v.id, BaselineAnomalyDetector.detect(tel), nil)
                        } catch {
                            return (v.id, [], error.localizedDescription)
                        }
                    }
                }
                for await (_, anomalies, err) in group {
                    found.append(contentsOf: anomalies)
                    if let err { errors.append(err) }
                }
            }
            i += chunk
        }
        let fresh = addLocalAnomalies(found)
        settings.lastScanAt = Int64(Date().timeIntervalSince1970 * 1000)
        settings.anomalyFeedSource = "rules"
        var hint = "правила на устройстве"
        if let standError {
            hint += " (стенд: \(standError))"
        }
        let error: String? = {
            if errors.count >= list.count { return errors.first }
            if !errors.isEmpty { return "Часть машин: \(errors.first!)" }
            return nil
        }()
        lastError = error
        return ScanOutcome(
            checkedVehicles: list.count - errors.count,
            newCount: fresh.count,
            feedHint: hint,
            error: error
        )
    }

    func loadTelemetry(vehicle: Vehicle, period: TelemetryPeriod) async throws -> VehicleTelemetry {
        let to = Date()
        let from = Calendar.current.date(byAdding: .hour, value: -period.hours, to: to) ?? to
        return try await loadTelemetry(vehicle: vehicle, from: from, to: to)
    }

    func loadTelemetry(vehicle: Vehicle, from: Date, to: Date) async throws -> VehicleTelemetry {
        if settings.demoMode {
            return Self.demoTelemetry(vehicle: vehicle, from: from, to: to)
        }
        try await ensureSession()
        return try await stand.get(
            "v1/telemetry",
            query: [
                "vehicleId": vehicle.id,
                "from": VehicleTelemetry.formatLocal(from),
                "to": VehicleTelemetry.formatLocal(to),
                "utcOffsetMinutes": "\(AppConfig.utcOffsetMinutes)",
            ],
            as: VehicleTelemetry.self,
            readTimeoutSeconds: StandClient.longTimeoutSeconds
        )
    }

    private static func demoTelemetry(vehicle: Vehicle, from: Date, to: Date) -> VehicleTelemetry {
        let step: TimeInterval = 5 * 60
        var times: [Date] = []
        var t = from
        while t <= to {
            times.append(t)
            t = t.addingTimeInterval(step)
        }
        if times.isEmpty { times = [from, to] }
        func series(_ base: Double, amp: Double) -> [Double?] {
            times.enumerated().map { i, _ in base + amp * sin(Double(i) / 8) }
        }
        let fuel = ParameterColumn(
            parameter: ParameterInfo(name: "FuelLevel", caption: "Уровень топлива", unit: "л", category: .fuel),
            values: series(220, amp: 18)
        )
        let drain = ParameterColumn(
            parameter: ParameterInfo(name: "FuelDrain", caption: "Слив", unit: "л", category: .fuel),
            values: times.indices.map { $0 == times.count / 2 ? 12.0 : 0 }
        )
        let voltage = ParameterColumn(
            parameter: ParameterInfo(name: "Voltage", caption: "Напряжение", unit: "В", category: .power),
            values: series(27.4, amp: 0.6)
        )
        let speed = ParameterColumn(
            parameter: ParameterInfo(name: "Speed", caption: "Скорость", unit: "км/ч", category: .motion),
            values: series(42, amp: 25)
        )
        let rpm = ParameterColumn(
            parameter: ParameterInfo(name: "RPM", caption: "Обороты", unit: "об/мин", category: .engine),
            values: series(1400, amp: 400)
        )
        return VehicleTelemetry(
            vehicle: vehicle,
            from: from,
            to: to,
            tables: [
                .fuel: CategoryTable(category: .fuel, timestamps: times, columns: [fuel, drain]),
                .power: CategoryTable(category: .power, timestamps: times, columns: [voltage]),
                .engine: CategoryTable(category: .engine, timestamps: times, columns: [rpm]),
                .motion: CategoryTable(category: .motion, timestamps: times, columns: [speed]),
            ]
        )
    }

    func loadWidgetStats(period: WidgetPeriod, from customFrom: Date? = nil, to customTo: Date? = nil) async {
        lastError = nil
        if settings.demoMode {
            widgetItems = Self.demoWidgetItems
            return
        }
        // Пресеты без сдвига: отдаём свежий кэш, если есть.
        let useCache = customFrom == nil && period != .custom
        if useCache, let cached = widgetPeriodCache[period],
           Date().timeIntervalSince(cached.at) < widgetCacheTTL {
            widgetItems = cached.items
            refreshFleetActivity()
            return
        }
        do {
            try await ensureSession()
            let rangeTo = customTo ?? Date()
            let rangeFrom: Date
            if let customFrom {
                // Текущее окно + такое же до него — для % к прошлому периоду.
                let from = Calendar.current.startOfDay(for: customFrom)
                let to = Calendar.current.startOfDay(for: rangeTo)
                let dayCount = max(1, (Calendar.current.dateComponents([.day], from: from, to: to).day ?? 0) + 1)
                rangeFrom = Calendar.current.date(byAdding: .day, value: -dayCount, to: from) ?? from
            } else {
                let days = period.bucketDays * 2
                let day = Calendar.current.startOfDay(for: rangeTo)
                rangeFrom = Calendar.current.date(byAdding: .day, value: -(days - 1), to: day) ?? day
            }
            let raw = try await loadWidgetStatsChunked(from: rangeFrom, to: rangeTo)
            let items = VehicleLiveStatsMath.enrichWidgetVehicles(
                VehicleLiveStatsMath.sanitizeWidgetItems(raw),
                vehicles: vehicles
            )
            widgetItems = items
            if useCache {
                widgetPeriodCache[period] = (items, Date())
            }
            refreshFleetActivity()
        } catch {
            lastError = error.localizedDescription
            widgetItems = []
            refreshFleetActivity()
        }
    }

    /// Суммы по машине из widget_daily_stats — как Android `loadVehiclePeriodTotals`.
    /// Для окон < 36 ч возвращает nil (сутки на стенде часто ещё пустые).
    func loadVehiclePeriodTotals(vehicleId: String, from: Date, to: Date) -> VehiclePeriodTotals? {
        let spanHours = to.timeIntervalSince(from) / 3600
        guard spanHours >= 36 else { return nil }
        let cal = Calendar.current
        let fromDay = cal.startOfDay(for: from)
        let toDay = cal.startOfDay(for: to)
        let dayCount = max(1, (cal.dateComponents([.day], from: fromDay, to: toDay).day ?? 0) + 1)
        let dayKeys = WidgetStatsMath.calendarDayKeys(ending: toDay, count: dayCount)
        let daySet = Set(dayKeys)
        guard WidgetStatsMath.serverDailyStatsUsable(
            items: widgetItems,
            recentDays: daySet,
            bucketDays: dayCount
        ) else { return nil }
        let mine = widgetItems.filter { $0.vehicle.id == vehicleId && daySet.contains($0.day) }
        guard !mine.isEmpty else { return nil }
        let fuel = mine.map(\.fuel).reduce(0, +)
        let mileage = mine.map(\.mileage).reduce(0, +)
        let idle = mine.map(\.idle).reduce(0, +)
        let refuels = mine.map(\.refuels).reduce(0, +)
        if fuel <= 0.01, mileage <= 0.01, idle <= 0.01, refuels <= 0 { return nil }
        return VehiclePeriodTotals(fuelL: fuel, mileageKm: mileage, idleHours: idle, refuels: refuels)
    }

    /// Сброс кэша периодов (после скана / смены стенда).
    func invalidateWidgetPeriodCache() {
        widgetPeriodCache.removeAll()
    }

    /// Прогрев week → day → month → quarter, как Android `WidgetPeriodCache.prefetch`.
    func prefetchWidgetPeriods() async {
        guard !settings.demoMode, !settings.sessionToken.isEmpty else { return }
        for p in [WidgetPeriod.week, .day, .month, .quarter] {
            if let cached = widgetPeriodCache[p], Date().timeIntervalSince(cached.at) < widgetCacheTTL {
                continue
            }
            await loadWidgetStats(period: p)
        }
    }

    func closeAnomalyWithOutcome(
        id: String,
        resolution: AnomalyResolution,
        outcomeDetail: String,
        actionsTaken: [String]
    ) async throws {
        let reason = resolution == .falseAlarm ? outcomeDetail : nil
        localOutcomes[id] = (outcomeDetail, actionsTaken)
        try await resolveAnomaly(id: id, resolution: resolution, reason: reason)
        applyLocalOutcome(id: id)
    }

    func refreshBackgroundAccess() async {
        backgroundError = nil
        guard !settings.demoMode, settings.backgroundOnServer else {
            backgroundStatus = nil
            return
        }
        do {
            try await ensureSession()
            backgroundStatus = try await stand.get(
                "v1/background/access",
                query: ["deviceId": settings.deviceId],
                as: BackgroundAccessStatus.self
            )
        } catch {
            backgroundError = error.localizedDescription
        }
    }

    /// Привести доступ на стенде к настройкам — как Android `BackgroundAccess.sync()`.
    func syncBackgroundAccess() async {
        backgroundError = nil
        if settings.demoMode {
            backgroundStatus = nil
            return
        }
        if !settings.backgroundOnServer {
            if settings.standAccessGranted {
                await revokeBackgroundAccess()
            } else {
                backgroundStatus = nil
            }
            return
        }
        await grantBackgroundAccess()
    }

    func grantBackgroundAccess() async {
        backgroundError = nil
        guard settings.backgroundOnServer else { return }
        do {
            try await ensureSession()
            // 1) Токен без пароля — как Android grantLocked.
            var status = try await stand.postJSON(
                "v1/background/access",
                body: BackgroundAccessRequest(
                    deviceId: settings.deviceId,
                    utcOffsetMinutes: AppConfig.utcOffsetMinutes,
                    savePassword: settings.standPasswordConsent,
                    password: nil
                ),
                as: BackgroundAccessStatus.self
            )
            settings.standAccessGranted = true
            settings.standScanIntervalMinutes = status.intervalMinutes
            backgroundStatus = status

            // 2) Пароль — только если стенд ещё не хранит и этот hash не отвергали.
            let pwd = settings.password ?? ""
            let hash = Self.sha256Hex(pwd)
            if settings.standPasswordConsent,
               !status.passwordStored,
               !pwd.isEmpty,
               hash != settings.standPasswordRejected {
                do {
                    status = try await stand.postJSON(
                        "v1/background/access",
                        body: BackgroundAccessRequest(
                            deviceId: settings.deviceId,
                            utcOffsetMinutes: AppConfig.utcOffsetMinutes,
                            savePassword: true,
                            password: pwd
                        ),
                        as: BackgroundAccessStatus.self
                    )
                    backgroundStatus = status
                    settings.standScanIntervalMinutes = status.intervalMinutes
                } catch StandError.http(let code, let detail) where code == 422 || code == 403 {
                    settings.standPasswordRejected = hash
                    backgroundError = detail
                } catch {
                    backgroundError = error.localizedDescription
                }
            }
        } catch {
            backgroundError = error.localizedDescription
        }
    }

    private static func sha256Hex(_ text: String) -> String {
        guard !text.isEmpty else { return "" }
        let digest = SHA256.hash(data: Data(text.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    func revokeBackgroundAccess() async {
        backgroundError = nil
        do {
            if !settings.demoMode, !settings.sessionToken.isEmpty {
                try await ensureSession()
                let body = BackgroundDeviceRequest(deviceId: settings.deviceId)
                backgroundStatus = try await stand.postJSON(
                    "v1/background/access/revoke",
                    body: body,
                    as: BackgroundAccessStatus.self
                )
            }
            settings.standAccessGranted = false
            backgroundStatus = nil
        } catch {
            backgroundError = error.localizedDescription
            settings.standAccessGranted = false
        }
    }

    /// Какие id ещё не показывали на других устройствах пользователя (`POST /v1/notifications/claim`).
    /// Стенд не ответил — вернуть все (как Android: лучше дубль, чем пропуск).
    func claimForNotify(_ anomalies: [Anomaly]) async -> [Anomaly] {
        guard settings.backgroundOnServer, !anomalies.isEmpty, !settings.demoMode else {
            return anomalies
        }
        do {
            try await ensureSession()
            let resp: NotificationClaimResponse = try await stand.postJSON(
                "v1/notifications/claim",
                body: NotificationClaimRequest(
                    deviceId: settings.deviceId,
                    ids: anomalies.map(\.id)
                ),
                as: NotificationClaimResponse.self
            )
            let allowed = Set(resp.ids)
            return anomalies.filter { allowed.contains($0.id) }
        } catch {
            return anomalies
        }
    }

    /// Новые с прошлой отметки (как Android `AnomalySync.refresh`). Первый вызов — только точка отсчёта.
    func takeFreshForNotify(advance: Bool) -> [Anomaly] {
        let latest = anomalies.compactMap(\.detectedAt).max()
        guard let mark = settings.anomalyNotifyMarkMs else {
            settings.anomalyNotifyMarkMs = latest ?? 0
            return []
        }
        let dayAgo = Date().addingTimeInterval(-86_400)
        let fresh = anomalies.filter { a in
            guard let at = a.detectedAt, at > mark else { return false }
            return a.eventDate > dayAgo
        }
        if advance, let latest, latest > mark {
            settings.anomalyNotifyMarkMs = latest
        }
        return fresh
    }

    /// Фоновый poll при resume: sync доступа + лента + пуш (claim + LocalNotifier).
    /// Без фона на стенде — локальный scan 3ч (как Android `AnomalyScanner.poll` → `scan(3h)`).
    func pollAnomaliesOnResume() async -> [Anomaly] {
        defer {
            settings.lastBackgroundPollAt = Int64(Date().timeIntervalSince1970 * 1000)
        }
        if settings.backgroundOnServer || settings.standAccessGranted {
            await syncBackgroundAccess()
            if settings.backgroundOnServer, backgroundStatus?.enabled == true {
                await loadAnomalies()
                let fresh = takeFreshForNotify(advance: true)
                let claimed = await claimForNotify(fresh)
                await LocalNotifier.notifyNewAnomalies(claimed, settings: settings)
                return claimed
            }
        }
        if settings.demoMode {
            return []
        }
        let outcome = await scanAnomaliesLocally(lookbackHours: 3)
        await announceScanResults()
        return outcome.newCount > 0 ? anomalies.filter(\.isNew) : []
    }

    /// После явного scan: claim + OS notify; двигает отметку, чтобы resume не дублировал.
    func announceScanResults() async {
        let claimed = await claimForNotify(anomalies.filter(\.isNew))
        await LocalNotifier.notifyNewAnomalies(claimed, settings: settings)
        if let latest = anomalies.compactMap(\.detectedAt).max() {
            if let mark = settings.anomalyNotifyMarkMs {
                if latest > mark { settings.anomalyNotifyMarkMs = latest }
            } else {
                settings.anomalyNotifyMarkMs = latest
            }
        }
    }

    /// Плитки главной: парк / на линии / стоят / проблемы.
    /// Предпочтительно из liveStats (телеметрия); иначе эвристика по widgetItems.
    /// Недогруженные машины не считаем offline — иначе главная раздувает «без связи» на время снимка.
    func refreshFleetActivity() {
        let park = vehicles.count
        let problemVehicles = Set(anomalies.filter(\.isNew).map(\.vehicleId))
        let problems = problemVehicles.count

        var onLine = 0
        var standing = 0
        var offline = 0
        var unknown = 0
        for v in vehicles {
            switch activity(for: v.id) {
            case .onLine: onLine += 1
            case .standing: standing += 1
            case .offline: offline += 1
            case .unknown: unknown += 1
            }
        }
        let snapshotComplete = !vehicles.isEmpty && vehicles.allSatisfy { liveStatsById[$0.id] != nil }
        let known = snapshotComplete || (!widgetItems.isEmpty && unknown == 0)
        if known || onLine + standing + offline > 0 {
            fleetActivity = FleetActivitySummary(
                inPark: park,
                onLine: onLine,
                standing: standing,
                // unknown не кладём в offline, пока снимок/виджет не закрыл все машины
                offline: offline,
                problems: problems,
                known: known
            )
            return
        }

        fleetActivity = FleetActivitySummary(
            inPark: park,
            onLine: 0,
            standing: 0,
            offline: 0,
            problems: problems,
            known: false
        )
    }

    /// Честные 4 метрики доклада из телеметрии за сутки — как Android `loadReportStats`.
    func loadReportStats(from: Date, to: Date) async -> ReportStats {
        if vehicles.isEmpty {
            await loadVehicles()
        }
        let total = vehicles.count
        if settings.demoMode {
            let stats = Array(liveStatsById.values)
            if stats.isEmpty {
                await refreshFleetSnapshot()
            }
            let list = Array(liveStatsById.values)
            let fuel = list.compactMap(\.fuelUsedL)
            let mileage = list.compactMap(\.mileageKm)
            let idle = list.compactMap(\.idleHours)
            let refuels = list.compactMap(\.refuels)
            return ReportStats(
                fuelLiters: fuel.isEmpty ? nil : fuel.reduce(0, +),
                mileageKm: mileage.isEmpty ? nil : mileage.reduce(0, +),
                idleHours: idle.isEmpty ? nil : idle.reduce(0, +),
                refuels: refuels.isEmpty ? nil : refuels.reduce(0, +),
                vehicleTotal: total
            )
        }
        var telemetries: [VehicleTelemetry] = []
        let list = vehicles
        let chunk = 4
        var i = 0
        while i < list.count {
            let slice = Array(list[i..<min(i + chunk, list.count)])
            await withTaskGroup(of: VehicleTelemetry?.self) { group in
                for v in slice {
                    group.addTask { @MainActor in
                        try? await self.loadTelemetry(vehicle: v, from: from, to: to)
                    }
                }
                for await tel in group {
                    if let tel { telemetries.append(tel) }
                }
            }
            i += chunk
        }
        return VehicleLiveStatsMath.reportStats(from: telemetries, vehicleTotal: total)
    }

    /// Как Android `FleetCache.ensureFresh` — статусы из телеметрии за сегодня.
    func ensureFleetSnapshotFresh() async {
        if let at = fleetSnapshotAt, Date().timeIntervalSince(at) < fleetSnapshotTTL, !liveStatsById.isEmpty {
            return
        }
        await refreshFleetSnapshot()
    }

    func refreshFleetSnapshot() async {
        if fleetSnapshotLoading { return }
        guard !vehicles.isEmpty else { return }
        if settings.demoMode {
            liveStatsById = Dictionary(uniqueKeysWithValues: vehicles.map { v in
                (v.id, VehicleLiveStats(
                    activity: .standing,
                    lastContact: Date(),
                    fuelLevel: 180,
                    fuelUnit: "л",
                    fuelUsedL: 12,
                    mileageKm: 40,
                    refuels: 0,
                    idleHours: 0.5,
                    fuelSensorOk: true
                ))
            })
            fleetSnapshotAt = Date()
            refreshFleetActivity()
            return
        }
        fleetSnapshotLoading = true
        defer { fleetSnapshotLoading = false }
        let list = vehicles
        // Один GET /v1/fleet/activity вместо N×/v1/telemetry — стенд сам параллелит AutoGRAPH.
        if let batch = try? await loadFleetActivity(lookbackHours: 2) {
            let byId = Dictionary(uniqueKeysWithValues: batch.vehicles.map { ($0.id, $0) })
            liveStatsById = Dictionary(uniqueKeysWithValues: list.map { v in
                let item = byId[v.id]
                return (v.id, VehicleLiveStats(
                    activity: item.map { VehicleActivity.fromStand($0.activity) } ?? .offline,
                    lastContact: item?.lastContact,
                    fuelLevel: nil,
                    fuelUnit: nil,
                    fuelUsedL: nil,
                    mileageKm: nil,
                    refuels: nil,
                    idleHours: nil,
                    fuelSensorOk: nil
                ))
            })
            fleetSnapshotAt = Date()
            refreshFleetActivity()
            return
        }
        // Fallback: старый стенд без /v1/fleet/activity или сбой batch.
        let to = Date()
        let from = Calendar.current.date(byAdding: .hour, value: -2, to: to) ?? to
        var next: [String: VehicleLiveStats] = [:]
        let chunk = 3
        var i = 0
        while i < list.count {
            let slice = Array(list[i..<min(i + chunk, list.count)])
            await withTaskGroup(of: (String, VehicleLiveStats).self) { group in
                for v in slice {
                    group.addTask { @MainActor in
                        do {
                            let tel = try await self.loadTelemetry(vehicle: v, from: from, to: to)
                            return (v.id, VehicleLiveStatsMath.compute(tel))
                        } catch {
                            return (v.id, VehicleLiveStats(
                                activity: .offline,
                                lastContact: nil,
                                fuelLevel: nil,
                                fuelUnit: nil,
                                fuelUsedL: nil,
                                mileageKm: nil,
                                refuels: nil,
                                idleHours: nil,
                                fuelSensorOk: nil
                            ))
                        }
                    }
                }
                for await (id, stats) in group {
                    next[id] = stats
                }
            }
            liveStatsById = next
            refreshFleetActivity()
            i += chunk
        }
        fleetSnapshotAt = Date()
        refreshFleetActivity()
    }

    /// Снимок активности парка со стенда (`GET /v1/fleet/activity`).
    func loadFleetActivity(lookbackHours: Int = 2) async throws -> FleetActivityResponse {
        try await ensureSession()
        return try await stand.get(
            "v1/fleet/activity",
            query: [
                "utcOffsetMinutes": "\(AppConfig.utcOffsetMinutes)",
                "lookbackHours": "\(lookbackHours)",
            ],
            as: FleetActivityResponse.self,
            readTimeoutSeconds: StandClient.longTimeoutSeconds
        )
    }

    func resolveAnomaly(id: String, resolution: AnomalyResolution?, reason: String? = nil, assignedTo: String? = nil) async throws {
        if settings.demoMode || !id.hasSuffix("Z") {
            applyLocalResolution(id: id, resolution: resolution, reason: reason, assignedTo: assignedTo)
            return
        }
        try await ensureSession()
        let body = ResolveRequest(
            resolution: resolution,
            reason: reason,
            utcOffsetMinutes: AppConfig.utcOffsetMinutes
        )
        let updated: Anomaly = try await stand.postSegmentsJSON(
            ["v1", "anomalies", id, "resolve"],
            body: body,
            as: Anomaly.self
        )
        upsertAnomaly(updated)
        refreshFleetActivity()
    }

    func reopenAnomaly(id: String) async throws {
        try await resolveAnomaly(id: id, resolution: nil, reason: nil, assignedTo: nil)
    }

    private func applyLocalResolution(id: String, resolution: AnomalyResolution?, reason: String?, assignedTo: String?) {
        guard let idx = anomalies.firstIndex(where: { $0.id == id }) else { return }
        anomalies[idx].resolution = resolution
        anomalies[idx].acknowledged = resolution != nil
        anomalies[idx].falseAlarmReason = resolution == .falseAlarm ? reason : nil
        anomalies[idx].assignedTo = resolution == .inProgress ? (assignedTo ?? reason) : nil
        if resolution == nil {
            anomalies[idx].assignedTo = nil
            anomalies[idx].falseAlarmReason = nil
        }
        persistAnomalies()
        refreshFleetActivity()
    }

    private func mergeOutcome(_ item: Anomaly) -> Anomaly {
        guard let local = localOutcomes[item.id] else { return item }
        var merged = item
        if merged.outcomeDetail == nil { merged.outcomeDetail = local.detail }
        if merged.actionsTaken.isEmpty { merged.actionsTaken = local.actions }
        return merged
    }

    private func upsertAnomaly(_ item: Anomaly) {
        let merged = mergeOutcome(item)
        if let idx = anomalies.firstIndex(where: { $0.id == item.id }) {
            anomalies[idx] = merged
        } else {
            anomalies.insert(merged, at: 0)
        }
        persistAnomalies()
    }

    private func applyLocalOutcome(id: String) {
        guard let local = localOutcomes[id],
              let idx = anomalies.firstIndex(where: { $0.id == id }) else { return }
        anomalies[idx].outcomeDetail = local.detail
        anomalies[idx].actionsTaken = local.actions
    }

    /// Чанки по 13 суток — как Android WIDGET_STATS_CHUNK_DAYS.
    private func loadWidgetStatsChunked(from: Date, to: Date) async throws -> [DailyVehicleStats] {
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.dateFormat = "yyyy-MM-dd"
        df.timeZone = .current

        let fullFrom = df.string(from: from)
        let fullTo = df.string(from: to)
        do {
            let resp: WidgetStatsResponse = try await stand.get(
                "v1/widget-stats",
                query: ["from": fullFrom, "to": fullTo],
                as: WidgetStatsResponse.self
            )
            return resp.items
        } catch {
            var merged: [DailyVehicleStats] = []
            var cursor = from
            let cal = Calendar.current
            while cursor <= to {
                let end = min(cal.date(byAdding: .day, value: 12, to: cursor) ?? to, to)
                let resp: WidgetStatsResponse = try await stand.get(
                    "v1/widget-stats",
                    query: ["from": df.string(from: cursor), "to": df.string(from: end)],
                    as: WidgetStatsResponse.self
                )
                merged.append(contentsOf: resp.items)
                guard let next = cal.date(byAdding: .day, value: 1, to: end) else { break }
                cursor = next
            }
            return merged
        }
    }

    /// Как Android `SwitchingChatAgent`: без стенда / демо — локальный `PetrovichAgent`.
    var usesLocalChatAgent: Bool {
        settings.demoMode
            || settings.serverURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func sendChat(message: String, history: [ChatMessage], anomalyId: String? = nil) async throws -> ChatReply {
        if usesLocalChatAgent {
            try? await Task.sleep(nanoseconds: 350_000_000)
            return PetrovichAgent.reply(
                history: history,
                anomalies: anomalies,
                vehicles: vehicles,
                contacts: settings.contacts,
                mutedKinds: settings.mutedKinds,
                contextAnomalyId: anomalyId
            )
        }
        try await ensureSession()
        let turns: [ChatTurn] = history
            .filter { !$0.isError && $0.role != .system }
            .map { ChatTurn(role: $0.role == .user ? "user" : "assistant", content: $0.text) }
        guard !turns.isEmpty else { throw StandError.http(400, "Пустой диалог") }
        let emailContacts = settings.contacts.compactMap(\.emailContact)
        let req = ChatRequest(
            messages: turns,
            utcOffsetMinutes: AppConfig.utcOffsetMinutes,
            anomaly: nil,
            anomalyId: anomalyId,
            allowEmail: settings.emailsFromChat && !emailContacts.isEmpty,
            emailContacts: settings.emailsFromChat ? emailContacts : nil
        )
        let resp: ChatResponse = try await stand.postJSON(
            "v1/chat",
            body: req,
            as: ChatResponse.self,
            readTimeoutSeconds: StandClient.defaultTimeoutSeconds
        )
        guard !resp.reply.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw StandError.http(200, "Стенд вернул пустой ответ")
        }
        return ChatReply(text: resp.reply, drafts: resp.drafts)
    }

    /// Перенос локальных (не стендовых) решений на стенд — как Android `AnomalySync.importLocal`.
    @discardableResult
    func importLocalAnomalyHistory(reloadAfter: Bool = true) async -> ImportReport? {
        let report = await importLocalOnly()
        if reloadAfter, report != nil {
            await loadAnomalies()
        }
        return report
    }

    /// Импорт без повторного `loadAnomalies` (чтобы не зациклиться из refresh).
    private func importLocalOnly() async -> ImportReport? {
        let local = anomalies.filter { !$0.isStandId }
        guard !local.isEmpty, !settings.demoMode, !settings.sessionToken.isEmpty else { return nil }
        do {
            try await ensureSession()
        } catch {
            return nil
        }
        var aggregate = AnomalyImportResponse()
        var failed: [String] = []
        var sent = 0
        let byVehicle = Dictionary(grouping: local, by: \.vehicleId)
        for (_, items) in byVehicle {
            sent += items.count
            let body = AnomalyImportRequest(
                utcOffsetMinutes: AppConfig.utcOffsetMinutes,
                items: items.map {
                    AnomalyImportItem(
                        localId: $0.id,
                        vehicleId: $0.vehicleId,
                        vehicleName: $0.vehicleName,
                        kind: $0.kind,
                        parameterName: $0.parameterName,
                        title: $0.title,
                        eventTime: $0.eventTime,
                        resolution: $0.resolution,
                        reason: $0.falseAlarmReason
                    )
                }
            )
            do {
                let resp: AnomalyImportResponse = try await stand.postJSON(
                    "v1/anomalies/import",
                    body: body,
                    as: AnomalyImportResponse.self,
                    readTimeoutSeconds: StandClient.longTimeoutSeconds
                )
                aggregate.merge(resp)
                if resp.scanErrors.isEmpty {
                    let ids = Set(items.map(\.id))
                    anomalies.removeAll { ids.contains($0.id) }
                    persistAnomalies()
                } else {
                    failed.append(items.first?.vehicleName ?? items.first?.vehicleId ?? "?")
                }
            } catch {
                failed.append(items.first?.vehicleName ?? items.first?.vehicleId ?? "?")
            }
        }
        let report = ImportReport(
            at: Int64(Date().timeIntervalSince1970 * 1000),
            sent: sent,
            applied: aggregate.applied,
            alreadyResolved: aggregate.alreadyResolved,
            unmatched: aggregate.unmatched.count,
            failedVehicles: failed,
            scanErrors: aggregate.scanErrors
        )
        lastImportReport = report
        if let data = try? JSONEncoder().encode(report) {
            UserDefaults.standard.set(data, forKey: "anomalyImportReport")
        }
        return report
    }

    func confirmEmail(_ draft: StandEmailDraft) async throws -> EmailResult {
        if draft.personal {
            return try await personalEmailAction(draft, action: "confirm")
        }
        try await ensureSession()
        let contacts = settings.contacts.compactMap(\.emailContact)
        do {
            return try await stand.postSegmentsJSON(
                ["v1", "emails", draft.id, "confirm"],
                body: EmailConfirmation(emailContacts: contacts.isEmpty ? nil : contacts),
                as: EmailResult.self
            )
        } catch StandError.http(let code, let detail)
            where code == 409 && detail.hasPrefix("Письмо уже отправлено")
        {
            return EmailResult(id: draft.id, status: "sent")
        }
    }

    func cancelEmail(_ draft: StandEmailDraft) async throws -> EmailResult {
        if draft.personal {
            return try await personalEmailAction(draft, action: "cancel")
        }
        try await ensureSession()
        return try await stand.postSegmentsJSON(
            ["v1", "emails", draft.id, "cancel"],
            body: EmptyJSON(),
            as: EmailResult.self
        )
    }

    private func personalEmailAction(_ draft: StandEmailDraft, action: String) async throws -> EmailResult {
        guard let identity, identity.state.connected,
              let scope = draft.personalScope,
              scope == identity.conversationScope()
        else {
            throw StandError.http(403, "Персональные письма недоступны — привяжите личность")
        }
        let contacts = settings.contacts.compactMap(\.emailContact)
        let bodyData: Data
        if action == "confirm" {
            bodyData = try JSONEncoder().encode(
                EmailConfirmation(emailContacts: contacts.isEmpty ? nil : contacts)
            )
        } else {
            bodyData = Data("{}".utf8)
        }
        do {
            return try await identity.personalJSON(
                method: "POST",
                path: "v2/emails/\(draft.id)/\(action)",
                bodyData: bodyData,
                as: EmailResult.self
            )
        } catch IdentityError.http(let code, let detail)
            where code == 409 && detail.hasPrefix("Письмо уже отправлено")
        {
            return EmailResult(id: draft.id, status: "sent")
        } catch IdentityError.http(let code, let detail) {
            throw StandError.http(code, detail)
        }
    }

    /// 409 «Письмо уже отправлено» — как Android `meansAlreadySent`.
    static func emailAlreadySent(_ error: Error) -> Bool {
        if case StandError.http(let code, let detail) = error {
            return code == 409 && detail.hasPrefix("Письмо уже отправлено")
        }
        return false
    }

    // MARK: - Telegram (как StandTelegram.kt)

    func telegramChats() async throws -> TelegramChats {
        try await ensureSession()
        return try await stand.get("v1/telegram/chats", as: TelegramChats.self)
    }

    func telegramPair(code: String) async throws -> TelegramChat {
        try await ensureSession()
        let body = TelegramPairRequest(
            deviceId: settings.deviceId,
            schemaName: settings.schemaName,
            utcOffsetMinutes: AppConfig.utcOffsetMinutes,
            code: code.trimmingCharacters(in: .whitespacesAndNewlines)
        )
        return try await stand.postJSON("v1/telegram/pair", body: body, as: TelegramChat.self)
    }

    func telegramLink() async throws -> TelegramLink {
        try await ensureSession()
        let body = TelegramLinkRequest(
            deviceId: settings.deviceId,
            schemaName: settings.schemaName,
            utcOffsetMinutes: AppConfig.utcOffsetMinutes
        )
        return try await stand.postJSON("v1/telegram/link", body: body, as: TelegramLink.self)
    }

    func telegramUnlink(chatId: String) async throws -> TelegramChats {
        try await ensureSession()
        return try await stand.postSegmentsJSON(
            ["v1", "telegram", "chats", chatId, "unlink"],
            body: EmptyJSON(),
            as: TelegramChats.self
        )
    }

    /// Очистить локальную копию ленты (как Android clear anomaly store) — затем можно обновить со стенда.
    func clearLocalAnomalyCopy() {
        anomalies = []
        localOutcomes.removeAll()
        AnomalyDiskStore.clear()
        refreshFleetActivity()
    }

    /// Как Android `pushMutedKinds`: выровнять mutedKinds во всех Telegram-чатах.
    func pushMutedKinds(_ kinds: Set<String>) async {
        guard !settings.demoMode, !settings.sessionToken.isEmpty else { return }
        do {
            let chats = try await telegramChats().chats
            guard !chats.isEmpty else { return }
            let list = Array(kinds).sorted()
            for chat in chats {
                if Set(chat.subscription.mutedKinds) == kinds { continue }
                var sub = chat.subscription
                sub.mutedKinds = list
                _ = try await telegramSetSubscription(chatId: chat.chatId, subscription: sub)
            }
        } catch {
            // Тихо: локальный фильтр уже сохранён.
        }
    }

    func syncCombineSchemas(enabled: Bool) async {
        guard let chats = try? await telegramChats().chats else { return }
        for chat in chats where chat.subscription.combineSchemas != enabled {
            var sub = chat.subscription
            sub.combineSchemas = enabled
            _ = try? await telegramSetSubscription(chatId: chat.chatId, subscription: sub)
        }
    }

    func telegramSetSubscription(chatId: String, subscription: TelegramSubscription) async throws -> TelegramChat {
        try await ensureSession()
        // Как Android: encodeDefaults + explicit nulls, иначе стенд подставит свои умолчания.
        let enc = JSONEncoder()
        let data = try enc.encode(subscription)
        let raw = try await stand.postSegmentsRaw(
            ["v1", "telegram", "chats", chatId, "subscription"],
            body: data
        )
        return try StandJSON.decode(TelegramChat.self, from: raw)
    }

    func activity(for vehicleId: String) -> VehicleActivity {
        if let live = liveStatsById[vehicleId] {
            return live.activity
        }
        let day = widgetItems.map(\.day).max()
        guard let day else { return .unknown }
        let rows = widgetItems.filter { $0.day == day && $0.vehicle.id == vehicleId }
        guard !rows.isEmpty else { return .unknown }
        let mileage = rows.map(\.mileage).reduce(0, +)
        let fuel = rows.map(\.fuel).reduce(0, +)
        if mileage > 0.5 || fuel > 1 { return .onLine }
        return .standing
    }

    func liveStats(for vehicleId: String) -> VehicleLiveStats? {
        liveStatsById[vehicleId]
    }

    func stats(for vehicleId: String, period: WidgetPeriod, rangeEnd: Date = Date()) -> (fuel: Double, idle: Double, mileage: Double, refuels: Int) {
        let window = Set(WidgetStatsMath.calendarDayKeys(ending: rangeEnd, count: period.bucketDays))
        let rows = widgetItems.filter { $0.vehicle.id == vehicleId && window.contains($0.day) }
        return (
            rows.map(\.fuel).reduce(0, +),
            rows.map(\.idle).reduce(0, +),
            rows.map(\.mileage).reduce(0, +),
            rows.map(\.refuels).reduce(0, +)
        )
    }

    func hasOpenProblems(vehicleId: String) -> Bool {
        anomalies.contains { $0.vehicleId == vehicleId && $0.isNew }
    }

    func registerPushToken(_ token: String) async throws {
        try await ensureSession()
        struct Body: Encodable {
            var platform: String
            var deviceToken: String
        }
        _ = try await stand.postRaw(
            "v1/devices/push-token",
            body: try StandJSON.encode(Body(platform: "ios", deviceToken: token))
        )
    }

    private struct EmptyJSON: Encodable {}

    private func ensureSession() async throws {
        if !settings.sessionToken.isEmpty {
            refreshSessionBindings()
            return
        }
        let creds = try await reloginCredentials()
        settings.sessionToken = creds.token
        refreshSessionBindings()
    }

    private func reloginCredentials() async throws -> StandCredentials {
        guard let password = settings.password, !settings.userName.isEmpty else {
            throw AutoGraphError.emptySession
        }
        let token = try await autoGraph.login(userName: settings.userName, password: password)
        await MainActor.run {
            settings.sessionToken = token
        }
        return StandCredentials(token: token, schemaId: settings.schemaId, userName: settings.userName)
    }

    // MARK: - Demo

    static let demoVehicles: [Vehicle] = [
        Vehicle(id: "1", name: "Газ Соболь", group: "Лёгкие", plate: "Н184ОМ196"),
        Vehicle(id: "2", name: "LADA Гранта", group: "Легковые", plate: "С504НР196"),
        Vehicle(id: "3", name: "Нива", group: "Легковые", plate: "Х814МН196"),
        Vehicle(id: "4", name: "УТМ-17", group: "Спец", plate: "В530ЕР186"),
    ]

    static var demoAnomalies: [Anomaly] {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        f.timeZone = .current
        return [
            Anomaly(
                id: "demo|data_gap|2|telemetry|\(f.string(from: Date().addingTimeInterval(-3600 * 30)))",
                vehicleId: "2",
                vehicleName: "С504НР196 · LADA Гранта",
                eventTime: f.string(from: Date().addingTimeInterval(-3600 * 30)),
                severity: .warning,
                title: "Пропуск данных",
                description: "Нет точек телеметрии дольше обычного.",
                source: "demo"
            ),
            Anomaly(
                id: "demo|fuel_drain|3|fuel|\(f.string(from: Date().addingTimeInterval(-3600 * 5)))",
                vehicleId: "3",
                vehicleName: "Х814МН196 · Нива",
                eventTime: f.string(from: Date().addingTimeInterval(-3600 * 5)),
                severity: .critical,
                title: "Слив топлива",
                description: "Подозрение на слив по датчику уровня.",
                source: "demo"
            ),
        ]
    }

    static var demoWidgetItems: [DailyVehicleStats] {
        let cal = Calendar.current
        let vehicles = demoVehicles
        let df = DateFormatter()
        df.dateFormat = "yyyy-MM-dd"
        return (0..<14).flatMap { offset -> [DailyVehicleStats] in
            let day = cal.date(byAdding: .day, value: -offset, to: Date())!
            let key = df.string(from: day)
            return vehicles.map { v in
                DailyVehicleStats(
                    vehicle: v,
                    day: key,
                    fuel: Double.random(in: 5...40),
                    idle: Double.random(in: 0.5...8),
                    mileage: Double.random(in: 20...180),
                    refuels: Int.random(in: 0...1)
                )
            }
        }
    }
}

struct WidgetStatsResult {
    var value: Double
    var points: [WidgetPoint]
    /// % к прошлому окну той же длины; nil — не с чем сравнивать.
    var changePercent: Double?
}

enum WidgetStatsMath {
    private static let activityEps = 0.01
    private static let minActiveDays = 3
    private static let previousCoverage = 0.8

    /// Календарное окно из n суток, заканчивающееся в `end` (как Android `buildDailySummary`).
    /// Не `suffix` по ключам JSON — иначе дыры в БД сдвигают период и дают ложные суммы.
    static func calendarDayKeys(ending end: Date, count: Int) -> [String] {
        let n = max(1, count)
        let cal = Calendar.current
        let endDay = cal.startOfDay(for: end)
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.dateFormat = "yyyy-MM-dd"
        df.timeZone = .current
        return (0..<n).compactMap { offset -> String? in
            let back = n - 1 - offset
            guard let d = cal.date(byAdding: .day, value: -back, to: endDay) else { return nil }
            return df.string(from: d)
        }
    }

    static func total(
        items: [DailyVehicleStats],
        period: WidgetPeriod,
        dayCount: Int? = nil,
        rangeEnd: Date = Date(),
        metric: (DailyVehicleStats) -> Double
    ) -> WidgetStatsResult {
        let n = max(1, dayCount ?? period.bucketDays)
        let current = calendarDayKeys(ending: rangeEnd, count: n)
        let previousEnd = Calendar.current.date(
            byAdding: .day,
            value: -n,
            to: Calendar.current.startOfDay(for: rangeEnd)
        ) ?? rangeEnd
        let previous = calendarDayKeys(ending: previousEnd, count: n)
        let currentSet = Set(current)
        let previousSet = Set(previous)

        let points: [WidgetPoint] = {
            if period == .quarter || current.count >= 61 {
                let chunk = 7
                return stride(from: 0, to: current.count, by: chunk).map { i in
                    let slice = Array(current[i..<min(i + chunk, current.count)])
                    let sum = items.filter { slice.contains($0.day) }.map(metric).reduce(0, +)
                    let a = slice.first ?? ""
                    let b = slice.last ?? a
                    return WidgetPoint(label: "\(short(a))\n\(short(b))", value: sum)
                }
            }
            return current.map { day in
                let sum = items.filter { $0.day == day }.map(metric).reduce(0, +)
                return WidgetPoint(label: short(day), value: sum)
            }
        }()
        let currentItems = items.filter { currentSet.contains($0.day) }
        let previousItems = items.filter { previousSet.contains($0.day) }
        let value = currentItems.map(metric).reduce(0, +)
        let previousTotal = previousItems.map(metric).reduce(0, +)
        // «День» (n=1): сравниваем суммы суток — minActiveDays=3 иначе почти всегда nil.
        let change: Double? = {
            if n == 1 {
                return changePercentByTotals(value, previousTotal)
            }
            return changePercentByActiveDays(
                activeDayTotals(currentItems, metric: metric),
                activeDayTotals(previousItems, metric: metric)
            )
        }()
        return WidgetStatsResult(value: value, points: points, changePercent: change)
    }

    /// Линия «обычно» для графика — среднее активных столбцов, откатанное на change%.
    static func usualDaily(points: [WidgetPoint], changePercent: Double?) -> Double? {
        guard let change = changePercent else { return nil }
        let active = points.map(\.value).filter { $0 > activityEps }
        guard !active.isEmpty else { return nil }
        let factor = 1.0 + change / 100.0
        guard factor > 0.01 else { return nil }
        return active.reduce(0, +) / Double(active.count) / factor
    }

    static func formatChangePercent(_ change: Double) -> String {
        let absVal = abs(change).rounded()
        let arrow = change >= 0 ? "↑" : "↓"
        return "\(arrow) \(Int(absVal))% к прошлому периоду"
    }

    /// Как Android `serverDailyStatsUsable` — не брать пустое/абсурдное окно за истину.
    static func serverDailyStatsUsable(
        items: [DailyVehicleStats],
        recentDays: Set<String>,
        bucketDays: Int
    ) -> Bool {
        guard !items.isEmpty else { return false }
        let recentRows = items.filter { recentDays.contains($0.day) }
        guard !recentRows.isEmpty else { return false }
        // Как Android: covered — по всему ответу, не только по recentRows.
        let covered = Set(items.map(\.vehicle.id)).count
        guard covered >= 1 else { return false }
        let recentFuel = recentRows.map(\.fuel).reduce(0, +)
        let recentKm = recentRows.map(\.mileage).reduce(0, +)
        let recentIdle = recentRows.map(\.idle).reduce(0, +)
        let recentRefuels = recentRows.map(\.refuels).reduce(0, +)
        if recentFuel <= 0.01, recentKm <= 0.01, recentIdle <= 0.01, recentRefuels <= 0 {
            return false
        }
        if covered > 0, recentFuel > Double(covered * bucketDays) * 250.0 {
            return false
        }
        return true
    }

    private static func activeDayTotals(
        _ items: [DailyVehicleStats],
        metric: (DailyVehicleStats) -> Double
    ) -> [Double] {
        Dictionary(grouping: items, by: \.day).compactMap { _, rows in
            guard rows.contains(where: { $0.hasActivity }) else { return nil }
            return rows.map(metric).reduce(0, +)
        }
    }

    private static func changePercentByActiveDays(_ current: [Double], _ previous: [Double]) -> Double? {
        guard !current.isEmpty, !previous.isEmpty else { return nil }
        let minPrev = max(minActiveDays, Int(ceil(Double(current.count) * previousCoverage)))
        guard previous.count >= minPrev else { return nil }
        let prevAvg = previous.reduce(0, +) / Double(previous.count)
        let curAvg = current.reduce(0, +) / Double(current.count)
        guard prevAvg > activityEps else { return nil }
        return (curAvg - prevAvg) / prevAvg * 100.0
    }

    private static func changePercentByTotals(_ currentTotal: Double, _ previousTotal: Double) -> Double? {
        guard previousTotal > activityEps else { return nil }
        return (currentTotal - previousTotal) / previousTotal * 100.0
    }

    private static func short(_ day: String) -> String {
        let parts = day.split(separator: "-")
        guard parts.count == 3, let d = Int(parts[2]), let m = Int(parts[1]) else { return day }
        return "\(d).\(String(format: "%02d", m))"
    }
}
