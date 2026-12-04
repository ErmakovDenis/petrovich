import Combine
import Foundation

/// Общий период для «Главной», «Отчётов» и детали виджета — как Android `ReportsPeriodStore`.
@MainActor
final class ReportsPeriodStore: ObservableObject {
    @Published var period: WidgetPeriod = .week
    @Published var customFrom: Date = Calendar.current.date(byAdding: .day, value: -13, to: Date()) ?? Date()
    @Published var customTo: Date = Date()
    /// Сдвиг окна стрелками; nil — базовый пресет/custom без сдвига.
    @Published private(set) var shiftedFrom: Date?
    @Published private(set) var shiftedTo: Date?

    private let cal = Calendar.current
    private let maxHistoryDays = 180

    var dayCount: Int {
        if period != .custom, shiftedFrom == nil { return period.bucketDays }
        let from = startOfDay(effectiveFrom)
        let to = startOfDay(effectiveTo)
        return max(1, (cal.dateComponents([.day], from: from, to: to).day ?? 0) + 1)
    }

    var baseFrom: Date {
        if period == .custom { return startOfDay(customFrom) }
        let to = startOfDay(Date())
        return cal.date(byAdding: .day, value: -(period.bucketDays - 1), to: to) ?? to
    }

    var baseTo: Date {
        if period == .custom { return startOfDay(customTo) }
        return Date()
    }

    var effectiveFrom: Date { shiftedFrom ?? baseFrom }
    var effectiveTo: Date { shiftedTo ?? baseTo }

    var atLatest: Bool {
        guard let shiftedTo else { return true }
        return startOfDay(shiftedTo) >= startOfDay(baseTo)
    }

    var canGoPrev: Bool {
        let prevStart = cal.date(byAdding: .day, value: -dayCount, to: startOfDay(effectiveFrom)) ?? effectiveFrom
        let earliest = cal.date(byAdding: .day, value: -maxHistoryDays, to: startOfDay(Date())) ?? Date()
        return prevStart >= earliest
    }

    var canGoNext: Bool { !atLatest }

    var rangeCaption: String {
        let from = startOfDay(effectiveFrom)
        let to = startOfDay(effectiveTo)
        let df = DateFormatter()
        df.locale = Locale(identifier: "ru_RU")
        df.dateFormat = "d MMMM yyyy"
        if from == to { return "данные за \(df.string(from: from))" }
        return "данные с \(df.string(from: from)) по \(df.string(from: to))"
    }

    func selectPreset(_ p: WidgetPeriod) {
        period = p
        clearShift()
    }

    func applyCustom(from: Date, to: Date) {
        customFrom = from
        customTo = to
        period = .custom
        clearShift()
    }

    func clearShift() {
        shiftedFrom = nil
        shiftedTo = nil
    }

    func shift(_ direction: Int) {
        let n = dayCount
        if direction > 0 && atLatest { return }
        if direction < 0 && !canGoPrev { return }
        let curFrom = startOfDay(effectiveFrom)
        let curTo = startOfDay(effectiveTo)
        guard let newFrom = cal.date(byAdding: .day, value: direction * n, to: curFrom),
              let newTo = cal.date(byAdding: .day, value: direction * n, to: curTo) else { return }
        if direction > 0 {
            if startOfDay(newTo) >= startOfDay(baseTo) {
                clearShift()
                return
            }
        }
        shiftedFrom = newFrom
        shiftedTo = min(newTo, startOfDay(Date()))
    }

    private func startOfDay(_ d: Date) -> Date { cal.startOfDay(for: d) }
}
