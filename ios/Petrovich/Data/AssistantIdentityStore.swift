import Foundation
import Combine

struct BoundIdentity: Codable {
    var principalId: String
    var tenantId: String
    var credential: String
    var autographSession: String
    var expiresAt: Int64
}

struct IdentityRecord: Codable {
    var serverURL: String
    var userName: String
    var schemaId: String
    var identity: BoundIdentity
    var generation: Int64

    enum CodingKeys: String, CodingKey {
        case serverURL, userName, schemaId, identity, generation
    }

    init(serverURL: String, userName: String, schemaId: String, identity: BoundIdentity, generation: Int64 = 0) {
        self.serverURL = serverURL
        self.userName = userName
        self.schemaId = schemaId
        self.identity = identity
        self.generation = generation
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        serverURL = try c.decode(String.self, forKey: .serverURL)
        userName = try c.decode(String.self, forKey: .userName)
        schemaId = try c.decode(String.self, forKey: .schemaId)
        identity = try c.decode(BoundIdentity.self, forKey: .identity)
        generation = try c.decodeIfPresent(Int64.self, forKey: .generation) ?? 0
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(serverURL, forKey: .serverURL)
        try c.encode(userName, forKey: .userName)
        try c.encode(schemaId, forKey: .schemaId)
        try c.encode(identity, forKey: .identity)
        try c.encode(generation, forKey: .generation)
    }

    @MainActor
    func matches(_ settings: AppSettings) -> Bool {
        !settings.serverURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && serverURL == settings.serverURL
            && userName == settings.userName
            && schemaId == settings.schemaId
    }
}

struct AssistantIdentityState: Equatable {
    var connected = false
    var pendingRevocation = false
    var expiresAt: Int64?
    var error: String?
    var principalHint: String?
    var hasLocalRecord = false
}

/// Личный профиль Петровича: `POST /v2/identity/bind|me|revoke`, секреты в Keychain.
@MainActor
final class AssistantIdentityStore: ObservableObject {
    @Published private(set) var state = AssistantIdentityState()

    private let settings: AppSettings
    private let account = "assistant-identity"
    private let needsRevocationKey = "identityNeedsRevocation"

    init(settings: AppSettings) {
        self.settings = settings
        refreshLocalState()
    }

    private var needsRevocation: Bool {
        get { UserDefaults.standard.bool(forKey: needsRevocationKey) }
        set { UserDefaults.standard.set(newValue, forKey: needsRevocationKey) }
    }

    func refreshLocalState() {
        guard let record = loadRecord() else {
            needsRevocation = false
            state = AssistantIdentityState()
            return
        }
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        if record.identity.expiresAt <= now {
            clearLocal()
            needsRevocation = false
            state = AssistantIdentityState()
            return
        }
        let matches = record.matches(settings)
        let pending = needsRevocation || !matches
        state = AssistantIdentityState(
            connected: !pending && matches,
            pendingRevocation: pending,
            expiresAt: record.identity.expiresAt,
            error: matches || needsRevocation
                ? nil
                : "Привязка относится к другому входу — отзовите или привяжите заново",
            principalHint: record.identity.principalId,
            hasLocalRecord: true
        )
    }

    /// Повтор отзыва при старте / foreground — как Android `cleanupIfNeeded`.
    @discardableResult
    func cleanupIfNeeded() async -> Bool {
        refreshLocalState()
        guard state.pendingRevocation, loadRecord() != nil else { return false }
        return await disconnect()
    }

    /// Владелец персонального scope — как Android `conversationScope` (для v2/emails).
    func conversationScope() -> String? {
        guard let record = loadRecord(), state.connected else { return nil }
        let parts = [
            record.serverURL,
            record.identity.principalId,
            record.identity.tenantId,
            String(record.generation),
        ]
        guard let data = try? JSONEncoder().encode(parts),
              let s = String(data: data, encoding: .utf8) else { return nil }
        return s
    }

