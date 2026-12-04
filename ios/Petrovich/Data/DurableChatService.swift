import Foundation
import Combine

struct DurableChatRequest: Encodable {
    var conversationId: String?
    var clientMessageId: String
    var expectedVersion: Int
    var content: String
    var utcOffsetMinutes: Int
    var anomalyId: String?
    var allowEmail: Bool
    var emailContacts: [EmailContact]?
}

struct DurableChatResponse: Decodable {
    var conversationId: String
    var clientMessageId: String
    var userMessageId: String
    var assistantMessageId: String?
    var version: Int
    var state: String
    var reply: String?
    var drafts: [StandEmailDraft]

    enum CodingKeys: String, CodingKey {
        case conversationId, clientMessageId, userMessageId, assistantMessageId
        case version, state, reply, drafts
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        conversationId = try c.decode(String.self, forKey: .conversationId)
        clientMessageId = try c.decode(String.self, forKey: .clientMessageId)
        userMessageId = try c.decode(String.self, forKey: .userMessageId)
        assistantMessageId = try c.decodeIfPresent(String.self, forKey: .assistantMessageId)
        version = try c.decode(Int.self, forKey: .version)
        state = try c.decode(String.self, forKey: .state)
        reply = try c.decodeIfPresent(String.self, forKey: .reply)
        drafts = try c.decodeIfPresent([StandEmailDraft].self, forKey: .drafts) ?? []
    }
}

struct ConversationView: Decodable, Identifiable {
    var id: String
    var channel: String
    var createdAt: Int64?
    var updatedAt: Int64?
    var version: Int
}

struct ConversationListResponse: Decodable {
    var conversations: [ConversationView]
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        conversations = try c.decodeIfPresent([ConversationView].self, forKey: .conversations) ?? []
    }
    enum CodingKeys: String, CodingKey { case conversations }
}

struct StoredChatMessage: Decodable {
    var id: String
    var clientMessageId: String
    var role: String
    var content: String
    var state: String
    var createdAt: Int64
    var drafts: [StandEmailDraft]

    enum CodingKeys: String, CodingKey {
        case id, clientMessageId, role, content, state, createdAt, drafts
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        clientMessageId = try c.decode(String.self, forKey: .clientMessageId)
        role = try c.decode(String.self, forKey: .role)
        content = try c.decode(String.self, forKey: .content)
        state = try c.decode(String.self, forKey: .state)
        createdAt = try c.decode(Int64.self, forKey: .createdAt)
        drafts = try c.decodeIfPresent([StandEmailDraft].self, forKey: .drafts) ?? []
    }
}

struct MessageListResponse: Decodable {
    var messages: [StoredChatMessage]
}

struct PendingConversation: Codable {
    var id: String?
    var version: Int
    var pendingClientMessageId: String?
    var pendingContent: String?
    var interruptedContent: String?
    var fresh: Bool

    init(
        id: String? = nil,
        version: Int = 0,
        pendingClientMessageId: String? = nil,
        pendingContent: String? = nil,
        interruptedContent: String? = nil,
        fresh: Bool = false
    ) {
        self.id = id
        self.version = version
        self.pendingClientMessageId = pendingClientMessageId
        self.pendingContent = pendingContent
        self.interruptedContent = interruptedContent
        self.fresh = fresh
    }
}

/// Память чата на стенде (`/v2/chat`, `/v2/conversations`) при привязанной личности.
@MainActor
final class DurableChatService: ObservableObject {
    private let identity: AssistantIdentityStore
    private let settings: AppSettings
    private let pointerKey = "durableChatPointer"

    init(identity: AssistantIdentityStore, settings: AppSettings) {
        self.identity = identity
        self.settings = settings
    }

    var isAvailable: Bool { identity.state.connected }

    func loadHistory() async throws -> [ChatMessage] {
        var current = readPointer()
        if current.id == nil {
            if let pending = current.pendingContent {
                return [ChatMessage(role: .user, text: pending)]
            }
            if current.fresh { return [] }
            let list: ConversationListResponse = try await identity.personalJSON(
                method: "GET",
                path: "v2/conversations",
                as: ConversationListResponse.self
            )
            // Предпочитаем iOS-канал; старые разговоры могли быть с channel "android".
            guard let latest = list.conversations.first(where: { $0.channel == Self.channel })
                    ?? list.conversations.first(where: { $0.channel == "android" }) else {
                return []
            }
            current = PendingConversation(id: latest.id, version: latest.version)
            writePointer(current)
        }
        guard let id = current.id else { return [] }
        let meta: ConversationView = try await identity.personalJSON(
            method: "GET",
            path: "v2/conversations/\(id)",
            as: ConversationView.self
        )
        current.version = meta.version
        writePointer(current)

        var start = max(0, meta.version * 2 - 100)
        var rows: [StoredChatMessage] = []
        while true {
            let page: MessageListResponse = try await identity.personalJSON(
                method: "GET",
                path: "v2/conversations/\(id)/messages",
                query: ["limit": "100", "offset": "\(start)"],
                as: MessageListResponse.self
            )
            rows.append(contentsOf: page.messages)
            if rows.count > 100 {
                rows = Array(rows.suffix(100))
            }
            start += page.messages.count
            if page.messages.count < 100 { break }
        }

        let scope = identity.conversationScope()
        return rows.compactMap { row -> ChatMessage? in
            guard row.role == "user" || row.role == "assistant" else { return nil }
            let drafts = scope.map { s in row.drafts.map { $0.markedPersonal(scope: s) } } ?? row.drafts
            var msg = ChatMessage(
                role: row.role == "user" ? .user : .assistant,
                text: row.content,
                drafts: drafts
            )
            // Preserve server id for ForEach stability when possible via text uniqueness.
            _ = row.id
            return msg
        }
    }

