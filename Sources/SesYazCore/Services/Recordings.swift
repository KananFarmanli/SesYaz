import Foundation

/// Хранит последние записи: звук (WAV) и что из него получилось (TXT).
/// Нужно, чтобы разбираться с ошибками распознавания на настоящем голосе.
/// Всё лежит только на этом Mac: ~/Library/Application Support/SesYaz/recordings.
enum Recordings {
    private static let queue = DispatchQueue(label: "sesyaz.recordings", qos: .utility)

    static func save(samples: [Float], text: String, details: [String], keep: Int) {
        guard keep > 0 else { return }
        let date = Date()
        queue.async {
            let fm = FileManager.default
            try? fm.createDirectory(at: Paths.recordings, withIntermediateDirectories: true)
            let formatter = DateFormatter()
            formatter.dateFormat = "yyyy-MM-dd_HH-mm-ss"
            let name = formatter.string(from: date)
            let wav = Paths.recordings.appendingPathComponent(name + ".wav")
            let txt = Paths.recordings.appendingPathComponent(name + ".txt")
            try? PCM.wavData(samples).write(to: wav)
            let body = ([text, ""] + details).joined(separator: "\n") + "\n"
            try? Data(body.utf8).write(to: txt)
            prune(keep: keep)
        }
    }

    /// Удаляет всё, кроме keep последних записей.
    private static func prune(keep: Int) {
        let fm = FileManager.default
        let files = (try? fm.contentsOfDirectory(at: Paths.recordings, includingPropertiesForKeys: nil)) ?? []
        let stems = Set(files.map { $0.deletingPathExtension().lastPathComponent }).sorted()
        for stem in stems.dropLast(keep) {
            for ext in ["wav", "txt"] {
                try? fm.removeItem(at: Paths.recordings.appendingPathComponent("\(stem).\(ext)"))
            }
        }
    }
}
