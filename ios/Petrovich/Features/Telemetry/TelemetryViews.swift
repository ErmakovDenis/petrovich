import SwiftUI

enum TelemetryMode { case tables, charts }

/// Общий каркас «Таблицы» / «Графики» — как Android CategoryScreen.
struct TelemetryCategoryView: View {
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var fleet: FleetRepository
    @EnvironmentObject private var telemetrySession: TelemetrySessionStore
    @Environment(\.petrovichColors) private var c

    let mode: TelemetryMode
    var initialVehicleId: String? = nil
    var initialCategory: MetricCategory? = nil

    @State private var telemetry: VehicleTelemetry?
    @State private var loading = false
    @State private var error: String?
    @State private var showVehiclePicker = false

    private var title: String { mode == .tables ? "Данные телеметрии" : "Графики" }

    private var vehicles: [Vehicle] { fleet.vehicles }

    private var vehicleId: Binding<String?> {
        Binding(get: { telemetrySession.vehicleId }, set: { telemetrySession.vehicleId = $0 })
    }

    private var period: Binding<TelemetryPeriod> {
        Binding(get: { telemetrySession.period }, set: { telemetrySession.period = $0 })
    }

    private var category: Binding<MetricCategory> {
        Binding(get: { telemetrySession.category }, set: { telemetrySession.category = $0 })
    }

    private var selected: Vehicle? {
        vehicles.first { $0.id == telemetrySession.vehicleId } ?? vehicles.first
    }

