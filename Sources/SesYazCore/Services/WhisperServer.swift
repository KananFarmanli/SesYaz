import Foundation

/// Локальный whisper-server: запуск, ожидание загрузки модели, перезапуск после падения, остановка.
/// Сервер держит модель в памяти (~3.5 ГБ), поэтому каждая фраза распознаётся быстро.
/// Если долго не диктуют (whisperUnloadMinutes), сервер останавливается и память освобождается;
/// при следующем нажатии клавиши модель загружается снова, пока человек говорит.
@MainActor
final class WhisperServer {
    enum Event {
        /// Модель загружается (первый запуск или перезапуск).
        case loading
        case ready
        case failed(String)
        /// Модель выгружена: давно не диктовали.
        case unloaded
    }

    var config: Config {
        didSet {
            if config.whisperUnloadMinutes != oldValue.whisperUnloadMinutes { scheduleIdleUnload() }
        }
    }
    /// Что происходит с сервером — для строки состояния в меню.
    var onEvent: ((Event) -> Void)?

    private var process: Process?
    /// Запуск, который сейчас идёт. Все, кому нужен сервер, ждут его, а не запускают свой.
    private var starting: Task<Void, Error>?
    /// Когда сервер падал сам: если падает раз за разом, перестаём перезапускать.
    private var crashes: [Date] = []
    private(set) var isReady = false
    private let logURL: URL
    /// Выгрузит модель, если до него не дойдёт следующее обращение к серверу.
    private var idleUnload: Task<Void, Never>?
    /// Сколько распознаваний идёт прямо сейчас: посреди них модель не выгружаем.
    private var busy = 0

    init(config: Config, logURL: URL = Paths.logs.appendingPathComponent("whisper-server.log")) {
        self.config = config
        self.logURL = logURL
    }

    var client: WhisperClient { WhisperClient(baseURL: config.whisperBaseURL) }

    // MARK: - Запуск

    /// Убеждается, что сервер отвечает; если нет — запускает его и ждёт загрузки модели.
    func ensureRunning() async throws {
        // Сразу, до первого await: иначе таймер простоя может выгрузить модель, пока мы проверяем сервер.
        scheduleIdleUnload()
        // И ещё раз в конце: пока шла загрузка, таймер не выгружает, так что простой считаем от готовности.
        defer { scheduleIdleUnload() }
        if let starting {
            return try await starting.value
        }
        let task = Task { try await self.startIfNeeded() }
        starting = task
        defer { if starting == task { starting = nil } }
        try await task.value
    }

    /// Нажали клавишу записи: если модель выгружена, начинаем загружать её, пока человек говорит.
    /// Ошибку здесь не показываем — её покажет само распознавание, когда дойдёт до сервера.
    func warmUp() {
        scheduleIdleUnload()
        guard !isReady, starting == nil else { return }
        Task { try? await self.ensureRunning() }
    }

    /// Работа с сервером: запускает его при необходимости и не даёт выгрузить модель, пока work не закончится.
    func withServer<T>(_ work: (WhisperClient) async throws -> T) async throws -> T {
        try await ensureRunning()
        busy += 1
        defer {
            busy -= 1
            scheduleIdleUnload() // простой считается от конца распознавания
        }
        return try await work(client)
    }

    /// Перед первым запуском: гасим whisper-server, оставшиеся от прошлых запусков приложения.
    /// Иначе приложение принимает чужой сервер за свой — и «Перезапустить распознавание»
    /// и смена модели ничего не меняют, а старая модель занимает память.
    func cleanUpOrphans() async {
        guard config.startWhisperServer else { return }
        let port = config.whisperPort
        let killed = await Task.detached(priority: .userInitiated) { () -> [pid_t] in
            let pids = ProcessTools.orphanedWhisperServers(port: port)
            ProcessTools.terminate(pids, timeout: 2)
            return pids
        }.value
        if !killed.isEmpty {
            Log.write("Остановил whisper-server от прошлого запуска (pid \(killed.map(String.init).joined(separator: ", ")))")
        }
    }

    private func startIfNeeded() async throws {
        let client = self.client
        if await client.isHealthy() {
            isReady = true
            return
        }
        isReady = false
        guard config.startWhisperServer else {
            throw AppError("whisper-server не отвечает на \(client.baseURL.absoluteString). Запустите его вручную или включите startWhisperServer в config.json.")
        }
        if process?.isRunning != true {
            try launch()
        }
        onEvent?(.loading)
        let loadStarted = Date()
        // Первая загрузка большой модели может занять до минуты.
        for _ in 0..<180 {
            if await client.isHealthy() {
                isReady = true
                Log.write(String(format: "Модель распознавания загружена за %.1f с", Date().timeIntervalSince(loadStarted)))
                onEvent?(.ready)
                return
            }
            guard let p = process, p.isRunning else {
                throw AppError("whisper-server завершился (код \(process?.terminationStatus ?? -1)). Подробности: меню → «Открыть логи» → whisper-server.log")
            }
            try await Task.sleep(nanoseconds: 500_000_000)
        }
        throw AppError("whisper-server не запустился за 90 секунд. Подробности: меню → «Открыть логи» → whisper-server.log")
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
            throw AppError("Не найдена модель Whisper: \(model). Скачайте её (см. README) или выберите другую в меню.")
        }

