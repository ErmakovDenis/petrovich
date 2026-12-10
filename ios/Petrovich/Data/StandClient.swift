import Foundation

enum StandError: LocalizedError {
    case http(Int, String)
    case notConfigured
    case unavailable

    var errorDescription: String? {
        switch self {
        case .http(_, let detail): return detail
        case .notConfigured: return "Стенд не настроен"
        case .unavailable: return "Стенд недоступен: проверьте адрес в настройках и сеть"
        }
    }
}

struct StandCredentials: Equatable {
    var token: String
    var schemaId: String
    var userName: String
}

/// HTTP к fleet_service — те же заголовки, что Android `StandClient`:
/// `Authorization: Bearer`, `X-Schema-Id`, `X-User-Name`.
actor StandClient {
    static let longTimeoutSeconds: TimeInterval = 300
    static let defaultTimeoutSeconds: TimeInterval = 120

    private var baseURL: URL
    private var credentials: StandCredentials
    /// При 401 — новый токен AutoGRAPH (как повтор Login на Android).
    private var refreshSession: (() async throws -> StandCredentials)?
    private let session: URLSession

    init(
        baseURL: URL,
        credentials: StandCredentials,
        refreshSession: (() async throws -> StandCredentials)? = nil,
        session: URLSession? = nil
    ) {
        self.baseURL = baseURL
        self.credentials = credentials
        self.refreshSession = refreshSession
        if let session {
            self.session = session
        } else {
            let cfg = URLSessionConfiguration.ephemeral
            cfg.timeoutIntervalForRequest = Self.defaultTimeoutSeconds
            cfg.timeoutIntervalForResource = Self.longTimeoutSeconds
            self.session = URLSession(configuration: cfg)
        }
    }

    func update(baseURL: URL, credentials: StandCredentials) {
        self.baseURL = baseURL
        self.credentials = credentials
    }

    func setRefresh(_ refresh: (() async throws -> StandCredentials)?) {
        self.refreshSession = refresh
    }

    func get<T: Decodable>(
        _ path: String,
        query: [String: String] = [:],
        as type: T.Type,
        readTimeoutSeconds: TimeInterval? = nil,
        schemaId: String? = nil
    ) async throws -> T {
        let data = try await call(
            path: path, method: "GET", query: query, body: nil,
            readTimeoutSeconds: readTimeoutSeconds, schemaId: schemaId
        )
        return try StandJSON.decode(T.self, from: data)
    }

    func getData(
        _ path: String,
        query: [String: String] = [:],
        readTimeoutSeconds: TimeInterval? = nil,
        schemaId: String? = nil
    ) async throws -> Data {
        try await call(
            path: path, method: "GET", query: query, body: nil,
            readTimeoutSeconds: readTimeoutSeconds, schemaId: schemaId
        )
    }

    func postJSON<T: Decodable>(
        _ path: String,
        body: some Encodable,
        as type: T.Type,
        readTimeoutSeconds: TimeInterval? = nil,
        schemaId: String? = nil
    ) async throws -> T {
        let data = try StandJSON.encode(body)
        let raw = try await call(
            path: path, method: "POST", query: [:], body: data,
            readTimeoutSeconds: readTimeoutSeconds, schemaId: schemaId
        )
        return try StandJSON.decode(T.self, from: raw)
    }

    func postRaw(
        _ path: String,
        body: Data,
        readTimeoutSeconds: TimeInterval? = nil,
        schemaId: String? = nil
    ) async throws -> Data {
        try await call(
            path: path, method: "POST", query: [:], body: body,
            readTimeoutSeconds: readTimeoutSeconds, schemaId: schemaId
        )
    }

    /// POST с сегментами пути (id с `|` / `:` не ломаются).
    func postSegmentsJSON<T: Decodable>(
        _ segments: [String],
        body: some Encodable,
        as type: T.Type,
        readTimeoutSeconds: TimeInterval? = nil,
        schemaId: String? = nil
    ) async throws -> T {
        let data = try StandJSON.encode(body)
        let raw = try await call(
            segments: segments, method: "POST", query: [:], body: data,
            readTimeoutSeconds: readTimeoutSeconds, schemaId: schemaId
        )
        return try StandJSON.decode(T.self, from: raw)
    }

    func postSegmentsRaw(
        _ segments: [String],
        body: Data = Data("{}".utf8),
        readTimeoutSeconds: TimeInterval? = nil,
        schemaId: String? = nil
    ) async throws -> Data {
        try await call(
            segments: segments, method: "POST", query: [:], body: body,
            readTimeoutSeconds: readTimeoutSeconds, schemaId: schemaId
        )
    }

    private func call(
        path: String,
        method: String,
        query: [String: String],
        body: Data?,
        readTimeoutSeconds: TimeInterval?,
        schemaId: String? = nil
    ) async throws -> Data {
        let segments = path.split(separator: "/").map(String.init).filter { !$0.isEmpty }
        return try await call(
            segments: segments, method: method, query: query, body: body,
            readTimeoutSeconds: readTimeoutSeconds, schemaId: schemaId
        )
    }

    private func call(
        segments: [String],
        method: String,
        query: [String: String],
        body: Data?,
        readTimeoutSeconds: TimeInterval?,
        schemaId: String? = nil
    ) async throws -> Data {
        var overloadRetries = 0
        var creds = credentials
        if let schemaId {
            creds.schemaId = schemaId
        }
        while true {
            var (code, data, retryAfter) = try await send(
                segments: segments, method: method, query: query, body: body, creds: creds,
                readTimeoutSeconds: readTimeoutSeconds
            )
            if code == 401, let refreshSession {
                let next = try await refreshSession()
                credentials = next
                creds = next
                if let schemaId {
                    creds.schemaId = schemaId
                }
                (code, data, retryAfter) = try await send(
                    segments: segments, method: method, query: query, body: body, creds: creds,
                    readTimeoutSeconds: readTimeoutSeconds
                )
            }
            if code == 503, overloadRetries < 2 {
                // Admission / очередь AutoGRAPH — подождать Retry-After и повторить.
                let wait = min(60, max(1, retryAfter ?? 5))
                try await Task.sleep(nanoseconds: UInt64(wait) * 1_000_000_000)
                overloadRetries += 1
                continue
            }
            switch code {
            case 200:
                return data
            case 401:
                throw StandError.http(401, "Стенд не принял сессию AutoGRAPH — войдите заново в настройках")
            default:
                let detail = Self.detail(from: data) ?? "Стенд ответил ошибкой \(code)"
                throw StandError.http(code, detail)
            }
        }
    }

    private func send(
        segments: [String],
        method: String,
        query: [String: String],
        body: Data?,
        creds: StandCredentials,
        readTimeoutSeconds: TimeInterval?
    ) async throws -> (Int, Data, Int?) {
        guard var comps = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) else {
            throw StandError.notConfigured
        }
        let basePath = comps.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        var parts: [String] = []
        if !basePath.isEmpty { parts.append(contentsOf: basePath.split(separator: "/").map(String.init)) }
        parts.append(contentsOf: segments)
        comps.path = "/" + parts.joined(separator: "/")
        if !query.isEmpty {
            comps.queryItems = query.map { URLQueryItem(name: $0.key, value: $0.value) }
        }
        guard let url = comps.url else { throw StandError.notConfigured }

        var req = URLRequest(url: url)
        req.httpMethod = method
        req.timeoutInterval = readTimeoutSeconds ?? Self.defaultTimeoutSeconds
        req.setValue("Bearer \(creds.token)", forHTTPHeaderField: "Authorization")
        req.setValue(creds.schemaId, forHTTPHeaderField: "X-Schema-Id")
        if !creds.userName.isEmpty {
            let encoded = creds.userName.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed)?
                .replacingOccurrences(of: "+", with: "%20") ?? creds.userName
            req.setValue(encoded, forHTTPHeaderField: "X-User-Name")
        }
        req.setValue("Petrovich-iOS", forHTTPHeaderField: "User-Agent")
        if let body {
            req.httpBody = body
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        do {
            let (data, response) = try await session.data(for: req)
            let http = response as? HTTPURLResponse
            let code = http?.statusCode ?? 0
            let retryAfter = http?.value(forHTTPHeaderField: "Retry-After").flatMap(Int.init)
            return (code, data, retryAfter)
        } catch {
            throw StandError.unavailable
        }
    }

    private static func detail(from data: Data) -> String? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        if let s = obj["detail"] as? String, !s.isEmpty { return s }
        return nil
    }
}

enum StandJSON {
    static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        return d
    }()

    static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        return e
    }()

    static func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        do {
            return try decoder.decode(T.self, from: data)
        } catch {
            throw StandError.http(200, "Стенд вернул данные в неожиданном формате")
        }
    }

    static func encode(_ value: some Encodable) throws -> Data {
        try encoder.encode(value)
    }
}
