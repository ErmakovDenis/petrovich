import Foundation
import Combine

struct AppNotification: Identifiable, Hashable, Codable {
    var id: String
    var title: String
    var body: String
    var anomalyId: String?
    var at: Date
    var read: Bool
}

@MainActor
final class NotificationStore: ObservableObject {
    @Published private(set) var items: [AppNotification] = []

    private let defaults = UserDefaults.standard
    private let key = "notificationInbox"
    private let readKey = "notificationReadIds"

    init() {
        load()
    }

    var unreadCount: Int { items.filter { !$0.read }.count }

    func syncFromAnomalies(
        _ anomalies: [Anomaly],
        settings: AppSettings,
        announceNew: Bool = false
    ) {
        var readIds = Set(defaults.stringArray(forKey: readKey) ?? [])
        let existing = Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0) })
        let cutoff = Date().addingTimeInterval(-14 * 24 * 3600)
        var next: [AppNotification] = []
        for a in anomalies where !settings.mutedKinds.contains(a.kind) {
            guard a.eventDate >= cutoff else { continue }
            let id = "anom-\(a.id)"
            let prev = existing[id]
            next.append(AppNotification(
                id: id,
                title: a.title,
                body: a.vehicleName,
                anomalyId: a.id,
                at: a.eventDate,
                read: prev?.read ?? (readIds.contains(id) || !a.isNew)
            ))
        }
        for i in next.indices where next[i].read {
            readIds.insert(next[i].id)
        }
        items = next.sorted { $0.at > $1.at }
        defaults.set(Array(readIds), forKey: readKey)
        persist()

        if announceNew {
            Task { await LocalNotifier.notifyNewAnomalies(anomalies, settings: settings) }
        } else {
            LocalNotifier.seedNotified(from: anomalies)
        }
    }

    func markRead(_ id: String) {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        items[i].read = true
        var readIds = Set(defaults.stringArray(forKey: readKey) ?? [])
        readIds.insert(id)
        defaults.set(Array(readIds), forKey: readKey)
        persist()
    }

    func markAllRead() {
        for i in items.indices { items[i].read = true }
        defaults.set(items.map(\.id), forKey: readKey)
        persist()
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(items) {
            defaults.set(data, forKey: key)
        }
    }

    private func load() {
        if let data = defaults.data(forKey: key),
           let list = try? JSONDecoder().decode([AppNotification].self, from: data) {
            items = list.sorted { $0.at > $1.at }
        }
    }
}
