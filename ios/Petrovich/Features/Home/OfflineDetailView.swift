import SwiftUI

struct OfflineDetailView: View {
    @EnvironmentObject private var fleet: FleetRepository
    @Environment(\.petrovichColors) private var c
    let summary: OfflineSummary

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                SurfaceCard {
                    Text("Кто молчит")
                        .font(.headline)
                        .foregroundStyle(c.ink)
                    Text("сейчас")
                        .font(.caption)
                        .foregroundStyle(c.muted)
                    Text("\(summary.count)")
                        .font(.system(size: 40, weight: .bold, design: .rounded))
                        .foregroundStyle(c.ink)
                    Text(summary.count == 0 ? "Все машины на связи" : "нет свежих данных")
                        .font(.caption)
                        .foregroundStyle(c.muted)
                }

                if !summary.silent.isEmpty {
                    SectionLabel(text: "Машины")
                    SurfaceCard {
                        ForEach(Array(summary.silent.enumerated()), id: \.element.id) { i, entry in
                            NavigationLink {
                                if let vehicle = fleet.vehicles.first(where: { $0.id == entry.id }) {
                                    VehicleDetailView(vehicle: vehicle)
                                } else {
                                    VehicleDetailView(vehicle: Vehicle(id: entry.id, name: entry.name))
                                }
                            } label: {
                                HStack {
                                    Text("\(i + 1).")
                                        .font(.caption.weight(.bold))
                                        .foregroundStyle(c.faint)
                                        .frame(width: 24, alignment: .leading)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(entry.name)
                                            .font(.subheadline)
                                            .foregroundStyle(c.ink)
                                            .lineLimit(1)
                                        Text(entry.status)
                                            .font(.caption)
                                            .foregroundStyle(c.muted)
                                    }
                                    Spacer()
                                    Image(systemName: "chevron.right")
                                        .font(.caption)
                                        .foregroundStyle(c.faint)
                                }
                            }
                            .buttonStyle(.plain)
                            .padding(.vertical, 4)
                            if i < summary.silent.count - 1 { Divider() }
                        }
                    }
                }

                NavigationLink {
                    ChatView(seed: "Какие машины сейчас без связи?")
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
        .navigationTitle("Без связи")
        .navigationBarTitleDisplayMode(.inline)
    }
}
