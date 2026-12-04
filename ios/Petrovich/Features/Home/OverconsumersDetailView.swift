import SwiftUI

struct OverconsumersDetailView: View {
    @EnvironmentObject private var fleet: FleetRepository
    @Environment(\.petrovichColors) private var c
    let report: OverconsumersReport
    let periodLabel: String

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                SurfaceCard {
                    Text("Кто перерасходует")
                        .font(.headline)
                        .foregroundStyle(c.ink)
                    Text(periodLabel)
                        .font(.caption)
                        .foregroundStyle(c.muted)
                    if let median = report.medianRate {
                        Text(String(format: "Медиана парка: %.1f л/100 км", median))
                            .font(.subheadline)
                            .foregroundStyle(c.muted)
                            .padding(.top, 4)
                    }
                    Text("\(report.rows.count)")
                        .font(.system(size: 40, weight: .bold, design: .rounded))
                        .foregroundStyle(c.ink)
                    Text(report.rows.isEmpty ? "Нет машин выше медианы на ≥15 %" : "выше медианы на ≥15 %")
                        .font(.caption)
                        .foregroundStyle(c.muted)
                }

                if !report.rows.isEmpty {
                    SectionLabel(text: "По машинам")
                    SurfaceCard {
                        ForEach(Array(report.rows.enumerated()), id: \.element.id) { i, row in
                            NavigationLink {
                                if let vehicle = fleet.vehicles.first(where: { $0.id == row.id }) {
                                    VehicleDetailView(vehicle: vehicle)
                                } else {
                                    VehicleDetailView(vehicle: Vehicle(id: row.id, name: row.name))
                                }
                            } label: {
                                HStack {
                                    Text("\(i + 1).")
                                        .font(.caption.weight(.bold))
                                        .foregroundStyle(c.faint)
                                        .frame(width: 24, alignment: .leading)
                                    Text(row.name)
                                        .font(.subheadline)
                                        .foregroundStyle(c.ink)
                                        .lineLimit(1)
                                    Spacer()
                                    VStack(alignment: .trailing, spacing: 2) {
                                        Text(String(format: "+%.0f %%", row.excessPercent))
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundStyle(c.high)
                                        Text(String(format: "%.1f л/100 км", row.ratePer100Km))
                                            .font(.caption2)
                                            .foregroundStyle(c.muted)
                                    }
                                    Image(systemName: "chevron.right")
                                        .font(.caption2)
                                        .foregroundStyle(c.faint)
                                }
                            }
                            .buttonStyle(.plain)
                            .padding(.vertical, 4)
                            if i < report.rows.count - 1 { Divider() }
                        }
                    }
                }

                NavigationLink {
                    ChatView(seed: "Кто перерасходует топливо за \(periodLabel.lowercased())?")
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
        .navigationTitle("Перерасход")
        .navigationBarTitleDisplayMode(.inline)
    }
}