    func connect(password: String, consent: Bool) async throws -> String {
        guard consent else { throw IdentityError.consentRequired }
        guard !password.isEmpty else { throw IdentityError.passwordRequired }
        guard !settings.userName.isEmpty, !settings.schemaId.isEmpty else {
            throw IdentityError.needLogin
        }
        guard !settings.serverURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw IdentityError.httpsRequired
        }
        if loadRecord() != nil {
            needsRevocation = true
            let stillPending = await disconnect()
            if stillPending {
                throw IdentityError.http(0, "Сначала завершите отзыв прежней привязки (или удалите только с устройства)")
            }
        }
        let bound = try await bind(
            serverURL: settings.serverURL,
            userName: settings.userName,
            password: password,
            schemaId: settings.schemaId
        )
        let record = IdentityRecord(
            serverURL: settings.serverURL,
            userName: settings.userName,
            schemaId: settings.schemaId,
            identity: bound,
            generation: Int64(Date().timeIntervalSince1970)
        )
        saveRecord(record)
        needsRevocation = false
        refreshLocalState()
        return "Привязка сохранена"
    }

    func verify() async throws -> String {
        guard let record = loadRecord() else { throw IdentityError.notBound }
        do {
            try await me(record: record)
            refreshLocalState()
            return "Привязка подтверждена стендом"
        } catch {
            if case IdentityError.http(let code, _) = error, code == 401 || code == 403 {
                needsRevocation = true
                refreshLocalState()
                throw IdentityError.http(code, "Подтверждение личности истекло или отозвано")
            }
            throw error
        }
    }

    /// Отозвать на стенде; при сбое сети оставить запись и `pendingRevocation`.
    /// Возвращает `true`, если отзыв ещё нужно повторить.
    @discardableResult
    func disconnect() async -> Bool {
        guard let record = loadRecord() else {
            needsRevocation = false
            refreshLocalState()
            return false
        }
        needsRevocation = true
        do {
            try await callRevoke(record: record)
            clearLocal()
            needsRevocation = false
            refreshLocalState()
            return false
        } catch {
            refreshLocalState()
            return true
        }
    }

    /// Как прежний `revoke`: успех — очистка; при `forgetLocalOnFailure` — сброс без стенда.
    func revoke(forgetLocalOnFailure: Bool = false) async throws -> String {
        guard loadRecord() != nil else {
            clearLocal()
            needsRevocation = false
            refreshLocalState()
            return "Локальная привязка удалена"
        }
        let pending = await disconnect()
        if !pending {
            return "Привязка отозвана на стенде"
        }
        if forgetLocalOnFailure {
            forgetLocally()
            return "Удалено с устройства. Отзыв на стенде не подтверждён"
        }
        throw IdentityError.http(0, "Отзыв на стенде не подтверждён — повторим при доступной сети")
    }

    func forgetLocally() {
        clearLocal()
        needsRevocation = false
        refreshLocalState()
    }

    /// Смена логина / схемы / URL: пометить отзыв и сбросить локальный pointer durable-чата.
    func invalidateForAccountChange(clearChat: (() -> Void)? = nil) {
        guard loadRecord() != nil else {
            clearChat?()
            return
        }
        needsRevocation = true
        clearChat?()
        refreshLocalState()
    }

    // MARK: - Personal HTTP (v2 chat / telegram)

    func personalJSON<T: Decodable>(
        method: String,
        path: String,
        query: [String: String] = [:],
        bodyData: Data? = nil,
        as type: T.Type
    ) async throws -> T {
        let (_, data) = try await personalRaw(method: method, path: path, query: query, bodyData: bodyData)
        return try StandJSON.decode(T.self, from: data)
    }

    func personalJSON<B: Encodable, T: Decodable>(
        method: String,
        path: String,
        query: [String: String] = [:],
        body: B,
        as type: T.Type
    ) async throws -> T {
        try await personalJSON(
            method: method,
            path: path,
            query: query,
            bodyData: try JSONEncoder().encode(body),
            as: type
        )
    }

    func personalRaw(
        method: String,
        path: String,
        query: [String: String] = [:],
        bodyData: Data? = nil
    ) async throws -> (Int, Data) {
        guard let record = loadRecord(), state.connected else { throw IdentityError.notBound }
        let url = try absoluteURL(record.serverURL, path: path, query: query)
        var req = URLRequest(url: url)
        req.httpMethod = method
        applyIdentityHeaders(&req, record.identity)
        if let bodyData {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = bodyData
        }
        let (data, response) = try await URLSession.shared.data(for: req)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        if method == "DELETE", code == 204 || code == 200 {
            return (code, data)
        }
        if code == 409 {
            return (code, data)
        }
        if !(200..<300).contains(code) {
            throw IdentityError.http(code, Self.safeDetail(data, fallback: "Стенд ответил ошибкой \(code)"))
        }
        return (code, data)
    }

    func pairTelegram(code: String, consent: Bool) async throws -> TelegramIdentityLink {
        guard consent else { throw IdentityError.consentRequired }
        struct Body: Encodable { var code: String; var consent: Bool }
        return try await personalJSON(
            method: "POST",
            path: "v2/identity/telegram/pair",
            body: Body(code: code.trimmingCharacters(in: .whitespacesAndNewlines), consent: true),
            as: TelegramIdentityLink.self
        )
    }

    func telegramLinks() async throws -> [TelegramIdentityLink] {
        struct Resp: Decodable { var links: [TelegramIdentityLink] }
        return try await personalJSON(
            method: "GET",
            path: "v2/identity/telegram",
            as: Resp.self
        ).links
    }

    func unlinkTelegram(chatId: String) async throws {
        _ = try await personalRaw(
            method: "DELETE",
            path: "v2/identity/telegram/links/\(chatId)"
        )
    }

    // MARK: - Network

    private func bind(serverURL: String, userName: String, password: String, schemaId: String) async throws -> BoundIdentity {
        struct Body: Encodable {
            var userName: String
            var password: String
            var schemaId: String
            var utcOffsetMinutes: Int
            var consent: Bool
        }
        let url = try identityURL(serverURL, action: "bind")
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONEncoder().encode(Body(
            userName: userName,
            password: password,
            schemaId: schemaId,
            utcOffsetMinutes: AppConfig.utcOffsetMinutes,
            consent: true
        ))
        let (data, response) = try await URLSession.shared.data(for: req)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard code == 200 else {
            throw IdentityError.http(code, Self.safeDetail(data, fallback: "Не удалось подтвердить учётную запись"))
        }
        let bound = try JSONDecoder().decode(BoundIdentity.self, from: data)
        guard bound.tenantId == schemaId,
              !bound.principalId.isEmpty,
              bound.credential.hasPrefix("pvi_"),
              bound.expiresAt > 0 else {
            throw IdentityError.badPayload
        }
        return bound
    }

    private func me(record: IdentityRecord) async throws {
        struct Status: Decodable {
            var principalId: String
            var tenantId: String
        }
        let url = try identityURL(record.serverURL, action: "me")
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        applyIdentityHeaders(&req, record.identity)
        let (data, response) = try await URLSession.shared.data(for: req)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard code == 200 else {
            throw IdentityError.http(code, Self.safeDetail(data, fallback: "Подтверждение личности истекло или отозвано"))
        }
        let status = try JSONDecoder().decode(Status.self, from: data)
        guard status.principalId == record.identity.principalId,
              status.tenantId == record.identity.tenantId else {
            throw IdentityError.mismatch
        }
    }

    private func callRevoke(record: IdentityRecord) async throws {
        let url = try identityURL(record.serverURL, action: "revoke")
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = Data("{}".utf8)
        applyIdentityHeaders(&req, record.identity)
        let (_, response) = try await URLSession.shared.data(for: req)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard code == 204 || code == 200 else {
            throw IdentityError.http(code, "Не удалось отозвать привязку")
        }
    }

    private func applyIdentityHeaders(_ req: inout URLRequest, _ identity: BoundIdentity) {
        req.setValue("Bearer \(identity.autographSession)", forHTTPHeaderField: "Authorization")
        req.setValue(identity.tenantId, forHTTPHeaderField: "X-Schema-Id")
        req.setValue(identity.credential, forHTTPHeaderField: "X-Identity-Credential")
    }

    private func identityURL(_ serverURL: String, action: String) throws -> URL {
        try absoluteURL(serverURL, path: "v2/identity/\(action)")
    }

    private func absoluteURL(_ serverURL: String, path: String, query: [String: String] = [:]) throws -> URL {
        let trimmed = serverURL.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard var comps = URLComponents(string: trimmed),
              comps.scheme == "https" || (comps.host?.contains("localhost") == true) else {
            throw IdentityError.httpsRequired
        }
        let basePath = comps.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let extra = path.split(separator: "/").map(String.init).filter { !$0.isEmpty }
        var parts: [String] = []
        if !basePath.isEmpty { parts.append(contentsOf: basePath.split(separator: "/").map(String.init)) }
        parts.append(contentsOf: extra)
        comps.path = "/" + parts.joined(separator: "/")
        if !query.isEmpty {
            comps.queryItems = query.map { URLQueryItem(name: $0.key, value: $0.value) }
        }
        guard let url = comps.url else { throw IdentityError.httpsRequired }
        return url
    }

    // MARK: - Keychain

    private func loadRecord() -> IdentityRecord? {
        guard let raw = KeychainStore.password(account: account),
              let data = raw.data(using: .utf8),
              let record = try? JSONDecoder().decode(IdentityRecord.self, from: data) else { return nil }
        return record
    }

    private func saveRecord(_ record: IdentityRecord) {
        guard let data = try? JSONEncoder().encode(record),
              let raw = String(data: data, encoding: .utf8) else { return }
        KeychainStore.setPassword(raw, account: account)
    }

    private func clearLocal() {
        KeychainStore.deletePassword(account: account)
    }

    private static func safeDetail(_ data: Data, fallback: String) -> String {
        if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let detail = obj["detail"] as? String,
           !detail.isEmpty,
           !detail.lowercased().contains("password"),
           !detail.lowercased().contains("pvi_") {
            return detail
        }
        return fallback
    }
}

enum IdentityError: LocalizedError {
    case consentRequired, passwordRequired, needLogin, notBound, httpsRequired, badPayload, mismatch, http(Int, String)

    var errorDescription: String? {
        switch self {
        case .consentRequired: return "Подтвердите согласие на проверку аккаунта стендом"
        case .passwordRequired: return "Введите пароль AutoGRAPH для подтверждения"
        case .needLogin: return "Сначала войдите в AutoGRAPH и выберите схему"
        case .notBound: return "Аккаунт не привязан"
        case .httpsRequired: return "Для подтверждения личности нужен адрес стенда по HTTPS"
        case .badPayload: return "Стенд вернул некорректное подтверждение личности"
        case .mismatch: return "Стенд подтвердил другую учётную запись"
        case .http(_, let detail): return detail
        }
    }
}
