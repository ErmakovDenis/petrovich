import SwiftUI

/// «Ход разбора и итог» — как Android ResolutionScreen: журнал шагов и форма закрытия.
struct ResolutionView: View {
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var fleet: FleetRepository
    @Environment(\.petrovichColors) private var c
    let anomalyId: String

    @State private var outcome: String?
    @State private var actions: Set<String> = []
    @State private var busy = false
    @State private var status: String?
    @State private var remindNote: String?

    private static let outcomeOptions = ["Слив подтвердился", "Водитель объяснил — не слив", "Ложная тревога"]
    private static let actionOptions = ["Вычли из премии", "Опломбировали бак", "Провели беседу", "Без мер"]

    private var anomaly: Anomaly? {
        fleet.anomalies.first { $0.id == anomalyId }
    }

    private var closed: Bool {
        guard let r = anomaly?.resolution else { return false }
        return r == .confirmed || r == .falseAlarm
    }

    var body: some View {
        ScrollView {
            if let anomaly {
                content(anomaly)
            } else {
                ContentUnavailableView("Событие не найдено", systemImage: "exclamationmark.triangle")
            }
        }
        .background(c.bg.ignoresSafeArea())
        .navigationTitle(anomaly.map { "Разбор · \($0.vehicleName)" } ?? "Разбор")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Text(closed ? "Закрыт" : "В работе")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(closed ? c.ok : c.muted)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(closed ? c.ok.opacity(0.15) : c.surface2)
                    .clipShape(Capsule())
            }
        }
    }

    @ViewBuilder
    private func content(_ anomaly: Anomaly) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            NavigationLink {
                AnomalyDetailView(anomaly: anomaly)
            } label: {
                SurfaceCard {
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(anomaly.title)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(c.ink)
                            Text(anomaly.eventDate.formatted(date: .abbreviated, time: .shortened))
                                .font(.caption)
                                .foregroundStyle(c.muted)
                        }
                        Spacer()
                        Image(systemName: "chevron.right")
                            .foregroundStyle(c.muted)
                    }
                }
            }
            .buttonStyle(.plain)

            SectionLabel(text: "Ход разбора")
            SurfaceCard {
                ForEach(timeline(anomaly), id: \.self) { step in
                    HStack(alignment: .top, spacing: 10) {
                        Circle()
                            .fill(c.accent)
                            .frame(width: 8, height: 8)
                            .padding(.top, 6)
                        Text(step)
                            .font(.subheadline)
                            .foregroundStyle(c.ink)
                    }
                    .padding(.vertical, 4)
                }
                if !closed {
                    HStack(alignment: .top, spacing: 10) {
                        Circle()
                            .fill(c.faint)
                            .frame(width: 8, height: 8)
                            .padding(.top, 6)
                        Text("Ждём итог проверки")
                            .font(.subheadline)
                            .foregroundStyle(c.muted)
                        Spacer()
                        if anomaly.assignedTo != nil {
                            Button("Напомнить") {
                                let hm = Date.now.formatted(date: .omitted, time: .shortened)
                                let text = "Напомнили \(anomaly.assignedTo ?? "") · \(hm)"
                                remindNote = text
                                LocalTimelineStore.append(anomalyId: anomalyId, text: text)
                                status = "Сотруднику напомнили"
                            }
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(c.accent)
                        }
                    }
                    .padding(.vertical, 4)
                    if let remindNote {
                        HStack(alignment: .top, spacing: 10) {
                            Circle()
                                .fill(c.accent)
                                .frame(width: 8, height: 8)
                                .padding(.top, 6)
                            Text(remindNote)
                                .font(.subheadline)
                                .foregroundStyle(c.ink)
                        }
                        .padding(.vertical, 4)
                    }
                }
            }

            if closed {
                SectionLabel(text: "Итог")
                SurfaceCard {
                    Text(anomaly.outcomeDetail ?? "Разбор закрыт")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(c.ink)
                    if !anomaly.actionsTaken.isEmpty {
                        Text(anomaly.actionsTaken.joined(separator: " · "))
                            .font(.caption)
                            .foregroundStyle(c.muted)
                            .padding(.top, 4)
                    }
                    Text(anomaly.vehicleName)
                        .font(.caption)
                        .foregroundStyle(c.faint)
                        .padding(.top, 6)
                }
            } else {
                SectionLabel(text: "Итог разбора")
                SurfaceCard {
                    Text("Чем закончилось?")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(c.ink)
                    ForEach(Self.outcomeOptions, id: \.self) { opt in
                        Button {
                            outcome = opt
                            if opt == "Ложная тревога" { actions = [] }
                        } label: {
                            HStack {
                                Image(systemName: outcome == opt ? "largecircle.fill.circle" : "circle")
                                    .foregroundStyle(c.accent)
                                Text(opt).foregroundStyle(c.ink)
                                Spacer()
                            }
                        }
                        .padding(.vertical, 4)
                    }
                }

                if let outcome, outcome != "Ложная тревога" {
                    SurfaceCard {
                        Text("Что сделали? можно несколько")
                            .font(.caption)
                            .foregroundStyle(c.muted)
                        ForEach(Self.actionOptions, id: \.self) { act in
                            Button {
                                if actions.contains(act) { actions.remove(act) } else { actions.insert(act) }
                            } label: {
                                HStack {
                                    Image(systemName: actions.contains(act) ? "checkmark.square.fill" : "square")
                                        .foregroundStyle(c.accent)
                                    Text(act).foregroundStyle(c.ink)
                                    Spacer()
                                }
                            }
                            .padding(.vertical, 4)
                        }
                    }
                }

                PrimaryButton(title: busy ? "Сохраняю…" : "Закрыть разбор", enabled: outcome != nil && !busy) {
                    Task { await close() }
                }
            }

            if let status {
                Text(status).font(.caption).foregroundStyle(c.muted)
            }
        }
        .padding(16)
        .petrovichTabScrollInset()
    }

    private func timeline(_ a: Anomaly) -> [String] {
        var steps: [String] = []
        steps.append("Обнаружено · \(a.eventDate.formatted(date: .abbreviated, time: .shortened))")
        steps.append(contentsOf: LocalTimelineStore.steps(for: a.id))
        if let who = a.assignedTo, !who.isEmpty {
            steps.append("В работе · \(who)")
        } else if a.resolution == .inProgress {
            steps.append("Взято в работу")
        }
        if let remindNote { steps.append(remindNote) }
        if closed {
            let detail = a.outcomeDetail ?? (a.resolution == .falseAlarm ? "Ложная тревога" : "Закрыто")
            steps.append("Итог · \(detail)")
        }
        return steps
    }

    private func close() async {
        guard let outcome else { return }
        busy = true
        defer { busy = false }
        let resolution: AnomalyResolution = outcome == "Ложная тревога" ? .falseAlarm : .confirmed
        do {
            try await fleet.closeAnomalyWithOutcome(
                id: anomalyId,
                resolution: resolution,
                outcomeDetail: outcome,
                actionsTaken: Array(actions).sorted()
            )
            status = "Разбор закрыт"
        } catch {
            status = error.localizedDescription
        }
    }
}
