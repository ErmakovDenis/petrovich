import SwiftUI

struct ConnectionView: View {
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var fleet: FleetRepository
    @EnvironmentObject private var identity: AssistantIdentityStore
    @EnvironmentObject private var durableChat: DurableChatService
    @EnvironmentObject private var push: PushRegistration
    @Environment(\.petrovichColors) private var c

    @State private var user = ""
    @State private var password = ""
    @State private var serverURL = ""
    @State private var busy = false
    @State private var status: String?
    @State private var schemas: [Schema] = []
    @State private var identityPassword = ""
    @State private var identityConsent = false
    @State private var identityBusy = false
    @State private var identityMessage: String?
    @State private var confirmForgetLocal = false
    @State private var importBusy = false
    /// URL, для которого revoke уже не удался — повтор сохранит без отзыва (как Android `urlWithoutRevoke`).
    @State private var urlWithoutRevoke: String?

    private let autoGraph = AutoGraphClient()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                SectionLabel(text: "AutoGRAPH")
                SurfaceCard {
                    Text(AppConfig.autoGraphBaseURL.absoluteString)
                        .font(.caption)
                        .foregroundStyle(c.muted)
                    field("Логин", text: $user)
                    SecureField("Пароль", text: $password)
                        .padding()
                        .background(c.surface2)
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                    PrimaryButton(title: busy ? "Входим…" : "Войти и загрузить схемы", enabled: !busy && !user.isEmpty) {
                        Task { await signIn() }
                    }
                    if let status {
                        Text(status).font(.caption).foregroundStyle(c.muted)
                    }
                    Text("Схема / автопарк")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(c.ink)
                        .padding(.top, 4)
                    Text("Активная схема AutoGRAPH. Другие схемы того же логина можно выбрать здесь — лента и парк переключатся.")
                        .font(.caption)
                        .foregroundStyle(c.muted)
                    if !settings.schemaName.isEmpty {
                        Text("Текущая: \(settings.schemaName)")
                            .font(.subheadline)
                    }
                    ForEach(schemas) { schema in
                        Button {
                            let changed = settings.schemaId != schema.id
                            settings.schemaId = schema.id
                            settings.schemaName = schema.name
                            fleet.refreshSessionBindings()
                            if changed {
                                invalidateIdentity("Схема изменена — подтвердите привязку заново")
                                Task {
                                    await fleet.loadVehicles()
                                    if settings.backgroundOnServer {
                                        await fleet.syncBackgroundAccess()
                                    }
                                }
                            }
                        } label: {
                            HStack {
                                Image(systemName: settings.schemaId == schema.id ? "largecircle.fill.circle" : "circle")
                                    .foregroundStyle(c.accent)
                                Text(schema.name).foregroundStyle(c.ink)
                                Spacer()
                            }
                        }
                    }
                }

                SectionLabel(text: "Стенд")
                SurfaceCard {
                    Text(
                        settings.standPasswordConsent
                            ? "Пароль AutoGRAPH передан стенду с вашего согласия для фоновой проверки."
                            : "Доступ — по сессии AutoGRAPH; пароль на стенд не передаётся, пока вы не разрешите ниже."
                    )
                    .font(.caption)
                    .foregroundStyle(c.muted)
                    field("Адрес стенда", text: $serverURL)
                    SoftButton(title: "Сохранить адрес", enabled: serverURL != settings.serverURL) {
                        Task { await saveServerURL() }
                    }
                }

                SectionLabel(text: "Лента на устройстве")
                SurfaceCard {
                    Text("Локальная копия событий. Очистка не трогает стенд — после обновления лента снова подтянется.")
                        .font(.caption)
                        .foregroundStyle(c.muted)
                    Text("Сейчас в памяти: \(fleet.anomalies.count)")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(c.ink)
                    SoftButton(title: "Очистить копию ленты на устройстве", ink: c.high) {
                        fleet.clearLocalAnomalyCopy()
                        status = "Локальная лента очищена"
                    }
                    SoftButton(title: "Обновить ленту со стенда") {
                        Task {
                            await fleet.loadAnomalies()
                            status = "Лента обновлена · \(fleet.anomalies.count) событий"
                        }
                    }
                    let localCount = fleet.anomalies.filter { !$0.isStandId }.count
                    if localCount > 0 {
                        SoftButton(
                            title: importBusy ? "Переношу…" : "Перенести локальную историю на стенд (\(localCount))",
                            enabled: !importBusy && !settings.demoMode
                        ) {
                            Task { await runImport() }
                        }
                    }
                    if let report = fleet.lastImportReport {
                        let at = Date(timeIntervalSince1970: TimeInterval(report.at) / 1000)
                        Text(
                            "Последний перенос \(at.formatted(date: .abbreviated, time: .shortened)): отправлено \(report.sent), применено \(report.applied), уже было \(report.alreadyResolved), без пары \(report.unmatched)"
                            + (report.failedVehicles.isEmpty ? "" : "; не удалось: \(report.failedVehicles.joined(separator: ", "))")
                        )
                        .font(.caption)
                        .foregroundStyle(c.muted)
                    }
                }