        // Лог сервера дописывается (а не стирается при каждом запуске): так видно, почему он упал в прошлый раз.
        LogFiles.prepare(logURL, maxBytes: 5_000_000)
        let logHandle = try FileHandle(forWritingTo: logURL)
        _ = try? logHandle.seekToEnd()
        try? logHandle.write(contentsOf: Data("\n=== \(Date()) запуск whisper-server ===\n".utf8))

        let p = Process()
        p.executableURL = URL(fileURLWithPath: exe)
        p.arguments = [
            "-m", model,
            "--host", config.whisperHost,
            "--port", String(config.whisperPort),
            "-l", "auto",
            "-t", String(config.whisperThreads),
        ]
        p.standardOutput = logHandle
        p.standardError = logHandle
        p.terminationHandler = { [weak self] proc in
            let pid = proc.processIdentifier
            let status = proc.terminationStatus
            Task { @MainActor in self?.processExited(pid: pid, status: status) }
        }
        defer { try? logHandle.close() } // у сервера своя копия дескриптора
        try p.run()
        process = p
        Log.write("whisper-server запущен: \(exe) \(p.arguments?.joined(separator: " ") ?? "")")
    }

    /// Сервер завершился. Если его остановили мы — ничего не делаем; если упал сам — поднимаем снова.
    private func processExited(pid: Int32, status: Int32) {
        guard let p = process, p.processIdentifier == pid else { return }
        process = nil
        isReady = false
        Log.write("whisper-server неожиданно завершился (код \(status))")

        let now = Date()
        crashes = crashes.filter { now.timeIntervalSince($0) < 120 } + [now]
        guard crashes.count <= 3 else {
            onEvent?(.failed("whisper-server падает раз за разом. Подробности: меню → «Открыть логи» → whisper-server.log"))
            return
        }
        Task {
            do {
                try await self.ensureRunning()
            } catch {
                self.onEvent?(.failed(error.localizedDescription))
            }
        }
    }

    // MARK: - Простой

    /// Заводит таймер простоя заново: модель выгрузится через whisperUnloadMinutes после этого момента.
    private func scheduleIdleUnload() {
        idleUnload?.cancel()
        idleUnload = nil
        let minutes = config.whisperUnloadMinutes
        guard minutes > 0, config.startWhisperServer else { return }
        idleUnload = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(minutes * 60 * 1_000_000_000))
            guard !Task.isCancelled else { return }
            self?.unloadIfIdle()
        }
    }

    private func unloadIfIdle() {
        // Идёт распознавание или загрузка — таймер заведётся снова, когда они закончатся.
        guard busy == 0, starting == nil, process != nil else { return }
        let minutes = config.whisperUnloadMinutes
        Log.write("Выгружаю модель распознавания: \(minutes.formatted()) мин без диктовки")
        stop()
        onEvent?(.unloaded)
    }

    // MARK: - Остановка

    /// Останавливает свой сервер, не дожидаясь выхода.
    func stop() {
        idleUnload?.cancel()
        idleUnload = nil
        starting?.cancel()
        starting = nil
        isReady = false
        guard let p = process else { return }
        process = nil
        if p.isRunning { p.terminate() }
    }

    /// При закрытии приложения: останавливает сервер и ждёт до timeout, потом — SIGKILL.
    func stopAndWait(timeout: TimeInterval) {
        guard let p = process else { return }
        stop()
        ProcessTools.terminate([p.processIdentifier], timeout: timeout)
    }

    func restart() async throws {
        let old = process
        stop()
        let client = self.client
        // Ждём, пока старый сервер действительно завершится и освободит порт.
        for _ in 0..<30 {
            let oldAlive = old?.isRunning == true
            if !oldAlive, !(await client.isHealthy(timeout: 0.3)) { break }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        if let old, old.isRunning {
            ProcessTools.terminate([old.processIdentifier], timeout: 0)
        }
        // Порт всё ещё отвечает — значит, это сервер, который запускали не мы (остался от прошлого запуска).
        if await client.isHealthy(timeout: 0.5) {
            await cleanUpOrphans()
            if await client.isHealthy(timeout: 0.5) {
                throw AppError("Порт \(config.whisperPort) занят другим whisper-server, перезапустить не получается. Закройте его (lsof -i :\(config.whisperPort)) или смените whisperPort в config.json.")
            }
        }
        crashes.removeAll()
        try await ensureRunning()
    }
}
