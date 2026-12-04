import SwiftUI

/// «Машина на карте» — схематичная карта, не геосервис (как Android SchematicMap).
struct VehicleMapView: View {
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var fleet: FleetRepository
    @Environment(\.petrovichColors) private var c

    let vehicleId: String
    @State private var period: MapPeriod = .today

    private enum MapPeriod: String, CaseIterable, Identifiable {
        case today, yesterday
        var id: String { rawValue }
        var title: String { self == .today ? "Сегодня" : "Вчера" }
    }

    private var vehicle: Vehicle? {
        fleet.vehicles.first { $0.id == vehicleId }
    }

    private var route: DemoVehicleRoute? {
        guard settings.demoMode, let vehicle else { return nil }
        return DemoVehicleRoute.build(vehicle: vehicle, yesterday: period == .yesterday)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    ForEach(MapPeriod.allCases) { p in
                        PChip(title: p.title, selected: period == p) { period = p }
                    }
                }

                if settings.demoMode, let route {
                    SchematicMapCanvas(
                        base: route.base,
                        points: route.points,
                        anomalyLabel: route.anomalyLabel
                    )
                    .frame(maxWidth: .infinity)
                    .aspectRatio(1.15, contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))

                    RouteLegendView()

                    SectionLabel(text: "События")
                    SurfaceCard {
                        ForEach(Array(route.events.enumerated()), id: \.offset) { i, ev in
                            HStack(alignment: .top, spacing: 10) {
                                Circle()
                                    .fill(ev.kind == .anomaly ? c.high : c.accent)
                                    .frame(width: 8, height: 8)
                                    .padding(.top, 6)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(ev.text)
                                        .font(.subheadline)
                                        .foregroundStyle(c.ink)
                                    Text(ev.at.formatted(date: .omitted, time: .shortened))
                                        .font(.caption)
                                        .foregroundStyle(c.muted)
                                }
                            }
                            .padding(.vertical, 4)
                            if i < route.events.count - 1 { Divider() }
                        }
                    }
                } else {
                    SurfaceCard {
                        Text("Петрович пока не получает координаты от AutoGRAPH для этой машины.")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(c.ink)
                        Text("Трек и геозоны появятся, когда источник начнёт их передавать. В демо-режиме можно посмотреть схему маршрута.")
                            .font(.caption)
                            .foregroundStyle(c.muted)
                            .padding(.top, 4)
                    }
                    SchematicMapCanvas(base: nil, points: [], anomalyLabel: nil)
                        .frame(maxWidth: .infinity)
                        .aspectRatio(1.15, contentMode: .fit)
                        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                        .opacity(0.55)
                }
            }
            .padding(16)
            .petrovichTabScrollInset()
        }
        .background(c.bg.ignoresSafeArea())
        .navigationTitle(vehicle.map { "\($0.name) на карте" } ?? "Машина на карте")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            if fleet.vehicles.isEmpty { await fleet.loadVehicles() }
        }
    }
}

struct RoutePointNorm: Hashable {
    var x: CGFloat
    var y: CGFloat
    var at: Date
}

struct GeoZoneNorm: Hashable {
    var x: CGFloat
    var y: CGFloat
    var width: CGFloat
    var height: CGFloat
    var label: String
}

struct DemoRouteEvent: Hashable {
    enum Kind { case departure, drive, stop, anomaly }
    var at: Date
    var text: String
    var kind: Kind
}

struct DemoVehicleRoute {
    var base: GeoZoneNorm?
    var points: [RoutePointNorm]
    var events: [DemoRouteEvent]
    var anomalyLabel: String?

    static func build(vehicle: Vehicle, yesterday: Bool) -> DemoVehicleRoute {
        let cal = Calendar.current
        let day = cal.date(byAdding: .day, value: yesterday ? -1 : 0, to: Date()) ?? Date()
        let start = cal.date(bySettingHour: 7, minute: 30, second: 0, of: day) ?? day
        let mid = cal.date(bySettingHour: 11, minute: 0, second: 0, of: day) ?? day
        let end = cal.date(bySettingHour: 16, minute: 40, second: 0, of: day) ?? day
        let base = GeoZoneNorm(x: 0.12, y: 0.55, width: 0.28, height: 0.22, label: "База · \(vehicle.group ?? "колонна")")
        let points = [
            RoutePointNorm(x: 0.22, y: 0.66, at: start),
            RoutePointNorm(x: 0.35, y: 0.40, at: mid),
            RoutePointNorm(x: 0.72, y: 0.28, at: end),
        ]
        let events = [
            DemoRouteEvent(at: start, text: "Выезд с базы", kind: .departure),
            DemoRouteEvent(at: mid, text: "В пути · ~38 км", kind: .drive),
            DemoRouteEvent(at: end, text: "Стоянка · объект", kind: .stop),
        ]
        return DemoVehicleRoute(base: base, points: points, events: events, anomalyLabel: yesterday ? nil : "Слив?")
    }
}