                SectionLabel(text: "Фоновая проверка")
                SurfaceCard {
                    SettingsSwitchRow(
                        title: "Проверять парк на стенде",
                        subtitle: "Стенд периодически сканирует схему от вашего имени. Выключено — доступ отзывается.",
                        isOn: Binding(
                            get: { settings.backgroundChecks },
                            set: { newValue in
                                settings.backgroundChecks = newValue
                                Task { await fleet.syncBackgroundAccess() }
                            }
                        )
                    )
                    if settings.backgroundOnServer {
                        Divider()
                        SettingsSwitchRow(
                            title: "Разрешить стенду входить самостоятельно",
                            subtitle: "Стенд хранит пароль AutoGRAPH в зашифрованном виде и сам входит, когда сессия истекла. Выключено — пароль удаляется со стенда.",
                            isOn: Binding(
                                get: { settings.standPasswordConsent },
                                set: { newValue in
                                    settings.standPasswordConsent = newValue
                                    if newValue { settings.standPasswordRejected = "" }
                                    Task { await fleet.syncBackgroundAccess() }
                                }
                            )
                        )
                        backgroundStatusText
                        SoftButton(title: "Обновить доступ на стенде") {
                            Task { await fleet.syncBackgroundAccess() }
                        }
                    }
                    if settings.lastBackgroundPollAt > 0 {
                        let at = Date(timeIntervalSince1970: TimeInterval(settings.lastBackgroundPollAt) / 1000)
                        Text("Фон на устройстве: \(at.formatted(date: .abbreviated, time: .shortened))")
                            .font(.caption)
                            .foregroundStyle(c.muted)
                    }
                }

                SectionLabel(text: "Личный профиль Петровича")
                SurfaceCard {
                    Text("Привязка аккаунта для будущей памяти ассистента. Обычный чат доступен без личного профиля.")
                        .font(.caption)
                        .foregroundStyle(c.muted)
                    if !identity.state.pendingRevocation, !settings.userName.isEmpty {
                        Text("Аккаунт: \(settings.userName). Схема: \(settings.schemaName.isEmpty ? settings.schemaId : settings.schemaName)")
                            .font(.caption)
                            .foregroundStyle(c.muted)
                    }
                    if let err = identity.state.error {
                        Text(err).font(.subheadline).foregroundStyle(c.high)
                    } else if identity.state.pendingRevocation {
                        Text("Привязка отключена на устройстве. Отзыв на прежнем стенде повторится при доступной сети.")
                            .font(.subheadline)
                            .foregroundStyle(c.ink)
                    } else if identity.state.connected, let exp = identity.state.expiresAt {
                        let date = Date(timeIntervalSince1970: TimeInterval(exp) / 1000)
                        Text("Привязка сохранена до \(date.formatted(date: .abbreviated, time: .shortened))")
                            .font(.subheadline)
                            .foregroundStyle(c.ink)
                    } else {
                        Text("Аккаунт не привязан.")
                            .font(.subheadline)
                            .foregroundStyle(c.ink)
                    }

                    if !identity.state.connected && !identity.state.pendingRevocation {
                        SecureField("Подтвердите пароль AutoGRAPH", text: $identityPassword)
                            .padding()
                            .background(c.surface2)
                            .clipShape(RoundedRectangle(cornerRadius: 12))
                        Toggle(isOn: $identityConsent) {
                            Text("Разрешаю передать пароль стенду для проверки аккаунта. Стенд не сохраняет этот пароль.")
                                .font(.caption)
                                .foregroundStyle(c.muted)
                        }
                        .tint(c.accent)
                        PrimaryButton(title: identityBusy ? "Привязываю…" : "Привязать аккаунт", enabled: !identityBusy) {
                            Task { await bindIdentity() }
                        }
                    }
                    if identity.state.connected {
                        SoftButton(title: "Проверить на стенде", enabled: !identityBusy) {
                            Task { await verifyIdentity() }
                        }
                    }
                    if identity.state.hasLocalRecord {
                        SoftButton(
                            title: identity.state.pendingRevocation
                                ? (identityBusy ? "Повторяю…" : "Повторить отзыв")
                                : (identityBusy ? "Отзываю…" : "Отключить привязку"),
                            enabled: !identityBusy,
                            ink: c.high
                        ) {
                            Task { await revokeIdentity() }
                        }
                    }
                    if identity.state.pendingRevocation || identity.state.error != nil {
                        Button("Удалить только с устройства") {
                            confirmForgetLocal = true
                        }
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(c.high)
                        .disabled(identityBusy)
                    }
                    if let identityMessage {
                        Text(identityMessage).font(.caption).foregroundStyle(c.muted)
                    }
                }
                .alert("Удалить локальную привязку?", isPresented: $confirmForgetLocal) {
                    Button("Удалить с устройства", role: .destructive) {
                        identity.forgetLocally()
                        identityMessage = "Локальные данные удалены; отзыв на стенде не подтверждён"
                    }
                    Button("Отмена", role: .cancel) {}
                } message: {
                    Text("Стенд не подтвердил отзыв. Его ключ доступа может действовать до исходного срока. После удаления повторить отзыв с устройства не получится.")
                }

