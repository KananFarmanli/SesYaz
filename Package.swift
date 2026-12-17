// swift-tools-version:5.9
// SəsYaz — голосовой ввод на клавише Fn для macOS (азербайджанский + русский).
// Собирается без Xcode: достаточно Command Line Tools (`xcode-select --install`).
import PackageDescription

let package = Package(
    name: "SesYaz",
    platforms: [.macOS(.v13)],
    targets: [
        .executableTarget(
            name: "SesYaz",
            path: "Sources/SesYaz",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("ApplicationServices"),
                .linkedFramework("SwiftUI"),
            ]
        )
    ]
)
