import SwiftUI

/// «Сводка на главной» — как Android WidgetsScreen: на главной / можно добавить + голос.
struct WidgetsCatalogView: View {
    @EnvironmentObject private var settings: AppSettings
    @Environment(\.petrovichColors) private var c

    @StateObject private var voice = VoiceInputController()
    @State private var voiceHint: String?

    private var onHome: [HomeWidgetKind] { settings.homeWidgets }
    private var available: [HomeWidgetKind] {
        HomeWidgetKind.allCases.filter { !onHome.contains($0) }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text("Что показывать каждый день на главном экране.")
                    .font(.subheadline)
                    .foregroundStyle(c.muted)

                SurfaceCard {
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Сказать, что добавить")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(c.ink)
                            Text(voiceHint ?? "«расход», «простой», «пробег», «молча»…")
                                .font(.caption)
                                .foregroundStyle(c.muted)
                        }
                        Spacer()
                        Button {
                            Task { await toggleVoice() }
                        } label: {
                            Image(systemName: voice.isListening ? "stop.circle.fill" : "mic.circle.fill")
                                .font(.system(size: 32))
                                .foregroundStyle(voice.isListening ? c.high : c.accent)
                        }
                    }
                    if let err = voice.errorText {
                        Text(err).font(.caption2).foregroundStyle(c.med)
                    }
                }

                if !onHome.isEmpty {
                    SectionLabel(text: "На главной")
                    ForEach(onHome) { kind in
                        SurfaceCard {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(kind.title)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(c.ink)
                                    Text(kind.subtitle)
                                        .font(.caption)
                                        .foregroundStyle(c.muted)
                                }
                                Spacer()
                                Button("Убрать") {
                                    settings.setHomeWidgetVisible(kind, enabled: false)
                                }
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(c.high)
                            }
                        }
                    }
                }

                if !available.isEmpty {
                    SectionLabel(text: "Можно добавить")
                    ForEach(available) { kind in
                        SurfaceCard {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(kind.title)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(c.ink)
                                    Text(kind.subtitle)
                                        .font(.caption)
                                        .foregroundStyle(c.muted)
                                }
                                Spacer()
                                Button {
                                    settings.setHomeWidgetVisible(kind, enabled: true)
                                } label: {
                                    Image(systemName: "plus")
                                        .font(.headline.weight(.bold))
                                        .foregroundStyle(c.onAccent)
                                        .frame(width: 32, height: 32)
                                        .background(c.accent)
                                        .clipShape(Circle())
                                }
                            }
                        }
                    }
                }
            }
            .padding(16)
            .petrovichTabScrollInset()
        }
        .background(c.bg.ignoresSafeArea())
        .navigationTitle("Сводка на главной")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: voice.transcript) { _, text in
            guard !text.isEmpty, !voice.isListening else { return }
            applyVoice(text)
        }
    }

    private func toggleVoice() async {
        if voice.isListening {
            voice.stop()
            return
        }
        voiceHint = "Слушаю…"
        await voice.start()
    }

    private func applyVoice(_ phrase: String) {
        guard let kind = Self.bestMatch(phrase) else {
            voiceHint = "Не распознал «\(phrase)». Попробуйте «расход» или «простой»."
            return
        }
        settings.setHomeWidgetVisible(kind, enabled: true)
        voiceHint = "Добавил: \(kind.title)"
    }

    /// Как Android WidgetsScreen.bestMatch — ключевые слова → виджет.
    static func bestMatch(_ phrase: String) -> HomeWidgetKind? {
        let p = phrase.lowercased()
        let rules: [(HomeWidgetKind, [String])] = [
            (.fuel, ["расход", "топлив", "литры", "жжёт"]),
            (.fuelTrucks, ["грузов", "фуры", "камаз"]),
            (.idle, ["простой", "холост", "мотором"]),
            (.mileage, ["пробег", "километр", "км"]),
            (.refuels, ["заправк"]),
            (.alarms, ["тревог", "подтверд"]),
            (.overconsumers, ["перерасход", "жру"]),
            (.offline, ["молч", "связи", "offline", "без связи"]),
            (.standing, ["стоят", "без движения"]),
        ]
        for (kind, keys) in rules {
            if keys.contains(where: { p.contains($0) }) { return kind }
        }
        return nil
    }
}