    private var table: CategoryTable? {
        guard selected != nil else { return nil }
        return telemetry?.tables[telemetrySession.category]
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            categoryTabs
            content
        }
        .background(c.bg.ignoresSafeArea())
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    Task { await reload() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .disabled(loading)
            }
        }
        .task {
            if fleet.vehicles.isEmpty {
                await fleet.loadVehicles()
            }
            if let initialVehicleId {
                telemetrySession.vehicleId = initialVehicleId
            } else if telemetrySession.vehicleId == nil {
                telemetrySession.vehicleId = fleet.vehicles.first?.id
            }
            if let initialCategory {
                telemetrySession.category = initialCategory
            }
            await reload()
        }
        .onChange(of: telemetrySession.vehicleId) { _, _ in Task { await reload() } }
        .onChange(of: telemetrySession.period) { _, new in
            if new != .custom { Task { await reload() } }
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Button {
                    stepVehicle(-1)
                } label: {
                    Image(systemName: "chevron.left")
                        .frame(width: 40, height: 40)
                        .background(c.surface)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                .disabled(vehicles.count < 2)
                .buttonStyle(.plain)

                Button { showVehiclePicker = true } label: {
                    HStack(spacing: 8) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(selected?.listName ?? "Машина")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(c.ink)
                                .lineLimit(2)
                                .minimumScaleFactor(0.85)
                                .fixedSize(horizontal: false, vertical: true)
                            Text(selected?.group ?? "выберите из парка")
                                .font(.caption)
                                .foregroundStyle(c.muted)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 0)
                        if let id = selected?.id {
                            let n = fleet.anomalies.filter {
                                $0.vehicleId == id && $0.isNew && !settings.mutedKinds.contains($0.kind)
                            }.count
                            if n > 0 {
                                Text("\(n)")
                                    .font(.caption.weight(.bold))
                                    .foregroundStyle(c.high)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 4)
                                    .background(c.highSoft)
                                    .clipShape(Capsule())
                            }
                        }
                        Image(systemName: "chevron.down")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(c.muted)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(c.surface)
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
                .buttonStyle(.plain)

                Button {
                    stepVehicle(1)
                } label: {
                    Image(systemName: "chevron.right")
                        .frame(width: 40, height: 40)
                        .background(c.surface)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                .disabled(vehicles.count < 2)
                .buttonStyle(.plain)
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack {
                    ForEach(TelemetryPeriod.allCases) { p in
                        PChip(title: p.title, selected: period.wrappedValue == p) { period.wrappedValue = p }
                    }
                }
            }

            if telemetrySession.period == .custom {
                SurfaceCard {
                    DatePicker("С", selection: Binding(
                        get: { telemetrySession.customFrom },
                        set: { telemetrySession.customFrom = $0 }
                    ), in: ...telemetrySession.customTo, displayedComponents: [.date, .hourAndMinute])
                    DatePicker("По", selection: Binding(
                        get: { telemetrySession.customTo },
                        set: { telemetrySession.customTo = $0 }
                    ), in: telemetrySession.customFrom..., displayedComponents: [.date, .hourAndMinute])
                    SoftButton(title: "Применить") { Task { await reload() } }
                }
            }
        }
        .padding(16)
        .sheet(isPresented: $showVehiclePicker) {
            VehiclePickerSheet(
                vehicles: vehicles,
                selectedId: telemetrySession.vehicleId,
                allowAll: false
            ) { id in
                if let id { telemetrySession.vehicleId = id }
            }
        }
    }

    private func stepVehicle(_ delta: Int) {
        guard !vehicles.isEmpty else { return }
        let idx = vehicles.firstIndex(where: { $0.id == telemetrySession.vehicleId }) ?? 0
        let next = (idx + delta + vehicles.count) % vehicles.count
        telemetrySession.vehicleId = vehicles[next].id
    }

    private var categoryTabs: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack {
                ForEach(MetricCategory.allCases) { cat in
                    PChip(title: cat.title, selected: category.wrappedValue == cat) { category.wrappedValue = cat }
                }
            }
            .padding(.horizontal, 16)
        }
        .padding(.bottom, 8)
    }

    @ViewBuilder
    private var content: some View {
        if loading && telemetry == nil {
            ProgressView("Загружаю…").frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let error {
            VStack(spacing: 12) {
                Text("Не удалось загрузить данные:\n\(error)")
                    .multilineTextAlignment(.center)
                    .foregroundStyle(c.muted)
                SoftButton(title: "Повторить") { Task { await reload() } }
            }
            .padding()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if vehicles.isEmpty {
            VStack(spacing: 16) {
                ContentUnavailableView(
                    "Нет доступных машин",
                    systemImage: "truck.box",
                    description: Text("Войдите в AutoGRAPH в настройках")
                )
                NavigationLink {
                    ConnectionView()
                } label: {
                    Text("Настройки подключения")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(c.accent)
                }
            }
        } else if let table, !table.columns.isEmpty, table.timestamps.count >= (mode == .charts ? 2 : 1) {
            if mode == .tables {
                TelemetryTableView(table: table, vehicleId: selected?.id)
            } else {
                TelemetryChartsView(table: table, vehicleId: selected?.id)
            }
        } else {
            ContentUnavailableView(
                "Нет данных «\(telemetrySession.category.title)»",
                systemImage: "chart.xyaxis.line",
                description: Text("За выбранный период")
            )
        }
    }

    private func reload() async {
        guard let selected else { return }
        loading = true
        error = nil
        defer { loading = false }
        do {
            if telemetrySession.period == .custom {
                let from = min(telemetrySession.customFrom, telemetrySession.customTo)
                let to = max(telemetrySession.customFrom, telemetrySession.customTo)
                guard to.timeIntervalSince(from) >= 60 else {
                    error = "Период слишком короткий"
                    telemetry = nil
                    return
                }
                telemetry = try await fleet.loadTelemetry(vehicle: selected, from: from, to: to)
            } else {
                telemetry = try await fleet.loadTelemetry(vehicle: selected, period: telemetrySession.period)
            }
        } catch {
            self.error = error.localizedDescription
            telemetry = nil
        }
    }
}

struct TelemetryTableView: View {
    @EnvironmentObject private var fleet: FleetRepository
    @Environment(\.petrovichColors) private var c
    let table: CategoryTable
    let vehicleId: String?

    private var rows: [Int] {
        table.timestamps.indices.reversed().filter { i in
            table.columns.contains { $0.values.indices.contains(i) && $0.values[i] != nil }
        }
    }

    var body: some View {
        ScrollView([.horizontal, .vertical]) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 0) {
                    cell("Время", bold: true, width: 88, align: .leading)
                    ForEach(table.columns, id: \.parameter.name) { col in
                        cell(col.parameter.caption, bold: true, width: columnWidth(for: col.parameter.caption))
                    }
                }
                .background(c.surface2)
                HStack(spacing: 0) {
                    cell("мин / ср / макс", width: 88, align: .leading)
                    ForEach(table.columns, id: \.parameter.name) { col in
                        cell(statsText(col.values), width: columnWidth(for: col.parameter.caption))
                    }
                }
                .background(c.surface)
                ForEach(Array(rows.enumerated()), id: \.offset) { rowIndex, i in
                    HStack(spacing: 0) {
                        cell(shortTime(table.timestamps[i]), width: 88, align: .leading)
                        ForEach(table.columns, id: \.parameter.name) { col in
                            let value = col.values.indices.contains(i) ? col.values[i] : nil
                            let marked = isMarked(col.parameter.name, at: table.timestamps[i])
                            cell(
                                value.map(format) ?? "—",
                                bold: marked,
                                width: columnWidth(for: col.parameter.caption),
                                color: marked ? c.high : c.ink
                            )
                        }
                    }
                    .background(rowIndex % 2 == 0 ? Color.clear : c.surface2.opacity(0.5))
                }
            }
            .padding(.horizontal, 8)
            .petrovichTabScrollInset()
        }
    }

    private func isMarked(_ parameter: String, at time: Date) -> Bool {
        guard let vehicleId else { return false }
        let key = VehicleTelemetry.formatLocal(time)
        return fleet.anomalies.contains {
            $0.vehicleId == vehicleId && $0.parameterName == parameter && $0.eventTime.hasPrefix(String(key.prefix(16)))
        }
    }

    private func columnWidth(for caption: String) -> CGFloat {
        caption.count > 18 ? 140 : (caption.count > 12 ? 120 : 110)
    }

    private func cell(
        _ text: String,
        bold: Bool = false,
        width: CGFloat,
        align: TextAlignment = .trailing,
        color: Color? = nil
    ) -> some View {
        Text(text)
            .font(bold ? .caption2.weight(.semibold) : .caption)
            .foregroundStyle(color ?? c.ink)
            .lineLimit(bold ? 2 : 1)
            .multilineTextAlignment(align)
            .minimumScaleFactor(0.75)
            .frame(width: width, alignment: align == .leading ? .leading : .trailing)
            .padding(.vertical, 6)
            .padding(.horizontal, 4)
    }

    private func shortTime(_ d: Date) -> String {
        d.formatted(date: .omitted, time: .shortened)
    }

    private func format(_ v: Double) -> String {
        abs(v) >= 100 ? String(format: "%.0f", v) : String(format: "%.1f", v)
    }

    /// Как Android `StatsRow`: мин / среднее / макс по колонке.
    private func statsText(_ values: [Double?]) -> String {
        let vals = values.compactMap { $0 }
        guard !vals.isEmpty else { return "—" }
        let minV = vals.min()!
        let maxV = vals.max()!
        let avg = vals.reduce(0, +) / Double(vals.count)
        return "\(format(minV)) / \(format(avg)) / \(format(maxV))"
    }
}

