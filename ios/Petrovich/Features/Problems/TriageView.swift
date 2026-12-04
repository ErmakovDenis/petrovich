import SwiftUI

/// «Разбор по порядку»: новые проблемы одна за другой — как Android TriageScreen.
struct TriageView: View {
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var fleet: FleetRepository
    @Environment(\.petrovichColors) private var c
    @Environment(\.dismiss) private var dismiss

    @State private var skipped: Set<String> = []
    @State private var index = 0
    @State private var busy = false
    @State private var status: String?
    @State private var showFalseAlarm = false
    @State private var falseAlarmReason = ""

    private var queue: [Anomaly] {
        fleet.anomalies
            .filter { !settings.mutedKinds.contains($0.kind) }
            .filter(\.isNew)
            .filter { !skipped.contains($0.id) }
            .sorted(by: AnomalyOrder.compare)
    }

    private var current: Anomaly? {
        guard !queue.isEmpty else { return nil }
        return queue[min(index, queue.count - 1)]
    }

    var body: some View {
        VStack(spacing: 0) {
            if let a = current {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("\(min(index + 1, queue.count)) из \(queue.count)")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(c.muted)

                        SurfaceCard {
                            Text(a.severity.label)
                                .font(.caption.weight(.bold))
                                .foregroundStyle(a.severity.color(in: c))
                            Text(a.headline)
                                .font(.title3.bold())
                                .foregroundStyle(c.ink)
                            Text("\(a.vehicleShortName) · \(a.whenLabel)")
                                .font(.subheadline)
                                .foregroundStyle(c.muted)
                            if !a.description.isEmpty {
                                Text(a.description)
                                    .font(.body)
                                    .foregroundStyle(c.ink)
                                    .padding(.top, 4)
                            }
                        }

                        SurfaceCard {
                            Text("Что проверить")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(c.ink)
                            ForEach(Array(a.advicePoints.enumerated()), id: \.offset) { i, point in
                                Text("\(i + 1). \(point)")
                                    .font(.subheadline)
                                    .foregroundStyle(c.ink)
                            }
                        }

                        NavigationLink {
                            ChatView(
                                seed: "Разбери событие: \(a.title) на \(a.vehicleName)",
                                anomalyId: a.isStandId ? a.id : nil
                            )
                        } label: {
                            Text("Спросить Петровича")
                                .font(.subheadline.weight(.semibold))
                                .frame(maxWidth: .infinity)
                                .frame(height: 44)
                                .foregroundStyle(c.accent)
                                .background(c.accentSoft)
                                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        }
                        .buttonStyle(.plain)

                        if let status {
                            Text(status).font(.caption).foregroundStyle(c.muted)
                        }
                    }
                    .padding(16)
            .petrovichTabScrollInset()
                }

                VStack(spacing: 10) {
                    PrimaryButton(title: "Подтвердить", enabled: !busy) {
                        Task { await confirm(a) }
                    }
                    SoftButton(title: "Ложная тревога", enabled: !busy) {
                        showFalseAlarm = true
                    }
                    SoftButton(title: "Пропустить", enabled: !busy) {
                        skip(a)
                    }
                }
                .padding(16)
                .background(c.bg)
            } else {
                ContentUnavailableView(
                    "Готово",
                    systemImage: "checkmark.circle",
                    description: Text("Новых проблем для разбора нет")
                )
                SoftButton(title: "Закрыть") { dismiss() }
                    .padding()
            }
        }
        .background(c.bg.ignoresSafeArea())
        .navigationTitle("Разбор по порядку")
        .navigationBarTitleDisplayMode(.inline)
        .task { await fleet.loadAnomalies() }
        .sheet(isPresented: $showFalseAlarm) {
            FalseAlarmSheet { reason in
                falseAlarmReason = reason
                if let a = current {
                    Task { await falseAlarm(a) }
                }
            }
        }
    }

    private func confirm(_ a: Anomaly) async {
        busy = true
        defer { busy = false }
        do {
            try await fleet.resolveAnomaly(id: a.id, resolution: .confirmed)
            advance()
        } catch {
            status = error.localizedDescription
        }
    }

    private func falseAlarm(_ a: Anomaly) async {
        busy = true
        defer { busy = false }
        do {
            try await fleet.resolveAnomaly(
                id: a.id,
                resolution: .falseAlarm,
                reason: falseAlarmReason.isEmpty ? "Ложная тревога" : falseAlarmReason
            )
            showFalseAlarm = false
            advance()
        } catch {
            status = error.localizedDescription
        }
    }

    private func skip(_ a: Anomaly) {
        skipped.insert(a.id)
        status = nil
        // После skip текущая уходит из queue — индекс оставляем на следующей.
        if index >= max(queue.count, 1) {
            index = max(0, queue.count - 1)
        }
    }

    private func advance() {
        status = nil
        // resolve убирает из isNew — queue пересчитается; держим индекс в границах.
        index = min(index, max(0, queue.count - 1))
    }
}
