import Foundation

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
