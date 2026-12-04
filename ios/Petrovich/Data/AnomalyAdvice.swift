import Foundation

extension Anomaly {
    /// Когда случилось — как Android `Anomaly.whenLabel()`.
    var whenLabel: String {
        let cal = Calendar.current
        let day = cal.startOfDay(for: eventDate)
        let today = cal.startOfDay(for: Date())
        if day == today {
            return eventDate.formatted(date: .omitted, time: .shortened)
        }
        if let yesterday = cal.date(byAdding: .day, value: -1, to: today), day == yesterday {
            return "вчера"
        }
        return eventDate.formatted(date: .abbreviated, time: .omitted)
    }

    /// Короткое имя машины с госномером, если есть.
    var vehicleShortName: String {
        VehiclePlate.shortName(from: vehicleName)
    }

    var isNodataKind: Bool {
        kind == "nodata" || kind.hasPrefix("data_gap") || kind == "telemetry_gap"
    }

    var isUrgentDrain: Bool {
        isNew && severity == .critical && ["drain", "drop", "fuel_drain"].contains(kind)
    }

    /// Заголовок с цифрой — как Android `Anomaly.headline()`.
    var headline: String {
        let n = value.map { abs($0) >= 100 ? String(format: "%.0f", $0) : String(format: "%.1f", $0) }
        switch kind {
        case "drain", "fuel_drain":
            return n.map { "Вероятный слив: −\($0) л" } ?? "Вероятный слив топлива"
        case "drop":
            if let range = description.range(of: #"[−\-](\d+[.,]?\d*)"#, options: .regularExpression) {
                let raw = String(description[range]).filter { $0.isNumber || $0 == "." || $0 == "," }
                    .replacingOccurrences(of: ",", with: ".")
                return "Вероятный слив: −\(raw) л за 15 мин"
            }
            return n.map { "Вероятный слив: уровень \($0) л" } ?? "Вероятный слив топлива"
        case "overheat":
            return n.map { "Перегрев двигателя: \($0) °C" } ?? title
        case "volt":
            return n.map { "Напряжение вне нормы: \($0) В" } ?? title
        case "oil":
            return n.map { "Низкое давление масла: \($0) кПа" } ?? title
        case "brake":
            return n.map { "Низкое давление тормозов: \($0) кПа" } ?? title
        case "nodata":
            return "Нет связи с датчиком"
        default:
            return n.map { "\(title): \($0)" } ?? title
        }
    }

    /// Что проверить — как Android `Anomaly.advice()`.
    var advice: String {
        switch kind {
        case "drain", "drop", "fuel_drain":
            return "Сверьте с заправками по картам за это время, проверьте пломбу и горловину бака. Покажите водителю график: уровень падает, пока машина стоит."
        case "towing":
            return "Уточните у водителя, кто и зачем буксировал машину — без заявки на буксировку это подозрительно."
        case "speed_without_movement":
            return "Скорость есть, а перемещения нет. Проверьте датчик скорости и настройки трекера."
        case "telemetry_gap", "data_gap":
            return "Сверьте с водителем, где машина была в это время, и проверьте связь в том районе. Если разрывы повторяются — напомните о проверке трекера и антенны."
        case "data_gap_channel_unavailable":
            return "Датчик не передавал данные. Проверьте подключение датчика — без этого Петрович не увидит показания по этой машине."
        case "data_gap_all_channels_unavailable", "data_gap_signal_unavailable":
            return "Машина не выходила на связь. Проверьте трекер, антенну и баланс SIM-карты."
        case "data_gap_gps_unavailable":
            return "GPS-позиции не было — трекер не видел спутники. Проверьте размещение антенны."
        case "power":
            return "Проверьте клеммы и предохранитель трекера. Если отключения повторяются, это частый признак вмешательства в питание."
        case "volt":
            return "Проверьте генератор и клеммы аккумулятора. Если напряжение не выравнивается — нужна диагностика."
        case "overheat":
            return "Остановите машину и проверьте уровень охлаждающей жидкости и термостат. Не эксплуатируйте с перегревом."
        case "oil":
            return "Проверьте уровень масла и датчик давления. Если давление действительно низкое — не эксплуатируйте машину."
        case "brake":
            return "Проверьте пневмосистему и датчик давления в тормозных контурах."
        case "nodata":
            return "Датчик не передаёт данные. Проверьте подключение датчика и напомните механику — без этого Петрович не увидит топливо по этой машине."
        default:
            return "Посмотрите график и уточните у водителя, что происходило в это время."
        }
    }

    /// Пункты «Что проверить» — до 3 предложений, как Android `WhatToCheckBlock`.
    var advicePoints: [String] {
        advice
            .replacingOccurrences(of: #"(?<=[.!?])\s+"#, with: "\n", options: .regularExpression)
            .split(separator: "\n")
            .prefix(3)
            .map(String.init)
    }
}

extension Array where Element == Anomaly {
    /// Похожий случай на той же машине раньше — «Петрович помнит».
    func previousOccurrence(of anomaly: Anomaly) -> Anomaly? {
        filter {
            $0.id != anomaly.id
                && $0.vehicleId == anomaly.vehicleId
                && $0.kind == anomaly.kind
                && $0.eventTime < anomaly.eventTime
        }
        .max(by: { $0.eventTime < $1.eventTime })
    }
}

extension Vehicle {
    private static let truckHint = try! NSRegularExpression(
        pattern: "камаз|\\bмаз\\b|scania|volvo fh|actros|\\bman\\b|урал|газон|грузов",
        options: [.caseInsensitive]
    )

    /// Как Android `Vehicle.isTruck()` / `truckHint`.
    var isTruck: Bool {
        let hay = "\(name) \(group ?? "")"
        let range = NSRange(hay.startIndex..<hay.endIndex, in: hay)
        return Self.truckHint.firstMatch(in: hay, options: [], range: range) != nil
    }
}

enum DailyBrief {
    static func pending(_ anomalies: [Anomaly], muted: Set<String>) -> [Anomaly] {
        HomeBrief(anomalies: anomalies, muted: muted, vehicleCount: nil, scanned: true).pending
    }

    static func verdict(pending: [Anomaly]) -> String {
        HomeBrief(anomalies: pending, muted: [], vehicleCount: nil, scanned: true).verdict
    }

    static func body(pending: [Anomaly]) -> String {
        let brief = HomeBrief(anomalies: pending, muted: [], vehicleCount: nil, scanned: true)
        if brief.pendingCount == 0 { return "Замечаний нет." }
        var text = brief.topLines.map { "\($0.vehicle) — \($0.what)" }.joined(separator: ". ")
        if brief.moreCount > 0 { text += ". И ещё \(brief.moreCount)." }
        return text
    }

    static func plural(_ n: Int, _ one: String, _ few: String, _ many: String) -> String {
        let m10 = n % 10
        let m100 = n % 100
        if m10 == 1 && m100 != 11 { return one }
        if (2...4).contains(m10) && !(12...14).contains(m100) { return few }
        return many
    }
}

extension AnomalySeverity {
    var sortRank: Int {
        switch self {
        case .critical: return 0
        case .warning: return 1
        case .info: return 2
        }
    }
}

/// Как Android `AnomalyOrder`: новые → срочные → свежие.
enum AnomalyOrder {
    static func compare(_ lhs: Anomaly, _ rhs: Anomaly) -> Bool {
        if lhs.isNew != rhs.isNew { return lhs.isNew && !rhs.isNew }
        if lhs.severity != rhs.severity { return lhs.severity.sortRank < rhs.severity.sortRank }
        return lhs.eventDate > rhs.eventDate
    }
}
