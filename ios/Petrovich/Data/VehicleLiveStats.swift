import Foundation

/// 4 показателя доклада — как Android `ReportStats` (только при наличии датчика).
struct ReportStats: Hashable {
    var fuelLiters: Double?
    var mileageKm: Double?
    var idleHours: Double?
    var refuels: Int?
    var vehicleTotal: Int
}

/// Честный снимок машины из телеметрии — как Android `VehicleStats` / `classifyActivity`.
struct VehicleLiveStats: Hashable {
    var activity: VehicleActivity
    var lastContact: Date?
    var fuelLevel: Double?
    var fuelUnit: String?
    var fuelUsedL: Double?
    var mileageKm: Double?
    var refuels: Int?
    var idleHours: Double?
    var fuelSensorOk: Bool?
}

enum VehicleLiveStatsMath {
    private static let freshness: TimeInterval = 45 * 60
    private static let movingSpeedKmh = 3.0
    /// Как Android `AutoGraphParameters.FUEL_LEVEL_NAMES`.
    private static let fuelLevelNames: Set<String> = [
        "TankMainFuelLevel", "FL1", "FLTankMain",
    ]

    static func hasFuelLevelSensor(_ t: VehicleTelemetry) -> Bool {
        t.tables[.fuel]?.columns.contains {
            fuelLevelNames.contains($0.parameter.name)
                || $0.parameter.name.localizedCaseInsensitiveContains("Level")
        } == true
    }

    static func hasSpeedSensor(_ t: VehicleTelemetry) -> Bool {
        t.tables[.motion]?.columns.contains { $0.parameter.name == "Speed" } == true
    }

    static func hasIgnitionSensor(_ t: VehicleTelemetry) -> Bool {
        t.tables[.power]?.columns.contains {
            $0.parameter.name == "Ignition" || $0.parameter.name == "IgnitionCAN"
        } == true
    }

    /// Агрегат по парку за период — как Android `loadReportStats`.
    static func reportStats(from telemetries: [VehicleTelemetry], vehicleTotal: Int) -> ReportStats {
        var fuel = 0.0, fuelSeen = false
        var mileage = 0.0, mileageSeen = false
        var idle = 0.0, idleSeen = false
        var refuels = 0, refuelsSeen = false
        for t in telemetries {
            let s = compute(t)
            if hasFuelLevelSensor(t) {
                fuel += s.fuelUsedL ?? 0
                fuelSeen = true
                refuels += s.refuels ?? 0
                refuelsSeen = true
            }
            if hasSpeedSensor(t) {
                mileage += s.mileageKm ?? 0
                mileageSeen = true
                if hasIgnitionSensor(t) {
                    idle += s.idleHours ?? 0
                    idleSeen = true
                }
            }
        }
        return ReportStats(
            fuelLiters: fuelSeen ? fuel : nil,
            mileageKm: mileageSeen ? mileage : nil,
            idleHours: idleSeen ? idle : nil,
            refuels: refuelsSeen ? refuels : nil,
            vehicleTotal: vehicleTotal
        )
    }

    static func classifyActivity(_ t: VehicleTelemetry, now: Date = Date()) -> VehicleActivity {
        let columns = t.tables.values.flatMap(\.columns)
        guard let timestamps = t.tables.values.first?.timestamps else { return .offline }
        let lastIdx = timestamps.indices.last { i in
            columns.contains { $0.values.indices.contains(i) && $0.values[i] != nil }
        }
        guard let lastIdx else { return .offline }
        if now.timeIntervalSince(timestamps[lastIdx]) > freshness { return .offline }
        let speedCol = columns.first { $0.parameter.name == "Speed" }
        let speed = speedCol.flatMap { $0.values.indices.contains(lastIdx) ? $0.values[lastIdx] : nil } ?? 0
        return speed >= movingSpeedKmh ? .onLine : .standing
    }

