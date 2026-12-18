import Foundation

/// Где на экране показывать индикатор записи.
enum OverlayPosition: String, Codable, CaseIterable, Sendable {
    case bottom, center, top, off

    var title: String {
        switch self {
        case .bottom: return "Внизу экрана"
        case .center: return "По центру экрана"
        case .top: return "Вверху экрана"
        case .off: return "Не показывать"
        }
    }
}

/// Языки речи, которые умеет переключать приложение.
enum SpeechLanguage: String, Codable, CaseIterable, Sendable {
    case az, ru, en

    var title: String {
        switch self {
        case .az: return "Azərbaycanca"
        case .ru: return "Русский"
        case .en: return "English"
        }
    }

    /// Список из настроек → языки в постоянном порядке, без повторов и неизвестных кодов.
    /// Пустой результат = все языки.
    static func normalized<S: Sequence>(_ codes: S) -> [SpeechLanguage] where S.Element == String {
        let set = Set(codes.map { $0.lowercased() })
        let list = allCases.filter { set.contains($0.rawValue) }
        return list.isEmpty ? allCases : list
    }
}

/// На каком языке диктовать: на выбранном (переключатель на панели, в меню, двойное нажатие
/// клавиши записи) или «авто» — язык определяется сам, но только из включённых.
/// С выбранным языком распознавание быстрее и не ошибается с языком.
enum DictationLanguage: Hashable, Codable, Sendable {
    case auto
    case only(SpeechLanguage)

    init?(rawValue: String) {
        let raw = rawValue.lowercased()
        if raw == "auto" {
            self = .auto
        } else if let language = SpeechLanguage(rawValue: raw) {
            self = .only(language)
        } else {
            return nil
        }
    }

    var rawValue: String {
        switch self {
        case .auto: return "auto"
        case .only(let language): return language.rawValue
        }
    }

    /// Короткая подпись на панели: «AZ», «RU», «EN», «АВТО».
    var label: String {
        switch self {
        case .auto: return "АВТО"
        case .only(let language): return language.rawValue.uppercased()
        }
    }

    /// Следующий язык по двойному нажатию: по кругу среди включённых. «Авто» в круг не входит:
    /// переключатель нужен как раз для того, чтобы язык не угадывался.
    func next(among enabled: [SpeechLanguage]) -> DictationLanguage {
        guard let first = enabled.first else { return self }
        guard case .only(let current) = self, let index = enabled.firstIndex(of: current) else {
            return .only(first)
        }
        return .only(enabled[(index + 1) % enabled.count])
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        guard let value = DictationLanguage(rawValue: raw) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Неизвестный язык «\(raw)»")
        }
        self = value
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}

/// На каком языке писать готовый промпт.
enum PromptLanguage: String, Codable, CaseIterable, Sendable {
    case ru, en, same

    var title: String {
        switch self {
        case .ru: return "Русский"
        case .en: return "English"
        case .same: return "Как говорил"
        }
    }
}
