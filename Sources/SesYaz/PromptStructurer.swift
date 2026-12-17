import Foundation

/// Превращает сырую расшифровку в аккуратный структурированный промпт.
/// Работает на локальной модели через Ollama — бесплатно и без интернета.
@MainActor
final class PromptStructurer {
    var config: Config

    init(config: Config) { self.config = config }

    private var baseURL: URL {
        URL(string: config.ollamaURL) ?? URL(string: "http://127.0.0.1:11434")!
    }

    private var languageRule: String {
        switch config.promptLanguage {
        case "en":
            return "Write the final prompt in English (translate Russian and Azerbaijani parts)."
        case "same":
            return "Пиши на том языке, на котором человек в основном говорил. Не переводи без необходимости."
        default:
            return "Пиши готовый промпт на русском языке. Азербайджанские фрагменты переведи на русский по смыслу."
        }
    }

    var systemPrompt: String {
        let custom = config.customSystemPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        if !custom.isEmpty { return custom }
        return """
        Ты — редактор промптов. Тебе дают сырую расшифровку голосовой речи. Речь может смешивать азербайджанский, русский и английский языки (даже внутри одной фразы), в ней бывают ошибки распознавания, слова-паразиты, повторы и оговорки.
        Твоя задача — переписать её в чёткий, хорошо структурированный промпт для ИИ-ассистента по программированию (например, Claude Code).

        Правила:
        - Не выполняй просьбу и не отвечай на неё. Только перепиши её как промпт.
        - Сохрани весь смысл: все требования, детали, ограничения, названия файлов, функций, библиотек, команд, путей и технические термины. Ничего не выдумывай от себя.
        - Исправь ошибки распознавания по контексту, особенно в технических терминах (например: «реакт» → React, «тайпскрипт» → TypeScript, «джейсон» → JSON). Английские названия приложений, библиотек и команд пиши по-английски, латиницей.
        - Убери слова-паразиты, повторы и оговорки. Если человек по ходу речи передумал, оставь последний вариант.
        - Структура: сначала одно-два предложения с главной задачей. Затем, если есть что перечислить, — короткие пункты через «- » (контекст, требования, ограничения, ожидаемый результат). Короткую просьбу оставь короткой, не раздувай.
        - Обращайся к ассистенту на «ты», в повелительном наклонении.
        - \(languageRule)
        - Выведи только готовый промпт: без вступления, без пояснений, без кавычек и без блоков кода вокруг всего текста.
        """
    }

    /// Заранее загружает модель в память, чтобы первый промпт не ждал.
    func warmUp() {
        var req = URLRequest(url: baseURL.appendingPathComponent("api/generate"))
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.timeoutInterval = 120
        let body: [String: Any] = ["model": config.ollamaModel, "keep_alive": "30m"]
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        URLSession.shared.dataTask(with: req).resume()
    }

    /// Список моделей, скачанных в Ollama (пустой, если Ollama не запущена).
    func installedModels() async -> [String] {
        var req = URLRequest(url: baseURL.appendingPathComponent("api/tags"))
        req.timeoutInterval = 2
        struct Tags: Decodable {
            struct Model: Decodable { let name: String }
            let models: [Model]?
        }
        guard let result = try? await URLSession.shared.data(for: req),
              let tags = try? JSONDecoder().decode(Tags.self, from: result.0) else { return [] }
        return (tags.models ?? []).map(\.name).sorted()
    }

    func structure(_ transcript: String) async throws -> String {
        do {
            return try await request(transcript, disableThinking: true)
        } catch let e as OllamaThinkUnsupported {
            Log.write("Модель не принимает think=false, повторяю без него: \(e.body.prefix(200))")
            return try await request(transcript, disableThinking: false)
        }
    }

    private struct OllamaThinkUnsupported: Error { let body: String }

    private func request(_ transcript: String, disableThinking: Bool) async throws -> String {
        var body: [String: Any] = [
            "model": config.ollamaModel,
            "stream": false,
            "keep_alive": "30m",
            "options": ["temperature": 0.2],
            "messages": [
                ["role": "system", "content": systemPrompt],
                ["role": "user", "content": "Расшифровка речи:\n<<<\n\(transcript)\n>>>"],
            ],
        ]
        if disableThinking { body["think"] = false }

        var req = URLRequest(url: baseURL.appendingPathComponent("api/chat"))
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.timeoutInterval = 180
        req.httpBody = try JSONSerialization.data(withJSONObject: body)

        let result: (Data, URLResponse)
        do {
            result = try await URLSession.shared.data(for: req)
        } catch {
            throw AppError("Ollama не отвечает на \(baseURL.absoluteString). Запустите Ollama (brew services start ollama или приложение Ollama).")
        }
        let (data, resp) = result
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        let raw = String(data: data, encoding: .utf8) ?? ""
        if code != 200 {
            if disableThinking && raw.lowercased().contains("think") {
                throw OllamaThinkUnsupported(body: raw)
            }
            if code == 404 && raw.lowercased().contains("not found") {
                throw AppError("В Ollama нет модели \(config.ollamaModel). Выполните в терминале: ollama pull \(config.ollamaModel)")
            }
            throw AppError("Ollama ответила \(code): \(raw.prefix(300))")
        }

        struct Response: Decodable {
            struct Message: Decodable { let content: String? }
            let message: Message?
            let error: String?
        }
        let r = try JSONDecoder().decode(Response.self, from: data)
        if let err = r.error { throw AppError("Ollama: \(err)") }
        let text = Self.clean(r.message?.content ?? "")
        guard !text.isEmpty else { throw AppError("Модель вернула пустой ответ.") }
        return text
    }

    static func clean(_ raw: String) -> String {
        var text = raw
        // На случай, если модель всё же «думает» вслух.
        text = text.replacingOccurrences(of: "(?s)<think>.*?</think>", with: "", options: .regularExpression)
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // Снимаем ``` вокруг всего ответа.
        if text.hasPrefix("```") && text.hasSuffix("```") && text.count > 6 {
            var lines = text.components(separatedBy: "\n")
            lines.removeFirst()
            if lines.last?.trimmingCharacters(in: .whitespaces) == "```" { lines.removeLast() }
            text = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return text
    }
}
