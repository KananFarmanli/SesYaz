import Foundation

/// Все настройки приложения. Хранятся в ~/Library/Application Support/SesYaz/config.json.
struct Config: Codable, Equatable, Sendable {
    /// Версия формата файла: по ней старые значения по умолчанию переводятся в новые один раз.
    static let currentSchema = 2
    var schemaVersion = Config.currentSchema

    // --- Распознавание (whisper.cpp) ---
    var whisperServerPath = "/opt/homebrew/bin/whisper-server"
    /// По умолчанию самая точная модель large-v3. Быстрее, но слабее на азербайджанском: large-v3-turbo.
    var whisperModelPath = "~/Library/Application Support/SesYaz/models/ggml-large-v3.bin"
    var whisperHost = "127.0.0.1"
    var whisperPort = 8178
    var whisperThreads = 6
    /// Запускать whisper-server автоматически вместе с приложением.
    var startWhisperServer = true
    /// Через сколько минут без диктовки выгружать модель из памяти (~3.5 ГБ у large-v3).
    /// Следующее нажатие клавиши загрузит её снова — пока вы говорите. 0 — держать всегда.
    var whisperUnloadMinutes = 10.0
    /// Включённые языки: "az", "ru", "en" в любом сочетании. Они же — кнопки переключателя на панели.
    var enabledLanguages = SpeechLanguage.allCases
    /// На каком языке диктовать: "az", "ru", "en" — только на нём; "auto" — язык определяется сам
    /// среди enabledLanguages.
    var dictationLanguage = DictationLanguage.auto
    /// Резать запись по паузам: куски распознаются ещё во время записи,
    /// а при нескольких языках у каждого куска язык определяется отдельно.
    var splitByPauses = true
    /// Пауза (мс), по которой можно разрезать запись. 500 мс — примерно конец фразы;
    /// короче — режет посреди фразы, и Whisper теряет смысл.
    var minPauseMs = 500
    /// Куски короче этого (сек.) склеиваются с соседними: на коротких Whisper ошибается чаще.
    var minSegmentSeconds = 3.0
    /// Своя подсказка для Whisper (необязательно). Пишите сюда так, как говорите сами,
    /// без переводов одной фразы на несколько языков: Whisper повторяет стиль подсказки,
    /// и если в ней фраза идёт с переводом, он начинает сам переводить вашу речь.
    var whisperPrompt = ""
    /// Слова и названия, которые часто говорите (особенно английские): Whisper будет писать их правильно.
    var vocabulary = ["Claude Code", "VS Code", "React", "TypeScript", "JavaScript", "Node.js", "GitHub", "npm", "API", "frontend", "backend", "deploy"]

    // --- Промпт (Ollama) ---
    var ollamaURL = "http://127.0.0.1:11434"
    var ollamaModel = "qwen3:8b"
    /// Сколько Ollama держит модель в памяти после промпта: "10m", "1h", "0" — сразу выгружать.
    /// Модель занимает ~5 ГБ; на 16 ГБ памяти долгое удержание загоняет Mac в swap.
    var ollamaKeepAlive = "10m"
    var promptLanguage = PromptLanguage.ru
    /// Если не пусто — заменяет встроенную инструкцию для модели.
    var customSystemPrompt = ""

    // --- Клавиши и поведение ---
    var triggerKey = TriggerKey.fn
    var structureModifier = StructureModifier.shift
    /// Короче этого (сек.) — считаем случайным нажатием.
    var minRecordingSeconds = 0.4
    /// Дольше этого (сек.) запись останавливается сама: на случай, если отпускание клавиши потерялось.
    var maxRecordingSeconds = 300.0
    /// Ниже этой громкости (RMS) запись считается тишиной.
    var silenceRMSThreshold: Float = 0.003
    var restoreClipboard = true
    var pressEnterAfterPaste = false
    var playSounds = true
    /// Где показывать панель: bottom, center, top или off.
    var overlayPosition = OverlayPosition.bottom
    /// Панель видна всегда (маленькая), а при записи раскрывается. false — только во время записи.
    var overlayAlwaysVisible = true
    /// Сколько последних записей хранить (звук + что распознано) в папке recordings. 0 — не хранить.
    var keepRecordings = 0

    init() {}

