import SwiftUI

struct AnomalyDetailView: View {
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var fleet: FleetRepository
    @Environment(\.petrovichColors) private var c
    @Environment(\.openURL) private var openURL

    let anomalyId: String
    @State private var busy = false
    @State private var status: String?
    @State private var showInProgress = false
    @State private var assignee = ""
    @State private var showFalseAlarm = false
    @State private var showContacts = false
    @State private var evidenceValues: [Double?] = []
    @State private var evidenceIndex: Int?
    @State private var evidenceCaption: String?
    @State private var nearbyChecks: [String] = []
    @State private var undoResolution: AnomalyResolution?
    @State private var undoReason: String?
    @State private var undoAssigned: String?
    @State private var showUndoBanner = false

    init(anomaly: Anomaly) {
        self.anomalyId = anomaly.id
    }

    private var anomaly: Anomaly? {
        fleet.anomalies.first { $0.id == anomalyId }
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
        .navigationTitle("Событие")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showInProgress) {
            inProgressSheet
        }
        .sheet(isPresented: $showFalseAlarm) {
            FalseAlarmSheet { reason in
                Task { await resolve(.falseAlarm, reason: reason) }
            }
        }
        .sheet(isPresented: $showContacts) {
            contactActionSheet
        }
        .task(id: anomalyId) {
            LocalTimelineStore.append(anomalyId: anomalyId, text: "Вы открыли событие")
            await loadEvidence()
        }
    }

    private func loadEvidence() async {
        guard let anomaly else { return }
        let vehicle = fleet.vehicles.first(where: { $0.id == anomaly.vehicleId })
            ?? Vehicle(id: anomaly.vehicleId, name: anomaly.vehicleName)
        let at = anomaly.eventDate
        do {
            let tel = try await fleet.loadTelemetry(
                vehicle: vehicle,
                from: at.addingTimeInterval(-3600),
                to: at.addingTimeInterval(3600)
            )
            nearbyChecks = NearbySignals.load(from: tel, at: at).checks
            var best: (caption: String, values: [Double?], index: Int?)?
            for (_, table) in tel.tables {
                for col in table.columns {
                    let matchName = anomaly.parameterName.map { col.parameter.name == $0 } ?? false
                    let matchCap = anomaly.parameterCaption.map { col.parameter.caption == $0 } ?? false
                    if matchName || matchCap || best == nil {
                        var nearest: Int?
                        var bestDist = Double.greatestFiniteMagnitude
                        for (i, ts) in table.timestamps.enumerated() {
                            let d = abs(ts.timeIntervalSince(at))
                            if d < bestDist { bestDist = d; nearest = i }
                        }
                        best = (col.parameter.caption + (col.parameter.unit.map { ", \($0)" } ?? ""), col.values, nearest)
                        if matchName || matchCap { break }
                    }
                }
            }
            if let best {
                evidenceCaption = best.caption
                evidenceValues = best.values
                evidenceIndex = best.index
            }
        } catch {
            evidenceValues = []
            nearbyChecks = []
        }
    }

    private var inProgressSheet: some View {
        NavigationStack {
            Form {
                if !settings.contacts.isEmpty {
                    Section("Из контактов") {
                        ForEach(settings.contacts) { contact in
                            Button(contact.label) {
                                assignee = contact.label
                                Task { await markInProgress() }
                            }
                        }
                    }
                }
                Section("Вручную") {
                    TextField("Кому передали (имя · роль)", text: $assignee)
                }
            }
            .navigationTitle("В работу")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Отмена") { showInProgress = false }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Передать") {
                        Task { await markInProgress() }
                    }
                    .disabled(assignee.trimmingCharacters(in: .whitespaces).isEmpty || busy)
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private var contactActionSheet: some View {
        NavigationStack {
            List {
                ForEach(settings.contacts) { contact in
                    Section(contact.label) {
                        if !contact.phone.isEmpty, let url = URL(string: "tel:\(contact.phone.filter { $0.isNumber || $0 == "+" })") {
                            Button("Позвонить \(contact.phone)") {
                                openURL(url)
                                assignee = contact.label
                                Task { await markInProgress() }
                            }
                        }
                        if !contact.email.isEmpty, let url = URL(string: "mailto:\(contact.email)") {
                            Button("Написать \(contact.email)") {
                                openURL(url)
                                assignee = contact.label
                                Task { await markInProgress() }
                            }
                        }
                        Button("Только отметить «в работе»") {
                            assignee = contact.label
                            Task { await markInProgress() }
                        }
                    }
                }
            }
            .navigationTitle("Связаться")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Закрыть") { showContacts = false }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    @ViewBuilder
    private func content(_ anomaly: Anomaly) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            SurfaceCard {
                Text(anomaly.severity == .critical ? "Срочно" : anomaly.severity == .warning ? "Внимание" : "К сведению")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(anomaly.severity.color(in: c))
                Text(anomaly.headline)
                    .font(.title3.bold())
                    .foregroundStyle(c.ink)
                NavigationLink {
                    chartsLink(anomaly)
                } label: {
                    HStack(spacing: 6) {
                        Text("\(anomaly.vehicleShortName) · \(anomaly.eventDate.formatted(date: .abbreviated, time: .shortened))")
                            .font(.subheadline)
                            .foregroundStyle(c.accent)
                        Image(systemName: "chart.xyaxis.line")
                            .font(.caption)
                            .foregroundStyle(c.accent)
                    }
                }
                .buttonStyle(.plain)
                if let resolution = anomaly.resolution {
                    Text(resolutionLabel(anomaly, resolution))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(c.muted)
                        .padding(.top, 4)
                }
            }

            SectionLabel(text: "Что случилось")
            SurfaceCard {
                Text(anomaly.description.isEmpty ? "Описание появится из стенда." : anomaly.description)
                    .foregroundStyle(c.ink)
            }

            if !evidenceValues.isEmpty {
                SectionLabel(text: "Доказательства")
                SurfaceCard {
                    if let evidenceCaption {
                        Text(evidenceCaption)
                            .font(.caption)
                            .foregroundStyle(c.muted)
                    }
                    EvidenceSparkline(values: evidenceValues, eventIndex: evidenceIndex)
                    Text("Окно ±1 ч вокруг события · тяните по графику")
                        .font(.caption2)
                        .foregroundStyle(c.faint)
                    NavigationLink {
                        chartsLink(anomaly)
                    } label: {
                        Text("Открыть графики машины")
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity)
                            .frame(height: 40)
                            .foregroundStyle(c.accent)
                            .background(c.accentSoft)
                            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .padding(.top, 4)
                }
            }

            if let prev = fleet.anomalies.previousOccurrence(of: anomaly) {
                RecallCard(prev: prev)
            }

            WhatToCheckBlock(anomaly: anomaly)

            SectionLabel(text: "Факты")
            SurfaceCard {
                fact(
                    "Тип",
                    anomaly.kind.isEmpty
                        ? "—"
                        : (EventKinds.title(for: anomaly.kind) ?? anomaly.title)
                )
                if let caption = anomaly.parameterCaption, !caption.isEmpty {
                    Divider()
                    fact("Параметр", caption)
                }
                Divider()
                fact("Серьёзность", anomaly.severity.label)
                if let value = anomaly.value {
                    Divider()
                    fact("Значение", String(format: "%.1f", value))
                }
                if let source = anomaly.source, !source.isEmpty {
                    Divider()
                    fact("Источник", source)
                }
                if let score = anomaly.score {
                    Divider()
                    fact("Оценка модели", String(format: "%.0f%%", score * 100))
                }
                if !nearbyChecks.isEmpty {
                    Divider()
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Проверено повторно")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(c.muted)
                        ForEach(nearbyChecks, id: \.self) { check in
                            HStack(spacing: 8) {
                                Image(systemName: "checkmark.circle")
                                    .foregroundStyle(c.ok)
                                Text(check)
                                    .font(.subheadline)
                                    .foregroundStyle(c.ink)
                            }
                        }
                    }
                    .padding(.vertical, 4)
                }
            }

            SectionLabel(text: "Решение")
            if anomaly.isNew && anomaly.isNodataKind {
                PrimaryButton(title: "Напомнить механику", enabled: !busy) {
                    Task { await remindMechanic(anomaly) }
                }
                vehicleLink(anomaly)
            } else if anomaly.isNew {
                NavigationLink {
                    ChatView(
                        seed: "Разбери событие: \(anomaly.title) на \(anomaly.vehicleName)",
                        anomalyId: anomaly.isStandId ? anomaly.id : nil
                    )
                } label: {
                    Text("Разобраться с Петровичем")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .frame(height: 52)
                        .foregroundStyle(c.onAccent)
                        .background(c.accent)
                        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                }
                .buttonStyle(.plain)
                HStack(spacing: 8) {
                    if anomaly.isUrgentDrain {
                        SoftButton(title: "Сообщить в СБ") {
                            Task { await reportSecurity(anomaly) }
                        }
                    }
                    SoftButton(title: "Ложная тревога") { showFalseAlarm = true }
                }
                SoftButton(title: "В работу") { showInProgress = true }
                if !settings.contacts.isEmpty {
                    SoftButton(title: "Позвонить / написать") { showContacts = true }
                }
                NavigationLink {
                    ActionView(anomalyId: anomaly.id)
                } label: {
                    Text("Разбор")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .frame(height: 44)
                        .foregroundStyle(c.ink)
                        .background(c.surface2)
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
                .buttonStyle(.plain)
                vehicleLink(anomaly)
            } else {
                SoftButton(title: "Вернуть в новые", enabled: !busy) {
                    Task { await reopenWithUndo() }
                }
                if anomaly.resolution == .inProgress {
                    NavigationLink {
                        ResolutionView(anomalyId: anomaly.id)
                    } label: {
                        Text("Ход разбора и итог")
                            .font(.headline)
                            .frame(maxWidth: .infinity)
                            .frame(height: 52)
                            .foregroundStyle(c.ink)
                            .background(c.surface2)
                            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    SoftButton(title: "Ложная тревога") { showFalseAlarm = true }
                    PrimaryButton(title: "Подтвердить и закрыть", enabled: !busy) {
                        Task { await resolve(.confirmed, reason: nil) }
                    }
                } else if anomaly.resolution == .confirmed || anomaly.resolution == .falseAlarm {
                    NavigationLink {
                        ResolutionView(anomalyId: anomaly.id)
                    } label: {
                        Text("Смотреть ход разбора")
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity)
                            .frame(height: 44)
                            .foregroundStyle(c.ink)
                            .background(c.surface2)
                            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
                vehicleLink(anomaly)
            }

            if showUndoBanner {
                HStack {
                    Text("Вернули в новые")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(c.ink)
                    Spacer()
                    Button("Отменить") {
                        Task { await undoReopen() }
                    }
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(c.accent)
                }
                .padding(12)
                .background(c.surface2)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            }

            if let status {
                Text(status).font(.caption).foregroundStyle(c.muted)
            }
        }
        .padding(16)
        .petrovichTabScrollInset()
    }

    private func fact(_ title: String, _ value: String) -> some View {
        HStack {
            Text(title).foregroundStyle(c.muted)
            Spacer()
            Text(value).font(.subheadline.weight(.semibold)).foregroundStyle(c.ink)
        }
        .padding(.vertical, 4)
    }

    private func chartsLink(_ anomaly: Anomaly) -> some View {
        let cat = anomaly.category.flatMap { MetricCategory(rawValue: $0.uppercased()) } ?? .fuel
        return TelemetryCategoryView(
            mode: .charts,
            initialVehicleId: anomaly.vehicleId,
            initialCategory: cat
        )
    }

    @ViewBuilder
    private func vehicleLink(_ anomaly: Anomaly) -> some View {
        let vehicle = fleet.vehicles.first(where: { $0.id == anomaly.vehicleId })
            ?? Vehicle(id: anomaly.vehicleId, name: anomaly.vehicleName)
        HStack(spacing: 8) {
            NavigationLink {
                VehicleDetailView(vehicle: vehicle)
            } label: {
                Text("Машина · \(anomaly.vehicleShortName)")
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .frame(height: 44)
                    .foregroundStyle(c.ink)
                    .background(c.surface2)
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
            .buttonStyle(.plain)
            NavigationLink {
                chartsLink(anomaly)
            } label: {
                Text("Графики")
                    .font(.subheadline.weight(.semibold))
                    .frame(width: 100)
                    .frame(height: 44)
                    .foregroundStyle(c.ink)
                    .background(c.surface2)
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
            .buttonStyle(.plain)
        }
    }

    private func mechanicContact() -> StaffContact? {
        settings.contacts.first { $0.role.localizedCaseInsensitiveContains("механ") }
            ?? settings.contacts.first { $0.role.localizedCaseInsensitiveContains("сервис") }
            ?? settings.contacts.first { !$0.phone.isEmpty }
    }

    private func securityContact() -> StaffContact? {
        settings.contacts.first { $0.role.localizedCaseInsensitiveContains("безопас") }
            ?? settings.contacts.first { !$0.phone.isEmpty }
            ?? settings.contacts.first
    }

    private func remindMechanic(_ anomaly: Anomaly) async {
        busy = true
        defer { busy = false }
        let contact = mechanicContact()
        if let contact {
            let digits = contact.phone.filter { $0.isNumber || $0 == "+" }
            if let url = URL(string: "tel:\(digits)"), !digits.isEmpty {
                openURL(url)
            }
            do {
                try await fleet.resolveAnomaly(
                    id: anomaly.id,
                    resolution: .inProgress,
                    reason: "Напоминание механику",
                    assignedTo: contact.label
                )
                LocalTimelineStore.append(anomalyId: anomaly.id, text: "Напоминание механику отправлено")
                status = "Механику напомнили"
            } catch {
                status = error.localizedDescription
            }
        } else {
            status = "Нет контакта механика — добавьте в Настройках"
        }
    }

    private func reportSecurity(_ anomaly: Anomaly) async {
        busy = true
        defer { busy = false }
        guard let contact = securityContact() else {
            status = "Нет контакта СБ — добавьте в Настройках"
            return
        }
        let digits = contact.phone.filter { $0.isNumber || $0 == "+" }
        if let url = URL(string: "tel:\(digits)"), !digits.isEmpty {
            openURL(url)
        }
        do {
            try await fleet.resolveAnomaly(
                id: anomaly.id,
                resolution: .inProgress,
                reason: "Сообщили в СБ: \(contact.label)",
                assignedTo: contact.label
            )
            LocalTimelineStore.append(anomalyId: anomaly.id, text: "Сообщили в СБ: \(contact.label)")
            status = "Сообщили в СБ"
        } catch {
            status = error.localizedDescription
        }
    }

    private func resolutionLabel(_ a: Anomaly, _ r: AnomalyResolution) -> String {
        switch r {
        case .inProgress: return a.assignedTo.map { "В работе · \($0)" } ?? "В работе"
        case .confirmed: return "Закрыто"
        case .falseAlarm: return a.falseAlarmReason.map { "Ложная тревога · \($0)" } ?? "Ложная тревога"
        }
    }

    private func resolve(_ resolution: AnomalyResolution, reason: String?) async {
        busy = true
        defer { busy = false }
        do {
            try await fleet.resolveAnomaly(id: anomalyId, resolution: resolution, reason: reason)
            status = "Сохранено"
            showFalseAlarm = false
            showInProgress = false
            showContacts = false
        } catch {
            status = error.localizedDescription
        }
    }

    private func markInProgress() async {
        let name = assignee.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        busy = true
        defer { busy = false }
        do {
            try await fleet.resolveAnomaly(
                id: anomalyId,
                resolution: .inProgress,
                reason: name,
                assignedTo: name
            )
            status = "Передано в работу"
            showInProgress = false
            showContacts = false
        } catch {
            status = error.localizedDescription
        }
    }

    private func reopenWithUndo() async {
        guard let anomaly else { return }
        busy = true
        defer { busy = false }
        undoResolution = anomaly.resolution
        undoReason = anomaly.falseAlarmReason
        undoAssigned = anomaly.assignedTo
        do {
            try await fleet.reopenAnomaly(id: anomalyId)
            status = nil
            showUndoBanner = true
            try? await Task.sleep(nanoseconds: 6_000_000_000)
            if showUndoBanner { showUndoBanner = false }
        } catch {
            status = error.localizedDescription
            showUndoBanner = false
        }
    }

    private func undoReopen() async {
        guard let previous = undoResolution else {
            showUndoBanner = false
            return
        }
        busy = true
        defer { busy = false }
        do {
            try await fleet.resolveAnomaly(
                id: anomalyId,
                resolution: previous,
                reason: undoReason,
                assignedTo: undoAssigned
            )
            showUndoBanner = false
            status = "Решение восстановлено"
        } catch {
            status = error.localizedDescription
        }
    }
}

/// «Петрович помнит»: такой же случай на этой машине уже был раньше.
private struct RecallCard: View {
    @Environment(\.petrovichColors) private var c
    let prev: Anomaly

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Text("П")
                .font(.subheadline.bold())
                .foregroundStyle(c.onAccent)
                .frame(width: 36, height: 36)
                .background(c.accent)
                .clipShape(Circle())
            Text("\(prev.eventDate.formatted(date: .long, time: .omitted)) у этой же машины уже было похожее. Это повтор.")
                .font(.subheadline)
                .foregroundStyle(c.ink)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(c.accentSoft)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}

/// Чеклист по типу события — как Android `WhatToCheckBlock`.
private struct WhatToCheckBlock: View {
    @Environment(\.petrovichColors) private var c
    let anomaly: Anomaly

    var body: some View {
        let points = anomaly.advicePoints
        SurfaceCard {
            Text("Что проверить")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(c.ink)
            ForEach(Array(points.enumerated()), id: \.offset) { index, point in
                Text("\(index + 1). \(point)")
                    .font(.subheadline)
                    .foregroundStyle(c.ink)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