    func send(content: String, anomalyId: String?) async throws -> ChatReply {
        let text = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw StandError.http(400, "Введите вопрос") }
        var current = readPointer()
        if current.interruptedContent == text {
            throw StandError.http(
                409,
                "Результат действия неизвестен. Сначала проверьте его отдельным вопросом"
            )
        }
        if let pending = current.pendingContent, pending != text {
            throw StandError.http(409, "Предыдущий вопрос не завершён. Повторите его или начните новый разговор")
        }
        let clientId = current.pendingClientMessageId ?? UUID().uuidString
        let emailContacts = settings.contacts.compactMap(\.emailContact)
        let payload = DurableChatRequest(
            conversationId: current.id,
            clientMessageId: clientId,
            expectedVersion: current.version,
            content: text,
            utcOffsetMinutes: AppConfig.utcOffsetMinutes,
            anomalyId: anomalyId,
            allowEmail: settings.emailsFromChat && !emailContacts.isEmpty,
            emailContacts: settings.emailsFromChat ? emailContacts : nil
        )
        current.pendingClientMessageId = clientId
        current.pendingContent = text
        writePointer(current)

        let (code, data) = try await identity.personalRaw(
            method: "POST",
            path: "v2/chat",
            bodyData: try JSONEncoder().encode(payload)
        )
        if code == 409 {
            if let interrupted = try? StandJSON.decode(DurableChatResponse.self, from: data),
               interrupted.state == "interrupted" {
                if interrupted.clientMessageId != clientId
                    || (current.id != nil && interrupted.conversationId != current.id) {
                    throw StandError.http(409, "Стенд вернул ответ другого запроса")
                }
                writePointer(PendingConversation(
                    id: interrupted.conversationId,
                    version: interrupted.version,
                    interruptedContent: text
                ))
                throw StandError.http(
                    409,
                    "Результат начатого действия неизвестен. Проверьте его перед новым вопросом"
                )
            }
            // Конфликт версии: подтянуть версию, сбросить pending.
            if let id = current.id {
                if let meta = try? await identity.personalJSON(
                    method: "GET",
                    path: "v2/conversations/\(id)",
                    as: ConversationView.self
                ) {
                    current.version = meta.version
                }
            }
            current.pendingClientMessageId = nil
            current.pendingContent = nil
            writePointer(current)
            throw StandError.http(409, "Разговор изменился на другом устройстве. История обновлена; повторите вопрос")
        }
        let result = try StandJSON.decode(DurableChatResponse.self, from: data)
        if result.clientMessageId != clientId
            || (current.id != nil && result.conversationId != current.id) {
            throw StandError.http(409, "Стенд вернул ответ другого запроса")
        }
        if code == 202 || result.state == "processing" {
            // Оставить pending для повтора того же вопроса.
            writePointer(PendingConversation(
                id: result.conversationId,
                version: current.version,
                pendingClientMessageId: clientId,
                pendingContent: text
            ))
            throw StandError.http(202, "Вопрос ещё обрабатывается. Повторите тот же вопрос чуть позже")
        }
        guard result.state == "completed",
              let reply = result.reply?.trimmingCharacters(in: .whitespacesAndNewlines),
              !reply.isEmpty else {
            throw StandError.http(200, "Стенд вернул незавершённый ответ")
        }
        writePointer(PendingConversation(id: result.conversationId, version: max(current.version, result.version)))
        let drafts: [StandEmailDraft]
        if let scope = identity.conversationScope() {
            drafts = result.drafts.map { $0.markedPersonal(scope: scope) }
        } else {
            drafts = result.drafts
        }
        return ChatReply(text: reply, drafts: drafts)
    }

    /// Канал истории на стенде — отдельный от Android, чтобы память не смешивалась.
    static let channel = "ios"

    func newConversation() async throws {
        struct Body: Encodable { var channel: String }
        let created: ConversationView = try await identity.personalJSON(
            method: "POST",
            path: "v2/conversations",
            body: Body(channel: Self.channel),
            as: ConversationView.self
        )
        writePointer(PendingConversation(id: created.id, version: created.version))
    }

    func deleteConversation() async throws {
        let current = readPointer()
        if let id = current.id {
            _ = try await identity.personalRaw(method: "DELETE", path: "v2/conversations/\(id)")
        }
        writePointer(PendingConversation(fresh: true))
    }

    /// Сброс указателя разговора при смене учётки/схемы/стенда — как Android identity generation bump.
    func clearLocalPointer() {
        writePointer(PendingConversation(fresh: true))
    }

    private func readPointer() -> PendingConversation {
        guard let data = UserDefaults.standard.data(forKey: pointerKey),
              let value = try? JSONDecoder().decode(PendingConversation.self, from: data) else {
            return PendingConversation()
        }
        return value
    }

    private func writePointer(_ value: PendingConversation) {
        if let data = try? JSONEncoder().encode(value) {
            UserDefaults.standard.set(data, forKey: pointerKey)
        }
    }
}
