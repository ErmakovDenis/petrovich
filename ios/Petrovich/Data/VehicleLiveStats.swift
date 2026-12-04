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

/// Суммы за период из widget_daily_stats — как Android `VehiclePeriodTotals`.
struct VehiclePeriodTotals: Hashable {
    var fuelL: Double
    var mileageKm: Double
    var idleHours: Double
    var refuels: Int
}

/// Арифметика как Android `WidgetStats.accumulate` / `totalOf` / `classifyActivity`.
enum VehicleLiveStatsMath {
    /// Свежесть «на линии» / «без связи» — 45 мин (Android `FRESHNESS`).
    static let freshness: TimeInterval = 45 * 60
    /// Порог «едет» для плиток парка (Android `classifyActivity`).
    private static let movingSpeedKmh = 3.0
    /// Холостой ход: скорость ниже этого при зажигании (Android `IDLE_SPEED_KMH`).
    private static let idleSpeedKmh = 1.0
    private static let maxGap: TimeInterval = 2 * 3600
    private static let maxFuelStepL = 120.0
    private static let fuelNoiseWindow: TimeInterval = 45 * 60
    private static let fuelNoiseRecover = 0.7
    private static let refuelThresholdL = 1.0
    private static let refuelGap: TimeInterval = 30 * 60
    private static let activityEps = 0.01
    /// Суточный расход выше — мусор в widget_daily_stats (Android `ABSURD_VEHICLE_DAY_FUEL_L`).
    static let absurdVehicleDayFuelL = 400.0

    /// Как Android `AutoGraphParameters.FUEL_LEVEL_NAMES`.
    private static let fuelLevelNames: Set<String> = [
        "TankMainFuelLevel", "FL1", "FLTankMain",
    ]

    static func hasFuelLevelSensor(_ t: VehicleTelemetry) -> Bool {
        fuelColumn(t.tables[.fuel]) != nil
    }

    static func hasSpeedSensor(_ t: VehicleTelemetry) -> Bool {
        speedColumn(t.tables[.motion]) != nil
    }

    static func hasIgnitionSensor(_ t: VehicleTelemetry) -> Bool {
        ignitionColumn(t.tables[.power]) != nil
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
        let speedCol = speedColumn(t.tables[.motion])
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
        let fuelCol = fuelColumn(fuelTable)
        let fuelLevel = fuelCol?.values.last { $0 != nil } ?? nil
        let fuelSensorOk: Bool? = {
            guard let cols = fuelTable?.columns, !cols.isEmpty else { return nil }
            return fuelCol?.values.contains(where: { $0 != nil }) ?? false
        }()

        let hasSignal = lastContact != nil
        let fuelUsedRaw = totalFuel(t)
        let mileageRaw = totalMileage(t)
        let idleRaw = totalIdle(t)
        let refuelsRaw = totalRefuels(t)

        let fuelUsedL: Double? = {
            if fuelUsedRaw > 0.01 { return fuelUsedRaw }
            if hasSignal && fuelTable != nil { return 0 }
            return nil
        }()
        let mileageKm: Double? = {
            if mileageRaw > 0.01 { return mileageRaw }
            if hasSignal && t.tables[.motion] != nil { return 0 }
            return nil
        }()
        let idleHours: Double? = {
            if idleRaw > 0.005 { return idleRaw }
            if hasSignal && hasIgnitionSensor(t) { return 0 }
            return nil
        }()
        let refuels: Int? = {
            if refuelsRaw > 0 { return refuelsRaw }
            if hasSignal && fuelTable != nil { return 0 }
            return nil
        }()

        return VehicleLiveStats(
            activity: activity,
            lastContact: lastContact,
            fuelLevel: fuelLevel,
            fuelUnit: fuelCol?.parameter.unit,
            fuelUsedL: fuelUsedL,
            mileageKm: mileageKm,
            refuels: refuels,
            idleHours: idleHours,
            fuelSensorOk: fuelSensorOk
        )
    }

    // MARK: - Column helpers (Android WidgetStats)

    private static func fuelColumn(_ table: CategoryTable?) -> ParameterColumn? {
        table?.columns.first { fuelLevelNames.contains($0.parameter.name) }
    }

    private static func speedColumn(_ table: CategoryTable?) -> ParameterColumn? {
        table?.columns.first { $0.parameter.name == "Speed" }
    }

    private static func ignitionColumn(_ table: CategoryTable?) -> ParameterColumn? {
        table?.columns.first {
            $0.parameter.name == "DIgnition" || $0.parameter.name == "DIgnitionCAN"
        }
    }

    // MARK: - Totals (= Android totalOf / accumulate sum)

    private static func totalMileage(_ t: VehicleTelemetry) -> Double {
        guard let table = t.tables[.motion], let speed = speedColumn(table) else { return 0 }
        let ts = table.timestamps
        var km = 0.0
        for i in 0..<(ts.count - 1) {
            guard let v0 = at(speed.values, i), let v1 = at(speed.values, i + 1) else { continue }
            let secs = ts[i + 1].timeIntervalSince(ts[i])
            guard secs >= 1, secs <= maxGap else { continue }
            km += (v0 + v1) / 2.0 * secs / 3600.0
        }
        return km
    }

