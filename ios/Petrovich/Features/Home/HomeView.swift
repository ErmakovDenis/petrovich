import SwiftUI

struct HomeView: View {
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var fleet: FleetRepository
    @EnvironmentObject private var notifications: NotificationStore
    @EnvironmentObject private var reportsPeriod: ReportsPeriodStore
    @Environment(\.petrovichColors) private var c

    @State private var scanning = false
    @State private var scanError: String?
    /// Тик раз в минуту — как Android `produceState` для «проверено N мин назад» / stale.
    @State private var nowTick = Date()
    @StateObject private var speaker = SpeechPlayer()

    private var period: WidgetPeriod { reportsPeriod.period }
    private var customFrom: Binding<Date> {
        Binding(get: { reportsPeriod.customFrom }, set: { reportsPeriod.customFrom = $0 })
    }
    private var customTo: Binding<Date> {
        Binding(get: { reportsPeriod.customTo }, set: { reportsPeriod.customTo = $0 })
    }

    private var greeting: String {
        let h = Calendar.current.component(.hour, from: Date())
        if h < 12 { return "Доброе утро" }
        if h < 18 { return "Добрый день" }
        return "Добрый вечер"
    }

    private var homeBrief: HomeBrief {
        HomeBrief(
            anomalies: fleet.anomalies,
            muted: settings.mutedKinds,
            vehicleCount: fleet.vehicles.isEmpty ? nil : fleet.vehicles.count,
            scanned: settings.lastScanAt > 0 || settings.demoMode || !fleet.anomalies.isEmpty
        )
    }

