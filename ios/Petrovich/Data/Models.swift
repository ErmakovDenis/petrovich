import Foundation

struct Schema: Identifiable, Codable, Hashable {
    var id: String
    var name: String
}

struct Vehicle: Identifiable, Codable, Hashable {
    var id: String
    var name: String
    var group: String?
    var plate: String?

    var listName: String { displayName }
}

enum AnomalySeverity: String, Codable, Hashable {
    case info = "INFO"
    case warning = "WARNING"
    case critical = "CRITICAL"

    /// Совместимость со старыми демо-строками.
    init(flexible raw: String) {
        switch raw.uppercased() {
        case "CRITICAL", "HIGH": self = .critical
        case "WARNING", "MED", "MEDIUM": self = .warning
        default: self = .info
        }
    }

    var label: String {
        switch self {
        case .info: return "К сведению"
        case .warning: return "Внимание"
        case .critical: return "Срочно"
        }
    }
}

enum AnomalyResolution: String, Codable, Hashable {
    case confirmed = "CONFIRMED"
    case falseAlarm = "FALSE_ALARM"
    case inProgress = "IN_PROGRESS"
}

/// Аномалия как на стенде / Android (`anomaly/Anomaly.kt`).
struct Anomaly: Identifiable, Codable, Hashable {
    var id: String
    var vehicleId: String
    var vehicleName: String
    var category: String?
    var parameterName: String?
    var parameterCaption: String?
    var eventTime: String
    var detectedAt: Int64?
    var severity: AnomalySeverity
    var title: String
    var description: String
    var value: Double?
    var score: Double?
    var source: String?
    var acknowledged: Bool
    var resolution: AnomalyResolution?
    var falseAlarmReason: String?
    var assignedTo: String?
    var resolvedBy: String?
    var resolvedAt: Int64?
    var outcomeDetail: String?
    var actionsTaken: [String]

    /// Тип события из id (`rule|<kind>|…` / `api|<kind>|…`).
    var kind: String {
        let parts = id.split(separator: "|", omittingEmptySubsequences: false)
        return parts.count > 1 ? String(parts[1]) : ""
    }

    /// id выдал стенд (время с «Z»), а не локальный детектор.
    var isStandId: Bool { id.hasSuffix("Z") }

    /// Вкладка «Новые»: без решения и не acknowledged.
    var isNew: Bool { resolution == nil && !acknowledged }

    var eventDate: Date {
        Self.parseEventTime(eventTime) ?? Date()
    }

    enum CodingKeys: String, CodingKey {
        case id, vehicleId, vehicleName, category, parameterName, parameterCaption
        case eventTime, detectedAt, severity, title, description, value, score, source
        case acknowledged, resolution, falseAlarmReason, assignedTo, resolvedBy, resolvedAt
        case outcomeDetail, actionsTaken
    }

    init(
        id: String,
        vehicleId: String,
        vehicleName: String,
        category: String? = nil,
        parameterName: String? = nil,
        parameterCaption: String? = nil,
        eventTime: String,
        detectedAt: Int64? = nil,
        severity: AnomalySeverity,
        title: String,
        description: String,
        value: Double? = nil,
        score: Double? = nil,
        source: String? = nil,
        acknowledged: Bool = false,
        resolution: AnomalyResolution? = nil,
        falseAlarmReason: String? = nil,
        assignedTo: String? = nil,
        resolvedBy: String? = nil,
        resolvedAt: Int64? = nil,
        outcomeDetail: String? = nil,
        actionsTaken: [String] = []
    ) {
        self.id = id
        self.vehicleId = vehicleId
        self.vehicleName = vehicleName
        self.category = category
        self.parameterName = parameterName
        self.parameterCaption = parameterCaption
        self.eventTime = eventTime
        self.detectedAt = detectedAt
        self.severity = severity
        self.title = title
        self.description = description
        self.value = value
        self.score = score
        self.source = source
        self.acknowledged = acknowledged
        self.resolution = resolution
        self.falseAlarmReason = falseAlarmReason
        self.assignedTo = assignedTo
        self.resolvedBy = resolvedBy
        self.resolvedAt = resolvedAt
        self.outcomeDetail = outcomeDetail
        self.actionsTaken = actionsTaken
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        vehicleId = try c.decode(String.self, forKey: .vehicleId)
        vehicleName = try c.decode(String.self, forKey: .vehicleName)
        category = try c.decodeIfPresent(String.self, forKey: .category)
        parameterName = try c.decodeIfPresent(String.self, forKey: .parameterName)
        parameterCaption = try c.decodeIfPresent(String.self, forKey: .parameterCaption)
        eventTime = try c.decode(String.self, forKey: .eventTime)
        detectedAt = try c.decodeIfPresent(Int64.self, forKey: .detectedAt)
        if let s = try c.decodeIfPresent(AnomalySeverity.self, forKey: .severity) {
            severity = s
        } else if let raw = try c.decodeIfPresent(String.self, forKey: .severity) {
            severity = AnomalySeverity(flexible: raw)
        } else {
            severity = .warning
        }
        title = try c.decode(String.self, forKey: .title)
        description = try c.decodeIfPresent(String.self, forKey: .description) ?? ""
        value = try c.decodeIfPresent(Double.self, forKey: .value)
        score = try c.decodeIfPresent(Double.self, forKey: .score)
        source = try c.decodeIfPresent(String.self, forKey: .source)
        acknowledged = try c.decodeIfPresent(Bool.self, forKey: .acknowledged) ?? false
        resolution = try c.decodeIfPresent(AnomalyResolution.self, forKey: .resolution)
        falseAlarmReason = try c.decodeIfPresent(String.self, forKey: .falseAlarmReason)
        assignedTo = try c.decodeIfPresent(String.self, forKey: .assignedTo)
        resolvedBy = try c.decodeIfPresent(String.self, forKey: .resolvedBy)
        resolvedAt = try c.decodeIfPresent(Int64.self, forKey: .resolvedAt)
        outcomeDetail = try c.decodeIfPresent(String.self, forKey: .outcomeDetail)
        actionsTaken = try c.decodeIfPresent([String].self, forKey: .actionsTaken) ?? []
    }

