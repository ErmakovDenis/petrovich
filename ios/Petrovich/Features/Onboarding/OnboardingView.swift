import SwiftUI

struct OnboardingView: View {
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var fleet: FleetRepository
    @EnvironmentObject private var push: PushRegistration
    @Environment(\.petrovichColors) private var c

    @State private var step = 0
    @State private var user = ""
    @State private var password = ""
    @State private var busy = false
    @State private var status: String?
    @State private var schemas: [Schema] = []
    @State private var selectedSchema: Schema?
    @State private var connectError: ConnectError?
    @Environment(\.openURL) private var openURL

    private let autoGraph = AutoGraphClient()
    private let dayTitles = ["Пн", "Вт", "Ср", "Чт", "Пт", "Сб", "Вс"]

    private struct ConnectError {
        var message: String
        var supportCode: String
    }

    var body: some View {
        Group {
            if let connectError {
                connectionError(connectError)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        Text("Шаг \(step + 1) из 4")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(c.muted)

                        ProgressView(value: Double(step + 1), total: 4)
                            .tint(c.accent)

                        switch step {
                        case 0: welcome
                        case 1: login
                        case 2: problems
                        default: finish
                        }
                    }
                    .padding(20)
                }
            }
        }
        .background(c.bg.ignoresSafeArea())
    }

    private func connectionError(_ error: ConnectError) -> some View {
        ScrollView {
            VStack(spacing: 18) {
                Text("Петрович.")
                    .font(.largeTitle.bold())
                    .foregroundStyle(c.accent)
                    .frame(maxWidth: .infinity, alignment: .leading)

                Image(systemName: "wifi.slash")
                    .font(.system(size: 36))
                    .foregroundStyle(c.muted)
                    .frame(width: 64, height: 64)
                    .background(c.surface2)
                    .clipShape(Circle())

                Text("Не получилось подключиться к АвтоГРАФ")
                    .font(.title2.bold())
                    .foregroundStyle(c.ink)
                    .multilineTextAlignment(.center)

                Text(error.message)
                    .font(.subheadline)
                    .foregroundStyle(c.muted)
                    .multilineTextAlignment(.center)

                SurfaceCard {
                    Text("Что сказать дилеру")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(c.ink)
                    Text("Нужен сервер АвтоГРАФ.WEB версии 2023.2.3.28 или новее.")
                        .font(.subheadline)
                        .foregroundStyle(c.muted)
                    Text("Код для поддержки: \(error.supportCode) · сервер дилера")
                        .font(.caption)
                        .foregroundStyle(c.faint)
                        .padding(.top, 4)
                }

                PrimaryButton(title: "Повторить") {
                    connectError = nil
                    Task { await signIn() }
                }
                SoftButton(title: "Написать дилеру") {
                    let body = """
                    Здравствуйте!

                    Не удаётся подключить приложение Петрович к АвтоГРАФ.WEB.
                    Нужна версия сервера 2023.2.3.28 или новее.

                    Код: \(error.supportCode)
                    Ошибка: \(error.message)
                    """
                    var comps = URLComponents()
                    comps.scheme = "mailto"
                    comps.queryItems = [
                        URLQueryItem(name: "subject", value: "Петрович · АвтоГРАФ.WEB"),
                        URLQueryItem(name: "body", value: body),
                    ]
                    if let url = comps.url { openURL(url) }
                }
                SoftButton(title: "Назад к логину") {
                    connectError = nil
                }
            }
            .padding(20)
        }
    }

    private var welcome: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Петрович.")
                .font(.largeTitle.bold())
                .foregroundStyle(c.accent)
            HStack {
                Spacer()
                ZStack {
                    Circle().fill(c.accent).frame(width: 72, height: 72)
                    Text("П").font(.title.bold()).foregroundStyle(c.onAccent)
                }
                Spacer()
            }
            Text("Здравствуйте!\nЯ Петрович")
                .font(.title2.bold())
                .foregroundStyle(c.ink)
            Text("Слежу за вашим автопарком и коротко расскажу, что важно.")
                .foregroundStyle(c.muted)

            featureRow("bell.badge", "Сразу сообщу, если с машиной что-то не так")
            featureRow("play.circle", "Каждое утро — короткий доклад")
            featureRow("phone", "Позвоню и напишу сотрудникам по вашей просьбе")

            PrimaryButton(title: "Войти через АвтоГРАФ") { step = 1 }
            SoftButton(title: "Демо-режим без логина") {
                Task {
                    await push.requestAuthorization()
                    await LocalNotifier.scheduleDailyReport(settings: settings)
                    settings.completeOnboarding(demo: true)
                }
            }
            Text("Данные берём только из вашей системы мониторинга АвтоГРАФ")
                .font(.caption)
                .foregroundStyle(c.muted)
                .frame(maxWidth: .infinity)
        }
    }

    private var login: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Вход в АвтоГРАФ")
                .font(.title2.bold())
                .foregroundStyle(c.ink)
            Text(AppConfig.autoGraphBaseURL.absoluteString)
                .font(.caption)
                .foregroundStyle(c.muted)

            TextField("Логин", text: $user)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .padding()
                .background(c.surface)
                .clipShape(RoundedRectangle(cornerRadius: 12))

            SecureField("Пароль", text: $password)
                .padding()
                .background(c.surface)
                .clipShape(RoundedRectangle(cornerRadius: 12))

            if let status {
                Text(status).font(.footnote).foregroundStyle(c.high)
            }

            PrimaryButton(title: busy ? "Входим…" : "Войти и загрузить схемы", enabled: !busy && !user.isEmpty) {
                Task { await signIn() }
            }

            if !schemas.isEmpty {
                SectionLabel(text: "Схема автопарка")
                Text("Выберите схему AutoGRAPH, с которой начнёте работу.")
                    .font(.subheadline)
                    .foregroundStyle(c.muted)
                Text("Другие схемы автопарков можно выбрать позже в Настройки → Подключение.")
                    .font(.caption)
                    .foregroundStyle(c.muted)
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(c.surface2)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                ForEach(schemas) { schema in
                    Button {
                        selectedSchema = schema
                    } label: {
                        HStack {
                            Image(systemName: selectedSchema?.id == schema.id ? "largecircle.fill.circle" : "circle")
                                .foregroundStyle(c.accent)
                            Text(schema.name).foregroundStyle(c.ink)
                            Spacer()
                        }
                        .padding(.vertical, 6)
                    }
                }
                if schemas.count > 1 {
                    SurfaceCard {
                        SettingsSwitchRow(
                            title: "Общий доклад по схемам",
                            subtitle: "Дом, доклад и Telegram — по всем схемам логина. Уведомления всё равно по каждой схеме отдельно.",
                            isOn: Binding(
                                get: { settings.combineSchemas },
                                set: { newValue in
                                    settings.combineSchemas = newValue
                                    Task { await fleet.syncCombineSchemas(enabled: newValue) }
                                }
                            )
                        )
                    }
                }
                PrimaryButton(title: "Продолжить", enabled: selectedSchema != nil) {
                    guard let selectedSchema else { return }
                    settings.schemaId = selectedSchema.id
                    settings.schemaName = selectedSchema.name
                    step = 2
                }
            }

            SoftButton(title: "Назад") { step = 0 }
        }
    }

    /// Как Android `Step.PROBLEMS` — какие события показывать.
    private var problems: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Какие события важны")
                .font(.title2.bold())
                .foregroundStyle(c.ink)
            Text("Выключенные типы не попадут в проблемы, push и доклады.")
                .font(.subheadline)
                .foregroundStyle(c.muted)

            ForEach(EventKinds.categories, id: \.id) { cat in
                Text(cat.title)
                    .font(.headline)
                    .foregroundStyle(c.ink)
                    .padding(.top, 4)
                SurfaceCard {
                    ForEach(EventKinds.byCategory[cat.id] ?? [], id: \.id) { kind in
                        Toggle(kind.title, isOn: Binding(
                            get: { settings.isKindEnabled(kind.id) },
                            set: { settings.setKindEnabled(kind.id, enabled: $0) }
                        ))
                        .tint(c.accent)
                    }
                }
            }

            PrimaryButton(title: "Дальше") { step = 3 }
            SoftButton(title: "Назад") { step = 1 }
        }
    }

    private var finish: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Как будем работать")
                .font(.title2.bold())
                .foregroundStyle(c.ink)

            Text("Оформление")
                .font(.headline)
            HStack(spacing: 8) {
                ForEach(ThemeMode.allCases) { mode in
                    PChip(title: mode.title, selected: settings.themeMode == mode) {
                        settings.themeMode = mode
                    }
                }
            }

            Text("Время доклада")
                .font(.headline)
            DatePicker(
                "Время",
                selection: Binding(
                    get: { Self.date(from: settings.reportTime) },
                    set: { settings.reportTime = Self.clock(from: $0) }
                ),
                displayedComponents: .hourAndMinute
            )
            .tint(c.accent)
            .labelsHidden()
            HStack {
                ForEach(["07:00", "08:00", "09:00", "10:00"], id: \.self) { t in
                    PChip(title: t, selected: settings.reportTime == t) {
                        settings.reportTime = t
                    }
                }
            }

            Text("Дни доклада")
                .font(.headline)
            HStack(spacing: 6) {
                ForEach(1...7, id: \.self) { day in
                    PChip(title: dayTitles[day - 1], selected: settings.reportDays.contains(day)) {
                        settings.toggleReportDay(day)
                    }
                }
            }

            Text("Доклад")
                .font(.headline)
            HStack(spacing: 8) {
                PChip(title: "Только текст", selected: !settings.voiceReportEnabled) {
                    settings.voiceReportEnabled = false
                }
                PChip(title: "Текст и голос", selected: settings.voiceReportEnabled) {
                    settings.voiceReportEnabled = true
                }
            }

            SurfaceCard {
                SettingsSwitchRow(
                    title: "Не больше 3 push в день",
                    subtitle: "Остальное — в утреннем докладе. Срочные без лимита.",
                    isOn: $settings.limitDailyPush
                )
                Divider()
                SettingsSwitchRow(
                    title: "Тихие часы",
                    subtitle: "\(settings.quietHoursStart)–\(settings.quietHoursEnd) — ночью только срочные",
                    isOn: $settings.quietHoursEnabled
                )
            }

            PrimaryButton(title: "Начать работу") {
                Task {
                    await push.requestAuthorization()
                    await LocalNotifier.scheduleDailyReport(settings: settings)
                    await push.syncStoredTokenIfNeeded()
                    settings.completeOnboarding(demo: false)
                }
            }
            SoftButton(title: "Назад") { step = 2 }
        }
    }

    private func featureRow(_ icon: String, _ text: String) -> some View {
        HStack(spacing: 12) {
            ZStack {
                Circle().fill(c.accentSoft).frame(width: 40, height: 40)
                Image(systemName: icon).foregroundStyle(c.accent)
            }
            Text(text).foregroundStyle(c.ink)
        }
    }

    private func signIn() async {
        busy = true
        status = nil
        defer { busy = false }
        do {
            let token = try await autoGraph.login(userName: user.trimmingCharacters(in: .whitespaces), password: password)
            let list = try await autoGraph.schemas(sessionToken: token)
            settings.userName = user.trimmingCharacters(in: .whitespaces)
            settings.password = password
            settings.sessionToken = token
            settings.demoMode = false
            schemas = list
            if list.count == 1 {
                selectedSchema = list[0]
                settings.schemaId = list[0].id
                settings.schemaName = list[0].name
            }
            status = "Вход выполнен. Схем: \(list.count)"
            await push.syncStoredTokenIfNeeded()
        } catch {
            let msg = error.localizedDescription
            status = msg
            let code = supportCode(for: error)
            connectError = ConnectError(
                message: msg.isEmpty
                    ? "Проверьте логин, пароль и адрес сервера в АвтоГРАФ.WEB. Если всё верно — скорее всего, у дилера старая версия сервера."
                    : msg,
                supportCode: code
            )
        }
    }

    private func supportCode(for error: Error) -> String {
        let raw = String(describing: error)
        let hash = abs(raw.hashValue % 900_000) + 100_000
        return "AG-\(hash)"
    }

    private static func date(from clock: String) -> Date {
        let parts = clock.split(separator: ":").compactMap { Int($0) }
        var comps = Calendar.current.dateComponents([.year, .month, .day], from: Date())
        comps.hour = parts.first ?? 9
        comps.minute = parts.count > 1 ? parts[1] : 0
        return Calendar.current.date(from: comps) ?? Date()
    }

    private static func clock(from date: Date) -> String {
        let cal = Calendar.current
        return String(format: "%02d:%02d", cal.component(.hour, from: date), cal.component(.minute, from: date))
    }
}
