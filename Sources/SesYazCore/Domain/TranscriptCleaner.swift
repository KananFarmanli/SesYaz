import Foundation

/// Чистит то, что вернул Whisper: служебные пометки и «фантазии» на тишине.
enum TranscriptCleaner {
    /// Фразы, которые Whisper «придумывает» на тишине (выучил из субтитров YouTube).
    static let hallucinations: [String] = [
        "продолжение следует",
        "спасибо за просмотр",
        "подписывайтесь на канал",
        "субтитры сделал dimatorzok",
        "субтитры создавал dimatorzok",
        "редактор субтитров",
        "abunə olun",
        "izlədiyiniz üçün təşəkkürlər",
        "altyazı",
        "thanks for watching",
        "please subscribe",
    ]

    static func clean(_ raw: String) -> String {
        var text = raw
        // Убираем пометки вроде [музыка], [BLANK_AUDIO].
        text = text.replacingOccurrences(of: "\\[[^\\]]*\\]", with: " ", options: .regularExpression)
        text = text.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)

        let bare = fold(text).trimmingCharacters(in: .punctuationCharacters.union(.whitespaces))
        if bare.contains("dimatorzok") { return "" }
        if foldedHallucinations.contains(where: { bare == $0 || bare.hasPrefix($0) && bare.count < $0.count + 4 }) {
            return ""
        }
        return text
    }

    /// Без регистра и диакритики. Простое lowercased() превращает азербайджанскую «İ»
    /// в «i» с отдельной точкой сверху, и «İzlədiyiniz…» не совпадало со списком.
    private static func fold(_ s: String) -> String {
        s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }

    private static let foldedHallucinations = hallucinations.map(fold)
}

/// Собирает текст по кускам и помнит конец сказанного — подсказку Whisper для следующего куска.
struct TranscriptAccumulator {
    /// Сколько символов уже распознанного текста отдавать Whisper как контекст.
    static let contextLength = 220

    private(set) var parts: [String] = []
    private(set) var context = ""

    mutating func add(_ text: String) {
        guard !text.isEmpty else { return }
        parts.append(text)
        context = String((context + " " + text).suffix(Self.contextLength))
            .trimmingCharacters(in: .whitespaces)
    }

    var text: String { TranscriptCleaner.clean(parts.joined(separator: " ")) }
}