    private static func parseEventTime(_ raw: String) -> Date? {
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = iso.date(from: raw) { return d }
        iso.formatOptions = [.withInternetDateTime]
        if let d = iso.date(from: raw) { return d }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = .current
        f.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        return f.date(from: raw)
    }
}

/// Чем стенд наполнил ленту (`FeedSource` в Android / fleet_service).
enum FeedSource {
    static let api = "api"
    static let apiCache = "api_cache"
    static let rules = "rules"
    static let unavailable = "unavailable"

    static func isDegraded(_ source: String) -> Bool {
        source == rules || source == apiCache || source == unavailable
    }
}

struct AnomalyListResponse: Codable {
    var total: Int
    var items: [Anomaly]
    var lastScanAt: Int64?
    var feedSource: String?
    var apiUpdatedAt: Int64?
}

struct AnomalyScanRequest: Encodable {
    var vehicleIds: [String]
    var from: String
    var to: String
    var utcOffsetMinutes: Int
    var fallbackRules: Bool
}

struct ResolveRequest: Encodable {
    var resolution: AnomalyResolution?
    var reason: String?
    var utcOffsetMinutes: Int

    enum CodingKeys: String, CodingKey {
        case resolution, reason, utcOffsetMinutes
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        // Как Android: null resolution = вернуть в «новые» (поле обязательно).
        try c.encode(resolution, forKey: .resolution)
        try c.encodeIfPresent(reason, forKey: .reason)
        try c.encode(utcOffsetMinutes, forKey: .utcOffsetMinutes)
    }
}

struct FleetActivitySummary: Equatable {
    var inPark: Int
    var onLine: Int
    var standing: Int
    var offline: Int
    var problems: Int
    var known: Bool
}

enum MetricCategory: String, Codable, CaseIterable, Identifiable, Hashable {
    case fuel = "FUEL"
    case power = "POWER"
    case engine = "ENGINE"
    case motion = "MOTION"
    var id: String { rawValue }
    var title: String {
        switch self {
        case .fuel: return "Топливо"
        case .power: return "Аккумулятор"
        case .engine: return "Двигатель"
        case .motion: return "Движение"
        }
    }
}

enum TelemetryPeriod: String, CaseIterable, Identifiable {
    case h6, h24, d3, d7, custom
    var id: String { rawValue }
    var title: String {
        switch self {
        case .h6: return "6 ч"
        case .h24: return "24 ч"
        case .d3: return "3 дня"
        case .d7: return "7 дней"
        case .custom: return "Свой"
        }
    }
    var hours: Int {
        switch self {
        case .h6: return 6
        case .h24: return 24
        case .d3: return 72
        case .d7: return 168
        case .custom: return 24
        }
    }
}

struct ParameterInfo: Codable, Hashable {
    var name: String
    var caption: String
    var unit: String?
    var category: MetricCategory
}

struct ParameterColumn: Codable, Hashable {
    var parameter: ParameterInfo
    var values: [Double?]
}

struct CategoryTable: Hashable {
    var category: MetricCategory
    var timestamps: [Date]
    var columns: [ParameterColumn]
}

struct VehicleTelemetry: Hashable {
    var vehicle: Vehicle
    var from: Date
    var to: Date
    var tables: [MetricCategory: CategoryTable]
}

