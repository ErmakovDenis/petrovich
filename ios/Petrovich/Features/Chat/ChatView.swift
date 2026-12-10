import SwiftUI
import Speech
import AVFoundation
import UIKit

struct ChatView: View {
    @EnvironmentObject private var fleet: FleetRepository
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var durableChat: DurableChatService
    @EnvironmentObject private var identity: AssistantIdentityStore
    @Environment(\.petrovichColors) private var c

    var seed: String? = nil
    var anomalyId: String? = nil
    var vehicleId: String? = nil
    /// Старт голосового ввода при открытии вкладки (как Android AskPill → mic).
    var autoStartVoice: Bool = false
    var onVoiceStarted: (() -> Void)? = nil

    @State private var messages: [ChatMessage] = [
        ChatMessage(role: .assistant, text: "Я Петрович. Спросите про простои, расход или конкретную машину.")
    ]
    @State private var draft = ""
    @State private var busy = false
    @State private var durableHint: String?
    @State private var didSeed = false
    @State private var lastUserText: String?
    @State private var sharePDF = false
    @State private var sharePDFURL: URL?
    @FocusState private var inputFocused: Bool
    @StateObject private var voice = VoiceInputController()

    private var useDurable: Bool {
        durableChat.isAvailable && settings.chatHistoryOnServer
    }

    private var contextAnomaly: Anomaly? {
        guard let anomalyId else { return nil }
        return fleet.anomalies.first { $0.id == anomalyId }
    }

    private var suggestions: [String] {
        if anomalyId != nil {
            return ["Он раньше так делал?", "Как это доказать?"]
        }
        if vehicleId != nil {
            return ["Что с этой машиной?", "Откуда повышенный расход?", "Аномалии за неделю", "Есть проблемы со связью?"]
        }
        return ["Что у меня не так?", "Аномалии за неделю", "Кто больше всех жжёт топливо?", "Есть проблемы со связью?"]
    }

    private var focusedVehicle: Vehicle? {
        guard let vehicleId else { return nil }
        return fleet.vehicles.first { $0.id == vehicleId }
            ?? Vehicle(id: vehicleId, name: vehicleId)
    }

