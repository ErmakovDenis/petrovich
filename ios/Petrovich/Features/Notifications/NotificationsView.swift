import SwiftUI

struct NotificationsView: View {
    @EnvironmentObject private var notifications: NotificationStore
    @EnvironmentObject private var fleet: FleetRepository
    @EnvironmentObject private var settings: AppSettings
    @Environment(\.petrovichColors) private var c
    @State private var showExample = false

    private var grouped: [(Date, [AppNotification])] {
        let cal = Calendar.current
        let map = Dictionary(grouping: notifications.items) { cal.startOfDay(for: $0.at) }
        return map.keys.sorted(by: >).map { ($0, map[$0]!.sorted { $0.at > $1.at }) }
    }

    var body: some View {
        Group {
            if notifications.items.isEmpty {
                VStack(spacing: 16) {
                    ContentUnavailableView(
                        "Пока тихо",
                        systemImage: "bell.slash",
                        description: Text("Здесь появятся события парка")
                    )
                    SoftButton(title: "Как выглядит срочное") { showExample = true }
                        .padding(.horizontal, 24)
                }
            } else {
                List {
                    Section {
                        Button { showExample = true } label: {
                            HStack(spacing: 12) {
                                Image(systemName: "bell.badge")
                                    .foregroundStyle(c.high)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("Как выглядит срочное")
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(c.ink)
                                    Text("Пример уведомления на экране блокировки")
                                        .font(.caption)
                                        .foregroundStyle(c.muted)
                                }
                                Spacer()
                                Image(systemName: "chevron.right").foregroundStyle(c.muted)
                            }
                        }
                    }

                    ForEach(grouped, id: \.0) { day, rows in
                        Section(dayLabel(day)) {
                            ForEach(rows) { item in
                                row(item)
                            }
                        }
                        .listRowBackground(c.surface)
                    }
                }
                .scrollContentBackground(.hidden)
                .petrovichTabScrollInset()
            }
        }
        .background(c.bg.ignoresSafeArea())
        .navigationTitle("Уведомления")
        .toolbar {
            if notifications.unreadCount > 0 {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Прочитать все") { notifications.markAllRead() }
                }
            }
        }
        .task {
            await fleet.loadAnomalies()
            notifications.syncFromAnomalies(fleet.anomalies, settings: settings)
        }
        .sheet(isPresented: $showExample) {
            NotificationExampleSheet()
        }
    }

    private func dayLabel(_ day: Date) -> String {
        let cal = Calendar.current
        if cal.isDateInToday(day) { return "Сегодня" }
        if cal.isDateInYesterday(day) { return "Вчера" }
        return day.formatted(date: .abbreviated, time: .omitted)
    }

    @ViewBuilder
    private func row(_ item: AppNotification) -> some View {
        if let anomalyId = item.anomalyId,
           let anomaly = fleet.anomalies.first(where: { $0.id == anomalyId }) {
            NavigationLink {
                AnomalyDetailView(anomaly: anomaly)
            } label: {
                label(item, anomaly: anomaly)
            }
            .simultaneousGesture(TapGesture().onEnded {
                notifications.markRead(item.id)
            })
        } else {
            Button {
                notifications.markRead(item.id)
            } label: {
                label(item, anomaly: nil)
            }
        }
    }

    private func label(_ item: AppNotification, anomaly: Anomaly?) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon(for: anomaly))
                .foregroundStyle(color(for: anomaly))
                .frame(width: 22)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.title)
                    .font(.subheadline.weight(item.read ? .regular : .semibold))
                    .foregroundStyle(c.ink)
                Text(item.body)
                    .font(.caption)
                    .foregroundStyle(c.muted)
                Text(item.at, style: .time)
                    .font(.caption2)
                    .foregroundStyle(c.faint)
            }
            if !item.read {
                Circle()
                    .fill(c.accent)
                    .frame(width: 8, height: 8)
                    .padding(.top, 6)
            }
        }
        .padding(.vertical, 4)
    }

    private func color(for anomaly: Anomaly?) -> Color {
        switch anomaly?.severity {
        case .critical: return c.high
        case .warning: return c.med
        case .info: return c.low
        case nil: return c.accent
        }
    }

    private func icon(for anomaly: Anomaly?) -> String {
        switch anomaly?.severity {
        case .critical: return "exclamationmark.triangle.fill"
        case .warning: return "exclamationmark.circle.fill"
        default: return "bell.fill"
        }
    }
}
