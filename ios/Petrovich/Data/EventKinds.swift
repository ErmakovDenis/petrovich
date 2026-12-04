import Foundation

/// Категории и kinds как Android `TELEGRAM_CATEGORIES` / `TELEGRAM_KINDS`.
enum EventKinds {
    static let categories: [(id: String, title: String)] = [
        ("FUEL", "Топливо"),
        ("MOTION", "Движение"),
        ("LINK", "Связь и GPS"),
    ]

    static let byCategory: [String: [(id: String, title: String)]] = [
        "FUEL": [
            ("fuel_drain", "Слив топлива"),
        ],
        "MOTION": [
            ("towing", "Буксировка"),
            ("speed_without_movement", "Скорость без движения"),
        ],
        "LINK": [
            ("data_gap", "Пропуск данных"),
            ("data_gap_gps_unavailable", "Нет GPS"),
            ("data_gap_channel_unavailable", "Нет данных с датчика"),
            ("data_gap_all_channels_unavailable", "Машина не на связи"),
            ("data_gap_signal_unavailable", "Нет сигнала"),
            ("telemetry_gap", "Разрыв телеметрии"),
        ],
    ]

    static var allKindIds: [String] {
        byCategory.values.flatMap { $0.map(\.id) }
    }

    /// Человеческий заголовок по kind slug (`data_gap` → «Пропуск данных»).
    static func title(for kind: String) -> String? {
        for kinds in byCategory.values {
            if let hit = kinds.first(where: { $0.id == kind }) {
                return hit.title
            }
        }
        return nil
    }
}