/// Разбор JSON стенда `GET /v1/telemetry` (camelCase, `from`/`to` без зоны).
extension VehicleTelemetry: Decodable {
    enum CodingKeys: String, CodingKey { case vehicle, from, to, tables }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        vehicle = try c.decode(Vehicle.self, forKey: .vehicle)
        from = try Self.decodeLocalDate(c, forKey: .from)
        to = try Self.decodeLocalDate(c, forKey: .to)
        let raw = try c.decodeIfPresent([String: RawCategoryTable].self, forKey: .tables) ?? [:]
        var mapped: [MetricCategory: CategoryTable] = [:]
        for (key, table) in raw {
            guard let cat = MetricCategory(rawValue: key) else { continue }
            mapped[cat] = CategoryTable(
                category: cat,
                timestamps: table.timestamps.compactMap(Self.parseLocalDate),
                columns: table.columns
            )
        }
        tables = mapped
    }

    private struct RawCategoryTable: Decodable {
        var category: MetricCategory?
        var timestamps: [String]
        var columns: [ParameterColumn]
    }

    private static func decodeLocalDate(_ c: KeyedDecodingContainer<CodingKeys>, forKey key: CodingKeys) throws -> Date {
        if let s = try? c.decode(String.self, forKey: key), let d = parseLocalDate(s) { return d }
        if let d = try? c.decode(Date.self, forKey: key) { return d }
        throw DecodingError.dataCorruptedError(forKey: key, in: c, debugDescription: "bad datetime")
    }

    static func parseLocalDate(_ raw: String) -> Date? {
        let s = raw
            .replacingOccurrences(of: "Z", with: "")
            .split(separator: "+").first
            .map(String.init) ?? raw
        let trimmed = String(s.prefix(19))
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = .current
        f.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        if let d = f.date(from: trimmed) { return d }
        f.dateFormat = "yyyy-MM-dd'T'HH:mm"
        return f.date(from: String(s.prefix(16)))
    }

    static func formatLocal(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = .current
        f.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        return f.string(from: date)
    }
}

struct DailyVehicleStats: Identifiable, Codable, Hashable {
    var id: String { "\(vehicle.id)-\(day)" }
    var vehicle: Vehicle
    var day: String
    var fuel: Double
    var idle: Double
    var mileage: Double
    var refuels: Int
    var lastSeen: String?

    enum CodingKeys: String, CodingKey {
        case vehicle, day, fuel, idle, mileage, refuels, lastSeen
    }

    init(vehicle: Vehicle, day: String, fuel: Double = 0, idle: Double = 0, mileage: Double = 0, refuels: Int = 0, lastSeen: String? = nil) {
        self.vehicle = vehicle
        self.day = day
        self.fuel = fuel
        self.idle = idle
        self.mileage = mileage
        self.refuels = refuels
        self.lastSeen = lastSeen
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        vehicle = try c.decode(Vehicle.self, forKey: .vehicle)
        if let s = try? c.decode(String.self, forKey: .day) {
            day = s
        } else {
            // date как массив / число — не ожидаем; fallback
            day = ""
        }
        fuel = try c.decodeIfPresent(Double.self, forKey: .fuel) ?? 0
        idle = try c.decodeIfPresent(Double.self, forKey: .idle) ?? 0
        mileage = try c.decodeIfPresent(Double.self, forKey: .mileage) ?? 0
        refuels = try c.decodeIfPresent(Int.self, forKey: .refuels) ?? 0
        lastSeen = try c.decodeIfPresent(String.self, forKey: .lastSeen)
    }

    /// Была ли активность в сутки (пустые дни не участвуют в % к прошлому периоду).
    var hasActivity: Bool {
        fuel > 0.01 || mileage > 0.01 || idle > 0.01 || refuels > 0
    }
}

struct WidgetStatsResponse: Codable {
    var fromDay: String
    var to: String
    var items: [DailyVehicleStats]

    enum CodingKeys: String, CodingKey {
        case fromDay = "from"
        case to
        case items
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        fromDay = try c.decodeIfPresent(String.self, forKey: .fromDay) ?? ""
        to = try c.decodeIfPresent(String.self, forKey: .to) ?? ""
        items = try c.decodeIfPresent([DailyVehicleStats].self, forKey: .items) ?? []
    }
}

struct ChatTurn: Codable, Hashable {
    var role: String
    var content: String
}

struct ChatRequest: Encodable {
    var messages: [ChatTurn]
    var utcOffsetMinutes: Int
    var anomaly: Anomaly? = nil
    var anomalyId: String? = nil
    var allowEmail: Bool = false
    var emailContacts: [EmailContact]? = nil
}

struct EmailContact: Codable, Hashable {
    var id: String
    var name: String
    var role: String
    var email: String
}

struct EmailRecipient: Codable, Hashable {
    var id: String
    var name: String
    var role: String
    var email: String
}

/// Состояние черновика письма в UI — как Android `DraftState`.
enum EmailDraftState: String, Hashable {
    case pending, sending, cancelling, sent, cancelled, expired, failed
}

struct StandEmailDraft: Identifiable, Codable, Hashable {
    var id: String
    var recipients: [EmailRecipient]
    var subject: String
    var body: String
    var expiresAt: Int64
    /// Клиентский статус: pending/sending/cancelling/sent/cancelled/failed/expired.
    var localStatus: String = "pending"
    var draftError: String? = nil
    /// Черновик из `/v2/chat` — confirm/cancel через `v2/emails` под личностью (как Android).
    var personal: Bool = false
    var personalScope: String? = nil

    enum CodingKeys: String, CodingKey {
        case id, recipients, subject, body, expiresAt, status
    }

    init(
        id: String,
        recipients: [EmailRecipient],
        subject: String,
        body: String,
        expiresAt: Int64,
        localStatus: String = "pending",
        draftError: String? = nil,
        personal: Bool = false,
        personalScope: String? = nil
    ) {
        self.id = id
        self.recipients = recipients
        self.subject = subject
        self.body = body
        self.expiresAt = expiresAt
        self.localStatus = localStatus
        self.draftError = draftError
        self.personal = personal
        self.personalScope = personalScope
    }

