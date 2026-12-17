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
