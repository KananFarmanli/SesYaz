import AppKit

/// Запуск приложения. Оно живёт только в строке меню (без иконки в Dock).
public enum SesYazApp {
    @MainActor
    public static func run() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        withExtendedLifetime(delegate) {
            app.run()
        }
    }
}
