import Foundation

/// Клиент API Антифрод 1 курса (Petrovich AI) по новому контракту:
/// `POST /api/v1/auth/login` → cookie `petrovich_session` (HTTP Basic больше не работает).
///
/// Основной путь приложения — лента со стенда (`GET /v1/anomalies`); стенд ходит в AI сам
/// (`FS_PETROVICH_AI_*`). Этот клиент — для отладки и опционального прямого доступа.
actor PetrovichAiClient {
    private let baseURL: URL
    private let username: String
    private let password: String
    private let session: URLSession
    private var cookie: String?

    init(
        baseURL: URL = AppConfig.petrovichAiURL,
        username: String,
        password: String,
        session: URLSession = .shared
    ) {
        self.baseURL = baseURL
        self.username = username
        self.password = password
        self.session = session
    }

    struct AuthMe: Decodable {
        var username: String
        var fullName: String?
        var role: String?
    }

    struct AnomalyEvent: Decodable, Identifiable {
        var id: Int64
        var vehicleId: Int
        var vehicle: String
        var kind: String
        var title: String
        var severity: String
        var status: String
        var startedAt: String
        var endedAt: String?
        var volumeL: Double?
        var metric: Double?
        var metricUnit: String?

        enum CodingKeys: String, CodingKey {
            case id, vehicle, kind, title, severity, status
            case vehicleId = "vehicle_id"
            case startedAt = "started_at"
            case endedAt = "ended_at"
            case volumeL = "volume_l"
            case metric
            case metricUnit = "metric_unit"
        }
    }

    struct EventsResponse: Decodable {
        var total: Int
        var items: [AnomalyEvent]
    }

    func health() async throws -> Bool {
        let url = baseURL.appendingPathComponent("health")
        let (data, response) = try await session.data(from: url)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else { return false }
        if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let status = obj["status"] as? String {
            return status == "ok"
        }
        return true
    }

    func me() async throws -> AuthMe {
        try await authorizedGet(path: "api/v1/auth/me", as: AuthMe.self)
    }

    func events(dateFrom: String, dateTo: String, limit: Int = 200, offset: Int = 0) async throws -> EventsResponse {
        try await authorizedGet(
            path: "api/v1/anomaly-events",
            query: [
                "date_from": dateFrom,
                "date_to": dateTo,
                "status": "new",
                "synthetic": "include",
                "limit": "\(limit)",
                "offset": "\(offset)",
            ],
            as: EventsResponse.self
        )
    }

    /// События ленты → модель приложения (как Android `AnomalyEventOut.toAnomaly`).
    func loadAnomalies(dateFrom: String, dateTo: String) async throws -> [Anomaly] {
        var all: [Anomaly] = []
        var offset = 0
        while true {
            let page = try await events(dateFrom: dateFrom, dateTo: dateTo, limit: 200, offset: offset)
            all += page.items.map { $0.toAnomaly() }
            offset += page.items.count
            if offset >= page.total || page.items.isEmpty || offset >= 2000 { break }
        }
        return all
    }

    private func authorizedGet<T: Decodable>(
        path: String,
        query: [String: String] = [:],
        as type: T.Type
    ) async throws -> T {
        if cookie == nil {
            try await login()
        }
        var (code, data) = try await get(path: path, query: query, cookie: cookie)
        if code == 401 {
            try await login()
            (code, data) = try await get(path: path, query: query, cookie: cookie)
        }
        guard (200..<300).contains(code) else {
            let detail = String(data: data, encoding: .utf8) ?? "ошибка \(code)"
            if code == 401 {
                throw StandError.http(401, "API аномалий не принял логин/пароль — проверьте их в настройках")
            }
            throw StandError.http(code, detail)
        }
        return try StandJSON.decode(T.self, from: data)
    }

    private func login() async throws {
        guard !username.trimmingCharacters(in: .whitespaces).isEmpty, !password.isEmpty else {
            throw StandError.http(401, "В настройках не заданы логин/пароль API детекции аномалий")
        }
        let url = join(path: "api/v1/auth/login")
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("", forHTTPHeaderField: "Cookie")
        struct Body: Encodable { var username: String; var password: String }
        req.httpBody = try StandJSON.encode(Body(username: username.trimmingCharacters(in: .whitespaces), password: password))
        let (_, response) = try await session.data(for: req)
        guard let http = response as? HTTPURLResponse else {
            throw StandError.unavailable
        }
        if http.statusCode == 401 {
            throw StandError.http(401, "API аномалий не принял логин/пароль — проверьте их в настройках")
        }
        guard (200..<300).contains(http.statusCode) else {
            throw StandError.http(http.statusCode, "API аномалий ответил ошибкой \(http.statusCode) при входе")
        }
        guard let setCookie = http.value(forHTTPHeaderField: "Set-Cookie") else {
            throw StandError.http(200, "API аномалий не выдал сессию после входа")
        }
        let value = setCookie.split(separator: ";").first.map(String.init)?.trimmingCharacters(in: .whitespaces) ?? ""
        guard value.hasPrefix("petrovich_session=") else {
            throw StandError.http(200, "API аномалий не выдал сессию после входа")
        }
        cookie = value
    }

    private func get(path: String, query: [String: String], cookie: String?) async throws -> (Int, Data) {
        var comps = URLComponents(url: join(path: path), resolvingAgainstBaseURL: false)!
        if !query.isEmpty {
            comps.queryItems = query.map { URLQueryItem(name: $0.key, value: $0.value) }
        }
        var req = URLRequest(url: comps.url!)
        if let cookie {
            req.setValue(cookie, forHTTPHeaderField: "Cookie")
        }
        let (data, response) = try await session.data(for: req)
        return ((response as? HTTPURLResponse)?.statusCode ?? 0, data)
    }

    private func join(path: String) -> URL {
        let base = baseURL.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let p = path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return URL(string: base + "/" + p)!
    }
}

private extension PetrovichAiClient.AnomalyEvent {
    func toAnomaly() -> Anomaly {
        let titles: [String: String] = [
            "fuel_drain": "Слив топлива",
            "towing": "Буксировка",
            "speed_without_movement": "Скорость без движения",
            "telemetry_gap": "Разрыв телеметрии",
            "data_gap": "Пропуск данных",
            "data_gap_channel_unavailable": "Нет данных с датчика",
            "data_gap_all_channels_unavailable": "Машина не на связи",
            "data_gap_signal_unavailable": "Нет сигнала",
            "data_gap_gps_unavailable": "Нет GPS",
        ]
        let displayTitle = titles[kind] ?? (title.isEmpty ? kind : title)
        let sev: AnomalySeverity
        switch severity {
        case "high": sev = .critical
        case "med": sev = .warning
        default: sev = .info
        }
        let resolution: AnomalyResolution?
        switch status {
        case "confirmed": resolution = .confirmed
        case "dismissed": resolution = .falseAlarm
        default: resolution = nil
        }
        return Anomaly(
            id: "api|\(kind)|\(id)",
            vehicleId: String(vehicleId),
            vehicleName: vehicle,
            parameterName: kind,
            parameterCaption: kind,
            eventTime: startedAt,
            severity: sev,
            title: displayTitle,
            description: displayTitle,
            value: volumeL ?? metric,
            source: "API Петрович AI",
            resolution: resolution
        )
    }
}
