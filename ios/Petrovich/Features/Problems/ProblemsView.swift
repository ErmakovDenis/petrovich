import SwiftUI

enum ProblemsTab: String, CaseIterable, Identifiable {
    case new, working, closed
    var id: String { rawValue }
    var title: String {
        switch self {
        case .new: return "Новые"
        case .working: return "В работе"
        case .closed: return "Закрыты"
        }
    }
}

struct ProblemsView: View {
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var fleet: FleetRepository
    @Environment(\.petrovichColors) private var c
    var initialTab: ProblemsTab = .new
    @State private var tab: ProblemsTab = .new
    @State private var vehicleId: String?
    @State private var showVehiclePicker = false
    @State private var scanBusy = false
    @State private var scanBanner: String?
    @State private var deepLinkAnomaly: Anomaly?

    private var unmuted: [Anomaly] {
        fleet.anomalies.filter { !settings.mutedKinds.contains($0.kind) }
    }

    private var filterVehicles: [Vehicle] {
        if !fleet.vehicles.isEmpty { return fleet.vehicles.sorted { $0.listName < $1.listName } }
        return Dictionary(grouping: unmuted, by: \.vehicleId)
            .compactMap { id, list -> Vehicle? in
                guard let name = list.first?.vehicleName else { return nil }
                return Vehicle(id: id, name: name)
            }
            .sorted { $0.listName < $1.listName }
    }

    private var scoped: [Anomaly] {
        guard let vehicleId else { return unmuted }
        return unmuted.filter { $0.vehicleId == vehicleId }
    }

    private var newItems: [Anomaly] {
        scoped.filter(\.isNew).sorted(by: AnomalyOrder.compare)
    }

    private var workingItems: [Anomaly] {
        scoped.filter { $0.resolution == .inProgress }.sorted(by: AnomalyOrder.compare)
    }

    private var closedItems: [Anomaly] {
        scoped.filter {
            $0.resolution == .confirmed || $0.resolution == .falseAlarm
        }.sorted(by: AnomalyOrder.compare)
    }

    private var items: [Anomaly] {
        switch tab {
        case .new: return newItems
        case .working: return workingItems
        case .closed: return closedItems
        }
    }

    private var selectedVehicle: Vehicle? {
        filterVehicles.first { $0.id == vehicleId }
    }