    func markedPersonal(scope: String) -> StandEmailDraft {
        var copy = self
        copy.personal = true
        copy.personalScope = scope
        return copy
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        recipients = try c.decode([EmailRecipient].self, forKey: .recipients)
        subject = try c.decode(String.self, forKey: .subject)
        body = try c.decode(String.self, forKey: .body)
        expiresAt = try c.decode(Int64.self, forKey: .expiresAt)
        if let status = try c.decodeIfPresent(String.self, forKey: .status), !status.isEmpty {
            localStatus = status == "draft" ? "pending" : status
        } else {
            localStatus = "pending"
        }
        draftError = nil
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(recipients, forKey: .recipients)
        try c.encode(subject, forKey: .subject)
        try c.encode(body, forKey: .body)
        try c.encode(expiresAt, forKey: .expiresAt)
        try c.encode(localStatus, forKey: .status)
    }

    /// Как Android `StandEmailDraft.uiState()`.
    var uiState: EmailDraftState {
        switch localStatus {
        case "sent": return .sent
        case "cancelled": return .cancelled
        case "sending": return .sending
        case "cancelling": return .cancelling
        case "failed": return .failed
        case "expired": return .expired
        default:
            if expiresAt > 0,
               Int64(Date().timeIntervalSince1970 * 1000) > expiresAt {
                return .expired
            }
            return .pending
        }
    }
}

struct ChatResponse: Decodable {
    var reply: String
    var drafts: [StandEmailDraft]
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        reply = try c.decode(String.self, forKey: .reply)
        drafts = try c.decodeIfPresent([StandEmailDraft].self, forKey: .drafts) ?? []
    }
    enum CodingKeys: String, CodingKey { case reply, drafts }
}

/// Локальный черновик письма (без стенда) — как Android `EmailDraft`.
struct LocalEmailDraft: Hashable {
    var recipientRole: String
    var recipientName: String?
    var recipientEmail: String?
    var subject: String
    var body: String
}

/// Предложение назначить случай — как Android `AssignSuggestion`.
struct AssignSuggestion: Hashable {
    var anomalyId: String
    var assigneeName: String
    var assigneeRole: String
}

struct ChatReply {
    var text: String
    var drafts: [StandEmailDraft] = []
    var openAnomalyId: String? = nil
    var actionLabel: String? = nil
    var emailDraft: LocalEmailDraft? = nil
    var assignable: AssignSuggestion? = nil
}

struct EmailResult: Decodable {
    var id: String
    var status: String
    var sentAt: Int64?

    init(id: String, status: String, sentAt: Int64? = nil) {
        self.id = id
        self.status = status
        self.sentAt = sentAt
    }
}

struct EmailConfirmation: Encodable {
    var emailContacts: [EmailContact]?
}

/// `POST /v1/anomalies/import`.
struct AnomalyImportItem: Encodable {
    var localId: String
    var vehicleId: String
    var vehicleName: String
    var kind: String
    var parameterName: String?
    var title: String
    var eventTime: String
    var resolution: AnomalyResolution?
    var reason: String?
}

struct AnomalyImportRequest: Encodable {
    var utcOffsetMinutes: Int
    var items: [AnomalyImportItem]
}

struct AnomalyImportUnmatched: Decodable, Hashable {
    var localId: String
    var vehicleId: String
    var vehicleName: String
    var title: String
    var eventTime: String
    var why: String
}

struct AnomalyImportResponse: Decodable {
    var decisions: Int
    var applied: Int
    var alreadyResolved: Int
    var unmatched: [AnomalyImportUnmatched]
    var restored: Int
    var notFound: Int
    var scanErrors: [String]

    enum CodingKeys: String, CodingKey {
        case decisions, applied, alreadyResolved, unmatched, restored, notFound, scanErrors
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        decisions = try c.decodeIfPresent(Int.self, forKey: .decisions) ?? 0
        applied = try c.decodeIfPresent(Int.self, forKey: .applied) ?? 0
        alreadyResolved = try c.decodeIfPresent(Int.self, forKey: .alreadyResolved) ?? 0
        unmatched = try c.decodeIfPresent([AnomalyImportUnmatched].self, forKey: .unmatched) ?? []
        restored = try c.decodeIfPresent(Int.self, forKey: .restored) ?? 0
        notFound = try c.decodeIfPresent(Int.self, forKey: .notFound) ?? 0
        scanErrors = try c.decodeIfPresent([String].self, forKey: .scanErrors) ?? []
    }

    init(
        decisions: Int = 0,
        applied: Int = 0,
        alreadyResolved: Int = 0,
        unmatched: [AnomalyImportUnmatched] = [],
        restored: Int = 0,
        notFound: Int = 0,
        scanErrors: [String] = []
    ) {
        self.decisions = decisions
        self.applied = applied
        self.alreadyResolved = alreadyResolved
        self.unmatched = unmatched
        self.restored = restored
        self.notFound = notFound
        self.scanErrors = scanErrors
    }