                SectionLabel(text: "Антифрод")
                SurfaceCard {
                    Text("API Антифрод 1 курса подключается на стенде (FS_PETROVICH_AI_*): cookie-сессия petrovich_session, HTTP Basic больше не используется.")
                        .font(.caption)
                        .foregroundStyle(c.muted)
                    SettingsSwitchRow(
                        title: "При недоступности антифрода использовать общие правила",
                        subtitle: "Если API Антифрод не отвечает — стенд посчитает проблемы пороговыми правилами. Чувствительность может быть выше. Выключено — останется последний снимок с антифрода.",
                        isOn: $settings.anomalyFallbackRules
                    )
                    if !settings.anomalyFeedSource.isEmpty {
                        Text("Сейчас лента: \(settings.anomalyFeedSource)")
                            .font(.caption)
                            .foregroundStyle(c.muted)
                    }
                }

                if settings.demoMode {
                    SurfaceCard {
                        Text("Сейчас включён демо-режим.")
                            .foregroundStyle(c.med)
                    }
                }
            }
            .padding(16)
            .petrovichTabScrollInset()
        }
        .background(c.bg.ignoresSafeArea())
        .navigationTitle("Подключение и данные")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            user = settings.userName
            password = settings.password ?? ""
            serverURL = settings.serverURL
            identity.refreshLocalState()
            Task { await refreshSchemasIfNeeded() }
        }
        .task {
            _ = await identity.cleanupIfNeeded()
            if settings.backgroundOnServer || settings.standAccessGranted {
                await fleet.syncBackgroundAccess()
            }
        }
    }

    private func runImport() async {
        importBusy = true
        defer { importBusy = false }
        if let report = await fleet.importLocalAnomalyHistory() {
            status = "Перенос: отправлено \(report.sent), применено \(report.applied)"
        } else {
            status = "Нечего переносить или нет сессии"
        }
    }

    private func bindIdentity() async {
        identityBusy = true
        defer { identityBusy = false }
        do {
            identityMessage = try await identity.connect(password: identityPassword, consent: identityConsent)
            identityPassword = ""
            identityConsent = false
        } catch {
            identityMessage = error.localizedDescription
        }
    }

    private func verifyIdentity() async {
        identityBusy = true
        defer { identityBusy = false }
        do {
            identityMessage = try await identity.verify()
        } catch {
            identityMessage = error.localizedDescription
        }
    }

    private func revokeIdentity() async {
        identityBusy = true
        defer { identityBusy = false }
        let stillPending = await identity.disconnect()
        identityMessage = stillPending
            ? "Привязка отключена; отзыв сохранён и будет повторён"
            : "Привязка отключена"
    }

    @ViewBuilder
    private var backgroundStatusText: some View {
        if let err = fleet.backgroundError {
            Text("Стенд не принял доступ: \(err). Повторим при следующем обновлении")
                .font(.caption)
                .foregroundStyle(c.high)
        } else if let st = fleet.backgroundStatus {
            let interval: String = {
                let v = st.intervalMinutes
                return v.truncatingRemainder(dividingBy: 1) == 0 ? "\(Int(v))" : String(format: "%.1f", v)
            }()
            let base = st.passwordStored
                ? "Доступ стенда: сессия AutoGRAPH и сохранённый пароль"
                : "Доступ стенда: сессия AutoGRAPH"
            let scanPart: String = {
                guard let scan = st.lastScanAt else { return "" }
                let date = Date(timeIntervalSince1970: TimeInterval(scan) / 1000)
                return ". Последняя проверка: \(date.formatted(date: .abbreviated, time: .shortened))"
            }()
            let errPart = (st.lastError?.isEmpty == false) ? ". \(st.lastError!)" : ""
            Text("\(base). Проверка каждые \(interval) мин за последние \(st.windowHours) ч\(scanPart)\(errPart)")
                .font(.caption)
                .foregroundStyle(st.lastError == nil ? c.muted : c.high)
        } else if settings.standAccessGranted {
            Text("Передаём стенду доступ…")
                .font(.caption)
                .foregroundStyle(c.muted)
        }
    }

    private func field(_ title: String, text: Binding<String>) -> some View {
        TextField(title, text: text)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .padding()
            .background(c.surface2)
            .clipShape(RoundedRectangle(cornerRadius: 12))
    }

    private func saveServerURL() async {
        let normalized = serverURL.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if !normalized.isEmpty {
            guard let url = URL(string: normalized),
                  let scheme = url.scheme?.lowercased(),
                  scheme == "http" || scheme == "https" else {
                status = "Адрес должен начинаться с http:// или https://"
                return
            }
            #if !DEBUG
            if scheme != "https" {
                status = "Нужен адрес https:// — без шифрования стенд доступен только в отладочной сборке"
                return
            }
            #endif
        }

        let skipRevoke = urlWithoutRevoke == normalized
        if settings.standAccessGranted && !skipRevoke {
            await fleet.revokeBackgroundAccess()
            if fleet.backgroundError != nil, urlWithoutRevoke != normalized {
                urlWithoutRevoke = normalized
                status = "Прежний стенд не ответил — доступ для фоновой проверки там не отозван (без обновлений он удалится сам). Нажмите «Сохранить адрес» ещё раз, чтобы сменить адрес без отзыва"
                return
            }
        }
        let previousURL = settings.serverURL
        urlWithoutRevoke = nil
        settings.standAccessGranted = false
        settings.serverURL = normalized.isEmpty ? AppConfig.standURL.absoluteString : normalized
        serverURL = settings.serverURL
        fleet.refreshSessionBindings()
        if previousURL != settings.serverURL {
            invalidateIdentity("Адрес стенда изменён — подтвердите привязку заново")
        }
        status = normalized.isEmpty
            ? "Адрес стенда сброшен на \(AppConfig.standURL.absoluteString)"
            : "Адрес стенда сохранён"
        if settings.backgroundOnServer {
            await fleet.syncBackgroundAccess()
        }
    }

    private func invalidateIdentity(_ message: String) {
        identity.invalidateForAccountChange {
            durableChat.clearLocalPointer()
        }
        if identity.state.pendingRevocation || identity.state.hasLocalRecord {
            identityMessage = message
        }
    }

    private func refreshSchemasIfNeeded() async {
        guard schemas.isEmpty else { return }
        let token = settings.sessionToken
        if !token.isEmpty {
            if let list = try? await autoGraph.schemas(sessionToken: token), !list.isEmpty {
                schemas = list
                return
            }
        }
        guard !user.isEmpty, !password.isEmpty else { return }
        guard let fresh = try? await autoGraph.login(userName: user, password: password) else { return }
        settings.sessionToken = fresh
        if let list = try? await autoGraph.schemas(sessionToken: fresh) {
            schemas = list
        }
    }

    private func signIn() async {
        busy = true
        defer { busy = false }
        do {
            let token = try await autoGraph.login(userName: user, password: password)
            let list = try await autoGraph.schemas(sessionToken: token)
            let accountChanged = settings.userName != user || settings.schemaId != (list.count == 1 ? list[0].id : settings.schemaId)
            settings.userName = user
            settings.password = password
            settings.standPasswordRejected = ""
            settings.sessionToken = token
            settings.demoMode = false
            schemas = list
            if list.count == 1 {
                settings.schemaId = list[0].id
                settings.schemaName = list[0].name
            }
            fleet.refreshSessionBindings()
            if accountChanged {
                invalidateIdentity("Учётка изменена — подтвердите привязку заново")
            }
            status = "Вход выполнен. Схем: \(list.count)"
            await fleet.loadVehicles()
            await push.syncStoredTokenIfNeeded()
            if settings.backgroundOnServer {
                await fleet.syncBackgroundAccess()
            }
        } catch {
            status = error.localizedDescription
        }
    }
}
