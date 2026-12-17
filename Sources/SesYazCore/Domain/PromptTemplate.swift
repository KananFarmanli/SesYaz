import Foundation

/// Текст запроса к модели, которая превращает расшифровку в промпт, и чистка её ответа.
enum PromptTemplate {
    /// Начало сообщения с расшифровкой. Прогрев модели отправляет его заранее,
    /// чтобы Ollama уже держала в кэше системный промпт и это начало.
    static let userPrefix = "Расшифровка речи:\n<<<\n"

    static func userMessage(_ transcript: String) -> String {
        userPrefix + transcript + "\n>>>"
    }

    static func systemPrompt(language: PromptLanguage, custom: String) -> String {
        let custom = custom.trimmingCharacters(in: .whitespacesAndNewlines)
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
        - \(languageRule(language))
        - Выведи только готовый промпт: без вступления, без пояснений, без кавычек и без блоков кода вокруг всего текста.
        """
    }

    static func languageRule(_ language: PromptLanguage) -> String {
        switch language {
        case .en:
            return "Write the final prompt in English (translate Russian and Azerbaijani parts)."
        case .same:
            return "Пиши на том языке, на котором человек в основном говорил. Не переводи без необходимости."
        case .ru:
            return "Пиши готовый промпт на русском языке. Азербайджанские фрагменты переведи на русский по смыслу."
        }
    }

    /// Сколько токенов модели можно написать. Промпт не длиннее расшифровки,
    /// а токен — это несколько букв, так что «по токену на букву» — запас с лихвой.
    /// Без потолка зациклившаяся модель пишет, пока не кончится таймаут (минуты).
    static func maxTokens(for transcript: String) -> Int {
        min(1_500, max(256, transcript.count))
    }

    static func cleanOutput(_ raw: String) -> String {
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