    mutating func merge(_ other: AnomalyImportResponse) {
        decisions += other.decisions
        applied += other.applied
        alreadyResolved += other.alreadyResolved
        unmatched += other.unmatched
        restored += other.restored
        notFound += other.notFound
        scanErrors += other.scanErrors
    }
}

struct ImportReport: Codable, Hashable {
    var at: Int64
    var sent: Int
    var applied: Int
    var alreadyResolved: Int
    var unmatched: Int
    var failedVehicles: [String]
    var scanErrors: [String]
}

struct StaffContact: Identifiable, Codable, Hashable {
    var id: String
    var name: String
    var role: String
    var phone: String
    var email: String

    init(id: String = UUID().uuidString, name: String, role: String, phone: String = "", email: String = "") {
        self.id = id
        self.name = name
        self.role = role
        self.phone = phone
        self.email = email
    }

    var label: String { "\(name) · \(role)" }

    var emailContact: EmailContact? {
        let e = email.trimmingCharacters(in: .whitespaces)
        guard !e.isEmpty else { return nil }
        return EmailContact(id: id, name: name, role: role, email: e)
    }
}

struct ChatMessage: Identifiable, Hashable {
    var id = UUID()
    var role: Role
    var text: String
    var createdAt = Date()
    var isError: Bool = false
    var drafts: [StandEmailDraft] = []
    var openAnomalyId: String? = nil
    var actionLabel: String? = nil
    var emailDraft: LocalEmailDraft? = nil
    var assignable: AssignSuggestion? = nil

    enum Role: String { case user, assistant, system }
}

struct TelegramLinkRequest: Encodable {
    var deviceId: String
    var schemaName: String
    var utcOffsetMinutes: Int
}

struct TelegramLink: Decodable {
    var url: String
    var expiresAt: Int64
}

struct TelegramPairRequest: Encodable {
    var deviceId: String
    var schemaName: String
    var utcOffsetMinutes: Int
    var code: String
}

struct TelegramReportSettings: Codable, Hashable {
    var daily: Bool
    var dailyTime: String
    var weekdaysOnly: Bool
    var whenEmpty: Bool
    var weekly: Bool
    var weeklyDay: Int
    var weeklyTime: String

    static let `default` = TelegramReportSettings(
        daily: true,
        dailyTime: "09:30",
        weekdaysOnly: false,
        whenEmpty: true,
        weekly: true,
        weeklyDay: 1,
        weeklyTime: "09:30"
    )

    init(
        daily: Bool = true,
        dailyTime: String = "09:30",
        weekdaysOnly: Bool = false,
        whenEmpty: Bool = true,
        weekly: Bool = true,
        weeklyDay: Int = 1,
        weeklyTime: String = "09:30"
    ) {
        self.daily = daily
        self.dailyTime = dailyTime
        self.weekdaysOnly = weekdaysOnly
        self.whenEmpty = whenEmpty
        self.weekly = weekly
        self.weeklyDay = weeklyDay
        self.weeklyTime = weeklyTime
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        daily = try c.decodeIfPresent(Bool.self, forKey: .daily) ?? true
        dailyTime = try c.decodeIfPresent(String.self, forKey: .dailyTime) ?? "09:30"
        weekdaysOnly = try c.decodeIfPresent(Bool.self, forKey: .weekdaysOnly) ?? false
        whenEmpty = try c.decodeIfPresent(Bool.self, forKey: .whenEmpty) ?? true
        weekly = try c.decodeIfPresent(Bool.self, forKey: .weekly) ?? true
        weeklyDay = try c.decodeIfPresent(Int.self, forKey: .weeklyDay) ?? 1
        weeklyTime = try c.decodeIfPresent(String.self, forKey: .weeklyTime) ?? "09:30"
    }

    enum CodingKeys: String, CodingKey {
        case daily, dailyTime, weekdaysOnly, whenEmpty, weekly, weeklyDay, weeklyTime
    }
}

struct TelegramSubscription: Codable, Hashable {
    var vehicleIds: [String]?
    var warnings: Bool
    var info: Bool
    var dailyLimit: Int?
    var quietFromHour: Int?
    var quietToHour: Int?
    var mutedKinds: [String]
    var repeatHours: Int?
    var reports: TelegramReportSettings
    var combineSchemas: Bool

    static let `default` = TelegramSubscription(
        vehicleIds: nil,
        warnings: true,
        info: false,
        dailyLimit: 3,
        quietFromHour: 22,
        quietToHour: 7,
        mutedKinds: [],
        repeatHours: nil,
        reports: .default,
        combineSchemas: false
    )

    enum CodingKeys: String, CodingKey {
        case vehicleIds, warnings, info, dailyLimit, quietFromHour, quietToHour, mutedKinds, repeatHours, reports, combineSchemas
    }

