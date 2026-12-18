import AppKit

/// Собирает приложение из частей и связывает их. Логики здесь почти нет:
/// диктовка — DictationController, меню — StatusBarController, сервер — WhisperServer.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let store = ConfigStore()
    private let status = AppStatus()
    private let hotkeys = HotkeyMonitor()
    private let recorder = AudioRecorder()
    private let overlay = OverlayController()
    private var server: WhisperServer!
    private var transcriber: WhisperTranscriber!
    private var ollama: OllamaClient!
    private var dictation: DictationController!
    private var statusBar: StatusBarController!

    private var tapRetryTask: Task<Void, Never>?
    private var signalSources: [DispatchSourceSignal] = []
    private var memoryPressure: DispatchSourceMemoryPressure?
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []

    // MARK: - Запуск

    func applicationDidFinishLaunching(_ notification: Notification) {
        store.load()
        let cfg = store.config
        server = WhisperServer(config: cfg)
        transcriber = WhisperTranscriber(config: cfg, server: server)
        ollama = OllamaClient(config: cfg)
        dictation = DictationController(config: cfg, recorder: recorder, transcriber: transcriber,
                                        ollama: ollama, overlay: overlay, status: status)
        statusBar = StatusBarController(
            store: store, status: status, dictation: dictation, ollama: ollama,
            actions: .init(restartWhisper: { [weak self] in self?.restartWhisper() },
                           reloadConfig: { [weak self] in self?.reloadConfig() }))

        status.onChange = { [weak self] in self?.statusBar.refresh() }
        dictation.onPhaseChange = { [weak self] in self?.statusBar.refresh() }
        server.onEvent = { [weak self] event in self?.serverEvent(event) }
        store.onChange = { [weak self] old, new in self?.apply(old: old, new: new) }
        hotkeys.onAction = { [weak self] action in
            guard let self else { return }
            if action == .switchLanguage {
                self.switchLanguage()
            } else {
                self.dictation.handle(action)
            }
        }
        overlay.onSelectLanguage = { [weak self] choice in self?.selectLanguage(choice) }
        let recorder = self.recorder
        overlay.levelProvider = { recorder.level }

        push(cfg)
        if let e = store.lastError { status.report(e) }
        overlay.start()

        installSignalHandlers()
        installMemoryPressureHandler()
        observeSleepAndLock()
        Permissions.requestMissing()
        startHotkeys()
        startWhisper()
        statusBar.refreshOllamaModels()
        Log.write("SəsYaz запущен")
    }

    func applicationWillTerminate(_ notification: Notification) {
        dictation?.shutdown()
        server?.stopAndWait(timeout: 2)
        Log.write("SəsYaz закрыт")
    }

    // MARK: - Настройки

    /// Раздаёт настройки всем частям.
    private func push(_ cfg: Config) {
        server.config = cfg
        transcriber.config = cfg
        ollama.config = cfg
        dictation.config = cfg
        status.soundsEnabled = cfg.playSounds
        hotkeys.trigger = cfg.triggerKey
        hotkeys.modifier = cfg.structureModifier
        overlay.position = cfg.overlayPosition
        overlay.alwaysVisible = cfg.overlayAlwaysVisible
        overlay.setLanguages(cfg.enabledLanguages, selected: cfg.effectiveDictationLanguage)
    }

    private func apply(old: Config, new: Config) {
        push(new)
        statusBar.refresh()
        if old.whisperServerSettings != new.whisperServerSettings {
            restartWhisper()
        }
    }

    private func reloadConfig() {
        store.load()
        if let e = store.lastError {
            status.report(e)
        } else {
            status.set("Настройки перечитаны")
        }
    }

    // MARK: - Язык диктовки

    /// Двойное нажатие клавиши записи: следующий из включённых языков.
    private func switchLanguage() {
        let cfg = store.config
        selectLanguage(cfg.effectiveDictationLanguage.next(among: cfg.enabledLanguages))
        status.sound("Bottle")
        overlay.flashLanguages()
    }

    private func selectLanguage(_ choice: DictationLanguage) {
        guard choice != store.config.dictationLanguage else { return }
        store.update { $0.dictationLanguage = choice }
        Log.write("Язык диктовки: \(choice.rawValue)")
    }

    // MARK: - Распознавание

    private func startWhisper() {
        status.set("Загружаю модель распознавания…")
        Task {
            await server.cleanUpOrphans()
            do {
                try await server.ensureRunning()
                status.set("Готово")
            } catch {
                status.report(error.localizedDescription)
            }
        }
    }

    private func restartWhisper() {
        status.set("Перезапускаю распознавание…")
        Task {
            do {
                try await server.restart()
                status.clearError()
                status.set("Готово")
            } catch {
                status.report(error.localizedDescription)
            }
        }
    }

    private func serverEvent(_ event: WhisperServer.Event) {
        switch event {
        case .loading: status.set("Загружаю модель распознавания…")
        case .ready: status.set("Готово")
        case .failed(let message): status.report(message)
        case .unloaded: status.set("Модель выгружена из памяти, загрузится при записи")
        }
    }

    // MARK: - Клавиша

    private func startHotkeys() {
        if hotkeys.start() { return }
        status.set("Нужен «Мониторинг ввода», чтобы слышать клавишу")
        tapRetryTask?.cancel()
        tapRetryTask = Task { [weak self] in
            var attempts = 0
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                guard let self else { return }
                attempts += 1
                if self.hotkeys.start() {
                    self.status.set("Готово")
                    return
                }
                if attempts == 5 {
                    // macOS часто применяет «Мониторинг ввода» только после перезапуска.
                    self.status.set("Включили «Мониторинг ввода»? Перезапустите приложение из меню")
                }
            }
        }
    }

    // MARK: - Система

    /// `pkill SesYaz` (так делает ./build.sh install), выход из терминала и т. п. присылают сигнал,
    /// а не «Выйти». Без обработчика приложение умирало, не остановив whisper-server.
    private func installSignalHandlers() {
        for sig in [SIGTERM, SIGINT, SIGHUP] {
            signal(sig, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            source.setEventHandler {
                MainActor.assumeIsolated { NSApp.terminate(nil) }
            }
            source.resume()
            signalSources.append(source)
        }
    }

    /// Mac просит память — выгружаем модель Ollama (~5 ГБ): иначе swap тормозит и Whisper.
    /// Следующий промпт загрузит её снова (прогрев начинается, как только зажали Fn+Shift).
    private func installMemoryPressureHandler() {
        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.ollama.unloadIfIdle() }
        }
        source.resume()
        memoryPressure = source
    }

    /// Сон, блокировка экрана, смена пользователя: отпускание клавиши в это время теряется,
    /// поэтому запись отменяем сразу, а не ждём.
    private func observeSleepAndLock() {
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.willSleepNotification,
                     NSWorkspace.screensDidSleepNotification,
                     NSWorkspace.sessionDidResignActiveNotification] {
            observe(workspace, name)
        }
        observe(DistributedNotificationCenter.default(), Notification.Name("com.apple.screenIsLocked"))
    }

    private func observe(_ center: NotificationCenter, _ name: Notification.Name) {
        let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, case .recording = self.dictation.phase else { return }
                Log.write("Запись отменена: \(name.rawValue)")
                self.dictation.cancelRecording()
                self.hotkeys.reset()
            }
        }
        observers.append((center, token))
    }
}
