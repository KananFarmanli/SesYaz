import Foundation

/// Распознавание речи через локальный whisper.cpp (`whisper-server`).
/// Сервер держит модель в памяти, поэтому каждая фраза распознаётся быстро.
@MainActor
final class WhisperService {
    var config: Config
    private var process: Process?

    init(config: Config) { self.config = config }

    private var baseURL: URL {
        URL(string: "http://\(config.whisperHost):\(config.whisperPort)")!
    }

    // MARK: - Сервер

    func isHealthy() async -> Bool {
        var req = URLRequest(url: baseURL.appendingPathComponent("health"))
        req.timeoutInterval = 1.5
        do {
            let (_, resp) = try await URLSession.shared.data(for: req)
            return (resp as? HTTPURLResponse)?.statusCode == 200
        } catch {
            return false
        }
    }

    /// Убеждается, что сервер отвечает; если нет — запускает его и ждёт загрузки модели.
    func ensureServer() async throws {
        if await isHealthy() { return }
        guard config.startWhisperServer else {
            throw AppError("whisper-server не отвечает на \(baseURL.absoluteString). Запустите его вручную или включите startWhisperServer в config.json.")
        }
        if process?.isRunning != true {
            try launch()
        }
        // Первая загрузка большой модели может занять до минуты.
        for _ in 0..<180 {
            if await isHealthy() { return }
            if let p = process, !p.isRunning {
                throw AppError("whisper-server завершился (код \(p.terminationStatus)). Подробности: ~/Library/Logs/SesYaz/whisper-server.log")
            }
            try await Task.sleep(nanoseconds: 500_000_000)
        }
        throw AppError("whisper-server не запустился за 90 секунд. Подробности: ~/Library/Logs/SesYaz/whisper-server.log")
    }

    private func resolveServerPath() -> String? {
        let fm = FileManager.default
        let candidates = [
            Paths.expand(config.whisperServerPath),
            "/opt/homebrew/bin/whisper-server",
            "/usr/local/bin/whisper-server",
        ]
        return candidates.first { fm.isExecutableFile(atPath: $0) }
    }

    private func launch() throws {
        guard let exe = resolveServerPath() else {
            throw AppError("Не найден whisper-server. Установите: brew install whisper-cpp (или укажите путь в config.json → whisperServerPath).")
        }
        let model = Paths.expand(config.whisperModelPath)
        guard FileManager.default.fileExists(atPath: model) else {
            throw AppError("Не найдена модель Whisper: \(model). Скачайте её (см. README) или поправьте whisperModelPath в config.json.")
        }

        let fm = FileManager.default
        try? fm.createDirectory(at: Paths.logs, withIntermediateDirectories: true)
        let logURL = Paths.logs.appendingPathComponent("whisper-server.log")
        fm.createFile(atPath: logURL.path, contents: nil)
        let logHandle = try FileHandle(forWritingTo: logURL)

        let p = Process()
        p.executableURL = URL(fileURLWithPath: exe)
        p.arguments = [
            "-m", model,
            "--host", config.whisperHost,
            "--port", String(config.whisperPort),
            "-l", "auto",
            "-t", String(max(1, config.whisperThreads)),
        ]
        p.standardOutput = logHandle
        p.standardError = logHandle
        try p.run()
        process = p
        Log.write("whisper-server запущен: \(exe) \(p.arguments?.joined(separator: " ") ?? "")")
    }

    func stopServer() {
        if let p = process, p.isRunning { p.terminate() }
        process = nil
    }

