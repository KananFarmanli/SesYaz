import Foundation

/// Как выбирать язык куска, если включено несколько языков.
enum LanguagePolicy {
    /// Имена языков в ответе whisper-server → коды.
    static let codesByName = [
        "azerbaijani": "az", "russian": "ru", "english": "en",
        "turkish": "tr", "turkmen": "tk", "uzbek": "uz",
        "ukrainian": "uk", "belarusian": "be", "bulgarian": "bg", "serbian": "sr", "macedonian": "mk",
    ]

    /// С чем Whisper обычно путает наши языки.
    static let lookalikes = [
        "tr": "az", "tk": "az", "uz": "az",
        "uk": "ru", "be": "ru", "bg": "ru", "sr": "ru", "mk": "ru",
    ]

    /// Код определённого языка. whisper-server пишет язык полным именем («russian»),
    /// а в настройках и в вероятностях — коды («ru»). Без перевода каждый кусок
    /// считался «чужим» и распознавался второй раз — запись обрабатывалась вдвое дольше.
    static func code(language: String, probabilities: [String: Double]) -> String {
        if let best = probabilities.max(by: { $0.value < $1.value }) {
            return best.key.lowercased()
        }
        let name = language.lowercased()
        return codesByName[name] ?? name
    }

    /// Whisper назвал язык не из включённых: на каком распознать кусок заново, не спрашивая
    /// у сервера вероятности (это ещё ~2 с). Сначала — знакомая путаница (турецкий → азербайджанский),
    /// потом — язык предыдущего куска: на коротких кусках Whisper часто «слышит» английский,
    /// а на деле человек продолжает говорить на том же языке. nil — угадать не из чего.
    static func fallback(detected: String, enabled: [String], previous: String?) -> String? {
        if let guess = lookalikes[detected], enabled.contains(guess) { return guess }
        if let previous, enabled.contains(previous) { return previous }
        return nil
    }

    /// Самый вероятный из включённых языков.
    static func mostLikely(_ probabilities: [String: Double], among enabled: [String]) -> String? {
        enabled.max { (probabilities[$0] ?? 0) < (probabilities[$1] ?? 0) }
    }
}

/// Подсказка для Whisper: своя фраза + словарь терминов + конец предыдущего куска.
enum WhisperPrompt {
    static func build(base: String, vocabulary: [String], context: String) -> String {
        var pieces: [String] = []
        let base = base.trimmingCharacters(in: .whitespacesAndNewlines)
        if !base.isEmpty { pieces.append(base) }
        let words = vocabulary.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        if !words.isEmpty { pieces.append(words.joined(separator: ", ") + ".") }
        let ctx = context.trimmingCharacters(in: .whitespaces)
        if !ctx.isEmpty { pieces.append(ctx) }
        return pieces.joined(separator: " ")
    }
}
