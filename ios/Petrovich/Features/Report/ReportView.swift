import SwiftUI

struct ReportView: View {
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var fleet: FleetRepository
    @Environment(\.petrovichColors) private var c
    @StateObject private var player = SpeechPlayer()
    @State private var stats: ReportStats?
    @State private var statsLoading = false

    /// Случаи за 24 часа без ложных тревог — как Android ReportScreen.
    private var dayCases: [Anomaly] {
        let since = Date().addingTimeInterval(-24 * 3600)
        return fleet.anomalies
            .filter { !settings.mutedKinds.contains($0.kind) }
            .filter { $0.resolution != .falseAlarm }
            .filter { $0.eventDate >= since }
            .sorted { lhs, rhs in
                if lhs.severity != rhs.severity {
                    return lhs.severity.sortRank < rhs.severity.sortRank
                }
                return lhs.eventDate > rhs.eventDate
            }
    }

    private var brief: HomeBrief {
        HomeBrief(
            anomalies: dayCases,
            muted: [],
            vehicleCount: fleet.vehicles.isEmpty ? nil : fleet.vehicles.count,
            scanned: true
        )
    }

    private var speechText: String { brief.speechBody() }

    private var vehicleTotal: Int? {
        if let n = stats?.vehicleTotal, n > 0 { return n }
        return fleet.vehicles.isEmpty ? nil : fleet.vehicles.count
    }