    init(
        vehicleIds: [String]? = nil,
        warnings: Bool = true,
        info: Bool = false,
        dailyLimit: Int? = 3,
        quietFromHour: Int? = 22,
        quietToHour: Int? = 7,
        mutedKinds: [String] = [],
        repeatHours: Int? = nil,
        reports: TelegramReportSettings = .default,
        combineSchemas: Bool = false
    ) {
        self.vehicleIds = vehicleIds
        self.warnings = warnings
        self.info = info
        self.dailyLimit = dailyLimit
        self.quietFromHour = quietFromHour
        self.quietToHour = quietToHour
        self.mutedKinds = mutedKinds
        self.repeatHours = repeatHours
        self.reports = reports
        self.combineSchemas = combineSchemas
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        vehicleIds = try c.decodeIfPresent([String].self, forKey: .vehicleIds)
        warnings = try c.decodeIfPresent(Bool.self, forKey: .warnings) ?? true
        info = try c.decodeIfPresent(Bool.self, forKey: .info) ?? false
        dailyLimit = try c.decodeIfPresent(Int.self, forKey: .dailyLimit)
        quietFromHour = try c.decodeIfPresent(Int.self, forKey: .quietFromHour)
        quietToHour = try c.decodeIfPresent(Int.self, forKey: .quietToHour)
        mutedKinds = try c.decodeIfPresent([String].self, forKey: .mutedKinds) ?? []
        repeatHours = try c.decodeIfPresent(Int.self, forKey: .repeatHours)
        reports = try c.decodeIfPresent(TelegramReportSettings.self, forKey: .reports) ?? .default
        combineSchemas = try c.decodeIfPresent(Bool.self, forKey: .combineSchemas) ?? false
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        // null = все машины (как Android explicitNulls).
        if let vehicleIds {
            try c.encode(vehicleIds, forKey: .vehicleIds)
        } else {
            try c.encodeNil(forKey: .vehicleIds)
        }
        try c.encode(warnings, forKey: .warnings)
        try c.encode(info, forKey: .info)
        if let dailyLimit {
            try c.encode(dailyLimit, forKey: .dailyLimit)
        } else {
            try c.encodeNil(forKey: .dailyLimit)
        }
        if let quietFromHour {
            try c.encode(quietFromHour, forKey: .quietFromHour)
        } else {
            try c.encodeNil(forKey: .quietFromHour)
        }
        if let quietToHour {
            try c.encode(quietToHour, forKey: .quietToHour)
        } else {
            try c.encodeNil(forKey: .quietToHour)
        }
        try c.encode(mutedKinds, forKey: .mutedKinds)
        if let repeatHours {
            try c.encode(repeatHours, forKey: .repeatHours)
        } else {
            try c.encodeNil(forKey: .repeatHours)
        }
        try c.encode(reports, forKey: .reports)
        try c.encode(combineSchemas, forKey: .combineSchemas)
    }
}

struct TelegramChat: Identifiable, Codable, Hashable {
    var chatId: String
    var schemaName: String
    var userName: String
    var linkedAt: Int64
    var title: String?
    var subscription: TelegramSubscription

    var id: String { chatId }

    enum CodingKeys: String, CodingKey {
        case chatId, schemaName, userName, linkedAt, title, subscription
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        chatId = try c.decode(String.self, forKey: .chatId)
        schemaName = try c.decode(String.self, forKey: .schemaName)
        userName = try c.decode(String.self, forKey: .userName)
        linkedAt = try c.decode(Int64.self, forKey: .linkedAt)
        title = try c.decodeIfPresent(String.self, forKey: .title)
        subscription = try c.decodeIfPresent(TelegramSubscription.self, forKey: .subscription) ?? .default
    }
}

struct TelegramChats: Decodable {
    var configured: Bool
    var botUrl: String?
    var chats: [TelegramChat]
    var vehiclesError: String?
}

enum VehicleActivity: String {
    case onLine, standing, offline, unknown

    var title: String {
        switch self {
        case .onLine: return "На линии"
        case .standing: return "Стоит"
        case .offline: return "Нет связи"
        case .unknown: return "Нет данных"
        }
    }

    /// Значения стенда `GET /v1/fleet/activity` (ON_LINE / STOPPED / OFFLINE).
    static func fromStand(_ raw: String) -> VehicleActivity {
        switch raw.uppercased() {
        case "ON_LINE": return .onLine
        case "STOPPED": return .standing
        case "OFFLINE": return .offline
        default: return .unknown
        }
    }
}

/// Ответ `GET /v1/fleet/activity` — активность парка одним запросом.
struct FleetActivityResponse: Decodable {
    var lookbackHours: Int
    var updatedAt: Date
    var vehicles: [FleetVehicleActivity]

    enum CodingKeys: String, CodingKey { case lookbackHours, updatedAt, vehicles }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        lookbackHours = try c.decode(Int.self, forKey: .lookbackHours)
        let rawAt = try c.decode(String.self, forKey: .updatedAt)
        updatedAt = VehicleTelemetry.parseLocalDate(rawAt) ?? Date()
        vehicles = try c.decode([FleetVehicleActivity].self, forKey: .vehicles)
    }
}

struct FleetVehicleActivity: Decodable {
    var id: String
    var activity: String
    var lastContact: Date?

    enum CodingKeys: String, CodingKey { case id, activity, lastContact }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        activity = try c.decode(String.self, forKey: .activity)
        if let s = try c.decodeIfPresent(String.self, forKey: .lastContact) {
            lastContact = VehicleTelemetry.parseLocalDate(s)
        } else {
            lastContact = nil
        }
    }
}