    var body: some View {
        VStack(spacing: 0) {
            if let anomaly = contextAnomaly {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle")
                        .foregroundStyle(c.med)
                    Text("Контекст: \(anomaly.headline)")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(c.ink)
                        .lineLimit(2)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(c.medSoft)
            } else if let focused = focusedVehicle {
                HStack(spacing: 8) {
                    Image(systemName: "truck.box")
                        .foregroundStyle(c.accent)
                    Text("Про машину \(focused.listName)")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(c.ink)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(c.accentSoft)
            }

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        ForEach(messages) { msg in
                            bubble(msg).id(msg.id)
                            if let aid = msg.openAnomalyId,
                               let anomaly = fleet.anomalies.first(where: { $0.id == aid }) {
                                NavigationLink {
                                    AnomalyDetailView(anomaly: anomaly)
                                } label: {
                                    Text(msg.actionLabel ?? "Открыть карточку")
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(c.accent)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 10)
                                        .background(c.accentSoft)
                                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                                }
                                .buttonStyle(.plain)
                            }
                            if let assign = msg.assignable {
                                SoftButton(title: "Передать · \(assign.assigneeName)") {
                                    Task { await assignAnomaly(assign) }
                                }
                            }
                            if let local = msg.emailDraft {
                                localEmailCard(local)
                            }
                            ForEach(msg.drafts) { email in
                                draftCard(email, messageId: msg.id)
                            }
                            if msg.isError, msg.id == messages.last?.id, lastUserText != nil {
                                Button("Повторить") {
                                    draft = lastUserText ?? ""
                                    Task { await send() }
                                }
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(c.accent)
                            }
                        }
                        if busy {
                            typingBubble.id("typing")
                        }
                    }
                    .padding(16)
                    .petrovichTabScrollInset()
                    // Тап по пустому месту ленты — свернуть клавиатуру (кнопки/ссылки выше перехватывают жест сами).
                    .contentShape(Rectangle())
                    .onTapGesture { inputFocused = false }
                }
                .scrollDismissesKeyboard(.interactively)
                .onChange(of: messages.count) { _, _ in
                    if let last = messages.last {
                        withAnimation { proxy.scrollTo(last.id, anchor: .bottom) }
                    }
                }
                .onChange(of: busy) { _, on in
                    if on {
                        withAnimation { proxy.scrollTo("typing", anchor: .bottom) }
                    }
                }
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(suggestions, id: \.self) { s in
                        PChip(title: s, selected: false) {
                            inputFocused = false
                            draft = s
                            Task { await send() }
                        }
                    }
                }
                .padding(.horizontal, 14)
            }
            .padding(.bottom, 8)

            HStack(alignment: .bottom, spacing: 8) {
                TextField("Спросить Петровича", text: $draft, axis: .vertical)
                    .lineLimit(1...4)
                    .focused($inputFocused)
                    .padding(12)
                    .background(c.surface)
                    .clipShape(RoundedRectangle(cornerRadius: 14))

                if draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Button {
                        inputFocused = false
                        Task { await toggleVoice() }
                    } label: {
                        Image(systemName: voice.isListening ? "stop.circle.fill" : "mic.circle.fill")
                            .font(.system(size: 32))
                            .foregroundStyle(voice.isListening ? c.high : c.accent)
                    }
                } else {
                    Button {
                        Task { await send() }
                    } label: {
                        Image(systemName: "arrow.up.circle.fill")
                            .font(.system(size: 32))
                            .foregroundStyle(busy ? c.faint : c.accent)
                    }
                    .disabled(busy)
                }
            }
            .padding(12)
            .background(c.bg)

            if let voiceError = voice.errorText {
                Text(voiceError)
                    .font(.caption2)
                    .foregroundStyle(c.med)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 8)
            }
        }
        .background(c.bg.ignoresSafeArea())
        .navigationTitle("Петрович")
        .sheet(isPresented: $sharePDF) {
            if let url = sharePDFURL {
                ShareSheet(items: [url])
            }
        }
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("Готово") { inputFocused = false }
            }
            if useDurable {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        Task { await refreshHistory() }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .disabled(busy)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button("Обновить историю") { Task { await refreshHistory() } }
                        Button("Новый разговор") { Task { await startNewDurable() } }
                        Button("Удалить переписку", role: .destructive) { Task { await deleteDurable() } }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                }
            }
        }
        .safeAreaInset(edge: .top) {
            if let durableHint {
                Text(durableHint)
                    .font(.caption2)
                    .foregroundStyle(c.muted)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 4)
                    .background(c.surface2)
            } else if useDurable {
                Text("Память на стенде · личный профиль")
                    .font(.caption2)
                    .foregroundStyle(c.muted)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 4)
                    .background(c.surface2)
            } else if fleet.usesLocalChatAgent {
                Text("Ответы по правилам и данным парка (без модели на стенде)")
                    .font(.caption2)
                    .foregroundStyle(c.muted)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 4)
                    .background(c.surface2)
            }
        }
        .onChange(of: voice.transcript) { _, text in
            if !text.isEmpty { draft = text }
        }
        .task {
            await loadDurableIfNeeded()
            if let seed, !didSeed {
                didSeed = true
                draft = seed
                await send()
            }
            if autoStartVoice {
                onVoiceStarted?()
                await voice.start()
            }
        }
        .onChange(of: autoStartVoice) { _, on in
            guard on else { return }
            onVoiceStarted?()
            Task { await voice.start() }
        }
        .onChange(of: identity.state.connected) { _, connected in
            guard useDurable, connected else { return }
            Task { await loadDurableIfNeeded() }
        }
    }

    private func loadDurableIfNeeded() async {
        guard useDurable else { return }
        do {
            let history = try await durableChat.loadHistory()
            if !history.isEmpty {
                messages = history
            }
            durableHint = nil
        } catch {
            durableHint = "История: \(error.localizedDescription)"
        }
    }

    private func refreshHistory() async {
        guard useDurable else { return }
        busy = true
        defer { busy = false }
        do {
            let history = try await durableChat.loadHistory()
            if history.isEmpty {
                messages = [ChatMessage(role: .assistant, text: "Я Петрович. Спросите про простои, расход или конкретную машину.")]
            } else {
                messages = history
            }
            durableHint = "История обновлена"
        } catch {
            durableHint = "История: \(error.localizedDescription)"
        }
    }

    private func startNewDurable() async {
        busy = true
        defer { busy = false }
        do {
            try await durableChat.newConversation()
            messages = [ChatMessage(role: .assistant, text: "Новый разговор. Чем помочь?")]
            durableHint = nil
        } catch {
            durableHint = error.localizedDescription
        }
    }

    private func deleteDurable() async {
        busy = true
        defer { busy = false }
        do {
            try await durableChat.deleteConversation()
            messages = [ChatMessage(role: .assistant, text: "Переписка удалена. Можно начать снова.")]
            durableHint = nil
        } catch {
            durableHint = error.localizedDescription
        }
    }

    private func toggleVoice() async {
        if voice.isListening {
            voice.stop()
            return
        }
        await voice.start()
    }

    private var typingBubble: some View {
        HStack(alignment: .bottom, spacing: 10) {
            petrovichAvatar
            Text("Петрович печатает…")
                .font(PetrovichFont.ui(14))
                .foregroundStyle(c.muted)
                .padding(.horizontal, 13)
                .padding(.vertical, 10)
                .background(c.surface)
                .clipShape(
                    UnevenRoundedRectangle(
                        topLeadingRadius: 6,
                        bottomLeadingRadius: 18,
                        bottomTrailingRadius: 18,
                        topTrailingRadius: 18,
                        style: .continuous
                    )
                )
            Spacer(minLength: 40)
        }
    }

    private var petrovichAvatar: some View {
        ZStack {
            Circle().fill(c.accent).frame(width: 32, height: 32)
            Text("П")
                .font(PetrovichFont.display(14, weight: .bold))
                .foregroundStyle(c.onAccent)
        }
    }

    @ViewBuilder
    private func bubble(_ msg: ChatMessage) -> some View {
        if msg.role == .user {
            HStack {
                Spacer(minLength: 40)
                Text(msg.text)
                    .font(PetrovichFont.ui(15))
                    .padding(.horizontal, 13)
                    .padding(.vertical, 10)
                    .foregroundStyle(c.onAccent)
                    .background(c.accent)
                    .clipShape(
                        UnevenRoundedRectangle(
                            topLeadingRadius: 18,
                            bottomLeadingRadius: 18,
                            bottomTrailingRadius: 6,
                            topTrailingRadius: 18,
                            style: .continuous
                        )
                    )
                    .frame(maxWidth: 320, alignment: .trailing)
            }
        } else {
            HStack(alignment: .top, spacing: 10) {
                petrovichAvatar
                Text(msg.text)
                    .font(PetrovichFont.ui(15))
                    .padding(.horizontal, 13)
                    .padding(.vertical, 10)
                    .foregroundStyle(msg.isError ? c.high : c.ink)
                    .background(c.surface)
                    .clipShape(
                        UnevenRoundedRectangle(
                            topLeadingRadius: 6,
                            bottomLeadingRadius: 18,
                            bottomTrailingRadius: 18,
                            topTrailingRadius: 18,
                            style: .continuous
                        )
                    )
                    .frame(maxWidth: 320, alignment: .leading)
                Spacer(minLength: 24)
            }
        }
    }

    private func draftCard(_ email: StandEmailDraft, messageId: UUID) -> some View {
        let state = email.uiState
        return SurfaceCard {
            Text("ЧЕРНОВИК ПИСЬМА · СТЕНД")
                .font(PetrovichFont.ui(11, weight: .bold))
                .foregroundStyle(c.accent)
            Text(email.subject)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(c.ink)
            Text(email.recipients.map { "\($0.name) <\($0.email)>" }.joined(separator: ", "))
                .font(.caption)
                .foregroundStyle(c.muted)
            Text(email.body)
                .font(.footnote)
                .foregroundStyle(c.ink)
                .lineLimit(6)
            draftStatusText(email)
            if state == .pending || state == .failed {
                HStack {
                    SoftButton(title: "Отменить") {
                        Task { await cancelDraft(email, messageId: messageId) }
                    }
                    PrimaryButton(
                        title: state == .failed ? "Повторить" : "Отправить",
                        enabled: !busy
                    ) {
                        Task { await sendDraft(email, messageId: messageId) }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func draftStatusText(_ email: StandEmailDraft) -> some View {
        let state = email.uiState
        let text: String? = {
            switch state {
            case .sent: return "✓ Отправлено"
            case .cancelled: return "Отменено — письмо не отправлялось"
            case .expired: return "Срок подтверждения истёк"
            case .sending: return "Отправляем…"
            case .cancelling: return "Отменяем…"
            case .failed: return "Не отправлено: \(email.draftError ?? "ошибка")"
            case .pending:
                return email.draftError.map { "Не получилось: \($0)" }
            }
        }()
        if let text {
            Text(text)
                .font(.caption.weight(.semibold))
                .foregroundStyle(
                    state == .failed || email.draftError != nil ? c.high
                        : state == .sent ? c.ok : c.muted
                )
        }
    }

    private func withVehicleFocus(_ text: String) -> String {
        guard let focused = focusedVehicle else { return text }
        let name = focused.listName
        if text.localizedCaseInsensitiveContains(name) { return text }
        return "Про машину \(name): \(text)"
    }

    private func send() async {
        voice.stop()
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        draft = ""
        lastUserText = text
        // Убрать прошлую ошибку перед новой попыткой
        if messages.last?.isError == true {
            messages.removeLast()
        }
        let outbound = withVehicleFocus(text)
        messages.append(ChatMessage(role: .user, text: text))
        busy = true
        defer { busy = false }
        do {
            let reply: ChatReply
            if useDurable {
                reply = try await durableChat.send(content: outbound, anomalyId: anomalyId)
            } else {
                var history = messages
                if outbound != text, let last = history.indices.last {
                    history[last] = ChatMessage(role: .user, text: outbound)
                }
                reply = try await fleet.sendChat(message: outbound, history: history, anomalyId: anomalyId)
            }
            messages.append(ChatMessage(
                role: .assistant,
                text: reply.text,
                drafts: reply.drafts,
                openAnomalyId: reply.openAnomalyId,
                actionLabel: reply.actionLabel,
                emailDraft: reply.emailDraft,
                assignable: reply.assignable
            ))
            durableHint = nil
            lastUserText = nil
        } catch {
            messages.append(ChatMessage(role: .assistant, text: "Не получилось: \(error.localizedDescription)", isError: true))
        }
    }

    private func assignAnomaly(_ suggestion: AssignSuggestion) async {
        busy = true
        defer { busy = false }
        do {
            let label = "\(suggestion.assigneeName) · \(suggestion.assigneeRole)"
            try await fleet.resolveAnomaly(
                id: suggestion.anomalyId,
                resolution: .inProgress,
                assignedTo: label
            )
            messages.append(ChatMessage(
                role: .assistant,
                text: "Передал «\(suggestion.assigneeName)». Случай в работе."
            ))
        } catch {
            messages.append(ChatMessage(
                role: .assistant,
                text: "Не удалось назначить: \(error.localizedDescription)",
                isError: true
            ))
        }
    }

    private func localEmailCard(_ draft: LocalEmailDraft) -> some View {
        LocalEmailDraftCard(draft: draft) { url in
            sharePDFURL = url
            sharePDF = true
        }
    }

    private func sendDraft(_ email: StandEmailDraft, messageId: UUID) async {
        updateDraft(email.id, messageId: messageId, status: "sending", error: nil)
        busy = true
        defer { busy = false }
        do {
            _ = try await fleet.confirmEmail(email)
            updateDraft(email.id, messageId: messageId, status: "sent", error: nil)
        } catch {
            if FleetRepository.emailAlreadySent(error) {
                updateDraft(email.id, messageId: messageId, status: "sent", error: nil)
            } else {
                updateDraft(
                    email.id,
                    messageId: messageId,
                    status: "failed",
                    error: error.localizedDescription
                )
            }
        }
    }

    private func cancelDraft(_ email: StandEmailDraft, messageId: UUID) async {
        updateDraft(email.id, messageId: messageId, status: "cancelling", error: nil)
        busy = true
        defer { busy = false }
        do {
            _ = try await fleet.cancelEmail(email)
            updateDraft(email.id, messageId: messageId, status: "cancelled", error: nil)
        } catch {
            updateDraft(
                email.id,
                messageId: messageId,
                status: "pending",
                error: error.localizedDescription
            )
        }
    }

    private func updateDraft(_ draftId: String, messageId: UUID, status: String, error: String?) {
        guard let mi = messages.firstIndex(where: { $0.id == messageId }) else { return }
        if let di = messages[mi].drafts.firstIndex(where: { $0.id == draftId }) {
            messages[mi].drafts[di].localStatus = status
            messages[mi].drafts[di].draftError = error
        }
    }
}

/// Локальный черновик как Android `EmailDraftCard`: правка тела, PDF, mailto.
private struct LocalEmailDraftCard: View {
    @Environment(\.petrovichColors) private var c
    let draft: LocalEmailDraft
    var onSharePDF: (URL) -> Void

    @State private var editing = false
    @State private var bodyText: String = ""
    @State private var opened = false

    var body: some View {
        SurfaceCard {
            Text("ЧЕРНОВИК ПИСЬМА")
                .font(PetrovichFont.ui(11, weight: .bold))
                .foregroundStyle(c.accent)
            Text(toLine)
                .font(.subheadline)
                .foregroundStyle(draft.recipientEmail == nil ? c.muted : c.ink)
            if draft.recipientEmail == nil {
                Text("Адрес «\(draft.recipientRole)» не указан — добавьте в «Настройках».")
                    .font(.caption2)
                    .foregroundStyle(c.muted)
            }
            Text(draft.subject)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(c.ink)

            if editing {
                TextEditor(text: $bodyText)
                    .frame(minHeight: 90)
                    .padding(8)
                    .background(c.surface2)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                HStack(spacing: 8) {
                    PrimaryButton(title: "Сохранить") { editing = false }
                    SoftButton(title: "Отмена") {
                        bodyText = draft.body
                        editing = false
                    }
                }
            } else {
                Text(bodyText.isEmpty ? draft.body : bodyText)
                    .font(.footnote)
                    .foregroundStyle(c.ink)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
                    .background(c.surface2)
                    .clipShape(RoundedRectangle(cornerRadius: 12))

                HStack(spacing: 6) {
                    Image(systemName: "doc.richtext")
                        .foregroundStyle(c.accent)
                    Text("Отчёт и данные · PDF")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(c.accent)
                    Spacer(minLength: 0)
                    SoftButton(title: "Поделиться") {
                        let text = bodyText.isEmpty ? draft.body : bodyText
                        if let url = ReportPDF.make(subject: draft.subject, body: text) {
                            onSharePDF(url)
                        }
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(c.accentSoft)
                .clipShape(RoundedRectangle(cornerRadius: 10))

                if opened {
                    Text("Письмо открыто в почтовом клиенте")
                        .font(.caption)
                        .foregroundStyle(c.muted)
                } else {
                    HStack(spacing: 8) {
                        PrimaryButton(title: "Отправить") {
                            openMailto()
                        }
                        SoftButton(title: "Изменить") {
                            if bodyText.isEmpty { bodyText = draft.body }
                            editing = true
                        }
                    }
                }
            }
        }
        .onAppear {
            if bodyText.isEmpty { bodyText = draft.body }
        }
    }

    private var toLine: String {
        var s = "Кому: \(draft.recipientName ?? draft.recipientRole)"
        if let email = draft.recipientEmail { s += " · \(email)" }
        return s
    }

    private func openMailto() {
        let text = bodyText.isEmpty ? draft.body : bodyText
        var comps = URLComponents()
        comps.scheme = "mailto"
        comps.path = draft.recipientEmail ?? ""
        comps.queryItems = [
            URLQueryItem(name: "subject", value: draft.subject),
            URLQueryItem(name: "body", value: text),
        ]
        if let url = comps.url {
            UIApplication.shared.open(url)
            opened = true
        }
        if let pdf = ReportPDF.make(subject: draft.subject, body: text) {
            onSharePDF(pdf)
        }
    }
}

@MainActor
final class VoiceInputController: ObservableObject {
    @Published var isListening = false
    @Published var transcript = ""
    @Published var errorText: String?

    private let audioEngine = AVAudioEngine()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "ru-RU"))

    func start() async {
        errorText = nil
        let speechOk = await withCheckedContinuation { (cont: CheckedContinuation<Bool, Never>) in
            SFSpeechRecognizer.requestAuthorization { status in
                cont.resume(returning: status == .authorized)
            }
        }
        guard speechOk else {
            errorText = "Нет доступа к распознаванию речи"
            return
        }
        let micOk = await withCheckedContinuation { (cont: CheckedContinuation<Bool, Never>) in
            AVAudioSession.sharedInstance().requestRecordPermission { cont.resume(returning: $0) }
        }
        guard micOk else {
            errorText = "Нет доступа к микрофону"
            return
        }
        guard let recognizer, recognizer.isAvailable else {
            errorText = "Распознавание речи недоступно"
            return
        }

        stop()
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        self.request = request

        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.record, mode: .measurement, options: .duckOthers)
            try session.setActive(true, options: .notifyOthersOnDeactivation)
        } catch {
            errorText = "Аудиосессия: \(error.localizedDescription)"
            return
        }

        let input = audioEngine.inputNode
        let format = input.outputFormat(forBus: 0)
        input.removeTap(onBus: 0)
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
            request.append(buffer)
        }
        audioEngine.prepare()
        do {
            try audioEngine.start()
        } catch {
            errorText = error.localizedDescription
            return
        }
        isListening = true
        task = recognizer.recognitionTask(with: request) { [weak self] result, error in
            Task { @MainActor in
                if let text = result?.bestTranscription.formattedString, !text.isEmpty {
                    self?.transcript = text
                }
                if error != nil || (result?.isFinal ?? false) {
                    self?.stop()
                }
            }
        }
    }

    func stop() {
        if audioEngine.isRunning {
            audioEngine.stop()
            audioEngine.inputNode.removeTap(onBus: 0)
        }
        request?.endAudio()
        task?.cancel()
        request = nil
        task = nil
        isListening = false
    }
}