struct TelemetryChartsView: View {
    @EnvironmentObject private var fleet: FleetRepository
    @Environment(\.petrovichColors) private var c
    let table: CategoryTable
    let vehicleId: String?

    private var palette: [Color] { [c.accent, c.med, c.ok, c.muted, c.high] }

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                ForEach(Array(table.columns.enumerated()), id: \.element.parameter.name) { idx, col in
                    let present = col.values.compactMap { $0 }
                    SurfaceCard {
                        Text(col.parameter.caption + (col.parameter.unit.map { ", \($0)" } ?? ""))
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(c.ink)
                            .fixedSize(horizontal: false, vertical: true)
                        if let last = present.last {
                            let markers = markerCount(for: col.parameter.name)
                            Text(
                                "Сейчас: \(fmt(last))"
                                    + (present.min().map { " · мин \(fmt($0))" } ?? "")
                                    + (present.max().map { " · макс \(fmt($0))" } ?? "")
                                    + (markers > 0 ? " · аномалий: \(markers)" : "")
                            )
                            .font(.caption)
                            .foregroundStyle(c.muted)
                            .fixedSize(horizontal: false, vertical: true)
                        }
                        TelemetryLineChart(
                            values: col.values,
                            timestamps: table.timestamps,
                            color: palette[idx % palette.count],
                            markers: markerIndices(for: col.parameter.name),
                            unit: col.parameter.unit
                        )
                        .frame(height: 140)
                    }
                }
            }
            .padding(16)
            .petrovichTabScrollInset()
        }
    }

    private func markerIndices(for parameter: String) -> Set<Int> {
        guard let vehicleId else { return [] }
        var set = Set<Int>()
        for (i, ts) in table.timestamps.enumerated() {
            let key = VehicleTelemetry.formatLocal(ts)
            if fleet.anomalies.contains(where: {
                $0.vehicleId == vehicleId && $0.parameterName == parameter && $0.eventTime.hasPrefix(String(key.prefix(16)))
            }) {
                set.insert(i)
            }
        }
        return set
    }

    private func markerCount(for parameter: String) -> Int { markerIndices(for: parameter).count }

    private func fmt(_ v: Double) -> String {
        abs(v) >= 100 ? String(format: "%.0f", v) : String(format: "%.1f", v)
    }
}