    static func compute(_ t: VehicleTelemetry, now: Date = Date()) -> VehicleLiveStats {
        let activity = classifyActivity(t, now: now)
        var lastContact: Date?
        for table in t.tables.values {
            for i in table.timestamps.indices {
                guard table.columns.contains(where: { $0.values.indices.contains(i) && $0.values[i] != nil }) else { continue }
                let ts = table.timestamps[i]
                if lastContact == nil || ts > lastContact! { lastContact = ts }
            }
        }

        let fuelTable = t.tables[.fuel]
        let fuelColumn = fuelTable?.columns.first { $0.parameter.name.localizedCaseInsensitiveContains("Level") }
            ?? fuelTable?.columns.first
        let fuelLevel = fuelColumn?.values.last { $0 != nil } ?? nil
        let fuelSensorOk: Bool? = {
            guard let cols = fuelTable?.columns, !cols.isEmpty else { return nil }
            return fuelColumn?.values.contains(where: { $0 != nil }) ?? false
        }()

        let hasSignal = lastContact != nil
        let fuelUsedRaw = sumFuelDrop(fuelColumn)
        let mileageRaw = integrateSpeed(t)
        let idleRaw = integrateIdle(t)
        let refuelsRaw = countRefuels(fuelColumn)

        let fuelUsedL: Double? = {
            if fuelUsedRaw > 0.01 { return fuelUsedRaw }
            if hasSignal && t.tables[.fuel] != nil { return 0 }
            return nil
        }()
        let mileageKm: Double? = {
            if mileageRaw > 0.01 { return mileageRaw }
            if hasSignal && t.tables[.motion] != nil { return 0 }
            return nil
        }()
        let idleHours: Double? = {
            if idleRaw > 0.005 { return idleRaw }
            if hasSignal && t.tables[.power] != nil { return 0 }
            return nil
        }()
        let refuels: Int? = {
            if refuelsRaw > 0 { return refuelsRaw }
            if hasSignal && t.tables[.fuel] != nil { return 0 }
            return nil
        }()

        return VehicleLiveStats(
            activity: activity,
            lastContact: lastContact,
            fuelLevel: fuelLevel,
            fuelUnit: fuelColumn?.parameter.unit,
            fuelUsedL: fuelUsedL,
            mileageKm: mileageKm,
            refuels: refuels,
            idleHours: idleHours,
            fuelSensorOk: fuelSensorOk
        )
    }

    /// Сумма падений уровня топлива между соседними точками.
    private static func sumFuelDrop(_ col: ParameterColumn?) -> Double {
        guard let values = col?.values else { return 0 }
        var sum = 0.0
        var prev: Double?
        for v in values {
            guard let cur = v else { continue }
            if let p = prev, p > cur {
                let drop = p - cur
                if drop <= 200 { sum += drop } // отсекаем скачки датчика
            }
            prev = cur
        }
        return sum
    }

    private static func countRefuels(_ col: ParameterColumn?) -> Int {
        guard let values = col?.values else { return 0 }
        var count = 0
        var prev: Double?
        for v in values {
            guard let cur = v else { continue }
            if let p = prev, cur - p >= 15 { count += 1 }
            prev = cur
        }
        return count
    }

    private static func integrateSpeed(_ t: VehicleTelemetry) -> Double {
        guard let motion = t.tables[.motion],
              let speedCol = motion.columns.first(where: { $0.parameter.name == "Speed" })
                ?? motion.columns.first
        else { return 0 }
        let ts = motion.timestamps
        var km = 0.0
        for i in 1..<ts.count {
            guard let s0 = speedCol.values.indices.contains(i - 1) ? speedCol.values[i - 1] : nil,
                  let s1 = speedCol.values.indices.contains(i) ? speedCol.values[i] : nil
            else { continue }
            let hours = ts[i].timeIntervalSince(ts[i - 1]) / 3600
            guard hours > 0, hours < 2 else { continue }
            km += (s0 + s1) / 2 * hours
        }
        return km
    }

    private static func integrateIdle(_ t: VehicleTelemetry) -> Double {
        guard let motion = t.tables[.motion],
              let speedCol = motion.columns.first(where: { $0.parameter.name == "Speed" })
                ?? motion.columns.first
        else { return 0 }
        let power = t.tables[.power]
        let ign = power?.columns.first {
            $0.parameter.name == "Ignition" || $0.parameter.name == "IgnitionCAN"
        }
        let ts = motion.timestamps
        var hours = 0.0
        for i in 1..<ts.count {
            let dt = ts[i].timeIntervalSince(ts[i - 1]) / 3600
            guard dt > 0, dt < 2 else { continue }
            let speed = (speedCol.values.indices.contains(i) ? speedCol.values[i] : nil) ?? 0
            let ignitionOn: Bool = {
                guard let ign, ign.values.indices.contains(i) else { return true }
                return (ign.values[i] ?? 0) > 0.5
            }()
            if ignitionOn && speed < movingSpeedKmh { hours += dt }
        }
        return hours
    }
}
