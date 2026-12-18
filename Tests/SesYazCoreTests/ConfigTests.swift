import Foundation
import Testing
@testable import SesYazCore

@Suite struct ConfigTests {
    private func decode(_ json: String) throws -> (config: Config, issues: [String]) {
        let issues = ConfigDecodingIssues()
        let decoder = JSONDecoder()
        decoder.userInfo[.configIssues] = issues
        let config = try decoder.decode(Config.self, from: Data(json.utf8))
        return (config, issues.fields)
    }

    @Test func emptyFileGivesDefaults() throws {
        let (config, issues) = try decode("{}")
        #expect(config == Config())
        #expect(issues.isEmpty)
    }

    @Test func badFieldFallsBackAloneAndIsReported() throws {
        let (config, issues) = try decode(#"{"triggerKey": "rightOpt", "whisperPort": 9000, "playSounds": "yes"}"#)
        #expect(config.triggerKey == .fn)
        #expect(config.whisperPort == 9000)
        #expect(config.playSounds)
        #expect(issues.sorted() == ["playSounds", "triggerKey"])
    }

    @Test func unknownLanguageDoesNotResetTheList() throws {
        let (config, _) = try decode(#"{"enabledLanguages": ["ru", "de"]}"#)
        #expect(config.enabledLanguages == [.ru])
    }

    /// Ловит поле, которое забыли прочитать в init(from:): оно бы молча сбрасывалось.
    @Test func roundTripKeepsEveryField() throws {
        var c = Config()
        c.whisperServerPath = "/x/whisper-server"
        c.whisperModelPath = "/x/model.bin"
        c.whisperHost = "::1"
        c.whisperPort = 9001
        c.whisperThreads = 2
        c.startWhisperServer = false
        c.whisperUnloadMinutes = 30
        c.enabledLanguages = [.az, .ru]
        c.dictationLanguage = .only(.az)
        c.splitByPauses = false
        c.minPauseMs = 700
        c.minSegmentSeconds = 4
        c.whisperPrompt = "Salam"
        c.vocabulary = ["SəsYaz"]
        c.ollamaURL = "http://localhost:1"
        c.ollamaModel = "qwen3:4b"
        c.ollamaKeepAlive = "1h"
        c.promptLanguage = .same
        c.customSystemPrompt = "Пиши кратко"
        c.triggerKey = .rightOption
        c.structureModifier = .command
        c.minRecordingSeconds = 1
        c.maxRecordingSeconds = 60
        c.silenceRMSThreshold = 0.01
        c.restoreClipboard = false
        c.pressEnterAfterPaste = true
        c.playSounds = false
        c.overlayPosition = .top
        c.overlayAlwaysVisible = false
        c.keepRecordings = 5
        let back = try JSONDecoder().decode(Config.self, from: JSONEncoder().encode(c))
        #expect(back == c)
    }

    @Test func dictationLanguageFromFile() throws {
        #expect(try decode(#"{"dictationLanguage": "RU"}"#).config.dictationLanguage == .only(.ru))
        #expect(try decode(#"{"dictationLanguage": "auto"}"#).config.dictationLanguage == .auto)
        let (bad, issues) = try decode(#"{"dictationLanguage": "de"}"#)
        #expect(bad.dictationLanguage == .auto)
        #expect(issues == ["dictationLanguage"])
    }

    /// Выбранный язык выключили в «Языках на выбор» — диктовка переходит на «определять сам».
    @Test func selectedLanguageMustBeEnabled() {
        var c = Config()
        c.enabledLanguages = [.az, .ru]
        c.dictationLanguage = .only(.en)
        #expect(c.validate() == ["dictationLanguage"])
        #expect(c.dictationLanguage == .auto)
    }

    @Test func activeLanguages() {
        var c = Config()
        c.enabledLanguages = [.az, .ru]
        #expect(c.activeLanguages == [.az, .ru])
        #expect(c.effectiveDictationLanguage == .auto)
        c.dictationLanguage = .only(.ru)
        #expect(c.activeLanguages == [.ru]) // только русский: без определения языка
        c.enabledLanguages = [.az]
        c.dictationLanguage = .auto
        #expect(c.effectiveDictationLanguage == .only(.az))
    }

    @Test func oldDefaultsAreMigratedOnlyOnce() throws {
        let (old, _) = try decode(#"{"minPauseMs": 300, "minSegmentSeconds": 1.5}"#)
        #expect(old.minPauseMs == 500)
        #expect(old.minSegmentSeconds == 3.0)
        // Файл новой версии: 300 мс — это выбор пользователя, его не трогаем.
        let (chosen, _) = try decode(#"{"schemaVersion": 2, "minPauseMs": 300}"#)
        #expect(chosen.minPauseMs == 300)
    }

    @Test func validateFixesImpossibleValues() {
        var c = Config()
        c.whisperHost = " 127.0.0.1 "
        c.whisperPort = -1
        c.whisperThreads = 0
        c.ollamaURL = "not a url"
        c.whisperUnloadMinutes = -5
        let fixed = c.validate()
        #expect(c.whisperHost == "127.0.0.1")
        #expect(c.whisperPort == 8178)
        #expect(c.whisperThreads == 1)
        #expect(c.ollamaURL == Config().ollamaURL)
        #expect(c.whisperUnloadMinutes == 0) // отрицательное — «никогда не выгружать»
        #expect(Set(fixed) == ["whisperHost", "whisperPort", "whisperThreads", "ollamaURL", "whisperUnloadMinutes"])
        var defaults = Config()
        #expect(defaults.validate().isEmpty) // значения по умолчанию верны
    }

    /// Раньше адрес строился через `URL(string:)!` — и приложение падало на каждом запуске.
    @Test func whisperURLNeverCrashes() {
        var c = Config()
        #expect(c.whisperBaseURL.absoluteString == "http://127.0.0.1:8178")
        c.whisperHost = "::1"
        #expect(c.whisperBaseURL.absoluteString == "http://[::1]:8178")
        c.whisperHost = "bad host"
        #expect(c.whisperBaseURL.absoluteString == "http://127.0.0.1:8178")
    }
}

@Suite @MainActor struct ConfigStoreTests {
    private func tempFile() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("sesyaz-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("config.json")
    }

    /// Опечатка в JSON не должна стоить всех настроек: файл не перезаписывается.
    @Test func brokenFileIsNeverOverwritten() throws {
        let file = try tempFile()
        let broken = #"{"vocabulary": ["React",], "playSounds": true"#
        try broken.write(to: file, atomically: true, encoding: .utf8)
        let store = ConfigStore(fileURL: file)
        store.load()
        #expect(store.isReadOnly)
        #expect(store.lastError != nil)
        store.update { $0.playSounds = false }
        #expect(store.config.playSounds == false) // в памяти поменялось
        #expect(try String(contentsOf: file, encoding: .utf8) == broken) // а файл цел
    }

    @Test func missingFileIsCreatedWithDefaults() throws {
        let file = try tempFile()
        let store = ConfigStore(fileURL: file)
        store.load()
        #expect(store.lastError == nil)
        #expect(FileManager.default.fileExists(atPath: file.path))
    }

    @Test func badValuesAreReportedAndFixed() throws {
        let file = try tempFile()
        try #"{"whisperPort": 0, "triggerKey": "nope"}"#.write(to: file, atomically: true, encoding: .utf8)
        let store = ConfigStore(fileURL: file)
        store.load()
        #expect(store.config.whisperPort == 8178)
        #expect(store.lastError?.contains("whisperPort") == true)
        #expect(store.lastError?.contains("triggerKey") == true)
    }

    @Test func updateNotifiesAboutChanges() throws {
        let store = ConfigStore(fileURL: try tempFile())
        store.load()
        var seen: [(Config, Config)] = []
        store.onChange = { seen.append(($0, $1)) }
        store.update { $0.whisperPort = 9100 }
        store.update { $0.whisperPort = 9100 } // ничего не поменялось — тишина
        #expect(seen.count == 1)
        #expect(seen.first?.0.whisperServerSettings != seen.first?.1.whisperServerSettings)
    }
}