    /// Читает файл «мягко»: чего нет — берётся по умолчанию, неверное поле не ломает остальные.
    /// Поля с неверным типом записываются в ConfigDecodingIssues из decoder.userInfo.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let issues = decoder.userInfo[.configIssues] as? ConfigDecodingIssues
        let d = Config()
        func v<T: Decodable>(_ key: CodingKeys, _ def: T) -> T {
            guard c.contains(key) else { return def }
            do {
                return try c.decodeIfPresent(T.self, forKey: key) ?? def
            } catch {
                issues?.add(key.stringValue)
                return def
            }
        }
        let schema = v(.schemaVersion, 1)
        schemaVersion = Config.currentSchema
        whisperServerPath = v(.whisperServerPath, d.whisperServerPath)
        whisperModelPath = v(.whisperModelPath, d.whisperModelPath)
        whisperHost = v(.whisperHost, d.whisperHost)
        whisperPort = v(.whisperPort, d.whisperPort)
        whisperThreads = v(.whisperThreads, d.whisperThreads)
        startWhisperServer = v(.startWhisperServer, d.startWhisperServer)
        whisperUnloadMinutes = v(.whisperUnloadMinutes, d.whisperUnloadMinutes)
        // Языки — списком строк: незнакомый код не должен сбрасывать весь список.
        enabledLanguages = SpeechLanguage.normalized(v(.enabledLanguages, d.enabledLanguages.map(\.rawValue)))
        dictationLanguage = v(.dictationLanguage, d.dictationLanguage)
        splitByPauses = v(.splitByPauses, d.splitByPauses)
        minPauseMs = v(.minPauseMs, d.minPauseMs)
        minSegmentSeconds = v(.minSegmentSeconds, d.minSegmentSeconds)
        whisperPrompt = v(.whisperPrompt, d.whisperPrompt)
        vocabulary = v(.vocabulary, d.vocabulary)
        ollamaURL = v(.ollamaURL, d.ollamaURL)
        ollamaModel = v(.ollamaModel, d.ollamaModel)
        ollamaKeepAlive = v(.ollamaKeepAlive, d.ollamaKeepAlive)
        promptLanguage = v(.promptLanguage, d.promptLanguage)
        customSystemPrompt = v(.customSystemPrompt, d.customSystemPrompt)
        triggerKey = v(.triggerKey, d.triggerKey)
        structureModifier = v(.structureModifier, d.structureModifier)
        minRecordingSeconds = v(.minRecordingSeconds, d.minRecordingSeconds)
        maxRecordingSeconds = v(.maxRecordingSeconds, d.maxRecordingSeconds)
        silenceRMSThreshold = v(.silenceRMSThreshold, d.silenceRMSThreshold)
        restoreClipboard = v(.restoreClipboard, d.restoreClipboard)
        pressEnterAfterPaste = v(.pressEnterAfterPaste, d.pressEnterAfterPaste)
        playSounds = v(.playSounds, d.playSounds)
        overlayPosition = v(.overlayPosition, d.overlayPosition)
        overlayAlwaysVisible = v(.overlayAlwaysVisible, d.overlayAlwaysVisible)
        keepRecordings = v(.keepRecordings, d.keepRecordings)

