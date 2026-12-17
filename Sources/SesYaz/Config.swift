import Foundation
import CoreGraphics

/// Клавиша, которую держат для записи.
enum TriggerKey: String, Codable, CaseIterable {
    case fn, rightOption, rightCommand, rightControl

    var title: String {
        switch self {
        case .fn: return "Fn (🌐)"
        case .rightOption: return "Правый Option"
        case .rightCommand: return "Правый Command"
        case .rightControl: return "Правый Control"
        }
    }

    /// Виртуальный код клавиши (Carbon kVK_*).
    var keyCode: Int64 {
        switch self {
        case .fn: return 63            // kVK_Function
        case .rightOption: return 61   // kVK_RightOption
        case .rightCommand: return 54  // kVK_RightCommand
        case .rightControl: return 62  // kVK_RightControl
        }
    }

    /// Общий флаг семейства клавиш (Option, Command, Control).
    var familyFlag: CGEventFlags {
        switch self {
        case .fn: return .maskSecondaryFn
        case .rightOption: return .maskAlternate
        case .rightCommand: return .maskCommand
        case .rightControl: return .maskControl
        }
    }

    /// Нажата ли именно эта клавиша (для правых клавиш смотрим «аппаратный» бит правой стороны).
    func isDown(_ flags: CGEventFlags) -> Bool {
        switch self {
        case .fn: return flags.contains(.maskSecondaryFn)
        case .rightOption: return flags.rawValue & 0x40 != 0    // NX_DEVICERALTKEYMASK
        case .rightCommand: return flags.rawValue & 0x10 != 0   // NX_DEVICERCMDKEYMASK
        case .rightControl: return flags.rawValue & 0x2000 != 0 // NX_DEVICERCTLKEYMASK
        }
    }
}

/// Вторая клавиша: если она зажата вместе с основной, текст превращается в промпт.
enum StructureModifier: String, Codable, CaseIterable {
    case shift, control, option, command

    var title: String {
        switch self {
        case .shift: return "Shift"
        case .control: return "Control"
        case .option: return "Option"
        case .command: return "Command"
        }
    }

    var flag: CGEventFlags {
        switch self {
        case .shift: return .maskShift
        case .control: return .maskControl
        case .option: return .maskAlternate
        case .command: return .maskCommand
        }
    }

    /// Бит левой клавиши этого семейства — нужен, если основная клавиша того же семейства
    /// (например, правый Command + Command).
    var leftDeviceMask: UInt64 {
        switch self {
        case .shift: return 0x02    // NX_DEVICELSHIFTKEYMASK
        case .control: return 0x01  // NX_DEVICELCTLKEYMASK
        case .option: return 0x20   // NX_DEVICELALTKEYMASK
        case .command: return 0x08  // NX_DEVICELCMDKEYMASK
        }
    }
}

struct Config: Codable {
    // --- Распознавание (whisper.cpp) ---
    var whisperServerPath = "/opt/homebrew/bin/whisper-server"
    /// По умолчанию самая точная модель large-v3. Быстрее, но слабее на азербайджанском: large-v3-turbo.
    var whisperModelPath = "~/Library/Application Support/SesYaz/models/ggml-large-v3.bin"
    var whisperHost = "127.0.0.1"
    var whisperPort = 8178
    var whisperThreads = 6
    /// Запускать whisper-server автоматически вместе с приложением.
    var startWhisperServer = true
    /// Включённые языки: "az", "ru", "en" в любом сочетании.
    /// Один язык — распознаём только его. Несколько — язык определяется сам, но только из этих.
    var enabledLanguages = ["az", "ru", "en"]
    /// Если языков несколько: резать запись по паузам и определять язык у каждого куска отдельно.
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
    /// Старая подсказка по умолчанию — из-за неё Whisper дописывал переводы на английский.
    static let legacyWhisperPrompt = "Salam! Bu gün layihə üzərində işləyirəm. Привет, сегодня работаю над проектом. Let's open the app and fix the bug. Mən deyirəm, что надо поправить код в VS Code."
    /// Слова и названия, которые часто говорите (особенно английские): Whisper будет писать их правильно.
    var vocabulary = ["Claude Code", "VS Code", "React", "TypeScript", "JavaScript", "Node.js", "GitHub", "npm", "API", "frontend", "backend", "deploy"]

    // --- Промпт (Ollama) ---
    var ollamaURL = "http://127.0.0.1:11434"
    var ollamaModel = "qwen3:8b"
    /// "ru", "en" или "same" (на каком говорили).
    var promptLanguage = "ru"
    /// Если не пусто — заменяет встроенную инструкцию для модели.
    var customSystemPrompt = ""

