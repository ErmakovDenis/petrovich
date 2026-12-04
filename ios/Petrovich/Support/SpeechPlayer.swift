import Foundation
import AVFoundation
import Combine

/// Озвучка доклада с прогрессом и скоростью — как Android `Speaker` / `PlayerCard`.
@MainActor
final class SpeechPlayer: NSObject, ObservableObject, AVSpeechSynthesizerDelegate {
    @Published private(set) var speaking = false
    @Published private(set) var progress: Double = 0
    @Published private(set) var rate: Float = 1
    @Published private(set) var available = true

    private let synthesizer = AVSpeechSynthesizer()
    private var tick: Timer?
    private var startedAt: Date?
    private var duration: TimeInterval = 4
    private var textLength = 0

    override init() {
        super.init()
        synthesizer.delegate = self
        available = AVSpeechSynthesisVoice(language: "ru-RU") != nil
            || !(AVSpeechSynthesisVoice.speechVoices().isEmpty)
    }

    func speak(_ text: String) {
        stop()
        let utter = AVSpeechUtterance(string: text)
        utter.voice = AVSpeechSynthesisVoice(language: "ru-RU")
            ?? AVSpeechSynthesisVoice.speechVoices().first
        utter.rate = AVSpeechUtteranceDefaultSpeechRate * 0.95 * rate
        textLength = text.count
        duration = max(4, Double(text.count) * 0.055 / Double(rate))
        progress = 0
        speaking = true
        startedAt = Date()
        synthesizer.speak(utter)
        startTick()
    }

    func stop() {
        synthesizer.stopSpeaking(at: .immediate)
        speaking = false
        progress = 0
        startedAt = nil
        tick?.invalidate()
        tick = nil
    }

    func toggle(_ text: String) {
        if speaking { stop() } else { speak(text) }
    }

    func cycleRate() {
        let options: [Float] = [0.75, 1, 1.25, 1.5]
        if let i = options.firstIndex(of: rate) {
            rate = options[(i + 1) % options.count]
        } else {
            rate = 1
        }
        if speaking, let startedAt {
            // Перезапуск с новой скоростью не делаем mid-utterance — только метка для UI.
            duration = max(4, Double(textLength) * 0.055 / Double(rate))
            let elapsed = Date().timeIntervalSince(startedAt)
            progress = min(1, elapsed / duration)
        }
    }

    var elapsedLabel: String {
        let total = Int(duration)
        let cur = Int(progress * duration)
        return "\(mmss(cur)) / \(mmss(total))"
    }

    var rateLabel: String {
        rate == rate.rounded() ? "\(Int(rate))×" : String(format: "%.2g×", rate)
    }

    private func mmss(_ s: Int) -> String {
        String(format: "%d:%02d", s / 60, s % 60)
    }

    private func startTick() {
        tick?.invalidate()
        tick = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.speaking, let startedAt = self.startedAt else { return }
                let elapsed = Date().timeIntervalSince(startedAt)
                self.progress = min(1, elapsed / self.duration)
            }
        }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor in
            self.speaking = false
            self.progress = 1
            self.tick?.invalidate()
            self.tick = nil
        }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        Task { @MainActor in
            self.speaking = false
            self.tick?.invalidate()
            self.tick = nil
        }
    }
}