    func restartServer() async throws {
        let old = process
        stopServer()
        // Ждём, пока старый сервер действительно завершится и освободит порт.
        for _ in 0..<30 {
            let oldAlive = old?.isRunning == true
            let stillAnswers = await isHealthy()
            if !oldAlive && !stillAnswers { break }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        try await ensureServer()
    }

    // MARK: - Распознавание

    /// Включённые языки (по умолчанию az, ru, en). Пустой список = все три.
    private var enabledLanguages: [String] {
        let known = Set(SpeechLanguage.allCases.map(\.rawValue))
        let list = config.enabledLanguages.map { $0.lowercased() }.filter { known.contains($0) }
        return list.isEmpty ? SpeechLanguage.allCases.map(\.rawValue) : list
    }

    /// Главный вход: сэмплы 16 кГц моно → текст.
    /// - Один включённый язык: распознаём только на нём.
    /// - Несколько: Whisper сам определяет язык, но только из включённых;
    ///   при splitByPauses запись режется по паузам, и язык определяется у каждого куска.
    func transcribe(samples: [Float]) async throws -> String {
        try await ensureServer()

        let languages = enabledLanguages
        let chunks: [[Float]]
        if languages.count > 1 && config.splitByPauses {
            chunks = Segmenter.split(samples,
                                     minPauseMs: config.minPauseMs,
                                     minSegmentSeconds: config.minSegmentSeconds,
                                     silenceFloor: config.silenceRMSThreshold)
        } else {
            chunks = [samples]
        }

        var parts: [String] = []
        var context = ""
        for (index, chunk) in chunks.enumerated() {
            let result = try await transcribeChunk(chunk, languages: languages, context: context)
            let text = result.text
            Log.write("Кусок \(index + 1)/\(chunks.count) (\(String(format: "%.1f", Double(chunk.count) / 16_000)) с, \(result.language)): \(text)")
            guard !text.isEmpty else { continue }
            parts.append(text)
            context = String((context + " " + text).suffix(220))
        }
        return Self.clean(parts.joined(separator: " "))
    }

    /// Один кусок, уже вырезанный по паузам (так работает распознавание во время записи).
    /// context — конец уже распознанного текста, чтобы Whisper продолжал в том же духе.
    func transcribePiece(_ samples: [Float], context: String) async throws -> PieceResult {
        try await ensureServer()
        return try await transcribeChunk(samples, languages: enabledLanguages, context: context)
    }

    /// Текст куска и язык, на котором он в итоге распознан («ru», «az»…).
    struct PieceResult {
        let text: String
        let language: String
    }

    private func transcribeChunk(_ samples: [Float], languages: [String], context: String) async throws -> PieceResult {
        let wav = AudioRecorder.wavData(samples)
        let prompt = buildPrompt(context: context)

        if languages.count == 1 {
            let text = try await request(wav: wav, language: languages[0], prompt: prompt, mode: .text).text
            return PieceResult(text: Self.clean(text), language: languages[0])
        }

        // Whisper определяет язык сам; проверяем, что он из включённых.
        // Вероятности всех языков здесь не просим: на них сервер тратит ещё один проход модели (+1 с).
        let first = try await request(wav: wav, language: "auto", prompt: prompt, mode: .textAndLanguage)
        let detected = Self.languageCode(first)
        if languages.contains(detected) {
            return PieceResult(text: Self.clean(first.text), language: detected)
        }
        // Азербайджанский чаще всего путается с турецким, русский — с украинским.
        // Знакомая путаница — сразу берём «родственный» язык; иначе спрашиваем у Whisper,
        // какой из включённых языков вероятнее, и распознаём кусок ещё раз.
        let best: String
        if let guess = Self.lookalikes[detected], languages.contains(guess) {
            best = guess
        } else {
            let probe = try await request(wav: wav, language: "auto", prompt: "", mode: .detectOnly)
            best = languages.max { (probe.probabilities[$0] ?? 0) < (probe.probabilities[$1] ?? 0) } ?? languages[0]
        }
        Log.write("Whisper решил, что это «\(first.language)», повторяю как «\(best)»")
        let text = try await request(wav: wav, language: best, prompt: prompt, mode: .text).text
        return PieceResult(text: Self.clean(text), language: best)
    }

    /// Подсказка для Whisper: базовая смешанная фраза + словарь терминов + конец предыдущего куска.
    private func buildPrompt(context: String) -> String {
        var pieces: [String] = []
        let base = config.whisperPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        if !base.isEmpty { pieces.append(base) }
        let words = config.vocabulary.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        if !words.isEmpty { pieces.append(words.joined(separator: ", ") + ".") }
        let ctx = context.trimmingCharacters(in: .whitespaces)
        if !ctx.isEmpty { pieces.append(ctx) }
        return pieces.joined(separator: " ")
    }

    private struct ChunkResult {
        let text: String
        /// Как его называет whisper-server: полное имя («russian», «azerbaijani»).
        let language: String
        /// Вероятности языков по кодам («ru», «az»).
        let probabilities: [String: Double]
    }

    /// Имена языков в ответе whisper-server → коды.
    private static let languageNames = [
        "azerbaijani": "az", "russian": "ru", "english": "en",
        "turkish": "tr", "turkmen": "tk", "uzbek": "uz",
        "ukrainian": "uk", "belarusian": "be", "bulgarian": "bg", "serbian": "sr", "macedonian": "mk",
    ]

    /// С чем Whisper обычно путает наши языки.
    private static let lookalikes = [
        "tr": "az", "tk": "az", "uz": "az",
        "uk": "ru", "be": "ru", "bg": "ru", "sr": "ru", "mk": "ru",
    ]

    /// Код определённого языка. whisper-server пишет язык полным именем («russian»),
    /// а в настройках и в вероятностях — коды («ru»). Без перевода каждый кусок
    /// считался «чужим» и распознавался второй раз — запись обрабатывалась вдвое дольше.
    private static func languageCode(_ result: ChunkResult) -> String {
        if let best = result.probabilities.max(by: { $0.value < $1.value }) {
            return best.key.lowercased()
        }
        return languageNames[result.language] ?? result.language
    }

    private enum RequestMode {
        /// Только текст.
        case text
        /// Текст и определённый язык (без вероятностей — это бесплатно).
        case textAndLanguage
        /// Только вероятности языков, без распознавания текста.
        case detectOnly
    }

    private func request(wav: Data, language: String, prompt: String, mode: RequestMode) async throws -> ChunkResult {
        let boundary = "SesYaz-\(UUID().uuidString)"
        var body = Data()
        func field(_ name: String, _ value: String) {
            body.append("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n".data(using: .utf8)!)
        }
        field("response_format", mode == .text ? "json" : "verbose_json")
        field("temperature", "0.0")
        field("temperature_inc", "0.2")
        field("language", language)
        field("no_timestamps", "true")
        field("suppress_non_speech", "true")
        if mode == .detectOnly {
            field("detect_language", "true")
        } else {
            field("no_language_probabilities", "true")
        }
        if !prompt.isEmpty { field("prompt", prompt) }
        body.append("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"speech.wav\"\r\nContent-Type: audio/wav\r\n\r\n".data(using: .utf8)!)
        body.append(wav)
        body.append("\r\n--\(boundary)--\r\n".data(using: .utf8)!)

        var req = URLRequest(url: baseURL.appendingPathComponent("inference"))
        req.httpMethod = "POST"
        req.timeoutInterval = 180
        req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        req.httpBody = body

        let (data, resp) = try await URLSession.shared.data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard code == 200 else {
            let text = String(data: data, encoding: .utf8) ?? ""
            throw AppError("whisper-server ответил \(code): \(text.prefix(300))")
        }
        struct Response: Decodable {
            let text: String?
            let error: String?
            let language: String?
            let language_probabilities: [String: Double]?
        }
        let r = try JSONDecoder().decode(Response.self, from: data)
        if let err = r.error { throw AppError("Whisper: \(err)") }
        return ChunkResult(text: r.text ?? "",
                           language: (r.language ?? language).lowercased(),
                           probabilities: r.language_probabilities ?? [:])
    }

    // MARK: - Очистка текста

    /// Фразы, которые Whisper «придумывает» на тишине (выучил из субтитров YouTube).
    private static let hallucinations: [String] = [
        "продолжение следует",
        "спасибо за просмотр",
        "подписывайтесь на канал",
        "субтитры сделал dimatorzok",
        "субтитры создавал dimatorzok",
        "редактор субтитров",
        "abunə olun",
        "izlədiyiniz üçün təşəkkürlər",
        "altyazı",
        "thanks for watching",
        "please subscribe",
    ]

    static func clean(_ raw: String) -> String {
        var text = raw
        // Убираем пометки вроде [музыка], [BLANK_AUDIO].
        text = text.replacingOccurrences(of: "\\[[^\\]]*\\]", with: " ", options: .regularExpression)
        text = text.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)

        let lower = text.lowercased()
        if lower.contains("dimatorzok") { return "" }
        let bare = lower.trimmingCharacters(in: .punctuationCharacters.union(.whitespaces))
        if hallucinations.contains(where: { bare == $0 || bare.hasPrefix($0) && bare.count < $0.count + 4 }) {
            return ""
        }
        return text
    }
}
