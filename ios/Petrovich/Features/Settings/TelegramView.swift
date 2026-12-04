import SwiftUI

struct TelegramView: View {
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var fleet: FleetRepository
    @EnvironmentObject private var identity: AssistantIdentityStore
    @Environment(\.petrovichColors) private var c
    @Environment(\.openURL) private var openURL

    @State private var code = ""
    @State private var status: String?
    @State private var chats: [TelegramChat] = []
    @State private var botURL: URL?
    @State private var busy = false
    @State private var identityCode = ""
    @State private var identityConsent = false
    @State private var identityBusy = false
    @State private var identityStatus: String?
    @State private var identityLinks: [TelegramIdentityLink] = []

    /// Как Android `TelegramScreen.ready`: бот только при фоне на стенде.
    private var ready: Bool {
        settings.backgroundOnServer && settings.standAccessGranted
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                SurfaceCard {
                    Text("Бот «Петровича» присылает события парка в Telegram. Работает по доступу фоновой проверки стенда.")
                        .font(.caption)
                        .foregroundStyle(c.muted)
                }

                if !ready {
                    SectionLabel(text: "Подключение")
                    SurfaceCard {
                        Text(
                            !settings.backgroundOnServer
                                ? "Сначала включите «Фоновая проверка» в настройках уведомлений: бот работает по доступу стенда к AutoGRAPH"
                                : "Ждём, пока стенд получит доступ фоновой проверки, — обычно это занимает несколько секунд"
                        )
                        .font(.subheadline)
                        .foregroundStyle(c.ink)
                        NavigationLink {
                            ConnectionView()
                        } label: {
                            Text("Открыть «Подключение и данные»")
                                .font(.headline)
                                .frame(maxWidth: .infinity)
                                .frame(height: 52)
                                .foregroundStyle(c.ink)
                                .background(c.surface2)
                                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                        }
                        .buttonStyle(.plain)
                    }
                } else {
                SectionLabel(text: chats.isEmpty ? "Подключить бота" : "Подключить ещё один чат")
                SurfaceCard {
                    Text("1. Откройте бота и отправьте /start.\n2. Введите здесь код, который пришлёт бот.")
                        .font(.subheadline)
                    if let botURL {
                        SoftButton(title: "Открыть @\(botURL.lastPathComponent)") {
                            openURL(botURL)
                        }
                    } else {
                        SoftButton(title: "Получить ссылку на бота") {
                            Task { await requestLink() }
                        }
                    }
                    TextField("XXXX-XXXX", text: $code)
                        .textInputAutocapitalization(.characters)
                        .autocorrectionDisabled()
                        .padding()
                        .background(c.surface2)
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                    PrimaryButton(
                        title: "Подключить",
                        enabled: !busy && code.filter(\.isLetter).count + code.filter(\.isNumber).count >= 8
                    ) {
                        Task { await pair() }
                    }
                    SoftButton(title: "Обновить список чатов") {
                        Task { await reload() }
                    }
                    if let status {
                        Text(status).font(.caption).foregroundStyle(c.muted)
                    }
                }

                if !chats.isEmpty {
                    SectionLabel(text: "Подключённые чаты")
                    ForEach(chats) { chat in
                        NavigationLink {
                            TelegramChatDetailView(chat: chat) { updated in
                                if let i = chats.firstIndex(where: { $0.chatId == updated.chatId }) {
                                    chats[i] = updated
                                }
                            }
                        } label: {
                            SurfaceCard {
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(chat.title ?? "чат \(chat.chatId)")
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundStyle(c.ink)
                                        Text("\(chat.userName) · \(chat.schemaName)")
                                            .font(.caption)
                                            .foregroundStyle(c.muted)
                                        Text("Выкл. событий: \(chat.subscription.mutedKinds.count)")
                                            .font(.caption2)
                                            .foregroundStyle(c.faint)
                                    }
                                    Spacer()
                                    Image(systemName: "chevron.right").foregroundStyle(c.muted)
                                }
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }

                SectionLabel(text: "Telegram: личный профиль")
                SurfaceCard {
                    Text("Отправьте /identity в личном чате с ботом и введите персональный код. Старое подключение уведомлений отдельного согласия не заменяет.")
                        .font(.caption)
                        .foregroundStyle(c.muted)
                    if !identity.state.connected {
                        Text("Сначала привяжите аккаунт в «Подключение и данные».")
                            .font(.caption)
                            .foregroundStyle(c.med)
                    } else {
                        TextField("Персональный код из Telegram", text: $identityCode)
                            .padding()
                            .background(c.surface2)
                            .clipShape(RoundedRectangle(cornerRadius: 12))
                        Toggle(isOn: $identityConsent) {
                            Text("Это мой личный чат. Разрешаю связать его с профилем Петровича.")
                                .font(.caption)
                                .foregroundStyle(c.muted)
                        }
                        .tint(c.accent)
                        PrimaryButton(
                            title: identityBusy ? "Подключаю…" : "Подключить личный чат",
                            enabled: !identityBusy && identityConsent && !identityCode.trimmingCharacters(in: .whitespaces).isEmpty
                        ) {
                            Task { await pairIdentity() }
                        }
                        SoftButton(title: "Показать привязки", enabled: !identityBusy) {
                            Task { await loadIdentityLinks() }
                        }
                        ForEach(identityLinks) { link in
                            SoftButton(title: "Отключить чат \(link.chatId)", enabled: !identityBusy, ink: c.high) {
                                Task { await unlinkIdentity(link.chatId) }
                            }
                        }
                    }
                    if let identityStatus {
                        Text(identityStatus).font(.caption).foregroundStyle(c.muted)
                    }
                }
                } // ready
            }
            .padding(16)
            .petrovichTabScrollInset()
        }
        .background(c.bg.ignoresSafeArea())
        .navigationTitle("Telegram")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            identity.refreshLocalState()
            if ready {
                await reload()
            }
        }
        .onChange(of: ready) { _, isReady in
            guard isReady else { return }
            Task { await reload() }
        }
    }

    private func pairIdentity() async {
        identityBusy = true
        defer { identityBusy = false }
        do {
            let linked = try await identity.pairTelegram(code: identityCode, consent: identityConsent)
            identityLinks = [linked]
            identityCode = ""
            identityConsent = false
            identityStatus = "Личный чат подключён. Проверить: /identity_status; отключить: /forget_identity"
        } catch {
            identityStatus = error.localizedDescription
        }
    }

    private func loadIdentityLinks() async {
        identityBusy = true
        defer { identityBusy = false }
        do {
            identityLinks = try await identity.telegramLinks()
            identityStatus = identityLinks.isEmpty ? "Подключённых личных чатов нет" : "Привязки загружены"
        } catch {
            identityStatus = error.localizedDescription
        }
    }

    private func unlinkIdentity(_ chatId: String) async {
        identityBusy = true
        defer { identityBusy = false }
        do {
            try await identity.unlinkTelegram(chatId: chatId)
            identityLinks.removeAll { $0.chatId == chatId }
            identityStatus = "Личный профиль этого чата отключён"
        } catch {
            identityStatus = error.localizedDescription
        }
    }

    private func reload() async {
        busy = true
        defer { busy = false }
        do {
            let resp = try await fleet.telegramChats()
            chats = resp.chats
            botURL = resp.botUrl.flatMap(URL.init(string:))
            settings.telegramLinked = !chats.isEmpty
            if let first = chats.first {
                settings.mutedKinds = Set(first.subscription.mutedKinds)
            }
            status = chats.isEmpty ? "Чатов пока нет" : "Чатов: \(chats.count)"
        } catch {
            status = error.localizedDescription
        }
    }

    private func requestLink() async {
        busy = true
        defer { busy = false }
        do {
            let link = try await fleet.telegramLink()
            botURL = URL(string: link.url)
            status = "Ссылка получена"
            if let botURL { openURL(botURL) }
        } catch {
            status = error.localizedDescription
        }
    }

    private func pair() async {
        busy = true
        defer { busy = false }
        do {
            _ = try await fleet.telegramPair(code: code)
            code = ""
            status = "Чат подключён"
            await reload()
        } catch {
            status = error.localizedDescription
        }
    }
}

