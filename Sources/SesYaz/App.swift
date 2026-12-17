import SesYazCore

/// Точка входа. Вся логика — в SesYazCore.
@main
enum Main {
    @MainActor
    static func main() {
        SesYazApp.run()
    }
}
