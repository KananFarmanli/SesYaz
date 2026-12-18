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

    /// Знакомая путаница: Whisper назвал язык, который почти наверняка значит один из включённых
    /// (турецкий → азербайджанский, украинский → русский). nil — такой путаницы нет.
    static func lookalike(detected: String, enabled: [String]) -> String? {
        guard let guess = lookalikes[detected], enabled.contains(guess) else { return nil }
        return guess
    }

    /// Кусок, распознанный на одном из включённых языков; text — уже почищенный.
    struct Candidate: Equatable {
        let language: String
        let text: String
        let confidence: Double
    }

    /// Какой из вариантов взять, когда Whisper не узнал язык. Определитель языка в Whisper
    /// азербайджанский узнаёт плохо: на настоящей азербайджанской фразе он дал румынскому 41 %,
    /// русскому 6 %, а азербайджанского не было и в первой шестёрке. Зато распознаёт
    /// он его хорошо — и на родном языке речи заметно увереннее (−0.40 против −0.70 у русского).
    /// Пустой вариант (одни «фантазии» на тишине) берётся, только если пусты все.
    static func mostConfident(_ candidates: [Candidate]) -> Candidate? {
        let withText = candidates.filter { !$0.text.isEmpty }
        return (withText.isEmpty ? candidates : withText).max { $0.confidence < $1.confidence }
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
