import SwiftUI

enum ParkFilter: String, CaseIterable, Identifiable {
    case all, problems, onLine, standing, offline
    var id: String { rawValue }
    var title: String {
        switch self {
        case .all: return "Все"
        case .problems: return "Проблемы"
        case .onLine: return "На линии"
        case .standing: return "Стоят"
        case .offline: return "Без связи"
        }
    }
}

struct ParkView: View {
    @EnvironmentObject private var fleet: FleetRepository
    @EnvironmentObject private var settings: AppSettings
    @Environment(\.petrovichColors) private var c
    var initialFilterHint: String? = nil
    @State private var query = ""
    @State private var filter: ParkFilter = .all
    @State private var groupFilter: String?

    private var groups: [String] {
        Array(Set(fleet.vehicles.compactMap(\.group).filter { !$0.isEmpty })).sorted()
    }

    private var rows: [ParkRow] {
        fleet.vehicles.map { v in
            ParkRow(
                vehicle: v,
                activity: fleet.activity(for: v.id),
                hasProblem: fleet.hasOpenProblems(vehicleId: v.id),
                worstSeverity: worstSeverity(for: v.id),
                dayStats: fleet.stats(for: v.id, period: .day)
            )
        }
    }

    private var filtered: [ParkRow] {
        let q = VehiclePlate.normalize(query.trimmingCharacters(in: .whitespacesAndNewlines))
        return rows
            .filter { row in
                let statusOk: Bool = {
                    switch filter {
                    case .all: return true
                    case .problems: return row.inProblems
                    case .onLine, .standing, .offline: return row.activityBucket == filter
                    // unknown не попадает ни в один статусный фильтр, пока нет данных
                    }
                }()
                return statusOk
                    && (groupFilter == nil || row.vehicle.group == groupFilter)
                    && (q.isEmpty
                        || VehiclePlate.normalize(row.vehicle.listName).contains(q)
                        || row.vehicle.resolvedPlate.map { VehiclePlate.normalize($0).contains(q) } == true)
            }
            .sorted {
                if $0.sortOrder != $1.sortOrder { return $0.sortOrder < $1.sortOrder }
                return $0.vehicle.listName < $1.vehicle.listName
            }
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(ParkFilter.allCases) { f in
                        let count: Int = {
                            switch f {
                            case .all: return rows.count
                            case .problems: return rows.filter(\.inProblems).count
                            case .onLine, .standing, .offline:
                                // Как плитки на главной: только активность, без вычитания «Проблем».
                                // unknown (ещё грузится) не кладём в «Без связи».
                                return rows.filter { $0.activityBucket == f }.count
                            }
                        }()
                        PChip(title: "\(f.title) \(count)", selected: filter == f) { filter = f }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 10)
            }

            if !groups.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        PChip(title: "Все базы · \(rows.count)", selected: groupFilter == nil) {
                            groupFilter = nil
                        }
                        ForEach(groups, id: \.self) { g in
                            let count = rows.filter { $0.vehicle.group == g }.count
                            PChip(title: "База «\(g)» · \(count)", selected: groupFilter == g) {
                                groupFilter = g
                            }
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                }
            }

            List {
                ForEach(filtered) { row in
                    NavigationLink {
                        VehicleDetailView(vehicle: row.vehicle)
                    } label: {
                        ParkVehicleRow(row: row)
                    }
                    .listRowBackground(c.surface)
                }
            }
            .scrollContentBackground(.hidden)
            .petrovichTabScrollInset()
        }
        .background(c.bg.ignoresSafeArea())
        .navigationTitle("Парк")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                VStack(spacing: 0) {
                    Text("Парк").font(.headline)
                    if !fleet.vehicles.isEmpty {
                        Text("\(fleet.vehicles.count) \(DailyBrief.plural(fleet.vehicles.count, "машина", "машины", "машин"))")
                            .font(.caption2)
                            .foregroundStyle(c.muted)
                    }
                }
            }
        }
        .searchable(text: $query, prompt: "Номер машины, например X452")
        .task {
            if let hint = initialFilterHint, let f = ParkFilter(rawValue: hint) {
                filter = f
            }
            await fleet.loadVehicles()
            await fleet.loadWidgetStats(period: .week)
            await fleet.loadAnomalies()
            await fleet.ensureFleetSnapshotFresh()
        }
        .refreshable {
            await fleet.loadVehicles()
            await fleet.loadWidgetStats(period: .week)
            await fleet.loadAnomalies()
            await fleet.refreshFleetSnapshot()
        }
        .onReceive(NotificationCenter.default.publisher(for: .openParkTab)) { note in
            if let hint = note.userInfo?["filter"] as? String, let f = ParkFilter(rawValue: hint) {
                filter = f
            }
        }
        .onChange(of: initialFilterHint) { _, hint in
            if let hint, let f = ParkFilter(rawValue: hint) { filter = f }
        }
        .overlay {
            if fleet.vehicles.isEmpty {
                ContentUnavailableView(
                    "Нет машин",
                    systemImage: "truck.box",
                    description: Text(fleet.lastError ?? "Проверьте подключение")
                )
            } else if filtered.isEmpty {
                ContentUnavailableView(
                    "Пусто",
                    systemImage: "line.3.horizontal.decrease.circle",
                    description: Text("Ничего не нашлось по этому фильтру")
                )
            }
        }
    }

    private func worstSeverity(for vehicleId: String) -> AnomalySeverity? {
        fleet.anomalies
            .filter { $0.vehicleId == vehicleId && $0.isNew && $0.severity != .info }
            .filter { !settings.mutedKinds.contains($0.kind) }
            .map(\.severity)
            .min(by: { $0.sortRank < $1.sortRank })
    }
}

