import Foundation

/// Дисковый кэш ленты — как Android `AnomalyStore` (JSON, лимит 500).
@MainActor
enum AnomalyDiskStore {
    private static let fileName = "anomalies.json"
    private static let maxItems = 500

    private static var fileURL: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let folder = dir.appendingPathComponent("Petrovich", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appendingPathComponent(fileName)
    }

    static func load() -> [Anomaly] {
        let url = fileURL
        guard let data = try? Data(contentsOf: url),
              let list = try? JSONDecoder().decode([Anomaly].self, from: data) else {
            return []
        }
        return Array(list.prefix(maxItems))
    }

    static func save(_ items: [Anomaly]) {
        let trimmed = Array(items.prefix(maxItems))
        guard let data = try? JSONEncoder().encode(trimmed) else { return }
        let url = fileURL
        let tmp = url.appendingPathExtension("tmp")
        do {
            try data.write(to: tmp, options: .atomic)
            if FileManager.default.fileExists(atPath: url.path) {
                try FileManager.default.removeItem(at: url)
            }
            try FileManager.default.moveItem(at: tmp, to: url)
        } catch {
            try? FileManager.default.removeItem(at: tmp)
        }
    }

    static func clear() {
        try? FileManager.default.removeItem(at: fileURL)
    }
}
