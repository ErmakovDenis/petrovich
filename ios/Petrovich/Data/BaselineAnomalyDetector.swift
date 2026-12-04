import Foundation

/// Пороговые правила на устройстве — как Android `BaselineAnomalyDetector`.
enum BaselineAnomalyDetector {
    private static let towingMinSpeed = 5.0
    private static let towingMaxRPM = 400.0
    private static let towingMinMinutes = 3.0
    private static let speedWithoutMinKmh = 3.0
    private static let speedWithoutMaxGps = 1.0 // 0.1 * 10
    private static let speedWithoutMinMinutes = 5.0
    private static let gapAllChannelsMin = 10.0
    private static let gapSignalMin = 10.0
    private static let gapTelemetryMin = 60.0
    private static let gapGpsMin = 15.0
    private static let gapChannelMin = 30.0
    private static let gapPartialMin = 15.0

    private static let gapRank: [String: Int] = [
        "telemetry_gap": 0,
        "data_gap_all_channels_unavailable": 1,
        "data_gap_signal_unavailable": 2,
        "data_gap_gps_unavailable": 3,
        "data_gap_channel_unavailable": 4,
        "data_gap": 5,
    ]

    static func detect(_ telemetry: VehicleTelemetry, nowMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000)) -> [Anomaly] {
        let columns = telemetry.tables.values.flatMap(\.columns)
        guard let times = telemetry.tables.values.first?.timestamps, times.count >= 2 else { return [] }
        let ctx = Ctx(telemetry: telemetry, times: times, nowMs: nowMs)
        var out: [Anomaly] = []

        let rpm = column(columns, name: "Rotation", keywords: ["оборот", "rpm"])
        let ignition = column(columns, name: "DIgnition")
            ?? column(columns, name: "Ignition")
            ?? column(columns, name: "DIgnitionCAN")
            ?? column(columns, name: "IgnitionCAN")
        let speed = column(columns, name: "Speed") ?? column(columns, name: "SpeedCAN")
        let gpsSpeed = column(columns, name: "GpsSpeed")
        let power = column(columns, name: "Power")

        if let drain = column(columns, name: "TankMainFuelDnVol") {
            out += ctx.episodes(column: drain, minMinutes: 0, condition: { _, v in v > 0 }) { i, v, _ in
                ctx.anomaly(
                    column: drain, index: i, value: v, severity: .critical, kind: "fuel_drain",
                    title: "Слив топлива",
                    description: "AutoGRAPH зафиксировал слив \(fmt(v)) \(drain.parameter.unit ?? "")."
                )
            }
        }

        if let speed {
            out += towing(ctx: ctx, speed: speed, ignition: ignition, rpm: rpm)
            if let gpsSpeed {
                out += speedWithoutMovement(ctx: ctx, speed: speed, gpsSpeed: gpsSpeed)
            }
        }
        out += gaps(ctx: ctx, columns: columns, power: power, gpsSpeed: gpsSpeed)
        return out
    }

    private static func towing(
        ctx: Ctx,
        speed: ParameterColumn,
        ignition: ParameterColumn?,
        rpm: ParameterColumn?
    ) -> [Anomaly] {
        guard ignition != nil || rpm != nil else { return [] }
        return ctx.episodes(
            column: speed,
            minMinutes: towingMinMinutes,
            condition: { i, v in
                guard v >= towingMinSpeed else { return false }
                let ignOff: Bool = {
                    guard let ignition else { return false }
                    let v = ignition.values.indices.contains(i) ? (ignition.values[i] ?? 0) : 0
                    return v < 0.5
                }()
                let rpmLow: Bool = {
                    guard let rpm else { return false }
                    let v = rpm.values.indices.contains(i) ? (rpm.values[i] ?? 0) : 0
                    return v <= towingMaxRPM
                }()
                return ignOff || rpmLow
            }
        ) { i, v, minutes in
            ctx.anomaly(
                column: speed, index: i, value: v, severity: .warning, kind: "towing",
                title: "Буксировка",
                description: "Скорость \(fmt(v)) км/ч ≈\(Int(minutes)) мин при выключенном двигателе — возможна буксировка."
            )
        }
    }

    private static func speedWithoutMovement(
        ctx: Ctx,
        speed: ParameterColumn,
        gpsSpeed: ParameterColumn
    ) -> [Anomaly] {
        ctx.episodes(
            column: speed,
            minMinutes: speedWithoutMinMinutes,
            condition: { i, v in
                guard v >= speedWithoutMinKmh else { return false }
                guard gpsSpeed.values.indices.contains(i), let g = gpsSpeed.values[i] else { return false }
                return g <= speedWithoutMaxGps
            }
        ) { i, v, minutes in
            ctx.anomaly(
                column: speed, index: i, value: v, severity: .warning, kind: "speed_without_movement",
                title: "Скорость без движения",
                description: "Спидометр \(fmt(v)) км/ч ≈\(Int(minutes)) мин при GpsSpeed ≈0 — проверьте датчик скорости."
            )
        }
    }

    private static func gaps(
        ctx: Ctx,
        columns: [ParameterColumn],
        power: ParameterColumn?,
        gpsSpeed: ParameterColumn?
    ) -> [Anomaly] {
        guard !columns.isEmpty else { return [] }
        let n = ctx.times.count
        func at(_ col: ParameterColumn, _ i: Int) -> Double? {
            col.values.indices.contains(i) ? col.values[i] : nil
        }
        let others = columns.filter { $0.parameter.name != power?.parameter.name }
        let allNull = (0..<n).map { i in columns.allSatisfy { at($0, i) == nil } }
        let othersNull = (0..<n).map { i in others.isEmpty || others.allSatisfy { at($0, i) == nil } }
        let powerOn = (0..<n).map { i in
            guard let power, let v = at(power, i) else { return false }
            return v >= 0.5
        }
        let anyOther = (0..<n).map { i in others.contains { at($0, i) != nil } }
        var claimed = Array(repeating: false, count: n)
        var result: [Anomaly] = []
        let telemetryCol = ParameterColumn(
            parameter: ParameterInfo(name: "telemetry", caption: "Телеметрия", unit: nil, category: .power),
            values: Array(repeating: nil as Double?, count: n)
        )

        func durationOk(_ start: Int, _ end: Int, minutes: Double) -> Bool {
            ctx.step * Double(end - start) >= minutes * 60
        }
        func emit(
            kind: String, title: String, description: String,
            start: Int, end: Int, column: ParameterColumn, value: Double? = nil
        ) {
            for i in start..<end { claimed[i] = true }
            result.append(ctx.anomaly(
                column: column, index: start, value: value, severity: .warning,
                kind: kind, title: title, description: description
            ))
        }
        func runs(_ mask: [Bool]) -> [(Int, Int)] {
            var out: [(Int, Int)] = []
            var start = -1
            for i in mask.indices {
                if mask[i] {
                    if start < 0 { start = i }
                } else if start >= 0 {
                    out.append((start, i))
                    start = -1
                }
            }
            if start >= 0 { out.append((start, mask.count)) }
            return out
        }
        func hasDataBefore(_ start: Int) -> Bool { (0..<start).contains { !allNull[$0] } }
        func hasDataAfter(_ end: Int) -> Bool { (end..<n).contains { !allNull[$0] } }

        for (start, end) in runs(allNull) {
            if start == 0 || end >= n { continue }
            guard hasDataBefore(start), hasDataAfter(end) else { continue }
            if durationOk(start, end, minutes: gapTelemetryMin) {
                let mins = Int(ctx.step * Double(end - start) / 60)
                emit(
                    kind: "telemetry_gap", title: "Разрыв телеметрии",
                    description: "Пауза в телеметрии ≈\(mins) мин при данных до и после.",
                    start: start, end: end, column: telemetryCol
                )
            }
        }

        let allUnclaimed = (0..<n).map { allNull[$0] && !claimed[$0] }
        for (start, end) in runs(allUnclaimed) {
            if durationOk(start, end, minutes: gapAllChannelsMin) {
                let mins = Int(ctx.step * Double(end - start) / 60)
                emit(
                    kind: "data_gap_all_channels_unavailable", title: "Машина не на связи",
                    description: "Нет данных ни по одному каналу ≈\(mins) мин.",
                    start: start, end: end, column: telemetryCol
                )
            }
        }

        let signalMask = (0..<n).map { powerOn[$0] && othersNull[$0] && !claimed[$0] }
        for (start, end) in runs(signalMask) {
            if durationOk(start, end, minutes: gapSignalMin) {
                let mins = Int(ctx.step * Double(end - start) / 60)
                emit(
                    kind: "data_gap_signal_unavailable", title: "Нет сигнала",
                    description: "Питание есть, остальные каналы молчат ≈\(mins) мин.",
                    start: start, end: end, column: power ?? telemetryCol, value: 1
                )
            }
        }

        if let gpsSpeed {
            let gpsMask = (0..<n).map {
                at(gpsSpeed, $0) == nil && anyOther[$0] && !claimed[$0]
            }
            for (start, end) in runs(gpsMask) {
                if durationOk(start, end, minutes: gapGpsMin) {
                    let mins = Int(ctx.step * Double(end - start) / 60)
                    emit(
                        kind: "data_gap_gps_unavailable", title: "Нет GPS",
                        description: "Скорость GPS не передавалась ≈\(mins) мин при других данных.",
                        start: start, end: end, column: gpsSpeed
                    )
                }
            }
        }

        for c in columns where c.parameter.name != power?.parameter.name {
            let mask = (0..<n).map { i in
                at(c, i) == nil
                    && columns.contains { $0.parameter.name != c.parameter.name && at($0, i) != nil }
                    && !claimed[i]
            }
            for (start, end) in runs(mask) {
                if durationOk(start, end, minutes: gapChannelMin) {
                    let mins = Int(ctx.step * Double(end - start) / 60)
                    emit(
                        kind: "data_gap_channel_unavailable", title: "Нет данных с датчика",
                        description: "\(c.parameter.caption) молчит ≈\(mins) мин при других данных.",
                        start: start, end: end, column: c
                    )
                }
            }
        }

        let partialMask = (0..<n).map { i -> Bool in
            if claimed[i] { return false }
            let nulls = columns.filter { at($0, i) == nil }.count
            let lives = columns.count - nulls
            return lives > 0 && nulls > 0 && nulls >= max(1, columns.count / 2)
        }
        for (start, end) in runs(partialMask) {
            if durationOk(start, end, minutes: gapPartialMin) {
                let mins = Int(ctx.step * Double(end - start) / 60)
                emit(
                    kind: "data_gap", title: "Пропуск данных",
                    description: "Часть каналов без данных ≈\(mins) мин.",
                    start: start, end: end, column: telemetryCol
                )
            }
        }

        return result.sorted {
            let r0 = gapRank[$0.kind] ?? 99
            let r1 = gapRank[$1.kind] ?? 99
            if r0 != r1 { return r0 < r1 }
            if $0.eventTime != $1.eventTime { return $0.eventTime < $1.eventTime }
            return $0.id < $1.id
        }
    }

    private static func column(_ columns: [ParameterColumn], name: String, keywords: [String] = []) -> ParameterColumn? {
        if let exact = columns.first(where: { $0.parameter.name == name }) { return exact }
        guard !keywords.isEmpty else { return nil }
        return columns.first { c in
            let hay = "\(c.parameter.name) \(c.parameter.caption)".lowercased()
            return keywords.contains { hay.contains($0) }
        }
    }

    private static func fmt(_ v: Double) -> String {
        if abs(v - v.rounded()) < 0.05 { return "\(Int(v.rounded()))" }
        return String(format: "%.1f", v)
    }

    private struct Ctx {
        let telemetry: VehicleTelemetry
        let times: [Date]
        let nowMs: Int64
        var step: TimeInterval { times[1].timeIntervalSince(times[0]) }

        func episodes(
            column: ParameterColumn,
            minMinutes: Double,
            condition: (Int, Double) -> Bool,
            build: (Int, Double, Double) -> Anomaly
        ) -> [Anomaly] {
            var result: [Anomaly] = []
            var runStart = -1
            var reported = false
            let minDuration = minMinutes * 60
            func close() {
                runStart = -1
                reported = false
            }
            for i in column.values.indices {
                guard let v = column.values[i], condition(i, v) else {
                    close()
                    continue
                }
                if runStart < 0 { runStart = i }
                let duration = step * Double(i - runStart + 1)
                if !reported, duration >= minDuration {
                    result.append(build(runStart, column.values[runStart] ?? v, duration / 60))
                    reported = true
                }
            }
            return result
        }

        func anomaly(
            column: ParameterColumn,
            index: Int,
            value: Double?,
            severity: AnomalySeverity,
            kind: String,
            title: String,
            description: String
        ) -> Anomaly {
            let eventTime = VehicleTelemetry.formatLocal(times[index])
            return Anomaly(
                id: "rule|\(kind)|\(telemetry.vehicle.id)|\(column.parameter.name)|\(eventTime)",
                vehicleId: telemetry.vehicle.id,
                vehicleName: telemetry.vehicle.listName,
                category: column.parameter.category.rawValue,
                parameterName: column.parameter.name,
                parameterCaption: column.parameter.caption,
                eventTime: eventTime,
                detectedAt: nowMs,
                severity: severity,
                title: title,
                description: description,
                value: value,
                source: "Базовые правила"
            )
        }
    }
}