    // --- Клавиши и поведение ---
    var triggerKey = TriggerKey.fn
    var structureModifier = StructureModifier.shift
    /// Короче этого (сек.) — считаем случайным нажатием.
    var minRecordingSeconds = 0.4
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

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = Config()
        func v<T: Decodable>(_ key: CodingKeys, _ def: T) -> T {
            (try? c.decodeIfPresent(T.self, forKey: key)) ?? def
        }
        whisperServerPath = v(.whisperServerPath, d.whisperServerPath)
        whisperModelPath = v(.whisperModelPath, d.whisperModelPath)
        whisperHost = v(.whisperHost, d.whisperHost)
        whisperPort = v(.whisperPort, d.whisperPort)
        whisperThreads = v(.whisperThreads, d.whisperThreads)
        startWhisperServer = v(.startWhisperServer, d.startWhisperServer)
        enabledLanguages = v(.enabledLanguages, d.enabledLanguages)
        splitByPauses = v(.splitByPauses, d.splitByPauses)
        // Старые значения по умолчанию (300 мс и 1.5 с) резали речь на обрывки — меняем на новые.
        let savedPause = v(.minPauseMs, d.minPauseMs)
        minPauseMs = savedPause == 300 ? d.minPauseMs : savedPause
        let savedSegment = v(.minSegmentSeconds, d.minSegmentSeconds)
        minSegmentSeconds = savedSegment == 1.5 ? d.minSegmentSeconds : savedSegment
        let savedPrompt = v(.whisperPrompt, d.whisperPrompt)
        whisperPrompt = savedPrompt == Config.legacyWhisperPrompt ? d.whisperPrompt : savedPrompt
        vocabulary = v(.vocabulary, d.vocabulary)
        ollamaURL = v(.ollamaURL, d.ollamaURL)
        ollamaModel = v(.ollamaModel, d.ollamaModel)
        promptLanguage = v(.promptLanguage, d.promptLanguage)
        customSystemPrompt = v(.customSystemPrompt, d.customSystemPrompt)
        triggerKey = v(.triggerKey, d.triggerKey)
        structureModifier = v(.structureModifier, d.structureModifier)
        minRecordingSeconds = v(.minRecordingSeconds, d.minRecordingSeconds)
        silenceRMSThreshold = v(.silenceRMSThreshold, d.silenceRMSThreshold)
        restoreClipboard = v(.restoreClipboard, d.restoreClipboard)
        pressEnterAfterPaste = v(.pressEnterAfterPaste, d.pressEnterAfterPaste)
        playSounds = v(.playSounds, d.playSounds)
        overlayPosition = v(.overlayPosition, d.overlayPosition)
        overlayAlwaysVisible = v(.overlayAlwaysVisible, d.overlayAlwaysVisible)
        keepRecordings = v(.keepRecordings, d.keepRecordings)
    }
}

/// Где на экране показывать индикатор записи.
enum OverlayPosition: String, Codable, CaseIterable {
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

/// Языки, которые умеет переключать приложение.
enum SpeechLanguage: String, CaseIterable {
    case az, ru, en

    var title: String {
        switch self {
        case .az: return "Azərbaycanca"
        case .ru: return "Русский"
        case .en: return "English"
        }
    }
}

enum Paths {
    static var appSupport: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("SesYaz", isDirectory: true)
    }

    static var configFile: URL { appSupport.appendingPathComponent("config.json") }

    static var models: URL { appSupport.appendingPathComponent("models", isDirectory: true) }

    static var recordings: URL { appSupport.appendingPathComponent("recordings", isDirectory: true) }

    static var logs: URL {
        let lib = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
        return lib.appendingPathComponent("Logs/SesYaz", isDirectory: true)
    }

    static func expand(_ path: String) -> String {
        (path as NSString).expandingTildeInPath
    }
}

final class ConfigStore {
    private(set) var config = Config()
    private(set) var lastError: String?

    func load() {
        lastError = nil
        let fm = FileManager.default
        try? fm.createDirectory(at: Paths.appSupport, withIntermediateDirectories: true)
        guard fm.fileExists(atPath: Paths.configFile.path) else {
            config = Config()
            save()
            return
        }
        do {
            let data = try Data(contentsOf: Paths.configFile)
            config = try JSONDecoder().decode(Config.self, from: data)
            save() // дописывает новые поля, если файл старый
        } catch {
            lastError = "config.json не читается (\(error.localizedDescription)). Использую настройки по умолчанию."
            config = Config()
        }
    }

    func update(_ change: (inout Config) -> Void) {
        change(&config)
        save()
    }

    private func save() {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        if let data = try? enc.encode(config) {
            try? data.write(to: Paths.configFile, options: .atomic)
        }
    }
}

/// Простой лог в ~/Library/Logs/SesYaz/app.log
enum Log {
    private static let queue = DispatchQueue(label: "sesyaz.log")

    static func write(_ message: String) {
        let line = "[\(ISO8601DateFormatter().string(from: Date()))] \(message)\n"
        queue.async {
            let fm = FileManager.default
            try? fm.createDirectory(at: Paths.logs, withIntermediateDirectories: true)
            let url = Paths.logs.appendingPathComponent("app.log")
            if !fm.fileExists(atPath: url.path) { fm.createFile(atPath: url.path, contents: nil) }
            if let h = try? FileHandle(forWritingTo: url) {
                h.seekToEndOfFile()
                h.write(line.data(using: .utf8) ?? Data())
                try? h.close()
            }
        }
    }
}

struct AppError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}