struct TelemetryLineChart: View {
    @Environment(\.petrovichColors) private var c
    let values: [Double?]
    var timestamps: [Date] = []
    let color: Color
    var markers: Set<Int> = []
    var unit: String? = nil

    @State private var selectedIndex: Int?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let selectedIndex, values.indices.contains(selectedIndex), let v = values[selectedIndex] {
                let timeText: String = {
                    if timestamps.indices.contains(selectedIndex) {
                        return timestamps[selectedIndex].formatted(date: .omitted, time: .shortened) + " · "
                    }
                    return ""
                }()
                Text("\(timeText)\(fmt(v))\(unit.map { " \($0)" } ?? "")")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(c.ink)
            }
            GeometryReader { geo in
                let chartH = geo.size.height
                let present = values.compactMap { $0 }
                let rawMin = present.min() ?? 0
                let rawMax = present.max() ?? 1
                // Плоская серия (все 0 / все 1 / константа) — иначе линия липнет к низу.
                let (minV, span): (Double, Double) = {
                    let diff = rawMax - rawMin
                    if diff < 1e-6 {
                        let mid = rawMin
                        let half = max(abs(mid) * 0.05 + 0.5, 0.5)
                        return (mid - half, half * 2)
                    }
                    let pad = diff * 0.08
                    return (rawMin - pad, diff + pad * 2)
                }()
                ZStack {
                    Path { path in
                        var started = false
                        for (i, v) in values.enumerated() {
                            guard let v else { continue }
                            let p = CGPoint(
                                x: xPos(i, width: geo.size.width),
                                y: chartH * (1 - CGFloat((v - minV) / span))
                            )
                            if started { path.addLine(to: p) } else { path.move(to: p); started = true }
                        }
                    }
                    .stroke(color, style: StrokeStyle(lineWidth: 2, lineJoin: .round))

                    ForEach(Array(markers).sorted(), id: \.self) { i in
                        if values.indices.contains(i), let v = values[i] {
                            Circle()
                                .fill(c.high)
                                .frame(width: 8, height: 8)
                                .position(
                                    x: xPos(i, width: geo.size.width),
                                    y: chartH * (1 - CGFloat((v - minV) / span))
                                )
                        }
                    }

                    if let selectedIndex, values.indices.contains(selectedIndex), let v = values[selectedIndex] {
                        let x = xPos(selectedIndex, width: geo.size.width)
                        let y = chartH * (1 - CGFloat((v - minV) / span))
                        Path { path in
                            path.move(to: CGPoint(x: x, y: 0))
                            path.addLine(to: CGPoint(x: x, y: chartH))
                        }
                        .stroke(c.muted.opacity(0.5), style: StrokeStyle(lineWidth: 1, dash: [3, 2]))
                        Circle()
                            .fill(color)
                            .frame(width: 10, height: 10)
                            .position(x: x, y: y)
                    }
                }
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            selectedIndex = index(at: value.location.x, width: geo.size.width)
                        }
                        .onEnded { _ in }
                )
            }
        }
    }

    private func index(at x: CGFloat, width: CGFloat) -> Int? {
        guard values.count > 1, width > 0 else {
            return values.firstIndex(where: { $0 != nil })
        }
        let raw = Int(round(Double(x / width) * Double(values.count - 1)))
        let clamped = max(0, min(values.count - 1, raw))
        if values[clamped] != nil { return clamped }
        // ближайшая ненулевая точка
        var best: Int?
        var bestDist = Int.max
        for i in values.indices where values[i] != nil {
            let d = abs(i - clamped)
            if d < bestDist { bestDist = d; best = i }
        }
        return best
    }

    private func xPos(_ i: Int, width: CGFloat) -> CGFloat {
        guard values.count > 1 else { return 0 }
        return width * CGFloat(i) / CGFloat(values.count - 1)
    }

    private func fmt(_ v: Double) -> String {
        abs(v) >= 100 ? String(format: "%.0f", v) : String(format: "%.1f", v)
    }
}

struct EvidenceSparkline: View {
    @Environment(\.petrovichColors) private var c
    let values: [Double?]
    var eventIndex: Int? = nil

    var body: some View {
        TelemetryLineChart(values: values, color: c.accent, markers: eventIndex.map { [$0] } ?? [])
            .frame(height: 88)
    }
}