struct TelegramChatDetailView: View {
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var fleet: FleetRepository
    @Environment(\.petrovichColors) private var c

    @State var chat: TelegramChat
    var onUpdate: (TelegramChat) -> Void

    @State private var status: String?
    @State private var busy = false

    /// Как Android `DAILY_TIMES`.
    private static let dailyTimes = ["07:00", "08:00", "09:00", "09:30", "10:00", "12:00", "17:00", "18:00"]
    /// Как Android `QUIET`: 22–7 / 23–7 / выкл.
    private static let quietPresets: [(from: Int?, to: Int?, label: String)] = [
        (22, 7, "22–7"),
        (23, 7, "23–7"),
        (nil, nil, "Выкл"),
    ]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                SurfaceCard {
                    Text(chat.title ?? "чат \(chat.chatId)")
                        .font(.headline)
                    Text("\(chat.userName) · \(chat.schemaName)")
                        .font(.caption)
                        .foregroundStyle(c.muted)
                }

                SectionLabel(text: "Уведомления")
                SurfaceCard {
                    Toggle("Предупреждения", isOn: binding(\.warnings)).tint(c.accent)
                    Toggle("Инфо", isOn: binding(\.info)).tint(c.accent)
                }
                .task {
                    if fleet.vehicles.isEmpty {
                        await fleet.loadVehicles()
                    }
                }

