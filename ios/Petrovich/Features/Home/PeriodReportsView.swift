import SwiftUI

struct PeriodReportsView: View {
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var fleet: FleetRepository
    @EnvironmentObject private var reportsPeriod: ReportsPeriodStore
    @Environment(\.petrovichColors) private var c

    private var period: WidgetPeriod { reportsPeriod.period }
    private var dayCount: Int { reportsPeriod.dayCount }

    private var openInPeriod: [Anomaly] {
        let from = Calendar.current.startOfDay(for: reportsPeriod.effectiveFrom)
        let end = Calendar.current.date(byAdding: .day, value: 1, to: Calendar.current.startOfDay(for: reportsPeriod.effectiveTo)) ?? Date()
        return fleet.anomalies
            .filter { !settings.mutedKinds.contains($0.kind) }
            .filter { $0.eventDate >= from && $0.eventDate < end }
            .sorted { $0.eventDate > $1.eventDate }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text("Сводка парка за выбранный отрезок.")
                    .font(.subheadline)
                    .foregroundStyle(c.muted)

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack {
                        ForEach(WidgetPeriod.allCases) { p in
                            PChip(title: p.title, selected: period == p && reportsPeriod.shiftedFrom == nil) {
                                reportsPeriod.selectPreset(p)
                                Task { await reload() }
                            }
                        }
                    }
                }

                if period == .custom && reportsPeriod.shiftedFrom == nil {
                    SurfaceCard {
                        DatePicker("С", selection: Binding(
                            get: { reportsPeriod.customFrom },
                            set: { reportsPeriod.customFrom = $0 }
                        ), in: ...reportsPeriod.customTo, displayedComponents: .date)
                        DatePicker("По", selection: Binding(
                            get: { reportsPeriod.customTo },
                            set: { reportsPeriod.customTo = $0 }
                        ), in: reportsPeriod.customFrom..., displayedComponents: .date)
                        SoftButton(title: "Применить период") {
                            reportsPeriod.applyCustom(from: reportsPeriod.customFrom, to: reportsPeriod.customTo)
                            Task { await reload() }
                        }
                    }
                }

                HStack {
                    Button {
                        reportsPeriod.shift(-1)
                        Task { await reload() }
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
                        Task { await reload() }
                    } label: {
                        Image(systemName: "chevron.right").frame(width: 36, height: 36)
                    }
                    .disabled(!reportsPeriod.canGoNext)
                }

                let end = reportsPeriod.effectiveTo
                let idle = WidgetStatsMath.total(items: fleet.widgetItems, period: period, dayCount: dayCount, rangeEnd: end) { $0.idle }
                let fuel = WidgetStatsMath.total(items: fleet.widgetItems, period: period, dayCount: dayCount, rangeEnd: end) { $0.fuel }
                let mileage = WidgetStatsMath.total(items: fleet.widgetItems, period: period, dayCount: dayCount, rangeEnd: end) { $0.mileage }
                let refuels = WidgetStatsMath.total(items: fleet.widgetItems, period: period, dayCount: dayCount, rangeEnd: end) { Double($0.refuels) }

                SurfaceCard {
                    metric("Простой", Formatters.hours(idle.value), change: idle.changePercent)
                    Divider()
                    metric("Расход", Formatters.liters(fuel.value), change: fuel.changePercent)
                    Divider()
                    metric("Пробег", Formatters.km(mileage.value), change: mileage.changePercent)
                    Divider()
                    metric("Заправки", "\(Int(refuels.value.rounded()))", change: refuels.changePercent)
                    Divider()
                    metric("События", "\(openInPeriod.count)")
                }

                WidgetSummaryCard(
                    title: "Простой с мотором",
                    period: period,
                    unit: "ч",
                    items: fleet.widgetItems,
                    metric: { $0.idle },
                    dayCount: dayCount,
                    rangeEnd: end
                )
                WidgetSummaryCard(
                    title: "Расход топлива",
                    period: period,
                    unit: "л",
                    items: fleet.widgetItems,
                    metric: { $0.fuel },
                    dayCount: dayCount,
                    rangeEnd: end
                )
                WidgetSummaryCard(
                    title: "Пробег",
                    period: period,
                    unit: "км",
                    items: fleet.widgetItems,
                    metric: { $0.mileage },
                    dayCount: dayCount,
                    rangeEnd: end
                )

                let topVehicles = Dictionary(grouping: openInPeriod, by: \.vehicleShortName)
                    .map { ($0.key, $0.value.count) }
                    .sorted { $0.1 > $1.1 }
                    .prefix(3)
                if !topVehicles.isEmpty {
                    SectionLabel(text: "Чаще всего")
                    SurfaceCard {
                        ForEach(Array(topVehicles.enumerated()), id: \.offset) { i, row in
                            HStack {
                                Text("\(i + 1). \(row.0)")
                                    .font(.subheadline)
                                    .foregroundStyle(c.ink)
                                    .lineLimit(1)
                                Spacer()
                                Text("\(row.1)")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(c.muted)
                            }
                            .padding(.vertical, 2)
                            if i < topVehicles.count - 1 { Divider() }
                        }
                    }
                }

                let byCat = Dictionary(grouping: openInPeriod) { a -> String in
                    if let cat = a.category, !cat.isEmpty {
                        return MetricCategory(rawValue: cat.uppercased())?.title ?? cat
                    }
                    // fallback по kind
                    switch a.kind {
                    case "drain", "drop", "fuel_drain": return MetricCategory.fuel.title
                    case "overheat", "oil", "brake": return MetricCategory.engine.title
                    case "volt", "power": return MetricCategory.power.title
                    case "towing", "speed_without_movement": return MetricCategory.motion.title
                    default: return "Прочее"
                    }
                }
                .map { ($0.key, $0.value.count) }
                .sorted { $0.1 > $1.1 }
                if !byCat.isEmpty {
                    SectionLabel(text: "По категориям")
                    SurfaceCard {
                        ForEach(Array(byCat.enumerated()), id: \.offset) { i, row in
                            HStack {
                                Text(row.0).font(.subheadline).foregroundStyle(c.ink)
                                Spacer()
                                Text("\(row.1)").font(.subheadline.weight(.semibold)).foregroundStyle(c.muted)
                            }
                            .padding(.vertical, 2)
                            if i < byCat.count - 1 { Divider() }
                        }
                    }
                }

                if !openInPeriod.isEmpty {
                    SectionLabel(text: "События за период")
                    ForEach(openInPeriod.prefix(10)) { a in
                        NavigationLink {
                            AnomalyDetailView(anomaly: a)
                        } label: {
                            SurfaceCard {
                                Text(a.headline).font(.subheadline.weight(.semibold)).foregroundStyle(c.ink)
                                Text("\(a.vehicleShortName) · \(a.whenLabel)").font(.caption).foregroundStyle(c.muted)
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
        .navigationTitle("Отчёты")
        .navigationBarTitleDisplayMode(.inline)
        .task { await reload(); await fleet.loadAnomalies() }
    }

    private func reload() async {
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

    private func metric(_ title: String, _ value: String, change: Double? = nil) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).foregroundStyle(c.muted)
            Spacer()
            VStack(alignment: .trailing, spacing: 2) {
                Text(value).font(.headline).foregroundStyle(c.ink)
                if let change {
                    Text(WidgetStatsMath.formatChangePercent(change))
                        .font(.caption2)
                        .foregroundStyle(change >= 0 ? c.med : c.ok)
                }
            }
        }
        .padding(.vertical, 4)
    }
}
