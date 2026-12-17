// swift-tools-version:6.0
// SəsYaz — голосовой ввод на клавише Fn для macOS (азербайджанский + русский).
// Собирается без Xcode: достаточно Command Line Tools (`xcode-select --install`).
import PackageDescription

let package = Package(
    name: "SesYaz",
    platforms: [.macOS(.v13)],
    targets: [
        // Вся логика приложения. Отдельная библиотека — чтобы её можно было проверять тестами.
        .target(
            name: "SesYazCore",
            path: "Sources/SesYazCore",
            swiftSettings: [
                .swiftLanguageMode(.v5),
                // Полная проверка многопоточности: гонки данных видны как предупреждения.
                .enableUpcomingFeature("StrictConcurrency"),
            ]
        ),
        // Точка входа: только запуск.
        .executableTarget(
            name: "SesYaz",
            dependencies: ["SesYazCore"],
            path: "Sources/SesYaz"
        ),
        // Тесты: ./test.sh
        .testTarget(
            name: "SesYazCoreTests",
            dependencies: ["SesYazCore"],
            path: "Tests/SesYazCoreTests"
        ),
    ]
)