struct SchematicMapCanvas: View {
    @Environment(\.petrovichColors) private var c
    let base: GeoZoneNorm?
    let points: [RoutePointNorm]
    var anomalyLabel: String?

    var body: some View {
        Canvas { ctx, size in
            let pad: CGFloat = 10
            let w = size.width - pad * 2
            let h = size.height - pad * 2
            func px(_ x: CGFloat) -> CGFloat { pad + x * w }
            func py(_ y: CGFloat) -> CGFloat { pad + y * h }

            ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(c.surface2))
            let step: CGFloat = 28
            var gx: CGFloat = 0
            while gx < size.width {
                var path = Path()
                path.move(to: CGPoint(x: gx, y: 0))
                path.addLine(to: CGPoint(x: gx, y: size.height))
                ctx.stroke(path, with: .color(c.line), lineWidth: 1)
                gx += step
            }
            var gy: CGFloat = 0
            while gy < size.height {
                var path = Path()
                path.move(to: CGPoint(x: 0, y: gy))
                path.addLine(to: CGPoint(x: size.width, y: gy))
                ctx.stroke(path, with: .color(c.line), lineWidth: 1)
                gy += step
            }

            if let base {
                let rect = CGRect(x: px(base.x), y: py(base.y), width: base.width * w, height: base.height * h)
                var box = Path(roundedRect: rect, cornerRadius: 8)
                ctx.stroke(
                    box,
                    with: .color(c.muted),
                    style: StrokeStyle(lineWidth: 1.6, dash: [10, 8])
                )
                ctx.draw(
                    Text(base.label).font(.caption2).foregroundStyle(c.muted),
                    at: CGPoint(x: rect.minX, y: rect.minY - 12),
                    anchor: .topLeading
                )
            }

            if points.count > 1 {
                var path = Path()
                for (i, p) in points.enumerated() {
                    let pt = CGPoint(x: px(p.x), y: py(p.y))
                    if i == 0 { path.move(to: pt) } else { path.addLine(to: pt) }
                }
                ctx.stroke(path, with: .color(c.accent), style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))
            }

            if let first = points.first {
                let center = CGPoint(x: px(first.x), y: py(first.y))
                ctx.fill(Path(ellipseIn: CGRect(x: center.x - 6, y: center.y - 6, width: 12, height: 12)), with: .color(c.ok))
            }
            if let last = points.last {
                let center = CGPoint(x: px(last.x), y: py(last.y))
                ctx.stroke(Path(ellipseIn: CGRect(x: center.x - 9, y: center.y - 9, width: 18, height: 18)), with: .color(c.ink), lineWidth: 2.5)
                ctx.fill(Path(ellipseIn: CGRect(x: center.x - 5, y: center.y - 5, width: 10, height: 10)), with: .color(c.ink))
            }

            if let anomalyLabel, let anchor = points.last ?? base.map({ RoutePointNorm(x: $0.x + $0.width / 2, y: $0.y + $0.height / 2, at: Date()) }) {
                let center = CGPoint(x: px(anchor.x), y: py(anchor.y))
                ctx.fill(Path(ellipseIn: CGRect(x: center.x - 6, y: center.y - 6, width: 12, height: 12)), with: .color(c.high))
                ctx.draw(
                    Text(anomalyLabel).font(.caption2.weight(.bold)).foregroundStyle(c.high),
                    at: CGPoint(x: center.x + 12, y: center.y),
                    anchor: .leading
                )
            }
        }
    }
}

struct RouteLegendView: View {
    @Environment(\.petrovichColors) private var c
    var body: some View {
        HStack(spacing: 14) {
            legendDot(c.ok, "выезд")
            legendDot(c.ink, "сейчас")
            Text("— маршрут")
                .font(.caption)
                .foregroundStyle(c.muted)
        }
    }

    private func legendDot(_ color: Color, _ title: String) -> some View {
        HStack(spacing: 4) {
            Circle().fill(color).frame(width: 8, height: 8)
            Text(title).font(.caption).foregroundStyle(c.muted)
        }
    }
}
