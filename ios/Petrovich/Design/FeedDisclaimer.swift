import SwiftUI

/// Дисклеймер, когда антифрод (API Антифрод 1 курса) не в живой выдаче — как Android `FeedDisclaimer` / `ApiDegradedCard`.
struct FeedDisclaimer: View {
    @Environment(\.petrovichColors) private var c
    let feedSource: String
    let apiUpdatedAt: Int64

    var body: some View {
        if FeedSource.isDegraded(feedSource), let text = message {
            SurfaceCard {
                Text("Антифрод недоступен")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(c.high)
                Text(text)
                    .font(.caption)
                    .foregroundStyle(c.muted)
            }
        }
    }

    private var message: String? {
        switch feedSource {
        case FeedSource.rules:
            return "Антифрод не отвечает — сейчас используются общие правила. Чувствительность оценки может быть выше."
        case FeedSource.apiCache:
            let when = apiUpdatedAt > 0
                ? Date(timeIntervalSince1970: TimeInterval(apiUpdatedAt) / 1000).formatted(date: .abbreviated, time: .shortened)
                : "ранее"
            return "Антифрод недоступен — показан последний снимок (\(when)). При необходимости обратитесь в поддержку."
        case FeedSource.unavailable:
            return "Антифрод недоступен. Обратитесь к разработчикам или в поддержку."
        default:
            return nil
        }
    }
}