    /// Idle только при колонке зажигания (Android: `ignitionColumn ?: return`).
    private static func totalIdle(_ t: VehicleTelemetry) -> Double {
        guard let motion = t.tables[.motion],
              let speed = speedColumn(motion),
              let ignition = ignitionColumn(t.tables[.power])
        else { return 0 }
        let ts = motion.timestamps
        var hours = 0.0
        for i in 0..<(ts.count - 1) {
            guard let v = at(speed.values, i), let ign = at(ignition.values, i) else { continue }
            let secs = ts[i + 1].timeIntervalSince(ts[i])
            guard secs >= 1, secs <= maxGap else { continue }
            if ign >= 0.5 && v < idleSpeedKmh {
                hours += secs / 3600.0
            }
        }
        return hours
    }

    private static func totalFuel(_ t: VehicleTelemetry) -> Double {
        guard let table = t.tables[.fuel] else { return 0 }
        let level = fuelColumn(table)
        var fromLevel = 0.0
        if let level {
            let values = level.values
            let ts = table.timestamps
            for i in 1..<ts.count {
                guard let prev = at(values, i - 1), let cur = at(values, i) else { continue }
                let drop = prev - cur
                guard drop > 0 else { continue }
                if drop > maxFuelStepL { continue }
                let gap = ts[i].timeIntervalSince(ts[i - 1])
                guard gap >= 1, gap <= maxGap else { continue }
                if isFuelNoiseDrop(timestamps: ts, levels: values, dropIndex: i, before: prev, after: cur) {
                    continue
                }
                fromLevel += drop
            }
        }
        if fromLevel > activityEps { return fromLevel }

        // Нет ДУТ / уровень плоский — прирост ConsumptionCAN (как Android).
        guard let can = table.columns.first(where: { $0.parameter.name == "ConsumptionCAN" }) else {
            return 0
        }
        var sum = 0.0
        var prev: Double?
        for i in table.timestamps.indices {
            guard let v = at(can.values, i) else { continue }
            if let p = prev, v > p {
                let step = v - p
                if step <= maxFuelStepL { sum += step }
            }
            prev = v
        }
        return sum
    }

    /// Заправки: подъём ≥ 1 л, склейка в окне 30 мин (Android REFUEL_*).
    private static func totalRefuels(_ t: VehicleTelemetry) -> Int {
        guard let table = t.tables[.fuel], let level = fuelColumn(table) else { return 0 }
        let values = level.values
        let ts = table.timestamps
        var count = 0
        var i = 1
        while i < ts.count {
            guard let prev = at(values, i - 1), let cur = at(values, i),
                  cur - prev > refuelThresholdL
            else {
                i += 1
                continue
            }
            let startLevel = prev
            var peak = cur
            var j = i
            while j + 1 < ts.count {
                let gapSec = ts[j + 1].timeIntervalSince(ts[j])
                guard gapSec >= 1, gapSec <= refuelGap else { break }
                guard let a = at(values, j), let b = at(values, j + 1) else { break }
                if b < a - refuelThresholdL { break }
                if b > peak { peak = b }
                j += 1
            }
            if peak - startLevel > refuelThresholdL { count += 1 }
            i = j + 1
        }
        return count
    }

    private static func isFuelNoiseDrop(
        timestamps: [Date],
        levels: [Double?],
        dropIndex: Int,
        before: Double,
        after: Double
    ) -> Bool {
        let drop = before - after
        guard drop > 0, dropIndex < timestamps.count else { return false }
        let deadline = timestamps[dropIndex].addingTimeInterval(fuelNoiseWindow)
        let need = after + drop * fuelNoiseRecover
        for j in (dropIndex + 1)..<timestamps.count {
            if timestamps[j] > deadline { break }
            guard let v = at(levels, j) else { continue }
            if v >= need { return true }
        }
        return false
    }

    private static func at(_ values: [Double?], _ i: Int) -> Double? {
        guard values.indices.contains(i) else { return nil }
        return values[i]
    }

    // MARK: - Widget sanitize / period totals

    /// Обнуляет абсурдный суточный расход (Android `sanitizeWidgetItems`).
    static func sanitizeWidgetItems(_ items: [DailyVehicleStats]) -> [DailyVehicleStats] {
        items.map { item in
            guard item.fuel > absurdVehicleDayFuelL else { return item }
            var copy = item
            copy.fuel = 0
            return copy
        }
    }

    /// Подставить plate/name из списка машин (Android `enrichWidgetVehicles`).
    static func enrichWidgetVehicles(_ items: [DailyVehicleStats], vehicles: [Vehicle]) -> [DailyVehicleStats] {
        guard !items.isEmpty, !vehicles.isEmpty else { return items }
        let byId = Dictionary(uniqueKeysWithValues: vehicles.map { ($0.id, $0) })
        return items.map { item in
            guard let known = byId[item.vehicle.id] else { return item }
            var copy = item
            var v = item.vehicle
            if (v.plate == nil || v.plate?.isEmpty == true), let plate = known.resolvedPlate ?? known.plate {
                v.plate = plate
            }
            if v.name.isEmpty || v.name == v.id {
                v.name = known.name
            }
            if v.group == nil { v.group = known.group }
            copy.vehicle = v
            return copy
        }
    }
}
