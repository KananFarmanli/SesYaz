import Foundation

/// Простой лог в ~/Library/Logs/SesYaz/app.log.
/// Пишет в фоне; больше 2 МБ — файл переименовывается в app.log.1, и лог начинается заново.
enum Log {
    private static let queue = DispatchQueue(label: "sesyaz.log", qos: .utility)
    private static let maxBytes: UInt64 = 2_000_000

    // Трогаются только внутри queue.
    nonisolated(unsafe) private static var handle: FileHandle?
    nonisolated(unsafe) private static var size: UInt64 = 0
    nonisolated(unsafe) private static let formatter = ISO8601DateFormatter()

    static func write(_ message: String) {
        let date = Date()
        queue.async {
            append("[\(formatter.string(from: date))] \(message)\n")
        }
    }

    private static func append(_ line: String) {
        let url = Paths.logs.appendingPathComponent("app.log")
        if handle == nil {
            LogFiles.prepare(url, maxBytes: maxBytes)
            handle = try? FileHandle(forWritingTo: url)
            size = (try? handle?.seekToEnd()) ?? 0
        }
        guard let h = handle else { return }
        let data = Data(line.utf8)
        do {
            // Новый API бросает ошибку вместо падения приложения (диск полон и т. п.).
            try h.write(contentsOf: data)
            size += UInt64(data.count)
        } catch {
            try? h.close()
            handle = nil
            return
        }
        if size > maxBytes {
            try? h.close()
            handle = nil // при следующей записи файл переименуется и начнётся новый
        }
    }
}

enum LogFiles {
    /// Готовит файл к дописыванию: создаёт папку и файл, а слишком большой
    /// переименовывает в «имя.1» (предыдущий «.1» удаляется).
    static func prepare(_ url: URL, maxBytes: UInt64) {
        let fm = FileManager.default
        try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let current = (try? fm.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.uint64Value ?? 0
        if current > maxBytes {
            let old = url.appendingPathExtension("1")
            try? fm.removeItem(at: old)
            try? fm.moveItem(at: url, to: old)
        }
        if !fm.fileExists(atPath: url.path) {
            fm.createFile(atPath: url.path, contents: nil)
        }
    }
}
