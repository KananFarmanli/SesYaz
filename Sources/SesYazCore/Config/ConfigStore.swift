import Foundation

/// Читает и пишет config.json и сообщает, что поменялось.
@MainActor
final class ConfigStore {
    private(set) var config = Config()
    /// Что было не так с config.json при последнем чтении (nil — всё в порядке).
    private(set) var lastError: String?
    /// Файл не читается: работаем на значениях по умолчанию и его не перезаписываем,
    /// чтобы опечатка в JSON не стоила всех ваших настроек.
    private(set) var isReadOnly = false
    /// Настройки поменялись (из меню или после «Перечитать настройки»).
    var onChange: ((_ old: Config, _ new: Config) -> Void)?

    private let fileURL: URL

    init(fileURL: URL = Paths.configFile) {
        self.fileURL = fileURL
    }

    func load() {
        let old = config
        lastError = nil
        isReadOnly = false
        let fm = FileManager.default
        try? fm.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)

        if !fm.fileExists(atPath: fileURL.path) {
            config = Config()
            save()
        } else {
            do {
                let data = try Data(contentsOf: fileURL)
                let issues = ConfigDecodingIssues()
                let decoder = JSONDecoder()
                decoder.userInfo[.configIssues] = issues
                var loaded = try decoder.decode(Config.self, from: data)
                let fixed = loaded.validate()
                config = loaded
                let problems = issues.fields + fixed.filter { !issues.fields.contains($0) }
                if !problems.isEmpty {
                    lastError = "В config.json неверные значения: \(problems.joined(separator: ", ")). Вместо них взяты значения по умолчанию."
                }
                save() // дописывает новые поля, если файл старый
            } catch {
                config = Config()
                isReadOnly = true
                lastError = "config.json не читается: \(Self.describe(error)). Пока работают настройки по умолчанию, а файл не трогаю. Исправьте его и нажмите «Перечитать настройки»."
            }
        }
        if old != config { onChange?(old, config) }
    }

    func update(_ change: (inout Config) -> Void) {
        let old = config
        change(&config)
        config.validate()
        save()
        if old != config { onChange?(old, config) }
    }

    private func save() {
        guard !isReadOnly else { return }
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        do {
            try enc.encode(config).write(to: fileURL, options: .atomic)
        } catch {
            Log.write("Не получилось сохранить config.json: \(error.localizedDescription)")
        }
    }

    /// Понятное описание ошибки JSON (с номером строки, если он есть).
    private static func describe(_ error: Error) -> String {
        if case DecodingError.dataCorrupted(let ctx) = error {
            if let underlying = ctx.underlyingError as NSError?,
               let detail = underlying.userInfo[NSDebugDescriptionErrorKey] as? String {
                return detail
            }
            return ctx.debugDescription
        }
        return error.localizedDescription
    }
}
