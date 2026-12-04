import SwiftUI

struct WidgetSummaryCard: View {
    @Environment(\.petrovichColors) private var c
    let title: String
    let period: WidgetPeriod
    let unit: String
    let items: [DailyVehicleStats]
    let metric: (DailyVehicleStats) -> Double
    var dayCount: Int? = nil
    var rangeEnd: Date = Date()
    var widgetKind: HomeWidgetKind? = nil

    var body: some View {
        let result = WidgetStatsMath.total(
            items: items, period: period, dayCount: dayCount, rangeEnd: rangeEnd, metric: metric
        )
        NavigationLink {
            WidgetDetailView(
                title: title,
                period: period,
                unit: unit,
                items: items,
                metric: metric,
                dayCount: dayCount,
                rangeEnd: rangeEnd,
                widgetKind: widgetKind
            )
        } label: {
            SurfaceCard {
                HStack(alignment: .top, spacing: 8) {
                    Text(title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(c.ink)
                        .lineLimit(2)
                        .minimumScaleFactor(0.85)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                    Text(period.title.lowercased())
                        .font(.caption)
                        .foregroundStyle(c.muted)
                        .lineLimit(1)
                }
                Text(format(result.value))
                    .font(.system(size: 34, weight: .bold, design: .rounded))
                    .foregroundStyle(c.ink)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                if let change = result.changePercent {
                    Text(WidgetStatsMath.formatChangePercent(change))
                        .font(.caption)
                        .foregroundStyle(change >= 0 ? c.med : c.ok)
                        .lineLimit(2)
                        .minimumScaleFactor(0.85)
                }
                MiniBarChart(points: result.points, baseline: WidgetStatsMath.usualDaily(points: result.points, changePercent: result.changePercent))
                    .frame(height: 56)
            }
        }
        .buttonStyle(.plain)
    }

    private func format(_ v: Double) -> String {
        switch unit {
        case "ч": return Formatters.hours(v)
        case "л": return Formatters.liters(v)
        case "км": return Formatters.km(v)
        case "": return "\(Int(v.rounded()))"
        default: return String(format: "%.0f %@", v, unit)
        }
    }
}

struct WidgetDetailView: View {
    @EnvironmentObject private var fleet: FleetRepository
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var reportsPeriod: ReportsPeriodStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.petrovichColors) private var c
    let title: String
    @State var period: WidgetPeriod
    let unit: String
    let items: [DailyVehicleStats]
    let metric: (DailyVehicleStats) -> Double
    var dayCount: Int? = nil
    var rangeEnd: Date = Date()
    var widgetKind: HomeWidgetKind? = nil
    @State private var selected = 0
    @State private var customFrom = Calendar.current.date(byAdding: .day, value: -13, to: Date()) ?? Date()
    @State private var customTo = Date()
    @State private var loadedItems: [DailyVehicleStats]?
    @State private var removed = false

    private var activeItems: [DailyVehicleStats] { loadedItems ?? items }

    private var activeDayCount: Int {
        if let dayCount, period != .custom, reportsPeriod.shiftedFrom == nil { return dayCount }
        if period != .custom, reportsPeriod.shiftedFrom == nil { return period.bucketDays }
        return reportsPeriod.dayCount
    }

    private var activeRangeEnd: Date {
        if period == .custom || reportsPeriod.shiftedFrom != nil {
            return reportsPeriod.effectiveTo
        }
        return rangeEnd
    }

    var body: some View {
        let result = WidgetStatsMath.total(
            items: activeItems, period: period, dayCount: activeDayCount, rangeEnd: activeRangeEnd, metric: metric
        )
        let points = result.points
        let baseline = WidgetStatsMath.usualDaily(points: points, changePercent: result.changePercent)
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack {
                        ForEach(WidgetPeriod.allCases) { p in
                            PChip(title: p.title, selected: period == p && reportsPeriod.shiftedFrom == nil) {
                                period = p
                                selected = 0
                                reportsPeriod.selectPreset(p)
                                if p == .custom {
                                    customFrom = reportsPeriod.customFrom
                                    customTo = reportsPeriod.customTo
                                }
                                Task { await reloadIfNeeded() }
                            }
                        }
                    }
                }
                if period == .custom && reportsPeriod.shiftedFrom == nil {
                    SurfaceCard {
                        DatePicker("С", selection: $customFrom, in: ...customTo, displayedComponents: .date)
                        DatePicker("По", selection: $customTo, in: customFrom..., displayedComponents: .date)
                        SoftButton(title: "Применить период") {
                            reportsPeriod.applyCustom(from: customFrom, to: customTo)
                            Task { await reloadIfNeeded() }
                        }
                    }
                }

