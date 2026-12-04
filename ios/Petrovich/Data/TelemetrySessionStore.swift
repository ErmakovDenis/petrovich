import Combine
import Foundation

/// Общее состояние «Таблицы» / «Графики» — как Android `TelemetryViewModel`.
@MainActor
final class TelemetrySessionStore: ObservableObject {
    @Published var vehicleId: String?
    @Published var period: TelemetryPeriod = .h24
    @Published var category: MetricCategory = .fuel
    @Published var customFrom: Date = Calendar.current.date(byAdding: .hour, value: -24, to: Date()) ?? Date()
    @Published var customTo: Date = Date()
}
