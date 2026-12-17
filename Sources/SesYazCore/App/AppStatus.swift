import AppKit

/// Строка состояния, последняя ошибка и звуки — то, что видно и слышно в строке меню.
@MainActor
final class AppStatus {
    /// Сколько секунд после ошибки иконка показывает треугольник.
    private static let errorIconSeconds: TimeInterval = 8

    private(set) var line = "Загружаю модель распознавания…"
    private(set) var lastError: String?
    private var errorVisibleUntil = Date.distantPast
    private var refreshTask: Task<Void, Never>?

    var soundsEnabled = true
    /// Что-то поменялось — перерисовать иконку и подсказку.
    var onChange: (() -> Void)?

    /// Показывать ли сейчас на иконке треугольник ошибки.
    var showsErrorIcon: Bool { Date() < errorVisibleUntil }

    func set(_ line: String) {
        self.line = line
        onChange?()
    }

    func report(_ message: String) {
        lastError = message
        line = "Ошибка (подробности в меню)"
        errorVisibleUntil = Date().addingTimeInterval(Self.errorIconSeconds)
        Log.write("Ошибка: \(message)")
        sound("Basso")
        onChange?()
        refreshTask?.cancel()
        refreshTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64((Self.errorIconSeconds + 0.2) * 1_000_000_000))
            guard !Task.isCancelled else { return }
            self?.onChange?()
        }
    }

    func clearError() {
        lastError = nil
        errorVisibleUntil = .distantPast
        onChange?()
    }

    func sound(_ name: String) {
        guard soundsEnabled else { return }
        NSSound(named: NSSound.Name(name))?.play()
    }
}