                HStack {
                    Button {
                        reportsPeriod.shift(-1)
                        period = .custom
                        customFrom = reportsPeriod.effectiveFrom
                        customTo = reportsPeriod.effectiveTo
                        Task { await reloadIfNeeded() }
                    } label: {
                        Image(systemName: "chevron.left")
                            .frame(width: 36, height: 36)
                    }
                    .disabled(!reportsPeriod.canGoPrev)
                    Text(reportsPeriod.rangeCaption)
                        .font(.caption)
                        .foregroundStyle(c.muted)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: .infinity)
                    Button {
                        reportsPeriod.shift(1)
                        if reportsPeriod.shiftedFrom == nil {
                            period = reportsPeriod.period
                        } else {
                            period = .custom
                            customFrom = reportsPeriod.effectiveFrom
                            customTo = reportsPeriod.effectiveTo
                        }
                        Task { await reloadIfNeeded() }
                    } label: {
                        Image(systemName: "chevron.right")
                            .frame(width: 36, height: 36)
                    }
                    .disabled(!reportsPeriod.canGoNext)
                }

                SurfaceCard {
                    Text(title).font(.headline)
                    Text(period.title).font(.caption).foregroundStyle(c.muted)
                    Text(format(result.value))
                        .font(.system(size: 40, weight: .bold, design: .rounded))
                    if let change = result.changePercent {
                        Text(WidgetStatsMath.formatChangePercent(change))
                            .font(.subheadline)
                            .foregroundStyle(change >= 0 ? c.med : c.ok)
                    }
                    MiniBarChart(points: points, selected: $selected, baseline: baseline)
                        .frame(height: 100)
                    if points.indices.contains(selected) {
                        let p = points[selected]
                        Text("\(p.label.replacingOccurrences(of: "\n", with: "–")) · \(format(p.value))")
                            .font(.subheadline.weight(.semibold))
                    }
                    ChartAxisLabels(points: points, selected: selected)
                }

                let ranking = vehicleRanking
                if !ranking.isEmpty {
                    SectionLabel(text: "По машинам")
                    SurfaceCard {
                        ForEach(Array(ranking.enumerated()), id: \.offset) { i, row in
                            NavigationLink {
                                if let vehicle = fleet.vehicles.first(where: { $0.id == row.id }) {
                                    VehicleDetailView(vehicle: vehicle)
                                } else {
                                    VehicleDetailView(vehicle: Vehicle(id: row.id, name: row.name))
                                }
                            } label: {
                                HStack {
                                    Text("\(i + 1).")
                                        .font(.caption.weight(.bold))
                                        .foregroundStyle(c.faint)
                                        .frame(width: 24, alignment: .leading)
                                    Text(row.name)
                                        .font(.subheadline)
                                        .foregroundStyle(c.ink)
                                        .lineLimit(1)
                                    Spacer()
                                    Text(format(row.value))
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(c.ink)
                                    Image(systemName: "chevron.right")
                                        .font(.caption2)
                                        .foregroundStyle(c.faint)
                                }
                            }
                            .buttonStyle(.plain)
                            .padding(.vertical, 4)
                            if i < ranking.count - 1 { Divider() }
                        }
                    }
                }

                commentCard(result: result, ranking: ranking)

                HStack(spacing: 10) {
                    NavigationLink {
                        ChatView(seed: askSeed(total: result.value, change: result.changePercent))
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
                    if widgetKind != nil {
                        SoftButton(title: removed ? "Убрано" : "Убрать", enabled: !removed) {
                            if let kind = widgetKind {
                                settings.setHomeWidgetVisible(kind, enabled: false)
                                removed = true
                                dismiss()
                            }
                        }
                    }
                }
            }
            .padding(16)
            .petrovichTabScrollInset()
        }
        .background(c.bg.ignoresSafeArea())
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            period = reportsPeriod.period
            customFrom = reportsPeriod.effectiveFrom
            customTo = reportsPeriod.effectiveTo
        }
    }

    private func commentCard(result: WidgetStatsResult, ranking: [(id: String, name: String, value: Double)]) -> some View {
        let leader = ranking.first.map { " Больше всего у \($0.name) — \(format($0.value))\(unit.isEmpty ? "" : " \(unit)")." } ?? ""
        let text: String = {
            guard let change = result.changePercent else {
                return "Данных за прошлый период пока нет — сравнивать не с чем.\(leader)"
            }
            let absChange = abs(change)
            if absChange < 10 {
                return "Без резких скачков, разница \(Int(absChange.rounded()))%.\(leader)"
            }
            if change > 0 {
                return "Рост на \(Int(absChange.rounded()))% к прошлому периоду. Это не обязательно проблема, но я слежу.\(leader)"
            }
            return "Снижение на \(Int(absChange.rounded()))% к прошлому периоду.\(leader)"
        }()
        return HStack(alignment: .top, spacing: 12) {
            Text("П")
                .font(.caption.bold())
                .foregroundStyle(c.onAccent)
                .frame(width: 32, height: 32)
                .background(c.accent)
                .clipShape(Circle())
            Text(text)
                .font(.subheadline)
                .foregroundStyle(c.ink)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(14)
        .background(c.accentSoft)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func askSeed(total: Double, change: Double?) -> String {
        var parts = ["Разбери сводку «\(title)» за \(period.title.lowercased()): \(format(total))"]
        if let change {
            parts.append(WidgetStatsMath.formatChangePercent(change))
        }
        return parts.joined(separator: ". ")
    }

    private func reloadIfNeeded() async {
        if period == .custom || reportsPeriod.shiftedFrom != nil {
            await fleet.loadWidgetStats(
                period: .custom,
                from: reportsPeriod.effectiveFrom,
                to: reportsPeriod.effectiveTo
            )
            loadedItems = fleet.widgetItems
        } else if dayCount == nil {
            await fleet.loadWidgetStats(period: period)
            loadedItems = fleet.widgetItems
        }
        selected = 0
    }

    private var vehicleRanking: [(id: String, name: String, value: Double)] {
        let window = Set(WidgetStatsMath.calendarDayKeys(ending: activeRangeEnd, count: activeDayCount))
        let rows = activeItems.filter { window.contains($0.day) }
        var sums: [String: (id: String, name: String, value: Double)] = [:]
        for row in rows {
            let key = row.vehicle.id
            let add = metric(row)
            if var cur = sums[key] {
                cur.value += add
                sums[key] = cur
            } else {
                sums[key] = (key, row.vehicle.listName, add)
            }
        }
        return sums.values.sorted { $0.value > $1.value }.filter { $0.value > 0 }.prefix(15).map { $0 }
    }

    private func format(_ v: Double) -> String {
        switch unit {
        case "ч": return Formatters.hours(v)
        case "л": return Formatters.liters(v)
        case "км": return Formatters.km(v)
        case "": return "\(Int(v.rounded()))"
        default: return String(format: "%.0f %@", v, unit)
        }
    }
}

struct MiniBarChart: View {
    @Environment(\.petrovichColors) private var c
    let points: [WidgetPoint]
    var selected: Binding<Int>? = nil
    var baseline: Double? = nil

    var body: some View {
        let maxV = max(points.map(\.value).max() ?? 1, baseline ?? 0, 0.01)
        GeometryReader { geo in
            ZStack(alignment: .bottom) {
                HStack(alignment: .bottom, spacing: 4) {
                    ForEach(Array(points.enumerated()), id: \.offset) { i, p in
                        let on = selected?.wrappedValue == i
                        RoundedRectangle(cornerRadius: 4)
                            .fill(on ? c.accent : c.accentSoft)
                            .frame(maxWidth: .infinity)
                            .frame(height: max(8, geo.size.height * (p.value / maxV)))
                            .onTapGesture { selected?.wrappedValue = i }
                    }
                }
                if let baseline, baseline > 0 {
                    let y = geo.size.height * (1 - baseline / maxV)
                    Path { path in
                        path.move(to: CGPoint(x: 0, y: y))
                        path.addLine(to: CGPoint(x: geo.size.width, y: y))
                    }
                    .stroke(c.muted.opacity(0.55), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                }
            }
        }
    }
}

struct ChartAxisLabels: View {
    @Environment(\.petrovichColors) private var c
    let points: [WidgetPoint]
    let selected: Int

    var body: some View {
        let step = points.count > 14 ? max(1, points.count / 7) : (points.count > 10 ? 2 : 1)
        HStack(spacing: 2) {
            ForEach(Array(points.enumerated()), id: \.offset) { i, p in
                let show = i == selected || i == 0 || i == points.count - 1 || i % step == 0
                Text(show ? p.label : " ")
                    .font(.system(size: points.count >= 10 ? 9 : 11))
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .minimumScaleFactor(0.7)
                    .foregroundStyle(i == selected ? c.ink : c.muted)
                    .fontWeight(i == selected ? .semibold : .regular)
                    .frame(maxWidth: .infinity)
            }
        }
    }
}
