import SwiftUI

struct AlarmsDetailView: View {
    @EnvironmentObject private var fleet: FleetRepository
    @EnvironmentObject private var settings: AppSettings
    @Environment(\.petrovichColors) private var c

    private var decided: [Anomaly] {
        fleet.anomalies
            .filter { !settings.mutedKinds.contains($0.kind) }
            .filter { $0.resolution == .confirmed || $0.resolution == .falseAlarm }
            .sorted { $0.eventDate > $1.eventDate }
    }

    private var confirmed: [Anomaly] {
        decided.filter { $0.resolution == .confirmed }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                SurfaceCard {
                    Text("Тревоги подтвердились")
                        .font(.headline)
                        .foregroundStyle(c.ink)
                    Text("сейчас")
                        .font(.caption)
                        .foregroundStyle(c.muted)
                    if decided.isEmpty {
                        Text("—")
                            .font(.system(size: 40, weight: .bold, design: .rounded))
                            .foregroundStyle(c.ink)
                        Text("Пока нет закрытых тревог")
                            .font(.caption)
                            .foregroundStyle(c.muted)
                    } else {
                        Text("\(confirmed.count) из \(decided.count)")
                            .font(.system(size: 40, weight: .bold, design: .rounded))
                            .foregroundStyle(c.ink)
                        Text("подтверждённых тревог")
                            .font(.caption)
                            .foregroundStyle(c.muted)
                        GeometryReader { geo in
                            ZStack(alignment: .leading) {
                                Capsule().fill(c.surface2)
                                Capsule()
                                    .fill(c.ok)
                                    .frame(width: max(8, geo.size.width * CGFloat(confirmed.count) / CGFloat(max(1, decided.count))))
                            }
                        }
                        .frame(height: 8)
                    }
                }

                if !decided.isEmpty {
                    SectionLabel(text: "Закрытые")
                    ForEach(decided.prefix(30)) { a in
                        NavigationLink {
                            AnomalyDetailView(anomaly: a)
                        } label: {
                            SurfaceCard {
                                HStack(alignment: .top) {
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(a.headline)
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundStyle(c.ink)
                                        Text("\(a.vehicleShortName) · \(a.whenLabel)")
                                            .font(.caption)
                                            .foregroundStyle(c.muted)
                                    }
                                    Spacer()
                                    Text(a.resolution == .confirmed ? "да" : "ложная")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(a.resolution == .confirmed ? c.ok : c.muted)
                                }
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }

                NavigationLink {
                    ChatView(seed: "Сколько тревог подтвердились и какие были ложными?")
                } label: {
                    Text("Спросить Петровича")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .frame(height: 52)
                        .foregroundStyle(c.onAccent)
                        .background(c.accent)
                        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                }
                .buttonStyle(.plain)
            }
            .padding(16)
            .petrovichTabScrollInset()
        }
        .background(c.bg.ignoresSafeArea())
        .navigationTitle("Тревоги")
        .navigationBarTitleDisplayMode(.inline)
    }
}
