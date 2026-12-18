import Foundation

/// HTTP-запросы к whisper-server. Без состояния: можно звать с любого потока.
struct WhisperClient: Sendable {
    let baseURL: URL

    enum Mode: Sendable {
        /// Только текст.
        case text
        /// Текст, определённый язык и уверенность модели (без вероятностей языков — это бесплатно).
        case verbose
        /// Только вероятности языков, без распознавания текста.
        case detectOnly
    }

    struct Result: Sendable, Equatable {
        let text: String
        /// Как его называет whisper-server: полное имя («russian», «azerbaijani»).
        let language: String
        /// Вероятности языков по кодам («ru», «az»).
        let probabilities: [String: Double]
        /// Средний логарифм вероятности токенов текста (ближе к 0 — увереннее). Есть только в `.verbose`.
        let confidence: Double?
    }

    func isHealthy(timeout: TimeInterval = 1.5) async -> Bool {
        var req = URLRequest(url: baseURL.appendingPathComponent("health"))
        req.timeoutInterval = timeout
        do {
            let (_, resp) = try await URLSession.shared.data(for: req)
            return (resp as? HTTPURLResponse)?.statusCode == 200
        } catch {
            return false
        }
    }

    /// Кусок до 28 с распознаётся за 1–3 с; минута — с огромным запасом,
    /// даже если сервер сначала доделывает предыдущие куски.
    static let inferenceTimeout: TimeInterval = 60

    func inference(wav: Data, language: String, prompt: String, mode: Mode) async throws -> Result {
        let boundary = "SesYaz-\(UUID().uuidString)"
        var body = Data()
        func field(_ name: String, _ value: String) {
            body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n".utf8))
        }
        field("response_format", mode == .text ? "json" : "verbose_json")
        field("temperature", "0.0")
        field("temperature_inc", "0.2")
        field("language", language)
        field("no_timestamps", "true")
        field("suppress_non_speech", "true")
        if mode == .detectOnly {
            field("detect_language", "true")
        } else {
            field("no_language_probabilities", "true")
        }
        if !prompt.isEmpty { field("prompt", prompt) }
        body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"speech.wav\"\r\nContent-Type: audio/wav\r\n\r\n".utf8))
        body.append(wav)
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))

        var req = URLRequest(url: baseURL.appendingPathComponent("inference"))
        req.httpMethod = "POST"
        req.timeoutInterval = Self.inferenceTimeout
        req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        req.httpBody = body

        let data: Data
        let resp: URLResponse
        do {
            (data, resp) = try await URLSession.shared.data(for: req)
        } catch let error as URLError where error.code == .timedOut {
            throw AppError("whisper-server не распознал кусок за \(Int(Self.inferenceTimeout)) с. Попробуйте «Перезапустить распознавание» в меню.")
        } catch let error as URLError where error.code != .cancelled {
            throw AppError("whisper-server не отвечает на \(baseURL.absoluteString): \(error.localizedDescription)")
        }
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard code == 200 else {
            let text = String(decoding: data, as: UTF8.self)
            throw AppError("whisper-server ответил \(code): \(text.prefix(300))")
        }
        return try Self.parse(data, requestedLanguage: language)
    }

    /// Ответ /inference (json или verbose_json).
    static func parse(_ data: Data, requestedLanguage: String) throws -> Result {
        struct Token: Decodable {}
        struct Segment: Decodable {
            let avg_logprob: Double?
            let tokens: [Token]?
        }
        struct Response: Decodable {
            let text: String?
            let error: String?
            let language: String?
            let language_probabilities: [String: Double]?
            let segments: [Segment]?
        }
        let r = try JSONDecoder().decode(Response.self, from: data)
        if let err = r.error { throw AppError("Whisper: \(err)") }
        // Уверенность всего текста: средняя по кускам, с весом по числу токенов.
        var weighted = 0.0, tokens = 0.0
        for segment in r.segments ?? [] {
            guard let logprob = segment.avg_logprob else { continue }
            let n = Double(max(segment.tokens?.count ?? 1, 1))
            weighted += logprob * n
            tokens += n
        }
        return Result(text: r.text ?? "",
                      language: (r.language ?? requestedLanguage).lowercased(),
                      probabilities: r.language_probabilities ?? [:],
                      confidence: tokens > 0 ? weighted / tokens : nil)
    }
}