enum WidgetPeriod: String, CaseIterable, Identifiable {
    case day, week, month, quarter, custom
    var id: String { rawValue }
    var title: String {
        switch self {
        case .day: return "День"
        case .week: return "Неделя"
        case .month: return "Месяц"
        case .quarter: return "3 месяца"
        case .custom: return "Свой"
        }
    }
    var bucketDays: Int {
        switch self {
        case .day: return 1
        case .week: return 7
        case .month: return 30
        case .quarter: return 90
        case .custom: return 14
        }
    }
}

enum HomeWidgetKind: String, CaseIterable, Identifiable {
    case idle, fuel, fuelTrucks = "fuel_trucks", mileage, refuels, standing, alarms, overconsumers, offline
    var id: String { rawValue }
    var title: String {
        switch self {
        case .idle: return "Простой с мотором"
        case .fuel: return "Расход топлива"
        case .fuelTrucks: return "Топливо · грузовые"
        case .mileage: return "Пробег"
        case .refuels: return "Заправки"
        case .standing: return "Без движения"
        case .alarms: return "Тревоги подтвердились"
        case .overconsumers: return "Кто перерасходует"
        case .offline: return "Кто молчит"
        }
    }
    var subtitle: String {
        switch self {
        case .idle: return "Сколько часов впустую с зажиганием"
        case .fuel: return "Тратим больше, чем обычно?"
        case .fuelTrucks: return "Расход топлива у грузовых машин"
        case .mileage: return "Километраж по данным скорости"
        case .refuels: return "Число заправок по датчику уровня"
        case .standing: return "Сейчас стоят без движения"
        case .alarms: return "Сколько тревог были настоящими"
        case .overconsumers: return "Какая машина жжёт больше нормы?"
        case .offline: return "Какие машины не на связи"
        }
    }

    /// Как Android `WidgetType.wide`: широкие на всю ширину, узкие — по две в ряд.
    /// На iPhone half-width давит длинные заголовки («Простой с мотором») — idle/alarms/offline тоже wide.
    var isWide: Bool {
        switch self {
        case .fuel, .fuelTrucks, .overconsumers, .idle, .alarms, .offline: return true
        case .mileage, .refuels, .standing: return false
        }
    }
}

enum FalseAlarmReasons {
    static let all = ["Штатная работа", "Ошибка датчика", "Уже известно", "Другое"]
}

struct OverconsumerRow: Identifiable, Hashable {
    var id: String
    var name: String
    var ratePer100Km: Double
    var excessPercent: Double
}

struct OverconsumersReport: Hashable {
    var medianRate: Double?
    var rows: [OverconsumerRow]
}

struct OfflineEntry: Identifiable, Hashable {
    var id: String
    var name: String
    var status: String
}

struct OfflineSummary: Hashable {
    var count: Int
    var silent: [OfflineEntry]
}

enum WidgetAnalytics {
    static func overconsumers(
        items: [DailyVehicleStats],
        dayCount: Int,
        rangeEnd: Date = Date(),
        minKm: Double = 5,
        threshold: Double = 0.15
    ) -> OverconsumersReport {
        let window = Set(WidgetStatsMath.calendarDayKeys(ending: rangeEnd, count: max(1, dayCount)))
        var acc: [String: (vehicle: Vehicle, fuel: Double, km: Double)] = [:]
        for item in items where window.contains(item.day) {
            guard item.mileage > 0.01 else { continue } // Android ACTIVITY_EPS
            var cur = acc[item.vehicle.id] ?? (item.vehicle, 0, 0)
            cur.fuel += max(0, item.fuel)
            cur.km += item.mileage
            acc[item.vehicle.id] = cur
        }
        let rates: [(id: String, name: String, rate: Double)] = acc.values.compactMap { row in
            guard row.km >= minKm, row.fuel > 0 else { return nil }
            return (row.vehicle.id, row.vehicle.listName, row.fuel / row.km * 100)
        }
        guard !rates.isEmpty else { return OverconsumersReport(medianRate: nil, rows: []) }
        let sorted = rates.map(\.rate).sorted()
        let median = medianOf(sorted)
        guard median > 0 else { return OverconsumersReport(medianRate: nil, rows: []) }
        let rows = rates.compactMap { row -> OverconsumerRow? in
            let excess = (row.rate - median) / median
            guard excess >= threshold else { return nil }
            return OverconsumerRow(id: row.id, name: row.name, ratePer100Km: row.rate, excessPercent: excess * 100)
        }.sorted { $0.excessPercent > $1.excessPercent }
        return OverconsumersReport(medianRate: median, rows: rows)
    }

