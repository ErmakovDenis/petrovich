import SwiftUI

/// «Разбор»: звонок / письмо / ложная тревога — как Android ActionScreen.
struct ActionView: View {
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var fleet: FleetRepository
    @Environment(\.petrovichColors) private var c
    @Environment(\.openURL) private var openURL

    let anomalyId: String
    @State private var status: String?
    @State private var busy = false
    @State private var showFalseAlarm = false
    @State private var falseAlarmReason = ""
    @State private var nearby: [(title: String, value: String)] = []
    @State private var showCallConfirm = false
    @State private var pendingCall: StaffContact?

    private var anomaly: Anomaly? {
        fleet.anomalies.first { $0.id == anomalyId }
    }

    private var securityContact: StaffContact? {
        settings.contacts.first { $0.role.localizedCaseInsensitiveContains("безопас") }
            ?? settings.contacts.first { $0.role.localizedCaseInsensitiveContains("сб") }
            ?? settings.contacts.first { !$0.phone.isEmpty }
            ?? settings.contacts.first
    }

    private var previous: Anomaly? {
        guard let anomaly else { return nil }
        return fleet.anomalies.previousOccurrence(of: anomaly)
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
        .sheet(isPresented: $showFalseAlarm) {
            FalseAlarmSheet { reason in
                falseAlarmReason = reason
                Task { await markFalseAlarm() }
            }
        }
        .confirmationDialog(
            "Позвонить \(pendingCall?.label ?? "")?",
            isPresented: $showCallConfirm,
            titleVisibility: .visible
        ) {
            Button("Позвонить") {
                if let contact = pendingCall, let anomaly {
                    Task { await placeCall(contact, anomaly: anomaly) }
                }
            }
            Button("Отмена", role: .cancel) { pendingCall = nil }
        } message: {
            if let phone = pendingCall?.phone, !phone.isEmpty {
                Text(phone)
            } else {
                Text("Номер не указан — добавьте в настройках")
            }
        }
        .task { await loadNearby() }
    }

    @ViewBuilder
    private func content(_ anomaly: Anomaly) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            SurfaceCard {
                Text(anomaly.title)
                    .font(.headline)
                    .foregroundStyle(c.ink)
                Text(anomaly.description.isEmpty ? "Петрович собрал факты по событию." : anomaly.description)
                    .font(.subheadline)
                    .foregroundStyle(c.muted)
                Text(anomaly.eventDate.formatted(date: .abbreviated, time: .shortened))
                    .font(.caption)
                    .foregroundStyle(c.faint)
            }

            if let prev = previous {
                HStack(alignment: .top, spacing: 12) {
                    Text("П")
                        .font(.caption.bold())
                        .foregroundStyle(c.onAccent)
                        .frame(width: 32, height: 32)
                        .background(c.accent)
                        .clipShape(Circle())
                    Text("Помню: \(prev.whenLabel) уже было похожее на этой машине. Что делаем?")
                        .font(.subheadline)
                        .foregroundStyle(c.ink)
                }
                .padding(14)
                .background(c.accentSoft)
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            }

            if !nearby.isEmpty {
                SectionLabel(text: "Факты рядом по времени")
                SurfaceCard {
                    ForEach(Array(nearby.enumerated()), id: \.offset) { i, row in
                        HStack {
                            Text(row.title).foregroundStyle(c.muted)
                            Spacer()
                            Text(row.value).font(.subheadline.weight(.semibold)).foregroundStyle(c.ink)
                        }
                        .padding(.vertical, 4)
                        if i < nearby.count - 1 { Divider() }
                    }
                }
            }

            SectionLabel(text: "Что сделать")
            actionRow(
                icon: "phone",
                title: "Позвонить",
                subtitle: securityContact.map { $0.label } ?? "Добавьте контакт в настройках"
            ) {
                pendingCall = securityContact
                showCallConfirm = true
            }
            NavigationLink {
                MailView(anomalyId: anomaly.id)
            } label: {
                actionLabel(icon: "envelope", title: "Написать письмо", subtitle: "Черновик и PDF по событию")
            }
            .buttonStyle(.plain)

