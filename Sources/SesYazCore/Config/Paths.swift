import Foundation

enum Paths {
    static var appSupport: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("SesYaz", isDirectory: true)
    }

    static var configFile: URL { appSupport.appendingPathComponent("config.json") }

    static var models: URL { appSupport.appendingPathComponent("models", isDirectory: true) }

    static var recordings: URL { appSupport.appendingPathComponent("recordings", isDirectory: true) }

    /// SESYAZ_LOG_DIR задаёт test.sh: тесты не должны писать в настоящий лог приложения.
    static var logs: URL {
        if let dir = ProcessInfo.processInfo.environment["SESYAZ_LOG_DIR"], !dir.isEmpty {
            return URL(fileURLWithPath: dir, isDirectory: true)
        }
        let lib = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
        return lib.appendingPathComponent("Logs/SesYaz", isDirectory: true)
    }

    static func expand(_ path: String) -> String {
        (path as NSString).expandingTildeInPath
    }
}
