import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var fleet: FleetRepository
    @EnvironmentObject private var push: PushRegistration
    @Environment(\.petrovichColors) private var c
    @State private var showNotificationExample = false
    @State private var showConnectionHelp = false

    private let quietStarts = ["21:00", "22:00", "23:00", "00:00"]
    private let quietEnds = ["06:00", "07:00", "08:00", "09:00"]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                SectionLabel(text: "Оформление")
                SurfaceCard {
                    HStack(spacing: 8) {
                        ForEach(ThemeMode.allCases) { mode in
                            PChip(title: mode.title, selected: settings.themeMode == mode) {
                                settings.themeMode = mode
                            }
                        }
                    }
                }

                SectionLabel(text: "Доклад")
                SurfaceCard {
                    SettingsSwitchRow(
                        title: "Общая сводка по схемам",
                        subtitle: "Дом, доклад и Telegram — по всем схемам логина. Уведомления всё равно по каждой схеме отдельно.",
                        isOn: Binding(
                            get: { settings.combineSchemas },
                            set: { newValue in
                                settings.combineSchemas = newValue
                                Task { await fleet.syncCombineSchemas(enabled: newValue) }
                            }
                        )
                    )
                    DatePicker(
                        "Время",
                        selection: Binding(
                            get: { Self.date(from: settings.reportTime) },
                            set: { settings.reportTime = Self.clock(from: $0) }
                        ),
                        displayedComponents: .hourAndMinute
                    )
                    .tint(c.accent)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack {
                            ForEach(["07:00", "08:00", "09:00", "09:30", "10:00"], id: \.self) { t in
                                PChip(title: t, selected: settings.reportTime == t) {
                                    settings.reportTime = t
                                }
                            }
                        }
                    }
                    Text("Дни недели").font(.caption).foregroundStyle(c.muted).padding(.top, 6)
                    HStack(spacing: 6) {
                        ForEach([(1, "Пн"), (2, "Вт"), (3, "Ср"), (4, "Чт"), (5, "Пт"), (6, "Сб"), (7, "Вс")], id: \.0) { day, title in
                            PChip(title: title, selected: settings.reportDays.contains(day)) {
                                settings.toggleReportDay(day)
                            }
                        }
                    }
                }

                SectionLabel(text: "Тихие часы")
                SurfaceCard {
                    SettingsSwitchRow(
                        title: "Не беспокоить ночью",
                        subtitle: "Push и доклад не трогают в выбранном окне (локальное время)",
                        isOn: $settings.quietHoursEnabled
                    )
                    if settings.quietHoursEnabled {
                        Text("С").font(.caption).foregroundStyle(c.muted)
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack {
                                ForEach(quietStarts, id: \.self) { t in
                                    PChip(title: t, selected: settings.quietHoursStart == t) {
                                        settings.quietHoursStart = t
                                    }
                                }
                            }
                        }
                        Text("До").font(.caption).foregroundStyle(c.muted)
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack {
                                ForEach(quietEnds, id: \.self) { t in
                                    PChip(title: t, selected: settings.quietHoursEnd == t) {
                                        settings.quietHoursEnd = t
                                    }
                                }
                            }
                        }
                    }
                }

                SectionLabel(text: "Какие события показывать")
                SurfaceCard {
                    Text("Выключенные типы скрываются в «Проблемах» и не должны приходить в уведомлениях.")
                        .font(.caption)
                        .foregroundStyle(c.muted)
                    ForEach(EventKinds.categories, id: \.id) { cat in
                        Text(cat.title)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(c.ink)
                            .padding(.top, 8)
                        ForEach(EventKinds.byCategory[cat.id] ?? [], id: \.id) { kind in
                            Toggle(isOn: Binding(
                                get: { settings.isKindEnabled(kind.id) },
                                set: { enabled in
                                    settings.setKindEnabled(kind.id, enabled: enabled)
                                    Task { await fleet.pushMutedKinds(settings.mutedKinds) }
                                }
                            )) {
                                Text(kind.title)
                                    .font(.subheadline)
                                    .foregroundStyle(c.ink)
                            }
                            .tint(c.accent)
                        }
                    }
                }

                SectionLabel(text: "Уведомления на телефоне")
                SurfaceCard {
                    SettingsSwitchRow(
                        title: "Push с приложения",
                        subtitle: settings.telegramLinked
                            ? "Можно выключить, если события уже идут в Telegram"
                            : "Пока Telegram не подключён, push остаются на телефоне",
                        isOn: Binding(
                            get: { settings.telegramLinked ? settings.appPushEnabled : true },
                            set: { settings.appPushEnabled = $0 }
                        )
                    )
                    Divider()
                    SettingsSwitchRow(
                        title: "Не больше 3 в день",
                        subtitle: "Остальное — в докладе. Срочные без лимита.",
                        isOn: $settings.limitDailyPush
                    )
                    Divider()
                    SettingsSwitchRow(
                        title: "Срочные",
                        subtitle: "Критичные события на телефон",
                        isOn: $settings.pushCritical
                    )
                    Divider()
                    SettingsSwitchRow(
                        title: "Предупреждения",
                        subtitle: "В тихие часы и при лимите — только срочные",
                        isOn: $settings.pushWarning
                    )
                    Divider()
                    PrimaryButton(title: push.isAuthorized ? "Push разрешены" : "Разрешить уведомления", enabled: !push.isAuthorized) {
                        Task { await push.requestAuthorization() }
                    }
                    if !push.statusText.isEmpty {
                        Text(push.statusText).font(.caption).foregroundStyle(c.muted)
                    }
                }

                SectionLabel(text: "Главная")
                NavigationLink {
                    WidgetsCatalogView()
                } label: {
                    settingsLink(title: "Сводка на главной", subtitle: "Какие виджеты показывать каждый день")
                }
                .buttonStyle(.plain)

                SectionLabel(text: "Петрович")
                SurfaceCard {
                    SettingsSwitchRow(
                        title: "Озвучивать доклад",
                        subtitle: "При открытии «Доклада» читать сводку вслух",
                        isOn: $settings.voiceReportEnabled
                    )
                    Divider()
                    SettingsSwitchRow(
                        title: "История чата на стенде",
                        subtitle: "Нужна привязка аккаунта в «Подключение и данные». Выключено — обычный чат без памяти на сервере.",
                        isOn: $settings.serverChatHistory
                    )
                }

                SectionLabel(text: "Ещё")
                NavigationLink {
                    ContactsView()
                } label: {
                    settingsLink(title: "Контакты", subtitle: "Кому звонить и писать при разборе")
                }
                .buttonStyle(.plain)
                NavigationLink {
                    TelegramView()
                } label: {
                    settingsLink(title: "Telegram", subtitle: "Подключить бота и выбрать, что присылать")
                }
                .buttonStyle(.plain)
                NavigationLink {
                    ConnectionView()
                } label: {
                    settingsLink(title: "Подключение и данные", subtitle: "AutoGRAPH, стенд")
                }
                .buttonStyle(.plain)

                SectionLabel(text: "Помощь")
                SurfaceCard {
                    helpRow("Как выглядит срочное уведомление") {
                        showNotificationExample = true
                    }
                    Divider()
                    helpRow("Если не удаётся подключиться") {
                        showConnectionHelp = true
                    }
                    Divider()
                    helpRow("Пройти знакомство заново") {
                        settings.onboarded = false
                    }
                }

                SoftButton(title: "Выйти", ink: c.high) {
                    settings.signOut()
                }
            }
            .padding(16)
            .petrovichTabScrollInset()
        }
        .background(c.bg.ignoresSafeArea())
        .navigationTitle("Настройки")
        .sheet(isPresented: $showNotificationExample) {
            NotificationExampleSheet()
        }
        .sheet(isPresented: $showConnectionHelp) {
            ConnectionHelpSheet()
        }
    }

    private func helpRow(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Text(title)
                    .font(.subheadline)
                    .foregroundStyle(c.ink)
                    .multilineTextAlignment(.leading)
                Spacer()
                Image(systemName: "chevron.right").foregroundStyle(c.muted)
            }
            .padding(.vertical, 4)
        }
        .buttonStyle(.plain)
    }

    private func settingsLink(title: String, subtitle: String) -> some View {
        SurfaceCard {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(c.ink)
                    Text(subtitle).font(.caption).foregroundStyle(c.muted)
                }
                Spacer()
                Image(systemName: "chevron.right").foregroundStyle(c.muted)
            }
        }
    }

    /// "HH:mm" → Date (сегодня); для DatePicker.
    private static func date(from clock: String) -> Date {
        let parts = clock.split(separator: ":").compactMap { Int($0) }
        var cal = Calendar.current
        cal.locale = Locale(identifier: "ru_RU")
        var comps = cal.dateComponents([.year, .month, .day], from: Date())
        comps.hour = parts.count > 0 ? parts[0] : 9
        comps.minute = parts.count > 1 ? parts[1] : 0
        return cal.date(from: comps) ?? Date()
    }

    private static func clock(from date: Date) -> String {
        let cal = Calendar.current
        let h = cal.component(.hour, from: date)
        let m = cal.component(.minute, from: date)
        return String(format: "%02d:%02d", h, m)
    }
}
