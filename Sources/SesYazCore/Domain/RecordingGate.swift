import Foundation

/// Стоит ли вообще распознавать запись.
enum RecordingGate {
    enum Verdict: Equatable {
        /// Слишком короткое нажатие — не диктовка.
        case accidental
        /// Записалась одна тишина.
        case silence
        case speech
    }

    /// Меньше 0.25 с звука Whisper не распознает осмысленно.
    static let minSamples = 4_000

    static func verdict(samples: [Float], seconds: Double,
                        minSeconds: Double, silenceThreshold: Float) -> Verdict {
        if seconds < minSeconds || samples.count < minSamples { return .accidental }
        if PCM.rms(samples) < silenceThreshold { return .silence }
        return .speech
    }
}