    var body: some View {
        let pending = dayCases.filter(\.isNew).count
        let vehiclesWithIssues = Set(dayCases.map(\.vehicleId)).count

        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if settings.voiceReportEnabled {
                    playerCard
                    if !player.available {
                        Text("На устройстве нет русского синтезатора речи")
                            .font(.caption)
                            .foregroundStyle(c.muted)
                    }
                }

                SurfaceCard {
                    Text("Последние 24 часа")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(c.muted)
                    Text("\(dayCases.count)")
                        .font(.system(size: 34, weight: .bold, design: .rounded))
                        .foregroundStyle(c.ink)
                    Text(DailyBrief.plural(dayCases.count, "аномалия", "аномалии", "аномалий"))
                        .font(.caption)
                        .foregroundStyle(c.muted)
                    Text(summaryPhrase(
                        count: dayCases.count,
                        vehiclesWithIssues: vehiclesWithIssues,
                        vehicleTotal: vehicleTotal,
                        top: dayCases.first.map { "\($0.vehicleShortName) — \($0.title.lowercased())" },
                        pending: pending
                    ))
                    .font(.body)
                    .foregroundStyle(c.ink)
                    .padding(.top, 4)
                }

                if statsLoading && stats == nil {
                    SurfaceCard {
                        ProgressView("Считаю показатели парка…")
                    }
                } else if let stats {
                    statsGrid(
                        fuel: stats.fuelLiters,
                        mileage: stats.mileageKm,
                        idle: stats.idleHours,
                        refuels: stats.refuels
                    )
                }

                if !dayCases.isEmpty {
                    SectionLabel(text: "Все случаи")
                    ForEach(dayCases) { a in
                        NavigationLink {
                            AnomalyDetailView(anomaly: a)
                        } label: {
                            ProblemRow(anomaly: a)
                                .padding(12)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(c.surface)
                                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        }
                        .buttonStyle(.plain)
                    }
                }

                if pending > 0 {
                    PrimaryButton(title: "Разобрать проблемы") {
                        NotificationCenter.default.post(name: .openProblemsTab, object: nil)
                    }
                }

                NavigationLink {
                    SettingsView()
                } label: {
                    Text("Изменить время доклада")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(c.accent)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.plain)

                NavigationLink {
                    ChatView(seed: "Разбери доклад за последние сутки")
                } label: {
                    Text("Спросить у Петровича")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .frame(height: 52)
                        .foregroundStyle(c.bg)
                        .background(c.ink)
                        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                }
                .buttonStyle(.plain)
            }
            .padding(16)
            .petrovichTabScrollInset()
        }
        .background(c.bg.ignoresSafeArea())
        .navigationTitle("Доклад на \(settings.reportTime)")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                VStack(spacing: 0) {
                    Text("Доклад на \(settings.reportTime)").font(.headline)
                    Text("за последние 24 часа").font(.caption2).foregroundStyle(c.muted)
                }
            }
        }
        .task {
            await fleet.loadAnomalies()
            if fleet.vehicles.isEmpty {
                await fleet.loadVehicles()
            }
            statsLoading = true
            let to = Date()
            let from = Calendar.current.date(byAdding: .hour, value: -24, to: to) ?? to
            stats = await fleet.loadReportStats(from: from, to: to)
            statsLoading = false
            if settings.voiceReportEnabled, !player.speaking {
                player.speak(speechText)
            }
        }
        .onDisappear { player.stop() }
    }

    private var playerCard: some View {
        HStack(spacing: 14) {
            Button {
                player.toggle(speechText)
            } label: {
                Image(systemName: player.speaking ? "pause.fill" : "play.fill")
                    .font(.title3)
                    .foregroundStyle(c.accent)
                    .frame(width: 56, height: 56)
                    .background(c.surface)
                    .clipShape(Circle())
            }
            .buttonStyle(.plain)

            VStack(alignment: .leading, spacing: 8) {
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(c.onAccent.opacity(0.25))
                        Capsule()
                            .fill(c.onAccent)
                            .frame(width: max(6, geo.size.width * player.progress))
                    }
                }
                .frame(height: 6)
                Text(player.elapsedLabel)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(c.onAccent.opacity(0.85))
            }

            Button {
                player.cycleRate()
            } label: {
                Text(player.rateLabel)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(c.onAccent)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .overlay(
                        Capsule().stroke(c.onAccent.opacity(0.5), lineWidth: 1)
                    )
            }
            .buttonStyle(.plain)
        }
        .padding(16)
        .background(c.accent)
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
    }

    @ViewBuilder
    private func statsGrid(fuel: Double?, mileage: Double?, idle: Double?, refuels: Int?) -> some View {
        let tiles: [(icon: String, label: String, value: String)] = {
            var list: [(String, String, String)] = []
            if let fuel { list.append(("fuelpump", "Топливо", Formatters.liters(fuel))) }
            if let mileage { list.append(("road.lanes", "Пробег", Formatters.km(mileage))) }
            if let idle { list.append(("clock", "Холостой ход", Formatters.hours(idle))) }
            if let refuels { list.append(("drop.fill", "Заправки", "\(refuels)")) }
            return list
        }()
        if !tiles.isEmpty {
            let rows = stride(from: 0, to: tiles.count, by: 2).map { Array(tiles[$0..<min($0 + 2, tiles.count)]) }
            VStack(spacing: 10) {
                ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                    HStack(spacing: 10) {
                        ForEach(Array(row.enumerated()), id: \.offset) { _, tile in
                            SurfaceCard(padding: 14) {
                                HStack(spacing: 6) {
                                    Image(systemName: tile.icon).foregroundStyle(c.muted).font(.caption)
                                    Text(tile.label).font(.caption.weight(.semibold)).foregroundStyle(c.muted)
                                }
                                Text(tile.value)
                                    .font(.title3.bold())
                                    .foregroundStyle(c.ink)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        if row.count == 1 {
                            Color.clear.frame(maxWidth: .infinity)
                        }
                    }
                }
            }
        }
    }

    private func summaryPhrase(
        count: Int,
        vehiclesWithIssues: Int,
        vehicleTotal: Int?,
        top: String?,
        pending: Int
    ) -> String {
        if count == 0 {
            if let vehicleTotal, vehicleTotal > 0 {
                return "Все \(vehicleTotal) \(DailyBrief.plural(vehicleTotal, "машина", "машины", "машин")) без замечаний: ни сливов топлива, ни перегревов."
            }
            return "За сутки замечаний нет — и это хорошо."
        }
        var s = ""
        if let vehicleTotal, vehicleTotal > 0 {
            let ok = max(0, vehicleTotal - vehiclesWithIssues)
            s += "\(ok) из \(vehicleTotal) \(DailyBrief.plural(vehicleTotal, "машины", "машин", "машин")) без замечаний. "
        }
        if let top {
            s += "Главное: \(top). "
        }
        if pending > 0 {
            s += "\(pending) \(DailyBrief.plural(pending, "случай ждёт", "случая ждут", "случаев ждут")) решения."
        }
        return s.trimmingCharacters(in: .whitespaces)
    }
}
