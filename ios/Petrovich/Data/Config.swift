import Foundation

enum AppConfig {
    static var standURL: URL {
        if let raw = Bundle.main.object(forInfoDictionaryKey: "StandURL") as? String,
           let url = URL(string: raw), !raw.isEmpty {
            return url
        }
        return URL(string: "https://petrovichai.ru")!
    }

    static var autoGraphBaseURL: URL {
        if let raw = Bundle.main.object(forInfoDictionaryKey: "AutoGraphBaseURL") as? String,
           let url = URL(string: raw), !raw.isEmpty {
            return url
        }
        return URL(string: "https://web.tk-ekat.ru/ServiceJSON/")!
    }

    /// Базовый URL API Антифрод 1 курса (Petrovich AI). Креды — на стенде `FS_PETROVICH_AI_*`;
    /// клиент ходит туда напрямую только для отладки/опционального пути.
    static var petrovichAiURL: URL {
        if let raw = Bundle.main.object(forInfoDictionaryKey: "PetrovichAiURL") as? String,
           let url = URL(string: raw), !raw.isEmpty {
            return url
        }
        return URL(string: "https://petrovichai.ru/")!
    }

    static var utcOffsetMinutes: Int {
        TimeZone.current.secondsFromGMT() / 60
    }
}
