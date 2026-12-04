import Foundation

enum BriefTone {
    case red, yellow, green, neutral
}

/// Сводка главной / доклада — как Android `HomeData`.
struct HomeBrief {
    let pending: [Anomaly]
    let urgentCount: Int
    let pendingCount: Int
    let vehiclesWithIssues: Int
    let tone: BriefTone
    let verdict: String
    let scanned: Bool
    let vehicleCount: Int?

    init(anomalies: [Anomaly], muted: Set<String>, vehicleCount: Int?, scanned: Bool) {
        let pending = anomalies
            .filter { !muted.contains($0.kind) }
            .filter(\.isNew)
            .sorted { lhs, rhs in
                if lhs.severity != rhs.severity {
                    return lhs.severity.sortRank < rhs.severity.sortRank
                }
                return lhs.eventTime > rhs.eventTime
            }
        let urgent = pending.filter { $0.severity == .critical }.count
        let count = pending.count
        self.pending = pending
        self.urgentCount = urgent
        self.pendingCount = count
        self.vehiclesWithIssues = Set(pending.map(\.vehicleId)).count
        self.scanned = scanned
        self.vehicleCount = vehicleCount
        let tone: BriefTone
        if count > 0 && urgent > 0 {
            tone = .red
        } else if count > 0 {
            tone = .yellow
        } else if !scanned {
            tone = .neutral
        } else {
            tone = .green
        }
        self.tone = tone
        switch tone {
        case .green:
            self.verdict = "Всё в порядке"
        case .neutral:
            self.verdict = "Ещё не проверял данные"
        case .red:
            self.verdict = "\(urgent) \(DailyBrief.plural(urgent, "срочный случай", "срочных случая", "срочных случаев"))"
        case .yellow:
            self.verdict = "Срочного нет, \(count) \(DailyBrief.plural(count, "замечание", "замечания", "замечаний"))"
        }
    }

    var statusTitle: String {
        switch tone {
        case .green: return "Всё в порядке"
        case .neutral: return "Ещё не проверял данные"
        case .red, .yellow:
            return "\(pendingCount) \(DailyBrief.plural(pendingCount, "проблема ждёт", "проблемы ждут", "проблем ждут")) решения"
        }
    }

    var topLines: [(vehicle: String, what: String)] {
        pending.prefix(3).map { a in
            let what = a.title.prefix(1).lowercased() + a.title.dropFirst()
            return (a.vehicleName, String(what))
        }
    }

    var moreCount: Int { max(0, pendingCount - 3) }

    func subtitle(freshness: String?) -> String {
        var parts: [String] = []
        switch tone {
        case .green, .neutral:
            if let vehicleCount {
                parts.append("Парк · \(vehicleCount) \(DailyBrief.plural(vehicleCount, "машина", "машины", "машин"))")
            }
        case .red, .yellow:
            if let vehicleCount {
                let rest = max(0, vehicleCount - vehiclesWithIssues)
                if rest > 0 {
                    parts.append("Остальные \(rest) \(DailyBrief.plural(rest, "машина в порядке", "машины в порядке", "машин в порядке"))")
                } else {
                    parts.append("Требует внимания")
                }
            } else {
                parts.append("Требует внимания")
            }
        }
        if let freshness { parts.append(freshness) }
        return parts.joined(separator: " · ")
    }

    func speechBody() -> String {
        var s = "Доклад Петровича. \(verdict). "
        switch tone {
        case .neutral:
            break
        case .green:
            if let vehicleCount, vehicleCount > 0 {
                s += "Все \(vehicleCount) \(DailyBrief.plural(vehicleCount, "машина", "машины", "машин")) без замечаний."
            } else {
                s += "Замечаний нет."
            }
        case .red, .yellow:
            for line in topLines {
                s += "\(line.vehicle): \(line.what). "
            }
            if moreCount > 0 {
                s += "И ещё \(moreCount) — в отчёте."
            }
        }
        return s
    }
}
