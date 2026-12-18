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

    init(config: Config, server: WhisperServer) {
        self.config = config
        self.server = server
    }

    var isServerReady: Bool { server.isReady }

    /// Нажали клавишу: модель, выгруженная после простоя, начинает загружаться сразу.
    func warmUp() { server.warmUp() }

    private var languages: [String] { config.activeLanguages.map(\.rawValue) }

    /// Вся запись целиком (без распознавания во время записи или при повторе).
    /// - Выбран один язык (или включён только один): распознаём только на нём.
    /// - Несколько: Whisper сам определяет язык, но только из включённых;
    ///   при splitByPauses запись режется по паузам, и язык определяется у каждого куска.
    func transcribe(samples: [Float]) async throws -> String {
        try await server.withServer { client in try await transcribe(samples, client: client) }
    }

    private func transcribe(_ samples: [Float], client: WhisperClient) async throws -> String {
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
            let piece = try await transcribeChunk(chunk, client: client, context: transcript.context)
            Log.write("Кусок \(index + 1)/\(chunks.count) (\(String(format: "%.1f", PCM.seconds(chunk.count))) с, \(piece.language)): \(piece.text)")
            transcript.add(piece.text)
        }
        return transcript.text
    }

    /// Один кусок, уже вырезанный по паузам (так работает распознавание во время записи).
    func transcribePiece(_ samples: [Float], context: String) async throws -> TranscribedPiece {
        try await server.withServer { client in try await transcribeChunk(samples, client: client, context: context) }
    }

    private func transcribeChunk(_ samples: [Float], client: WhisperClient, context: String) async throws -> TranscribedPiece {
        let languages = self.languages
        let wav = PCM.wavData(samples)
        let prompt = WhisperPrompt.build(base: config.whisperPrompt, vocabulary: config.vocabulary, context: context)

        if languages.count == 1 {
            let text = try await client.inference(wav: wav, language: languages[0], prompt: prompt, mode: .text).text
            return TranscribedPiece(text: TranscriptCleaner.clean(text), language: languages[0])
        }

        // Whisper определяет язык сам; проверяем, что он из включённых.
        // Вероятности всех языков здесь не просим: на них сервер тратит ещё один проход модели (+1 с).
        let first = try await client.inference(wav: wav, language: "auto", prompt: prompt, mode: .verbose)
        let detected = LanguagePolicy.code(language: first.language, probabilities: first.probabilities)
        if languages.contains(detected) {
            return TranscribedPiece(text: TranscriptCleaner.clean(first.text), language: detected)
        }

        // Знакомая путаница (турецкий вместо азербайджанского) — один проход на нужном языке.
        if let guess = LanguagePolicy.lookalike(detected: detected, enabled: languages) {
            Log.write("Whisper решил, что это «\(first.language)», повторяю как «\(guess)»")
            let text = try await client.inference(wav: wav, language: guess, prompt: prompt, mode: .text).text
            return TranscribedPiece(text: TranscriptCleaner.clean(text), language: guess)
        }

        // Язык не узнан: распознаём на каждом включённом и берём тот, где модель увереннее.
        var candidates: [LanguagePolicy.Candidate] = []
        for language in languages {
            let r = try await client.inference(wav: wav, language: language, prompt: prompt, mode: .verbose)
            candidates.append(.init(language: language, text: TranscriptCleaner.clean(r.text),
                                    confidence: r.confidence ?? -.infinity))
        }
        let best = LanguagePolicy.mostConfident(candidates) ?? candidates[0]
        let scores = candidates.map { "\($0.language) \(String(format: "%.2f", $0.confidence))" }.joined(separator: ", ")
        Log.write("Whisper решил, что это «\(first.language)»; уверенность: \(scores) → «\(best.language)»")
        return TranscribedPiece(text: best.text, language: best.language)
    }
}
