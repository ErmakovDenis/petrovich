import SwiftUI

struct VehicleDetailView: View {
    @EnvironmentObject private var fleet: FleetRepository
    @EnvironmentObject private var settings: AppSettings
    @Environment(\.petrovichColors) private var c
    let vehicle: Vehicle
    @State private var period: WidgetPeriod = .week
    @State private var customFrom = Calendar.current.date(byAdding: .day, value: -13, to: Date()) ?? Date()
    @State private var customTo = Date()
    @State private var periodLive: VehicleLiveStats?
    @State private var periodStand: VehiclePeriodTotals?
    @State private var periodLoading = false
    @State private var periodError: String?

    private var related: [Anomaly] {
        fleet.anomalies
            .filter { $0.vehicleId == vehicle.id }
            .filter { !settings.mutedKinds.contains($0.kind) }
            .sorted { $0.eventDate > $1.eventDate }
    }

    private var currentProblem: Anomaly? {
        related.filter(\.isNew).sorted { $0.severity.sortRank < $1.severity.sortRank }.first
    }

    private var remembered: Anomaly? {
        related
            .filter { $0.resolution == .confirmed || $0.resolution == .falseAlarm || $0.resolution == .inProgress }
            .first
    }

    private var stats: (fuel: Double, idle: Double, mileage: Double, refuels: Int) {
        fleet.stats(for: vehicle.id, period: period)
    }

    private var dayStats: (fuel: Double, idle: Double, mileage: Double, refuels: Int) {
        fleet.stats(for: vehicle.id, period: .day)
    }

    private var live: VehicleLiveStats? { fleet.liveStats(for: vehicle.id) }

    private var liveContactText: String? {
        guard let at = live?.lastContact else { return nil }
        let mins = Int(Date().timeIntervalSince(at) / 60)
        if mins < 1 { return "только что" }
        if mins < 60 { return "\(mins) мин назад" }
        return at.formatted(date: .omitted, time: .shortened)
    }

    private var lastContactText: String? {
        let rows = fleet.widgetItems.filter { $0.vehicle.id == vehicle.id }
        guard let raw = rows.compactMap(\.lastSeen).max() ?? rows.map(\.day).max() else { return nil }
        return "последние данные \(String(raw.prefix(16)))"
    }

    private var customStats: (fuel: Double, idle: Double, mileage: Double, refuels: Int) {
        let from = Calendar.current.startOfDay(for: customFrom)
        let to = Calendar.current.startOfDay(for: customTo)
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.dateFormat = "yyyy-MM-dd"
        let fromDay = df.string(from: from)
        let toDay = df.string(from: to)
        let rows = fleet.widgetItems.filter {
            $0.vehicle.id == vehicle.id && $0.day >= fromDay && $0.day <= toDay
        }
        return (
            rows.map(\.fuel).reduce(0, +),
            rows.map(\.idle).reduce(0, +),
            rows.map(\.mileage).reduce(0, +),
            rows.map(\.refuels).reduce(0, +)
        )
    }