                SectionLabel(text: "Машины")
                SurfaceCard {
                    Toggle("Все машины", isOn: Binding(
                        get: { chat.subscription.vehicleIds == nil },
                        set: { all in
                            var s = chat.subscription
                            s.vehicleIds = all ? nil : fleet.vehicles.map(\.id)
                            Task { await save(s) }
                        }
                    ))
                    .tint(c.accent)
                    if let chosen = chat.subscription.vehicleIds {
                        Text("Выбрано \(chosen.count) из \(fleet.vehicles.count)")
                            .font(.caption)
                            .foregroundStyle(c.muted)
                        ForEach(fleet.vehicles.prefix(40)) { v in
                            Toggle(v.listName, isOn: Binding(
                                get: { chosen.contains(v.id) },
                                set: { on in
                                    var s = chat.subscription
                                    var ids = Set(s.vehicleIds ?? [])
                                    if on { ids.insert(v.id) } else { ids.remove(v.id) }
                                    s.vehicleIds = Array(ids).sorted()
                                    Task { await save(s) }
                                }
                            ))
                            .tint(c.accent)
                        }
                    }
                }

                SectionLabel(text: "Лимит и повторы")
                SurfaceCard {
                    Text("Не больше в день (кроме критичных)")
                        .font(.caption)
                        .foregroundStyle(c.muted)
                    HStack {
                        ForEach([Optional(3), Optional(5), Optional(10), nil] as [Int?], id: \.self) { lim in
                            PChip(
                                title: lim.map(String.init) ?? "Нет",
                                selected: chat.subscription.dailyLimit == lim
                            ) {
                                var s = chat.subscription
                                s.dailyLimit = lim
                                Task { await save(s) }
                            }
                        }
                    }
                    Text("Повтор того же события")
                        .font(.caption)
                        .foregroundStyle(c.muted)
                        .padding(.top, 8)
                    HStack {
                        ForEach([Optional(1), Optional(3), Optional(6), nil] as [Int?], id: \.self) { h in
                            PChip(
                                title: h.map { "\($0) ч" } ?? "Каждый раз",
                                selected: chat.subscription.repeatHours == h
                            ) {
                                var s = chat.subscription
                                s.repeatHours = h
                                Task { await save(s) }
                            }
                        }
                    }
                }

