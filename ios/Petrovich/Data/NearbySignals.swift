import Foundation

/// Скорость и зажигание рядом с событием — как Android `NearbySignals`.
struct NearbySignals: Hashable {
    var movingKmh: Double?
    var ignitionOn: Bool?

    var checks: [String] {
        var rows: [String] = []
        if let kmh = movingKmh {
            rows.append(kmh < 1 ? "Скорость ≈ 0 — машина стояла" : String(format: "Скорость ≈ %.0f км/ч", kmh))
        }
        if let on = ignitionOn {
            rows.append(on ? "Зажигание было включено" : "Зажигание было выключено")
        }
        return rows
    }

    static func load(from telemetry: VehicleTelemetry, at: Date) -> NearbySignals {
        func valueNear(category: MetricCategory, names: [String]) -> Double? {
            guard let table = telemetry.tables[category], !table.timestamps.isEmpty else { return nil }
            var bestIdx = 0
            var bestDist = Double.greatestFiniteMagnitude
            for (i, ts) in table.timestamps.enumerated() {
                let d = abs(ts.timeIntervalSince(at))
                if d < bestDist { bestDist = d; bestIdx = i }
            }
            for name in names {
                if let col = table.columns.first(where: { $0.parameter.name == name }),
                   let v = col.values[safe: bestIdx] ?? nil {
                    return v
                }
            }
            for name in names {
                let lower = name.lowercased()
                if let col = table.columns.first(where: {
                    $0.parameter.name.lowercased().contains(lower)
                        || ($0.parameter.caption.lowercased().contains("скорост") && lower == "speed")
                        || ($0.parameter.caption.lowercased().contains("зажиган") && lower.contains("ignition"))
                }), let v = col.values[safe: bestIdx] ?? nil {
                    return v
                }
            }
            return nil
        }
        let speed = valueNear(category: .motion, names: ["Speed"])
        let ignition = valueNear(category: .power, names: ["DIgnition", "DIgnitionCAN"])
        return NearbySignals(
            movingKmh: speed,
            ignitionOn: ignition.map { $0 >= 0.5 }
        )
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? {
        guard indices.contains(index) else { return nil }
        return self[index]
    }
}
