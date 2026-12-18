import Foundation

/// Превращает сырую расшифровку в аккуратный структурированный промпт.
/// Работает на локальной модели через Ollama — бесплатно и без интернета.
@MainActor
final class OllamaClient {
    var config: Config
    /// Сейчас идёт запрос (пока он идёт, модель не выгружаем).
    private(set) var isBusy = false

    /// Обычно промпт пишется за 2–10 с (плюс загрузка модели, если она выгружена).
    /// Дольше полутора минут ждать незачем: за это время человек уже сам бы всё набрал.
    private static let requestTimeout: TimeInterval = 90

    init(config: Config) { self.config = config }

    private var baseURL: URL {
        URL(string: config.ollamaURL) ?? URL(string: "http://127.0.0.1:11434")!
    }

    private var systemPrompt: String {
        PromptTemplate.systemPrompt(language: config.promptLanguage, custom: config.customSystemPrompt)
    }

    /// Заранее загружает модель в память и считает системный промпт: первый промпт после
    /// загрузки не тратит на это ~0.5 с. Зовётся, как только зажали Fn+Shift.
    func warmUp() {
        let body: [String: Any] = [
            "model": config.ollamaModel,
            "stream": false,
            // Модель должна дожить до конца записи, даже если ollamaKeepAlive короче (1m, 0):
            // запись бывает до maxRecordingSeconds. Свой срок ставит уже сам промпт.
            "keep_alive": "\(Int(config.maxRecordingSeconds) + 60)s",
            "options": ["num_predict": 1, "temperature": 0.2],
            "messages": [
                ["role": "system", "content": systemPrompt],
                ["role": "user", "content": PromptTemplate.userPrefix],
            ],
        ]
        send("api/chat", body, timeout: 120)
    }

    /// Выгружает модель из памяти (Mac просит память). Если идёт запрос — не трогаем.
    func unloadIfIdle() {
        guard !isBusy else { return }
        send("api/generate", ["model": config.ollamaModel, "keep_alive": 0], timeout: 5)
        Log.write("Мало памяти: выгружаю \(config.ollamaModel) из Ollama")
    }

    private func send(_ path: String, _ body: [String: Any], timeout: TimeInterval) {
        var req = URLRequest(url: baseURL.appendingPathComponent(path))
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.timeoutInterval = timeout
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        URLSession.shared.dataTask(with: req).resume()
    }

    /// Модели, скачанные в Ollama. nil — Ollama не запущена.
    func installedModels() async -> [String]? {
        var req = URLRequest(url: baseURL.appendingPathComponent("api/tags"))
        req.timeoutInterval = 2
        struct Tags: Decodable {
            struct Model: Decodable { let name: String }
            let models: [Model]?
        }
        guard let (data, _) = try? await URLSession.shared.data(for: req),
              let tags = try? JSONDecoder().decode(Tags.self, from: data) else { return nil }
        return (tags.models ?? []).map(\.name).sorted()
    }

    func structure(_ transcript: String) async throws -> String {
        isBusy = true
        defer { isBusy = false }
        do {
            return try await request(transcript, disableThinking: true)
        } catch let e as ThinkUnsupported {
            Log.write("Модель не принимает think=false, повторяю без него: \(e.body.prefix(200))")
            return try await request(transcript, disableThinking: false)
        }
    }

    private struct ThinkUnsupported: Error { let body: String }

    private func request(_ transcript: String, disableThinking: Bool) async throws -> String {
        let model = config.ollamaModel
        var body: [String: Any] = [
            "model": model,
            "stream": false,
            "keep_alive": config.ollamaKeepAlive,
            "options": [
                "temperature": 0.2,
                "num_predict": PromptTemplate.maxTokens(for: transcript),
            ],
            "messages": [
                ["role": "system", "content": systemPrompt],
                ["role": "user", "content": PromptTemplate.userMessage(transcript)],
            ],
        ]
        // Без этого qwen3 сначала «думает» вслух: ~30 с вместо ~2 с.
        if disableThinking { body["think"] = false }

        var req = URLRequest(url: baseURL.appendingPathComponent("api/chat"))
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.timeoutInterval = Self.requestTimeout
        req.httpBody = try JSONSerialization.data(withJSONObject: body)

        let data: Data
        let resp: URLResponse
        do {
            (data, resp) = try await URLSession.shared.data(for: req)
        } catch let error as URLError {
            switch error.code {
            case .cancelled:
                throw CancellationError()
            case .timedOut:
                throw AppError("Ollama не успела написать промпт за \(Int(Self.requestTimeout)) с. Попробуйте модель поменьше (меню → «Модель для промптов»).")
            case .cannotConnectToHost, .cannotFindHost, .networkConnectionLost:
                throw AppError("Ollama не запущена (\(baseURL.absoluteString)). Запустите её: brew services start ollama или приложение Ollama.")
            default:
                throw AppError("Ollama: \(error.localizedDescription)")
            }
        }
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        let raw = String(decoding: data, as: UTF8.self)
        if code != 200 {
            if disableThinking && raw.lowercased().contains("think") {
                throw ThinkUnsupported(body: raw)
            }
            if code == 404 && raw.lowercased().contains("not found") {
                throw AppError("В Ollama нет модели \(model). Выполните в терминале: ollama pull \(model)")
            }
            throw AppError("Ollama ответила \(code): \(raw.prefix(300))")
        }

        struct Response: Decodable {
            struct Message: Decodable { let content: String? }
            let message: Message?
            let error: String?
            let done_reason: String?
        }
        let r = try JSONDecoder().decode(Response.self, from: data)
        if let err = r.error { throw AppError("Ollama: \(err)") }
        // Упёрлась в лимит длины — значит, зациклилась: такой текст вставлять нельзя.
        if r.done_reason == "length" {
            throw AppError("Модель \(model) зациклилась и не закончила промпт.")
        }
        let text = PromptTemplate.cleanOutput(r.message?.content ?? "")
        guard !text.isEmpty else { throw AppError("Модель вернула пустой ответ.") }
        return text
    }
}