    private var fleetFreshnessText: String? {
        guard settings.lastScanAt > 0 else { return nil }
        let minutes = Int((nowTick.timeIntervalSince1970 - TimeInterval(settings.lastScanAt) / 1000) / 60)
        if minutes < 1 { return "только что" }
        if minutes < 60 { return "проверено \(minutes) мин назад" }
        return "проверено \(minutes / 60) ч назад"
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(Date.now, format: .dateTime.weekday(.wide).day().month(.wide))
                            .font(PetrovichFont.ui(13))
                            .foregroundStyle(c.muted)
                        Text(greeting)
                            .font(PetrovichFont.display(22, weight: .bold))
                            .foregroundStyle(c.ink)
                    }
                    Spacer(minLength: 0)
                    NavigationLink {
                        NotificationsView()
                    } label: {
                        ZStack(alignment: .topTrailing) {
                            Image(systemName: "bell")
                                .font(.body.weight(.semibold))
                                .foregroundStyle(c.ink)
                                .frame(width: 40, height: 40)
                                .background(c.surface2)
                                .clipShape(Circle())
                            if notifications.unreadCount > 0 {
                                Text(notifications.unreadCount > 9 ? "9+" : "\(notifications.unreadCount)")
                                    .font(PetrovichFont.ui(9, weight: .bold))
                                    .foregroundStyle(c.onHigh)
                                    .frame(width: 16, height: 16)
                                    .background(c.high)
                                    .clipShape(Circle())
                                    .offset(x: 3, y: -3)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                    Button {
                        NotificationCenter.default.post(
                            name: .openChatTab,
                            object: nil,
                            userInfo: ["startVoice": true]
                        )
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "mic.fill")
                                .font(.system(size: 14, weight: .semibold))
                            Text("Спросить")
                                .font(PetrovichFont.ui(14, weight: .semibold))
                        }
                        .foregroundStyle(c.ink)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .background(c.surface)
                        .overlay(Capsule().stroke(c.line, lineWidth: 1))
                        .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }

                StatusBanner(
                    brief: homeBrief,
                    freshness: fleetFreshnessText,
                    speaking: speaker.speaking,
                    voiceEnabled: settings.voiceReportEnabled,
                    scanError: scanError,
                    onSpeak: { speaker.toggle(homeBrief.speechBody()) },
                    onOpenProblems: { NotificationCenter.default.post(name: .openProblemsTab, object: nil) },
                    onRetryScan: { Task { await runScan() } }
                )

                FeedDisclaimer(
                    feedSource: settings.anomalyFeedSource,
                    apiUpdatedAt: settings.anomalyApiUpdatedAt
                )

                fleetTiles

                SectionLabel(text: "Неделя в цифрах")
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack {
                        ForEach(WidgetPeriod.allCases) { p in
                            PChip(title: p.title, selected: period == p && reportsPeriod.shiftedFrom == nil) {
                                reportsPeriod.selectPreset(p)
                                Task { await reloadWidgets() }
                            }
                        }
                    }
                }
                if period == .custom && reportsPeriod.shiftedFrom == nil {
                    SurfaceCard {
                        DatePicker("С", selection: customFrom, in: ...reportsPeriod.customTo, displayedComponents: .date)
                        DatePicker("По", selection: customTo, in: reportsPeriod.customFrom..., displayedComponents: .date)
                        SoftButton(title: "Применить период") {
                            reportsPeriod.applyCustom(from: reportsPeriod.customFrom, to: reportsPeriod.customTo)
                            Task { await reloadWidgets() }
                        }
                    }
                }
                HStack {
                    Button {
                        reportsPeriod.shift(-1)
                        Task { await reloadWidgets() }
                    } label: {
                        Image(systemName: "chevron.left").frame(width: 36, height: 36)
                    }
                    .disabled(!reportsPeriod.canGoPrev)
                    Text(reportsPeriod.rangeCaption)
                        .font(.caption)
                        .foregroundStyle(c.muted)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: .infinity)
                    Button {
                        reportsPeriod.shift(1)
                        Task { await reloadWidgets() }
                    } label: {
                        Image(systemName: "chevron.right").frame(width: 36, height: 36)
                    }
                    .disabled(!reportsPeriod.canGoNext)
                }

                if settings.homeWidgets.isEmpty {
                    SurfaceCard {
                        Text("Нет виджетов на главной")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(c.ink)
                        Text("Добавьте их в каталоге сводки")
                            .font(.caption)
                            .foregroundStyle(c.muted)
                    }
                }

                widgetsGrid

                NavigationLink {
                    WidgetsCatalogView()
                } label: {
                    Text("+ Добавить или убрать виджеты")
                        .font(PetrovichFont.ui(15, weight: .bold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 16)
                        .foregroundStyle(c.accent)
                        .dashedBorder(color: c.line, cornerRadius: 18)
                        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                }
                .buttonStyle(.plain)

                if isScanStale {
                    SurfaceCard {
                        Text("Стенд давно не проверял данные")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(c.high)
                        Text("Последняя проверка — \(scanAgeText). AutoGRAPH или стенд недоступны, сведения ниже могут быть устаревшими.")
                            .font(.caption)
                            .foregroundStyle(c.muted)
                        SoftButton(title: scanning ? "Проверяю…" : "Проверить сейчас", enabled: !scanning) {
                            Task { await runScan() }
                        }
                    }
                }

                SectionLabel(text: "Данные по машинам")
                VStack(spacing: 8) {
                    HStack(spacing: 10) {
                        NavigationLink {
                            TelemetryCategoryView(mode: .tables)
                        } label: {
                            SurfaceCard(padding: 12) {
                                Text("Таблицы").font(.subheadline.weight(.semibold)).foregroundStyle(c.ink)
                                Text("Значения по времени").font(.caption2).foregroundStyle(c.muted).lineLimit(2)
                            }
                        }
                        .buttonStyle(.plain)
                        NavigationLink {
                            TelemetryCategoryView(mode: .charts)
                        } label: {
                            SurfaceCard(padding: 12) {
                                Text("Графики").font(.subheadline.weight(.semibold)).foregroundStyle(c.ink)
                                Text("Линии и аномалии").font(.caption2).foregroundStyle(c.muted).lineLimit(2)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                    NavigationLink {
                        PeriodReportsView()
                    } label: {
                        SurfaceCard(padding: 12) {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("Отчёты").font(.subheadline.weight(.semibold)).foregroundStyle(c.ink)
                                    Text("Сводка по периодам").font(.caption2).foregroundStyle(c.muted)
                                }
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(c.faint)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                }

                NavigationLink {
                    ReportView()
                } label: {
                    SurfaceCard(padding: 0, cornerRadius: 16, spacing: 0) {
                        HStack(spacing: 12) {
                            ZStack {
                                Circle().fill(c.accentSoft).frame(width: 40, height: 40)
                                Image(systemName: "doc.text")
                                    .font(.system(size: 16, weight: .semibold))
                                    .foregroundStyle(c.accent)
                            }
                            Text("Доклад на \(settings.reportTime) готов")
                                .font(PetrovichFont.display(15, weight: .bold))
                                .foregroundStyle(c.ink)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            Text("Открыть")
                                .font(PetrovichFont.ui(14, weight: .semibold))
                                .foregroundStyle(c.accent)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 12)
                    }
                }
                .buttonStyle(.plain)

                if let err = fleet.lastError {
                    Text(err).font(.caption).foregroundStyle(c.med)
                }
            }
            .padding(16)
            .petrovichTabScrollInset()
        }
        .background(c.bg.ignoresSafeArea())
        .navigationBarHidden(true)
        .task {
            await fleet.loadVehicles()
            await fleet.loadAnomalies()
            // Первая точка отсчёта пушей — без уведомлений обо всей истории.
            _ = fleet.takeFreshForNotify(advance: false)
            await reloadWidgets()
            notifications.syncFromAnomalies(fleet.anomalies, settings: settings)
            await LocalNotifier.scheduleDailyReport(settings: settings)
            await LocalNotifier.deliverDailyReportIfDue(anomalies: fleet.anomalies, settings: settings)
            Task { await fleet.prefetchWidgetPeriods() }
            Task { await fleet.ensureFleetSnapshotFresh() }
            if shouldAutoScan {
                await runScan()
            }
            if settings.backgroundOnServer {
                await fleet.syncBackgroundAccess()
                if let scan = fleet.backgroundStatus?.lastScanAt, scan > settings.lastScanAt {
                    settings.lastScanAt = scan
                }
            }
        }
        .task {
            while !Task.isCancelled {
                nowTick = Date()
                try? await Task.sleep(nanoseconds: 60_000_000_000)
            }
        }
        .onChange(of: fleet.anomalies) { _, _ in
            notifications.syncFromAnomalies(fleet.anomalies, settings: settings)
        }
        .onChange(of: settings.reportTime) { _, _ in
            Task { await LocalNotifier.scheduleDailyReport(settings: settings) }
        }
        .onChange(of: settings.reportDays) { _, _ in
            Task { await LocalNotifier.scheduleDailyReport(settings: settings) }
        }
        .onChange(of: settings.appPushEnabled) { _, _ in
            Task { await LocalNotifier.scheduleDailyReport(settings: settings) }
        }
        .onDisappear { speaker.stop() }
    }

    private var fleetTiles: some View {
        let a = fleet.fleetActivity
        return VStack(alignment: .leading, spacing: 8) {
            // Как Android FleetTiles: На линии / Стоят / Без связи.
            HStack(spacing: 8) {
                tile(a.known ? "\(a.onLine)" : "—", "На линии", a.known && a.onLine > 0 ? c.ok : c.ink, filter: .onLine)
                tile(a.known ? "\(a.standing)" : "—", "Стоят", c.ink, filter: .standing)
                tile(a.known ? "\(a.offline)" : "—", "Без связи", a.known && a.offline > 0 ? c.med : c.ink, filter: .offline)
            }
            if !a.known && !settings.demoMode {
                Text("Активность парка появится после загрузки суточной статистики")
                    .font(PetrovichFont.ui(11))
                    .foregroundStyle(c.faint)
            }
        }
    }

    private var isScanStale: Bool {
        guard settings.backgroundOnServer, settings.lastScanAt > 0 else { return false }
        let intervalMin = max(settings.standScanIntervalMinutes, 5)
        let threshold = intervalMin * 3 * 60
        let age = nowTick.timeIntervalSince1970 - TimeInterval(settings.lastScanAt) / 1000
        return age > threshold
    }

    private var shouldAutoScan: Bool {
        guard !settings.demoMode, !settings.sessionToken.isEmpty else { return false }
        if settings.lastScanAt == 0 { return true }
        let age = Date().timeIntervalSince1970 - TimeInterval(settings.lastScanAt) / 1000
        return age > 30 * 60
    }

    private var scanAgeText: String {
        let date = Date(timeIntervalSince1970: TimeInterval(settings.lastScanAt) / 1000)
        return date.formatted(date: .abbreviated, time: .shortened)
    }

    private func runScan() async {
        scanning = true
        scanError = nil
        defer { scanning = false }
        // Фон на стенде: poll ленты без POST /scan и без N×telemetry за сутки.
        if settings.backgroundOnServer {
            _ = await fleet.pollAnomaliesOnResume()
            if let scan = fleet.backgroundStatus?.lastScanAt, scan > settings.lastScanAt {
                settings.lastScanAt = scan
            } else if settings.lastScanAt == 0 {
                settings.lastScanAt = Int64(Date().timeIntervalSince1970 * 1000)
            }
        } else {
            await fleet.scanAnomalies()
        }
        if let err = fleet.lastError, !err.isEmpty {
            scanError = err
        } else {
            scanError = nil
        }
        notifications.syncFromAnomalies(fleet.anomalies, settings: settings)
        await fleet.announceScanResults()
        await LocalNotifier.deliverDailyReportIfDue(anomalies: fleet.anomalies, settings: settings)
        Task { await fleet.ensureFleetSnapshotFresh() }
    }

    private var widgetDayCount: Int { reportsPeriod.dayCount }

    private func reloadWidgets() async {
        if period == .custom || reportsPeriod.shiftedFrom != nil {
            await fleet.loadWidgetStats(
                period: .custom,
                from: reportsPeriod.effectiveFrom,
                to: reportsPeriod.effectiveTo
            )
        } else {
            await fleet.loadWidgetStats(period: period)
        }
    }

    /// Узкие виджеты по две в ряд, широкие — на всю ширину (как Android HomeWidgetsGrid).
    private var widgetsGrid: some View {
        let kinds = settings.homeWidgets
        return VStack(spacing: 10) {
            let pairs = pairedWidgets(kinds)
            ForEach(Array(pairs.enumerated()), id: \.offset) { _, row in
                if row.count == 2 {
                    HStack(alignment: .top, spacing: 10) {
                        homeWidget(row[0]).frame(maxWidth: .infinity)
                        homeWidget(row[1]).frame(maxWidth: .infinity)
                    }
                } else if let only = row.first {
                    homeWidget(only)
                }
            }
        }
    }

    private func pairedWidgets(_ kinds: [HomeWidgetKind]) -> [[HomeWidgetKind]] {
        var rows: [[HomeWidgetKind]] = []
        var i = 0
        while i < kinds.count {
            let cur = kinds[i]
            if !cur.isWide, i + 1 < kinds.count, !kinds[i + 1].isWide {
                rows.append([cur, kinds[i + 1]])
                i += 2
            } else {
                rows.append([cur])
                i += 1
            }
        }
        return rows
    }

    @ViewBuilder
    private func homeWidget(_ kind: HomeWidgetKind) -> some View {
        switch kind {
        case .idle:
            WidgetSummaryCard(title: "Простой с мотором", period: period, unit: "ч", items: fleet.widgetItems, metric: { $0.idle }, dayCount: widgetDayCount, rangeEnd: reportsPeriod.effectiveTo, widgetKind: .idle)
        case .fuel:
            WidgetSummaryCard(title: "Расход топлива", period: period, unit: "л", items: fleet.widgetItems, metric: { $0.fuel }, dayCount: widgetDayCount, rangeEnd: reportsPeriod.effectiveTo, widgetKind: .fuel)
        case .fuelTrucks:
            WidgetSummaryCard(
                title: "Топливо · грузовые",
                period: period,
                unit: "л",
                items: fleet.widgetItems.filter { $0.vehicle.isTruck },
                metric: { $0.fuel },
                dayCount: widgetDayCount,
                rangeEnd: reportsPeriod.effectiveTo,
                widgetKind: .fuelTrucks
            )
        case .mileage:
            WidgetSummaryCard(title: "Пробег", period: period, unit: "км", items: fleet.widgetItems, metric: { $0.mileage }, dayCount: widgetDayCount, rangeEnd: reportsPeriod.effectiveTo, widgetKind: .mileage)
        case .refuels:
            WidgetSummaryCard(title: "Заправки", period: period, unit: "", items: fleet.widgetItems, metric: { Double($0.refuels) }, dayCount: widgetDayCount, rangeEnd: reportsPeriod.effectiveTo, widgetKind: .refuels)
        case .standing:
            SurfaceCard(padding: 12) {
                Text("\(fleet.fleetActivity.standing)")
                    .font(.title.bold())
                    .foregroundStyle(c.ink)
                Text("Без движения · сейчас")
                    .font(.caption)
                    .foregroundStyle(c.muted)
            }
        case .alarms:
            alarmsCard
        case .overconsumers:
            overconsumersCard
        case .offline:
            offlineCard
        }
    }

    private var alarmsCard: some View {
        let stats = WidgetAnalytics.confirmedAlarms(anomalies: fleet.anomalies.filter { !settings.mutedKinds.contains($0.kind) })
        return NavigationLink {
            AlarmsDetailView()
        } label: {
            SurfaceCard(padding: 12) {
                Text("Тревоги подтвердились")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(c.muted)
                if stats.decided == 0 {
                    Text("—").font(.title.bold()).foregroundStyle(c.ink)
                    Text("Пока нет закрытых тревог").font(.caption).foregroundStyle(c.muted)
                } else {
                    Text("\(stats.confirmed) из \(stats.decided)")
                        .font(.title.bold())
                        .foregroundStyle(c.ink)
                    Text(String(format: "%.0f %% подтвердились", Double(stats.confirmed) * 100 / Double(stats.decided)))
                        .font(.caption)
                        .foregroundStyle(c.muted)
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule().fill(c.surface2)
                            Capsule()
                                .fill(c.ok)
                                .frame(width: max(8, geo.size.width * CGFloat(stats.confirmed) / CGFloat(stats.decided)))
                        }
                    }
                    .frame(height: 8)
                }
            }
        }
        .buttonStyle(.plain)
    }

    private var overconsumersCard: some View {
        let report = WidgetAnalytics.overconsumers(
            items: fleet.widgetItems,
            dayCount: widgetDayCount,
            rangeEnd: reportsPeriod.effectiveTo
        )
        return NavigationLink {
            OverconsumersDetailView(report: report, periodLabel: period.title)
        } label: {
            SurfaceCard(padding: 12) {
                Text("Кто перерасходует")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(c.muted)
                Text("\(report.rows.count)")
                    .font(.title.bold())
                    .foregroundStyle(c.ink)
                Text(report.rows.isEmpty ? "Нет перерасхода за период" : "выше медианы парка на ≥15 %")
                    .font(.caption)
                    .foregroundStyle(c.muted)
                    .fixedSize(horizontal: false, vertical: true)
                ForEach(report.rows.prefix(3)) { row in
                    HStack(spacing: 8) {
                        Text(row.name).font(.caption).foregroundStyle(c.ink).lineLimit(1)
                        Spacer(minLength: 4)
                        Text(String(format: "+%.0f %% · %.0f л/100 км", row.excessPercent, row.ratePer100Km))
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(c.high)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                    }
                }
            }
        }
        .buttonStyle(.plain)
    }

    private var offlineCard: some View {
        let liveContact = Dictionary(uniqueKeysWithValues:
            fleet.liveStatsById.compactMap { id, s in s.lastContact.map { (id, $0) } }
        )
        let full = WidgetAnalytics.offline(
            items: fleet.widgetItems,
            vehicles: fleet.vehicles,
            liveLastContact: liveContact
        )
        let preview = OfflineSummary(count: full.count, silent: Array(full.silent.prefix(3)))
        return NavigationLink {
            OfflineDetailView(summary: full)
        } label: {
            SurfaceCard(padding: 12) {
                Text("Кто молчит · сейчас")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(c.muted)
                Text("\(preview.count)")
                    .font(.title.bold())
                    .foregroundStyle(c.ink)
                Text(
                    preview.count == 0
                        ? "Все машины на связи"
                        : preview.silent.map { "\($0.name) — \($0.status)" }.joined(separator: "; ")
                )
                .font(.caption)
                .foregroundStyle(c.muted)
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
            }
        }
        .buttonStyle(.plain)
    }

    private func tile(_ value: String, _ label: String, _ valueColor: Color, filter: ParkFilter) -> some View {
        Button {
            NotificationCenter.default.post(
                name: .openParkTab,
                object: nil,
                userInfo: ["filter": filter.rawValue]
            )
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(value)
                    .font(PetrovichFont.display(24, weight: .heavy))
                    .foregroundStyle(valueColor)
                    .lineLimit(1)
                Text(label)
                    .font(PetrovichFont.ui(13))
                    .foregroundStyle(c.muted)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .padding(.horizontal, 12)
            .padding(.vertical, 14)
            .background(c.surface)
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .stroke(c.line, lineWidth: 1)
            )
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(.plain)
    }
}

