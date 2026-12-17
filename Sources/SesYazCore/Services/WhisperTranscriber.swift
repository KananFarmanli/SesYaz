import Foundation

/// Текст куска и язык, на котором он в итоге распознан («ru», «az»…).
struct TranscribedPiece: Sendable {
    let text: String
    let language: String
}

/// То, что умеет распознавать куски записи. Протокол — чтобы LiveTranscription можно было
/// проверять тестами без настоящего whisper-server.
@MainActor
protocol PieceTranscriber: AnyObject {
    /// context — конец уже распознанного текста, чтобы Whisper продолжал в том же духе.
    func transcribePiece(_ samples: [Float], context: String) async throws -> TranscribedPiece
}

/// Распознавание речи через локальный whisper.cpp с выбором языка по кускам.
@MainActor
final class WhisperTranscriber: PieceTranscriber {
    var config: Config
    private let server: WhisperServer
    /// Язык последнего распознанного куска. Если Whisper назвал язык не из включённых,
    /// кусок перераспознаётся на нём, а не после ещё одного прохода «какой это язык» (~2 с).
    private var lastLanguage: String?

    init(config: Config, server: WhisperServer) {
        self.config = config
        self.server = server
    }

    var isServerReady: Bool { server.isReady }

    private var languages: [String] { config.enabledLanguages.map(\.rawValue) }

    /// Вся запись целиком (без распознавания во время записи или при повторе).
    /// - Один включённый язык: распознаём только на нём.
    /// - Несколько: Whisper сам определяет язык, но только из включённых;
    ///   при splitByPauses запись режется по паузам, и язык определяется у каждого куска.
    func transcribe(samples: [Float]) async throws -> String {
        try await server.ensureRunning()
        let chunks: [[Float]]
        if languages.count > 1 && config.splitByPauses {
            chunks = Segmenter.split(samples,
                                     minPauseMs: config.minPauseMs,
                                     minSegmentSeconds: config.minSegmentSeconds,
                                     silenceFloor: config.silenceRMSThreshold)
        } else {
            chunks = [samples]
        }

        var transcript = TranscriptAccumulator()
        for (index, chunk) in chunks.enumerated() {
            let piece = try await transcribeChunk(chunk, context: transcript.context)
            Log.write("Кусок \(index + 1)/\(chunks.count) (\(String(format: "%.1f", PCM.seconds(chunk.count))) с, \(piece.language)): \(piece.text)")
            transcript.add(piece.text)
        }
        return transcript.text
    }

    /// Один кусок, уже вырезанный по паузам (так работает распознавание во время записи).
    func transcribePiece(_ samples: [Float], context: String) async throws -> TranscribedPiece {
        try await server.ensureRunning()
        return try await transcribeChunk(samples, context: context)
    }

    private func transcribeChunk(_ samples: [Float], context: String) async throws -> TranscribedPiece {
        let client = server.client
        let languages = self.languages
        let wav = PCM.wavData(samples)
        let prompt = WhisperPrompt.build(base: config.whisperPrompt, vocabulary: config.vocabulary, context: context)

        if languages.count == 1 {
            let text = try await client.inference(wav: wav, language: languages[0], prompt: prompt, mode: .text).text
            return TranscribedPiece(text: TranscriptCleaner.clean(text), language: languages[0])
        }

        // Whisper определяет язык сам; проверяем, что он из включённых.
        // Вероятности всех языков здесь не просим: на них сервер тратит ещё один проход модели (+1 с).
        let first = try await client.inference(wav: wav, language: "auto", prompt: prompt, mode: .textAndLanguage)
        let detected = LanguagePolicy.code(language: first.language, probabilities: first.probabilities)
        if languages.contains(detected) {
            lastLanguage = detected
            return TranscribedPiece(text: TranscriptCleaner.clean(first.text), language: detected)
        }

        // Язык не из включённых (азербайджанский принят за турецкий, короткий русский кусок — за английский).
        // Берём «родственный» язык или язык предыдущего куска; спрашиваем вероятности, только если угадать не из чего.
        let best: String
        if let guess = LanguagePolicy.fallback(detected: detected, enabled: languages, previous: lastLanguage) {
            best = guess
        } else {
            let probe = try await client.inference(wav: wav, language: "auto", prompt: "", mode: .detectOnly)
            best = LanguagePolicy.mostLikely(probe.probabilities, among: languages) ?? languages[0]
        }
        Log.write("Whisper решил, что это «\(first.language)», повторяю как «\(best)»")
        let text = try await client.inference(wav: wav, language: best, prompt: prompt, mode: .text).text
        lastLanguage = best
        return TranscribedPiece(text: TranscriptCleaner.clean(text), language: best)
    }
}