    var body: some View {
        VStack(spacing: 0) {
            Picker("", selection: $tab) {
                Text("\(ProblemsTab.new.title) · \(newItems.count)").tag(ProblemsTab.new)
                Text("\(ProblemsTab.working.title) · \(workingItems.count)").tag(ProblemsTab.working)
                Text("\(ProblemsTab.closed.title) · \(closedItems.count)").tag(ProblemsTab.closed)
            }
            .pickerStyle(.segmented)
            .padding(.horizontal)
            .padding(.top)
            .padding(.bottom, 8)

            if !filterVehicles.isEmpty {
                vehicleFilterBar
                    .padding(.horizontal)
                    .padding(.bottom, 8)
            }

            if FeedSource.isDegraded(settings.anomalyFeedSource) {
                FeedDisclaimer(
                    feedSource: settings.anomalyFeedSource,
                    apiUpdatedAt: settings.anomalyApiUpdatedAt
                )
                .padding(.horizontal)
                .padding(.bottom, 8)
            }

            List {
                if tab == .new, !workingItems.isEmpty {
                    Section {
                        ForEach(workingItems.prefix(3)) { a in
                            NavigationLink {
                                AnomalyDetailView(anomaly: a)
                            } label: {
                                ProblemRow(anomaly: a)
                            }
                            .listRowBackground(c.surface)
                        }
                    } header: {
                        Text("В работе")
                    }
                }

                Section {
                    ForEach(items) { a in
                        if tab == .new {
                            NewProblemCard(anomaly: a)
                                .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
                                .listRowBackground(Color.clear)
                                .listRowSeparator(.hidden)
                        } else {
                            NavigationLink {
                                AnomalyDetailView(anomaly: a)
                            } label: {
                                ProblemRow(anomaly: a)
                            }
                            .listRowBackground(c.surface)
                        }
                    }
                } header: {
                    if tab == .new, !workingItems.isEmpty {
                        Text("Новые")
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .petrovichTabScrollInset()
        }
        .background(c.bg.ignoresSafeArea())
        .navigationTitle("Проблемы")
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                NavigationLink {
                    TriageView()
                } label: {
                    Text("По порядку")
                }
                .disabled(newItems.isEmpty)
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button(scanBusy ? "…" : "Проверить") {
                    Task { await runScan() }
                }
                .disabled(scanBusy)
            }
        }
        .safeAreaInset(edge: .bottom) {
            if let bannerText = scanBanner {
                Text(bannerText)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(c.ink)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .frame(maxWidth: .infinity)
                    .background(c.surface2)
                    .onTapGesture { self.scanBanner = nil }
            }
        }
        .refreshable { await fleet.loadAnomalies() }
        .navigationDestination(item: $deepLinkAnomaly) { anomaly in
            AnomalyDetailView(anomaly: anomaly)
        }
        .task {
            tab = initialTab
            await fleet.loadVehicles()
            await fleet.loadAnomalies()
        }
        .onReceive(NotificationCenter.default.publisher(for: .openProblemsTab)) { note in
            if let raw = note.userInfo?["problemsTab"] as? String,
               let t = ProblemsTab(rawValue: raw) {
                tab = t
            } else {
                tab = .new
            }
            if let id = note.userInfo?["anomalyId"] as? String {
                Task { await openDeepLinkAnomaly(id: id) }
            }
        }
        .sheet(isPresented: $showVehiclePicker) {
            VehiclePickerSheet(
                vehicles: filterVehicles,
                selectedId: vehicleId,
                allowAll: true
            ) { id in
                vehicleId = id
            }
        }
        .overlay {
            if items.isEmpty && !(tab == .new && !workingItems.isEmpty) {
                ContentUnavailableView(
                    "Пусто",
                    systemImage: "checkmark.circle",
                    description: Text(
                        vehicleId != nil
                            ? "По этой машине в «\(tab.title)» ничего нет."
                            : "В этой вкладке нет событий"
                    )
                )
            }
        }
    }

    private var vehicleFilterBar: some View {
        HStack(spacing: 6) {
            Button { showVehiclePicker = true } label: {
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(selectedVehicle?.listName ?? "Все машины")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(c.ink)
                            .lineLimit(1)
                        Text(
                            selectedVehicle.map { v in
                                [v.group, v.resolvedPlate].compactMap { $0 }.joined(separator: " · ")
                                    .ifEmpty("только эта машина")
                            } ?? "фильтр по парку"
                        )
                        .font(.caption2)
                        .foregroundStyle(c.muted)
                        .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    if let id = vehicleId {
                        let n = unmuted.filter { $0.vehicleId == id && $0.isNew }.count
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
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(c.surface)
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
            .buttonStyle(.plain)

            if vehicleId != nil {
                Button {
                    vehicleId = nil
                } label: {
                    Image(systemName: "xmark")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(c.muted)
                        .frame(width: 40, height: 40)
                        .background(c.surface)
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func runScan() async {
        scanBusy = true
        defer { scanBusy = false }
        let outcome = await fleet.scanAnomalies()
        if let err = outcome.error {
            scanBanner = "Проверка не удалась: \(err)"
        } else {
            var parts = ["Проверено машин: \(outcome.checkedVehicles)", "новых проблем: \(outcome.newCount)"]
            if let hint = outcome.feedHint { parts.append(hint) }
            scanBanner = parts.joined(separator: ", ")
        }
        try? await Task.sleep(nanoseconds: 5_000_000_000)
        if scanBanner != nil { scanBanner = nil }
    }

    /// Открыть карточку события из push / deep link.
    private func openDeepLinkAnomaly(id: String) async {
        if fleet.anomalies.isEmpty {
            await fleet.loadAnomalies()
        }
        if let found = fleet.anomalies.first(where: { $0.id == id }) {
            if found.isNew { tab = .new }
            else if found.resolution == .inProgress { tab = .working }
            else { tab = .closed }
            deepLinkAnomaly = found
        }
    }
}

struct NewProblemCard: View {
    @Environment(\.petrovichColors) private var c
    let anomaly: Anomaly

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            NavigationLink {
                AnomalyDetailView(anomaly: anomaly)
            } label: {
                HStack(alignment: .top, spacing: 12) {
                    Circle()
                        .fill(soft)
                        .frame(width: 40, height: 40)
                        .overlay {
                            Image(systemName: anomaly.kindSystemImage)
                                .foregroundStyle(severityColor)
                                .font(.system(size: 16, weight: .semibold))
                        }
                    VStack(alignment: .leading, spacing: 4) {
                        Text("\(anomaly.severity.label) · \(anomaly.whenLabel)")
                            .font(PetrovichFont.ui(12, weight: .semibold))
                            .foregroundStyle(severityColor)
                        Text(anomaly.headline)
                            .font(PetrovichFont.display(16, weight: .heavy))
                            .foregroundStyle(c.ink)
                            .multilineTextAlignment(.leading)
                        Text(
                            [
                                anomaly.vehicleShortName,
                                anomaly.description.isEmpty ? nil : anomaly.description.oneLine,
                            ]
                            .compactMap { $0 }
                            .joined(separator: " · ")
                        )
                        .font(PetrovichFont.ui(15))
                        .foregroundStyle(c.muted)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                    }
                    Spacer(minLength: 0)
                }
            }
            .buttonStyle(.plain)

            NavigationLink {
                ChatView(
                    seed: "Разбери событие: \(anomaly.title) на \(anomaly.vehicleName)",
                    anomalyId: anomaly.isStandId ? anomaly.id : nil
                )
            } label: {
                Text("Спросить Петровича")
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .frame(height: 40)
                    .foregroundStyle(c.accent)
                    .background(c.accentSoft)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            .buttonStyle(.plain)
        }
        .padding(14)
        .background(c.surface)
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private var severityColor: Color { anomaly.severity.color(in: c) }
    private var soft: Color { anomaly.severity.softColor(in: c) }
}

struct ProblemRow: View {
    @Environment(\.petrovichColors) private var c
    let anomaly: Anomaly

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(anomaly.headline).font(.headline).foregroundStyle(c.ink)
            Text(anomaly.vehicleShortName).font(.subheadline).foregroundStyle(c.muted)
            HStack {
                Text(statusText)
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(statusColor)
                Spacer()
                Text(anomaly.whenLabel)
                    .font(.caption)
                    .foregroundStyle(c.faint)
            }
        }
        .padding(.vertical, 4)
    }

    private var statusText: String {
        if anomaly.isNodataKind { return "В РАБОТЕ" }
        switch anomaly.resolution {
        case .inProgress:
            return anomaly.assignedTo.map { "В РАБОТЕ · \($0.uppercased())" } ?? "В РАБОТЕ"
        case .confirmed: return "ЗАКРЫТО"
        case .falseAlarm:
            return anomaly.falseAlarmReason.map { "ЛОЖНАЯ · \($0.uppercased())" } ?? "ЛОЖНАЯ ТРЕВОГА"
        case nil:
            return anomaly.severity.label.uppercased()
        }
    }

    private var statusColor: Color {
        if anomaly.isNodataKind { return c.muted }
        switch anomaly.resolution {
        case .confirmed: return c.ok
        case .falseAlarm, .inProgress: return c.muted
        case nil:
            switch anomaly.severity {
            case .critical: return c.high
            case .warning: return c.med
            case .info: return c.low
            }
        }
    }
}

private extension String {
    func ifEmpty(_ fallback: String) -> String {
        isEmpty ? fallback : self
    }

    /// Первая фраза описания — как Android `oneLine()`.
    var oneLine: String {
        var s = self
        if let r = range(of: " — ") {
            s = String(self[..<r.lowerBound])
        } else if let r = range(of: ". ") {
            s = String(self[..<r.lowerBound])
        }
        return s.trimmingCharacters(in: CharacterSet(charactersIn: "."))
    }
}
