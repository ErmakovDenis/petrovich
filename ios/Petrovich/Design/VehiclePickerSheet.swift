import SwiftUI

/// Общий выбор машины — как Android `VehicleSheet`: поиск, «С аномалиями», секции по группе.
struct VehiclePickerSheet: View {
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var fleet: FleetRepository
    @Environment(\.petrovichColors) private var c
    @Environment(\.dismiss) private var dismiss

    let vehicles: [Vehicle]
    var selectedId: String?
    var allowAll: Bool = false
    let onSelect: (String?) -> Void

    @State private var query = ""

    private var pendingByVehicle: [String: Int] {
        Dictionary(
            grouping: fleet.anomalies
                .filter { !settings.mutedKinds.contains($0.kind) }
                .filter(\.isNew),
            by: \.vehicleId
        ).mapValues(\.count)
    }

    private var filtered: [Vehicle] {
        let q = VehiclePlate.normalize(query.trimmingCharacters(in: .whitespacesAndNewlines))
        let base = vehicles.filter { v in
            q.isEmpty
                || VehiclePlate.normalize(v.listName).contains(q)
                || v.resolvedPlate.map { VehiclePlate.normalize($0).contains(q) } == true
                || (v.group.map { VehiclePlate.normalize($0).contains(q) } == true)
        }
        return base.sorted { a, b in
            let pa = pendingByVehicle[a.id] ?? 0
            let pb = pendingByVehicle[b.id] ?? 0
            if pa != pb { return pa > pb }
            return a.listName < b.listName
        }
    }

    private var withIssues: [Vehicle] {
        filtered.filter { (pendingByVehicle[$0.id] ?? 0) > 0 }
    }

    private var withoutIssues: [Vehicle] {
        filtered.filter { (pendingByVehicle[$0.id] ?? 0) == 0 }
    }

    /// Группы для «остальных» — как Android `groupBy { group }`.
    private var groupedRest: [(name: String, vehicles: [Vehicle])] {
        let dict = Dictionary(grouping: withoutIssues) { v in
            let g = v.group?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return g.isEmpty ? "Без группы" : g
        }
        return dict.keys.sorted().map { key in
            (key, dict[key]!.sorted { $0.listName < $1.listName })
        }
    }

    var body: some View {
        NavigationStack {
            List {
                if allowAll {
                    Button {
                        onSelect(nil)
                        dismiss()
                    } label: {
                        HStack {
                            Text("Все машины").foregroundStyle(c.ink)
                            Spacer()
                            if selectedId == nil {
                                Image(systemName: "checkmark").foregroundStyle(c.accent)
                            }
                        }
                    }
                }

                if !withIssues.isEmpty {
                    Section("С аномалиями") {
                        ForEach(withIssues) { v in
                            vehicleRow(v)
                        }
                    }
                }

                if groupedRest.count <= 1 {
                    Section(withIssues.isEmpty ? "Машины" : "Остальные") {
                        ForEach(withoutIssues) { v in
                            vehicleRow(v)
                        }
                    }
                } else {
                    ForEach(groupedRest, id: \.name) { group in
                        Section(group.name) {
                            ForEach(group.vehicles) { v in
                                vehicleRow(v)
                            }
                        }
                    }
                }
            }
            .searchable(text: $query, prompt: "Номер или группа")
            .navigationTitle("Машина")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Закрыть") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func vehicleRow(_ v: Vehicle) -> some View {
        Button {
            onSelect(v.id)
            dismiss()
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(v.listName).foregroundStyle(c.ink)
                    if let group = v.group, !group.isEmpty {
                        Text(group).font(.caption).foregroundStyle(c.muted)
                    }
                }
                Spacer()
                if let n = pendingByVehicle[v.id], n > 0 {
                    Text("\(n)")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(c.high)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(c.highSoft)
                        .clipShape(Capsule())
                }
                if selectedId == v.id {
                    Image(systemName: "checkmark").foregroundStyle(c.accent)
                }
            }
        }
    }
}
