import AppKit

/// Точка входа. Приложение живёт только в строке меню (без иконки в Dock).
@main
enum SesYazApp {
    @MainActor
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        withExtendedLifetime(delegate) {
            app.run()
        }
    }
}