/// Цветная плашка статуса — как Android `StatusBanner`.
private struct StatusBanner: View {
    @Environment(\.petrovichColors) private var c
    let brief: HomeBrief
    let freshness: String?
    var speaking: Bool = false
    var voiceEnabled: Bool = true
    var scanError: String? = nil
    var onSpeak: (() -> Void)? = nil
    let onOpenProblems: () -> Void
    var onRetryScan: (() -> Void)? = nil

    private var effectiveTone: BriefTone {
        if scanError != nil, brief.tone == .green || brief.tone == .neutral { return .neutral }
        return brief.tone
    }

    private var bg: Color {
        switch effectiveTone {
        case .red: return c.high
        case .yellow: return c.med
        case .green: return c.ok
        case .neutral: return c.surface2
        }
    }

    private var onColor: Color {
        switch effectiveTone {
        case .red: return c.onHigh
        case .yellow: return c.onMed
        case .green: return c.onOk
        case .neutral: return c.ink
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button(action: {
                if brief.pendingCount > 0 { onOpenProblems() }
            }) {
                HStack(alignment: .top, spacing: 10) {
                    if effectiveTone == .red || effectiveTone == .yellow {
                        Image(systemName: "exclamationmark.triangle")
                            .font(.title2)
                            .foregroundStyle(onColor)
                            .padding(.top, 2)
                    }
                    Text(scanError != nil && brief.pendingCount == 0 ? "Проверка не удалась" : brief.statusTitle)
                        .font(PetrovichFont.display(26, weight: .heavy))
                        .foregroundStyle(onColor)
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .buttonStyle(.plain)

            HStack(alignment: .top) {
                if let scanError {
                    Text(scanError)
                        .font(.subheadline)
                        .foregroundStyle(onColor.opacity(0.85))
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    let sub = brief.subtitle(freshness: freshness)
                    if !sub.isEmpty {
                        Text(sub)
                            .font(.subheadline)
                            .foregroundStyle(onColor.opacity(0.85))
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                if voiceEnabled, let onSpeak, scanError == nil {
                    Button(action: onSpeak) {
                        Image(systemName: speaking ? "pause.circle.fill" : "speaker.wave.2.circle.fill")
                            .font(.title2)
                            .foregroundStyle(onColor)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(speaking ? "Остановить доклад" : "Слушать доклад")
                }
            }

            if scanError != nil, let onRetryScan {
                SoftButton(title: "Проверить сейчас") { onRetryScan() }
            }

            if let main = brief.pending.first {
                VStack(alignment: .leading, spacing: 8) {
                    Text(
                        [
                            main.severity.label.uppercased(),
                            main.whenLabel,
                            main.vehicleShortName,
                        ].joined(separator: " · ")
                    )
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(main.severity.color(in: c))

                    Text(main.headline)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(c.ink)

                    NavigationLink {
                        AnomalyDetailView(anomaly: main)
                    } label: {
                        Text("Разобрать")
                            .font(.headline)
                            .frame(maxWidth: .infinity)
                            .frame(height: 44)
                            .foregroundStyle(c.onAccent)
                            .background(c.accent)
                            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(c.surface)
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(bg)
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
    }
}