        if schema < 2 { migrateFromSchema1() }
    }

    /// Старая подсказка по умолчанию — из-за неё Whisper дописывал переводы на английский.
    static let legacyWhisperPrompt = "Salam! Bu gün layihə üzərində işləyirəm. Привет, сегодня работаю над проектом. Let's open the app and fix the bug. Mən deyirəm, что надо поправить код в VS Code."

    /// Файлы без schemaVersion писала старая версия: её значения по умолчанию
    /// (пауза 300 мс, кусок 1.5 с, подсказка с переводами) резали речь на обрывки.
    /// Меняем их один раз; после этого выбор пользователя не трогаем.
    private mutating func migrateFromSchema1() {
        let d = Config()
        if minPauseMs == 300 { minPauseMs = d.minPauseMs }
        if minSegmentSeconds == 1.5 { minSegmentSeconds = d.minSegmentSeconds }
        if whisperPrompt == Config.legacyWhisperPrompt { whisperPrompt = d.whisperPrompt }
    }

    // MARK: - Проверка значений

    /// Исправляет невозможные значения (порт −1, пустой хост, ноль потоков…) на разумные.
    /// Возвращает имена исправленных полей.
    @discardableResult
    mutating func validate() -> [String] {
        let d = Config()
        var fixed: [String] = []
        func fix<T: Equatable>(_ name: String, _ value: inout T, _ corrected: T) {
            if value != corrected {
                value = corrected
                fixed.append(name)
            }
        }
        func clamp<T: Comparable>(_ v: T, _ lo: T, _ hi: T) -> T { min(max(v, lo), hi) }

        let host = whisperHost.trimmingCharacters(in: .whitespacesAndNewlines)
        fix("whisperHost", &whisperHost, host.isEmpty ? d.whisperHost : host)
        fix("whisperPort", &whisperPort, (1...65_535).contains(whisperPort) ? whisperPort : d.whisperPort)
        fix("whisperThreads", &whisperThreads,
            clamp(whisperThreads, 1, max(1, ProcessInfo.processInfo.activeProcessorCount)))
        fix("whisperUnloadMinutes", &whisperUnloadMinutes, clamp(whisperUnloadMinutes, 0, 24 * 60))
        fix("minPauseMs", &minPauseMs, clamp(minPauseMs, 100, 5_000))
        fix("minSegmentSeconds", &minSegmentSeconds, clamp(minSegmentSeconds, 0.5, 25))
        fix("minRecordingSeconds", &minRecordingSeconds, clamp(minRecordingSeconds, 0, 5))
        fix("maxRecordingSeconds", &maxRecordingSeconds, clamp(maxRecordingSeconds, 10, 3_600))
        fix("silenceRMSThreshold", &silenceRMSThreshold, clamp(silenceRMSThreshold, 0, 0.2))
        fix("keepRecordings", &keepRecordings, clamp(keepRecordings, 0, 1_000))
        let url = ollamaURL.trimmingCharacters(in: .whitespacesAndNewlines)
        fix("ollamaURL", &ollamaURL, URL(string: url)?.host == nil ? d.ollamaURL : url)
        let model = ollamaModel.trimmingCharacters(in: .whitespacesAndNewlines)
        fix("ollamaModel", &ollamaModel, model.isEmpty ? d.ollamaModel : model)
        let keep = ollamaKeepAlive.trimmingCharacters(in: .whitespacesAndNewlines)
        fix("ollamaKeepAlive", &ollamaKeepAlive, keep.isEmpty ? d.ollamaKeepAlive : keep)
        // Выбран язык, которого нет среди включённых (выключили в меню, поправили файл руками).
        if case .only(let language) = dictationLanguage, !enabledLanguages.contains(language) {
            fix("dictationLanguage", &dictationLanguage, .auto)
        }
        return fixed
    }

    // MARK: - Производные значения

    /// Языки, на которых сейчас распознавать: выбранный или все включённые («авто»).
    var activeLanguages: [SpeechLanguage] {
        if case .only(let language) = dictationLanguage { return [language] }
        return enabledLanguages
    }

    /// Что сейчас выбрано по сути: «авто» с одним включённым языком — это он и есть.
    var effectiveDictationLanguage: DictationLanguage {
        if case .auto = dictationLanguage, enabledLanguages.count == 1 { return .only(enabledLanguages[0]) }
        return dictationLanguage
    }

    /// Адрес whisper-server. Не падает на любом хосте: IPv6 берётся в скобки, мусор → 127.0.0.1.
    var whisperBaseURL: URL {
        var comps = URLComponents()
        comps.scheme = "http"
        let host = whisperHost.trimmingCharacters(in: .whitespaces)
        comps.host = host.contains(":") && !host.hasPrefix("[") ? "[\(host)]" : host
        comps.port = whisperPort
        if let url = comps.url { return url }
        comps.host = "127.0.0.1"
        return comps.url ?? URL(fileURLWithPath: "/")
    }

    /// Всё, от чего зависит запущенный whisper-server: если поменялось — его надо перезапустить.
    var whisperServerSettings: [String] {
        [whisperServerPath, whisperModelPath, whisperHost, String(whisperPort),
         String(whisperThreads), String(startWhisperServer)]
    }
}

/// Сюда декодер складывает имена полей config.json, которые не прочитались.
final class ConfigDecodingIssues: @unchecked Sendable {
    private let lock = NSLock()
    private var names: [String] = []

    func add(_ name: String) {
        lock.lock(); defer { lock.unlock() }
        names.append(name)
    }

    var fields: [String] {
        lock.lock(); defer { lock.unlock() }
        return names
    }
}

extension CodingUserInfoKey {
    static let configIssues = CodingUserInfoKey(rawValue: "sesyaz.configIssues")!
}