private struct ParkRow: Identifiable {
    var id: String { vehicle.id }
    var vehicle: Vehicle
    var activity: VehicleActivity
    var hasProblem: Bool
    var worstSeverity: AnomalySeverity?
    var dayStats: (fuel: Double, idle: Double, mileage: Double, refuels: Int)

    /// Есть открытая проблема — отдельный фильтр, не вычитаем из «Стоят / Без связи».
    var inProblems: Bool { hasProblem || worstSeverity != nil }

    /// Активность как на главной. `nil` = ещё нет данных (не offline).
    var activityBucket: ParkFilter? {
        switch activity {
        case .onLine: return .onLine
        case .standing: return .standing
        case .offline: return .offline
        case .unknown: return nil
        }
    }

    var sortOrder: Int {
        if inProblems { return 0 }
        switch activityBucket {
        case .offline?: return 1
        case .standing?: return 2
        case .onLine?: return 3
        default: return 4
        }
    }

    var subtitle: String {
        let model: String? = {
            guard let plate = vehicle.resolvedPlate else { return nil }
            let stripped = vehicle.name.replacingOccurrences(of: plate, with: "", options: .caseInsensitive)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return stripped.isEmpty || stripped == vehicle.name ? nil : stripped
        }()
        let status: String
        switch activity {
        case .unknown:
            status = "нет данных сегодня"
        case .offline:
            status = "нет связи"
        case .onLine:
            let km = dayStats.mileage > 0.5 ? " · \(Int(dayStats.mileage)) км сегодня" : ""
            status = "в пути\(km)"
        case .standing:
            status = vehicle.group.map { "База «\($0)»" } ?? "стоит"
        }
        return [model, status].compactMap { $0 }.joined(separator: " · ")
    }
}

private struct ParkVehicleRow: View {
    @Environment(\.petrovichColors) private var c
    let row: ParkRow

    var body: some View {
        HStack(spacing: 12) {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(pillBg)
                .frame(width: 40, height: 40)
                .overlay {
                    Image(systemName: "truck.box.fill")
                        .foregroundStyle(pillColor)
                        .font(.subheadline)
                }
            VStack(alignment: .leading, spacing: 2) {
                Text(row.vehicle.resolvedPlate ?? row.vehicle.listName)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(c.ink)
                    .lineLimit(1)
                Text(row.subtitle)
                    .font(.caption)
                    .foregroundStyle(c.muted)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            Text(pillText)
                .font(.caption2.weight(.bold))
                .foregroundStyle(pillColor)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(pillBg)
                .clipShape(Capsule())
        }
        .padding(.vertical, 4)
    }

    private var pillText: String {
        if let sev = row.worstSeverity {
            return sev.label.uppercased()
        }
        return row.activity.title
    }

    private var pillColor: Color {
        if let sev = row.worstSeverity {
            return sev.color(in: c)
        }
        switch row.activity {
        case .onLine: return c.ok
        case .standing: return c.muted
        case .offline, .unknown: return c.med
        }
    }

    private var pillBg: Color {
        if let sev = row.worstSeverity {
            return sev == .critical ? c.highSoft : c.medSoft
        }
        switch row.activity {
        case .onLine: return c.okSoft
        case .standing: return c.surface2
        case .offline, .unknown: return c.medSoft
        }
    }
}