            SoftButton(title: "Ложная тревога") { showFalseAlarm = true }

            NavigationLink {
                ResolutionView(anomalyId: anomaly.id)
            } label: {
                Text("Ход разбора и итог")
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .frame(height: 44)
                    .foregroundStyle(c.ink)
                    .background(c.surface2)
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

    private func actionRow(icon: String, title: String, subtitle: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            actionLabel(icon: icon, title: title, subtitle: subtitle)
        }
        .buttonStyle(.plain)
    }

    private func actionLabel(icon: String, title: String, subtitle: String) -> some View {
        SurfaceCard {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .foregroundStyle(c.accent)
                    .frame(width: 28)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(c.ink)
                    Text(subtitle).font(.caption).foregroundStyle(c.muted)
                }
                Spacer()
                Image(systemName: "chevron.right").foregroundStyle(c.muted)
            }
        }
    }

    private func placeCall(_ contact: StaffContact, anomaly: Anomaly) async {
        let digits = contact.phone.filter { $0.isNumber || $0 == "+" }
        if let url = URL(string: "tel:\(digits)"), !digits.isEmpty {
            openURL(url)
        } else {
            status = "У контакта нет телефона"
            return
        }
        do {
            try await fleet.resolveAnomaly(
                id: anomaly.id,
                resolution: .inProgress,
                reason: contact.label,
                assignedTo: contact.label
            )
            status = "Звонок · передано в работу"
        } catch {
            status = error.localizedDescription
        }
    }

    private func markFalseAlarm() async {
        busy = true
        defer { busy = false }
        do {
            try await fleet.resolveAnomaly(
                id: anomalyId,
                resolution: .falseAlarm,
                reason: falseAlarmReason.isEmpty ? "Ложная тревога" : falseAlarmReason
            )
            showFalseAlarm = false
            status = "Закрыто как ложная тревога"
        } catch {
            status = error.localizedDescription
        }
    }

    private func loadNearby() async {
        guard let anomaly else { return }
        let vehicle = fleet.vehicles.first(where: { $0.id == anomaly.vehicleId })
            ?? Vehicle(id: anomaly.vehicleId, name: anomaly.vehicleName)
        let at = anomaly.eventDate
        let from = at.addingTimeInterval(-30 * 60)
        let to = at.addingTimeInterval(30 * 60)
        do {
            let tel = try await fleet.loadTelemetry(vehicle: vehicle, from: from, to: to)
            var rows: [(String, String)] = []
            // Предпочитаем зажигание / скорость / датчики — как Android NearbySignals facts.
            let preferred = ["DIgnition", "DIgnitionCAN", "Ignition", "IgnitionCAN", "Speed", "TankMainFuelLevel", "Voltage"]
            for name in preferred {
                for (_, table) in tel.tables {
                    if let col = table.columns.first(where: { $0.parameter.name == name }),
                       let v = nearest(col.values, times: table.timestamps, at: at) {
                        let unit = col.parameter.unit.map { " \($0)" } ?? ""
                        rows.append((col.parameter.caption, String(format: "%.1f%@", v, unit)))
                    }
                }
            }
            if rows.isEmpty {
                for (_, table) in tel.tables {
                    for col in table.columns.prefix(4) {
                        if let v = nearest(col.values, times: table.timestamps, at: at) {
                            let unit = col.parameter.unit.map { " \($0)" } ?? ""
                            rows.append((col.parameter.caption, String(format: "%.1f%@", v, unit)))
                        }
                    }
                }
            }
            nearby = Array(rows.prefix(6))
        } catch {
            nearby = []
        }
    }

    private func nearest(_ values: [Double?], times: [Date], at: Date) -> Double? {
        guard !times.isEmpty else { return nil }
        var best = 0
        var bestDist = abs(times[0].timeIntervalSince(at))
        for i in times.indices {
            let d = abs(times[i].timeIntervalSince(at))
            if d < bestDist {
                bestDist = d
                best = i
            }
        }
        return values.indices.contains(best) ? values[best] : nil
    }
}