    /// Как Android `VehicleCardScreen`: для ≥36 ч предпочитаем суммы стенда (совпадают с виджетами).
    private var displayStats: (fuel: Double?, idle: Double?, mileage: Double?, refuels: Int?) {
        if let stand = periodStand {
            return (stand.fuelL, stand.idleHours, stand.mileageKm, stand.refuels)
        }
        if let live = periodLive {
            return (live.fuelUsedL, live.idleHours, live.mileageKm, live.refuels)
        }
        let base = period == .custom ? customStats : stats
        return (base.fuel, base.idle, base.mileage, base.refuels)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                SurfaceCard {
                    Text(vehicle.resolvedPlate ?? vehicle.name)
                        .font(.title2.bold())
                        .foregroundStyle(c.ink)
                    if vehicle.resolvedPlate != nil {
                        Text(vehicle.name).font(.headline).foregroundStyle(c.accent)
                    }
                    if let group = vehicle.group {
                        Text("База «\(group)»").font(.caption).foregroundStyle(c.muted)
                    }
                    let act = fleet.activity(for: vehicle.id)
                    Text(whereText(act))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(act == .onLine ? c.ok : c.muted)
                        .padding(.top, 4)
                }

                if let current = currentProblem {
                    NavigationLink {
                        AnomalyDetailView(anomaly: current)
                    } label: {
                        HStack(spacing: 10) {
                            Circle()
                                .fill(severityColor(current.severity))
                                .frame(width: 8, height: 8)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(current.headline)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(c.ink)
                                    .lineLimit(1)
                                Text(current.whenLabel)
                                    .font(.caption)
                                    .foregroundStyle(c.muted)
                            }
                            Spacer()
                            Image(systemName: "chevron.right").foregroundStyle(c.muted)
                        }
                        .padding(14)
                        .background(severitySoft(current.severity))
                        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }

                if let prev = remembered {
                    HStack(alignment: .top, spacing: 12) {
                        Text("П")
                            .font(.caption.bold())
                            .foregroundStyle(c.onAccent)
                            .frame(width: 32, height: 32)
                            .background(c.accent)
                            .clipShape(Circle())
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Петрович помнит")
                                .font(.caption)
                                .foregroundStyle(c.muted)
                            Text("\(prev.whenLabel) — \(prev.headline)" + (resolutionSuffix(prev).map { " · \($0)" } ?? ""))
                                .font(.subheadline)
                                .foregroundStyle(c.ink)
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(c.accentSoft)
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                }

                SectionLabel(text: "Сейчас")
                SurfaceCard {
                    detailRow("Статус", fleet.activity(for: vehicle.id).title)
                    if let level = live?.fuelLevel {
                        Divider()
                        detailRow("В баке", Formatters.liters(level))
                    }
                    if let sensor = live?.fuelSensorOk {
                        Divider()
                        detailRow("Датчик топлива", sensor ? "передаёт" : "нет данных")
                    }
                    if let contact = liveContactText ?? lastContactText {
                        Divider()
                        detailRow("Связь", contact)
                    }
                    Divider()
                    detailRow("Пробег сегодня", live?.mileageKm.map { Formatters.km($0) } ?? Formatters.km(dayStats.mileage))
                    Divider()
                    detailRow("Расход сегодня", live?.fuelUsedL.map { Formatters.liters($0) } ?? Formatters.liters(dayStats.fuel))
                }

                SectionLabel(text: "Показатели")
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack {
                        ForEach([WidgetPeriod.day, .week, .month, .custom], id: \.self) { p in
                            PChip(title: p.title, selected: period == p) {
                                period = p
                                Task { await reloadPeriodMetrics() }
                            }
                        }
                    }
                }
                if period == .custom {
                    SurfaceCard {
                        DatePicker("С", selection: $customFrom, in: ...customTo, displayedComponents: .date)
                        DatePicker("По", selection: $customTo, in: customFrom..., displayedComponents: .date)
                        SoftButton(title: "Применить") {
                            Task { await reloadPeriodMetrics() }
                        }
                    }
                }
                SurfaceCard {
                    if periodLoading {
                        ProgressView("Считаю по телеметрии…")
                    } else {
                        metric("Простой", displayStats.idle.map { Formatters.hours($0) } ?? "—")
                        Divider()
                        metric("Расход", displayStats.fuel.map { Formatters.liters($0) } ?? "—")
                        Divider()
                        metric("Пробег", displayStats.mileage.map { Formatters.km($0) } ?? "—")
                        Divider()
                        metric("Заправки", displayStats.refuels.map { "\($0)" } ?? "—")
                        if let periodError {
                            Text(periodError)
                                .font(.caption2)
                                .foregroundStyle(c.med)
                                .padding(.top, 4)
                        }
                    }
                }

                HStack(spacing: 10) {
                    NavigationLink {
                        TelemetryCategoryView(mode: .tables, initialVehicleId: vehicle.id)
                    } label: {
                        SurfaceCard {
                            Text("Таблицы").font(.subheadline.weight(.semibold)).foregroundStyle(c.ink)
                            Text("Данные").font(.caption).foregroundStyle(c.muted)
                        }
                    }
                    .buttonStyle(.plain)
                    NavigationLink {
                        TelemetryCategoryView(mode: .charts, initialVehicleId: vehicle.id)
                    } label: {
                        SurfaceCard {
                            Text("Графики").font(.subheadline.weight(.semibold)).foregroundStyle(c.ink)
                            Text("Линии").font(.caption).foregroundStyle(c.muted)
                        }
                    }
                    .buttonStyle(.plain)
                }

                NavigationLink {
                    VehicleMapView(vehicleId: vehicle.id)
                } label: {
                    SurfaceCard {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("На карте").font(.subheadline.weight(.semibold)).foregroundStyle(c.ink)
                                Text("Схема маршрута").font(.caption).foregroundStyle(c.muted)
                            }
                            Spacer()
                            Image(systemName: "map").foregroundStyle(c.accent)
                        }
                    }
                }
                .buttonStyle(.plain)

                NavigationLink {
                    ChatView(
                        seed: "Что с машиной \(vehicle.listName) за \(period.title.lowercased())?",
                        vehicleId: vehicle.id
                    )
                } label: {
                    Text("Спросить Петровича")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .frame(height: 52)
                        .foregroundStyle(c.onAccent)
                        .background(c.accent)
                        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                }
                .buttonStyle(.plain)

                if !related.isEmpty {
                    SectionLabel(text: "Проблемы")
                    ForEach(related.prefix(8)) { a in
                        NavigationLink {
                            AnomalyDetailView(anomaly: a)
                        } label: {
                            SurfaceCard {
                                Text(a.headline).font(.subheadline.weight(.semibold)).foregroundStyle(c.ink)
                                HStack {
                                    Text(a.severity.label.uppercased())
                                        .font(.caption2)
                                        .foregroundStyle(severityColor(a.severity))
                                    Text(a.whenLabel)
                                        .font(.caption2)
                                        .foregroundStyle(c.faint)
                                    Spacer()
                                    if a.isNew {
                                        Text("Новая").font(.caption2.weight(.bold)).foregroundStyle(c.high)
                                    }
                                }
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(16)
            .petrovichTabScrollInset()
        }
        .background(c.bg.ignoresSafeArea())
        .navigationTitle(vehicle.resolvedPlate ?? vehicle.name)
        .navigationBarTitleDisplayMode(.inline)
        .task {
            await fleet.loadAnomalies()
            await fleet.loadWidgetStats(period: .week)
            await fleet.ensureFleetSnapshotFresh()
            await reloadPeriodMetrics()
        }
    }

    private func reloadPeriodMetrics() async {
        periodLoading = true
        periodError = nil
        periodStand = nil
        periodLive = nil
        defer { periodLoading = false }
        let to: Date
        let from: Date
        switch period {
        case .day:
            to = Date()
            from = Calendar.current.startOfDay(for: to)
        case .week:
            to = Date()
            from = Calendar.current.date(byAdding: .day, value: -6, to: Calendar.current.startOfDay(for: to)) ?? to
        case .month:
            to = Date()
            from = Calendar.current.date(byAdding: .day, value: -29, to: Calendar.current.startOfDay(for: to)) ?? to
        case .quarter:
            to = Date()
            from = Calendar.current.date(byAdding: .day, value: -89, to: Calendar.current.startOfDay(for: to)) ?? to
        case .custom:
            from = Calendar.current.startOfDay(for: customFrom)
            to = Calendar.current.date(byAdding: .day, value: 1, to: Calendar.current.startOfDay(for: customTo)) ?? customTo
            await fleet.loadWidgetStats(period: .custom, from: customFrom, to: customTo)
        }
        if period != .custom {
            await fleet.loadWidgetStats(period: period == .day ? .week : period)
        }
        // Стенд для ≥36 ч — те же цифры, что в виджетах (Android loadVehiclePeriodTotals).
        periodStand = fleet.loadVehiclePeriodTotals(vehicleId: vehicle.id, from: from, to: to)
        if periodStand != nil { return }
        do {
            let tel = try await fleet.loadTelemetry(vehicle: vehicle, from: from, to: to)
            periodLive = VehicleLiveStatsMath.compute(tel)
        } catch {
            periodLive = nil
            periodError = "Телеметрия: \(error.localizedDescription). Показаны суточные статы."
        }
    }

    private func whereText(_ act: VehicleActivity) -> String {
        switch act {
        case .onLine:
            let km = (live?.mileageKm ?? dayStats.mileage)
            let kmText = km > 0.5 ? " · \(Int(km)) км сегодня" : ""
            return "В пути\(kmText)"
        case .standing:
            return vehicle.group.map { "Стоит · база «\($0)»" } ?? "Стоит"
        case .offline:
            return "Нет связи"
        case .unknown:
            return "Нет данных сегодня"
        }
    }

    private func resolutionSuffix(_ a: Anomaly) -> String? {
        switch a.resolution {
        case .confirmed: return "закрыто"
        case .falseAlarm: return "ложная тревога"
        case .inProgress: return a.assignedTo.map { "в работе · \($0)" } ?? "в работе"
        case nil: return nil
        }
    }

    private func metric(_ title: String, _ value: String) -> some View {
        HStack {
            Text(title).foregroundStyle(c.muted)
            Spacer()
            Text(value).font(.headline).foregroundStyle(c.ink)
        }
        .padding(.vertical, 4)
    }

    private func detailRow(_ title: String, _ value: String) -> some View {
        HStack {
            Text(title).font(.subheadline).foregroundStyle(c.muted)
            Spacer()
            Text(value).font(.subheadline.weight(.semibold)).foregroundStyle(c.ink)
        }
        .padding(.vertical, 4)
    }

    private func severityColor(_ s: AnomalySeverity) -> Color {
        s.color(in: c)
    }

    private func severitySoft(_ s: AnomalySeverity) -> Color {
        s.softColor(in: c)
    }
}