                SectionLabel(text: "Доклады в боте")
                SurfaceCard {
                    Toggle("Утренний доклад", isOn: Binding(
                        get: { chat.subscription.reports.daily },
                        set: { v in
                            var s = chat.subscription
                            s.reports.daily = v
                            Task { await save(s) }
                        }
                    )).tint(c.accent)
                    if chat.subscription.reports.daily {
                        Text("Время утреннего доклада")
                            .font(.caption)
                            .foregroundStyle(c.muted)
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 6) {
                                ForEach(Self.dailyTimes, id: \.self) { t in
                                    PChip(title: t, selected: chat.subscription.reports.dailyTime == t) {
                                        var s = chat.subscription
                                        s.reports.dailyTime = t
                                        Task { await save(s) }
                                    }
                                }
                            }
                        }
                        Toggle("Только будни", isOn: Binding(
                            get: { chat.subscription.reports.weekdaysOnly },
                            set: { v in
                                var s = chat.subscription
                                s.reports.weekdaysOnly = v
                                Task { await save(s) }
                            }
                        )).tint(c.accent)
                        Toggle("Даже без событий", isOn: Binding(
                            get: { chat.subscription.reports.whenEmpty },
                            set: { v in
                                var s = chat.subscription
                                s.reports.whenEmpty = v
                                Task { await save(s) }
                            }
                        )).tint(c.accent)
                    }
                    Toggle("Недельная сводка", isOn: Binding(
                        get: { chat.subscription.reports.weekly },
                        set: { v in
                            var s = chat.subscription
                            s.reports.weekly = v
                            Task { await save(s) }
                        }
                    )).tint(c.accent)
                    if chat.subscription.reports.weekly {
                        Text("Время недельной сводки")
                            .font(.caption)
                            .foregroundStyle(c.muted)
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 6) {
                                ForEach(Self.dailyTimes, id: \.self) { t in
                                    PChip(title: t, selected: chat.subscription.reports.weeklyTime == t) {
                                        var s = chat.subscription
                                        s.reports.weeklyTime = t
                                        Task { await save(s) }
                                    }
                                }
                            }
                        }
                    }
                }

                SectionLabel(text: "Тихие часы в боте")
                SurfaceCard {
                    Text("В тихие часы бот шлёт только срочное.")
                        .font(.caption)
                        .foregroundStyle(c.muted)
                    HStack(spacing: 6) {
                        ForEach(Self.quietPresets, id: \.label) { preset in
                            let selected =
                                chat.subscription.quietFromHour == preset.from
                                && chat.subscription.quietToHour == preset.to
                            PChip(title: preset.label, selected: selected) {
                                var s = chat.subscription
                                s.quietFromHour = preset.from
                                s.quietToHour = preset.to
                                Task { await save(s) }
                            }
                        }
                    }
                    if let from = chat.subscription.quietFromHour,
                       let to = chat.subscription.quietToHour,
                       !Self.quietPresets.contains(where: { $0.from == from && $0.to == to }) {
                        Text("Сейчас: \(String(format: "%02d", from)):00–\(String(format: "%02d", to)):00")
                            .font(.caption)
                            .foregroundStyle(c.muted)
                    }
                }

                SectionLabel(text: "Какие события присылать")
                SurfaceCard {
                    ForEach(EventKinds.categories, id: \.id) { cat in
                        Text(cat.title).font(.subheadline.weight(.semibold)).padding(.top, 4)
                        ForEach(EventKinds.byCategory[cat.id] ?? [], id: \.id) { kind in
                            Toggle(kind.title, isOn: Binding(
                                get: { !chat.subscription.mutedKinds.contains(kind.id) },
                                set: { enabled in
                                    var s = chat.subscription
                                    var muted = Set(s.mutedKinds)
                                    if enabled { muted.remove(kind.id) } else { muted.insert(kind.id) }
                                    s.mutedKinds = Array(muted).sorted()
                                    Task { await save(s) }
                                }
                            ))
                            .tint(c.accent)
                        }
                    }
                }

                SoftButton(title: "Отключить этот чат", ink: c.high) {
                    Task { await unlink() }
                }
                if let status {
                    Text(status).font(.caption).foregroundStyle(c.muted)
                }
            }
            .padding(16)
            .petrovichTabScrollInset()
        }
        .background(c.bg.ignoresSafeArea())
        .navigationTitle("Чат")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func binding(_ keyPath: WritableKeyPath<TelegramSubscription, Bool>) -> Binding<Bool> {
        Binding(
            get: { chat.subscription[keyPath: keyPath] },
            set: { value in
                var s = chat.subscription
                s[keyPath: keyPath] = value
                Task { await save(s) }
            }
        )
    }

    private func save(_ subscription: TelegramSubscription) async {
        busy = true
        defer { busy = false }
        do {
            let updated = try await fleet.telegramSetSubscription(chatId: chat.chatId, subscription: subscription)
            chat = updated
            onUpdate(updated)
            settings.mutedKinds = Set(updated.subscription.mutedKinds)
            status = "Сохранено"
        } catch {
            status = error.localizedDescription
        }
    }

    private func unlink() async {
        do {
            _ = try await fleet.telegramUnlink(chatId: chat.chatId)
            status = "Чат отключён"
        } catch {
            status = error.localizedDescription
        }
    }
}