    /// «Без связи» — freshness 45 мин, как Android `FleetWeek.offline` / `FRESHNESS`.
    /// При наличии `liveLastContact` берём его (свежее, чем lastSeen в суточных статах).
    static func offline(
        items: [DailyVehicleStats],
        vehicles: [Vehicle],
        liveLastContact: [String: Date] = [:],
        now: Date = Date()
    ) -> OfflineSummary {
        let freshness = VehicleLiveStatsMath.freshness
        let byVehicle = Dictionary(grouping: items, by: \.vehicle.id)
        // Как Android FleetWeek.offline(serverItems): только машины из суточных статов —
        // иначе весь парк без строк widget-stats попадает в «молчит» ложно.
        let ids = Set(byVehicle.keys)
        var silent: [OfflineEntry] = []
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.timeZone = .current
        df.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        for id in ids {
            let rows = byVehicle[id] ?? []
            let name = rows.first?.vehicle.listName
                ?? vehicles.first(where: { $0.id == id })?.listName
                ?? id
            let lastSeenRaw = rows.compactMap(\.lastSeen).max()
            let lastDate: Date? = {
                if let live = liveLastContact[id] { return live }
                if let raw = lastSeenRaw {
                    if let d = df.date(from: String(raw.prefix(19))) { return d }
                    df.dateFormat = "yyyy-MM-dd'T'HH:mm"
                    if let d = df.date(from: String(raw.prefix(16))) { return d }
                    df.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
                }
                // Не подставляем полночь дня — это завышает «давность» и плодит ложных молчунов.
                return nil
            }()
            if let lastDate, now.timeIntervalSince(lastDate) <= freshness { continue }
            let status: String
            if let lastDate {
                let hours = Int(now.timeIntervalSince(lastDate) / 3600)
                status = hours < 1
                    ? "молчит \(max(1, Int(now.timeIntervalSince(lastDate) / 60))) мин"
                    : "молчит \(hours) ч"
            } else {
                status = "нет свежих данных"
            }
            silent.append(OfflineEntry(id: id, name: name, status: status))
        }
        silent.sort { $0.status > $1.status }
        return OfflineSummary(count: silent.count, silent: silent)
    }

    /// Для карточки на главной — первые 3.
    static func offlinePreview(
        items: [DailyVehicleStats],
        vehicles: [Vehicle],
        liveLastContact: [String: Date] = [:],
        now: Date = Date()
    ) -> OfflineSummary {
        let full = offline(items: items, vehicles: vehicles, liveLastContact: liveLastContact, now: now)
        return OfflineSummary(count: full.count, silent: Array(full.silent.prefix(3)))
    }

    static func confirmedAlarms(anomalies: [Anomaly]) -> (confirmed: Int, decided: Int) {
        let decided = anomalies.filter { $0.resolution == .confirmed || $0.resolution == .falseAlarm }
        let confirmed = decided.filter { $0.resolution == .confirmed }.count
        return (confirmed, decided.count)
    }

    private static func medianOf(_ sorted: [Double]) -> Double {
        guard !sorted.isEmpty else { return 0 }
        let mid = sorted.count / 2
        if sorted.count % 2 == 0 { return (sorted[mid - 1] + sorted[mid]) / 2 }
        return sorted[mid]
    }
}

struct TelegramIdentityLink: Decodable, Identifiable, Hashable {
    var chatId: String
    var expiresAt: Int64
    var id: String { chatId }
}

struct EmptyJSON: Encodable {}

struct BackgroundAccessStatus: Decodable {
    var enabled: Bool
    var registered: Bool
    var tokenActive: Bool
    var tokenSince: Int64?
    var passwordStored: Bool
    var lastOkAt: Int64?
    var lastError: String?
    var lastScanAt: Int64?
    var intervalMinutes: Double
    var windowHours: Int

    enum CodingKeys: String, CodingKey {
        case enabled, registered, tokenActive, tokenSince, passwordStored
        case lastOkAt, lastError, lastScanAt, intervalMinutes, windowHours
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try c.decode(Bool.self, forKey: .enabled)
        registered = try c.decode(Bool.self, forKey: .registered)
        tokenActive = try c.decodeIfPresent(Bool.self, forKey: .tokenActive) ?? false
        tokenSince = try c.decodeIfPresent(Int64.self, forKey: .tokenSince)
        passwordStored = try c.decodeIfPresent(Bool.self, forKey: .passwordStored) ?? false
        lastOkAt = try c.decodeIfPresent(Int64.self, forKey: .lastOkAt)
        lastError = try c.decodeIfPresent(String.self, forKey: .lastError)
        lastScanAt = try c.decodeIfPresent(Int64.self, forKey: .lastScanAt)
        intervalMinutes = try c.decodeIfPresent(Double.self, forKey: .intervalMinutes) ?? 15
        windowHours = try c.decodeIfPresent(Int.self, forKey: .windowHours) ?? 3
    }
}

struct BackgroundAccessRequest: Encodable {
    var deviceId: String
    var utcOffsetMinutes: Int
    var savePassword: Bool
    var password: String?
}

struct BackgroundDeviceRequest: Encodable {
    var deviceId: String
}

/// `POST /v1/notifications/claim` — одно push на пользователя между устройствами.
struct NotificationClaimRequest: Encodable {
    var deviceId: String
    var ids: [String]
}

struct NotificationClaimResponse: Decodable {
    var ids: [String]
}

struct WidgetPoint: Identifiable, Hashable {
    var id: String { label }
    var label: String
    var value: Double
}
