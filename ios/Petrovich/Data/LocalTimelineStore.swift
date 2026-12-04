import Foundation

/// Локальные шаги хода разбора (открытие карточки, напоминания) — как Android `AnomalyStore.appendStep`.
enum LocalTimelineStore {
    private static let key = "anomalyTimelineSteps"

    static func steps(for anomalyId: String) -> [String] {
        load()[anomalyId] ?? []
    }

    static func append(anomalyId: String, text: String) {
        var all = load()
        var list = all[anomalyId] ?? []
        if list.contains(text) { return }
        list.append(text)
        all[anomalyId] = list
        save(all)
    }

    private static func load() -> [String: [String]] {
        guard let data = UserDefaults.standard.data(forKey: key),
              let map = try? JSONDecoder().decode([String: [String]].self, from: data) else {
            return [:]
        }
        return map
    }

    private static func save(_ map: [String: [String]]) {
        if let data = try? JSONEncoder().encode(map) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }
}
